import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../domain/patrimonio_ocr_service.dart';

/// Diagnóstico de validação física do OCR — SÓ ativo quando o app é
/// compilado com `--dart-define=OCR_DIAGNOSTICO=true` (build de teste). Na
/// release definitiva (sem o define) é `false` e nada deste arquivo roda.
const bool scannerDiagnosticoOcrAtivo = bool.fromEnvironment('OCR_DIAGNOSTICO');

/// Estatísticas de um quadro capturado do preview — usadas para provar se o
/// `RepaintBoundary.toImage()` devolve a imagem real da câmera ou um quadro
/// vazio (preto/transparente/uniforme).
class QuadroEstatisticas {
  const QuadroEstatisticas({
    required this.luminanciaMedia,
    required this.desvioPadrao,
    required this.fracaoTransparente,
  });

  final double luminanciaMedia;
  final double desvioPadrao;
  final double fracaoTransparente;

  /// Quadro sem conteúdo útil: praticamente uniforme ou quase todo
  /// transparente.
  bool get suspeitoVazio => desvioPadrao < 3 || fracaoTransparente > 0.5;
}

/// Calcula [QuadroEstatisticas] amostrando o RGBA bruto de [image] (a cada
/// ~16 pixels — barato). Só chamado com o diagnóstico ativo.
Future<QuadroEstatisticas> calcularEstatisticasQuadro(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) {
    return const QuadroEstatisticas(
      luminanciaMedia: 0,
      desvioPadrao: 0,
      fracaoTransparente: 1,
    );
  }
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  var n = 0;
  var soma = 0.0;
  var somaQ = 0.0;
  var transparentes = 0;
  for (var i = 0; i + 3 < bytes.length; i += 64) {
    final a = bytes[i + 3];
    if (a < 16) transparentes++;
    final y = 0.299 * bytes[i] + 0.587 * bytes[i + 1] + 0.114 * bytes[i + 2];
    soma += y;
    somaQ += y * y;
    n++;
  }
  if (n == 0) {
    return const QuadroEstatisticas(
      luminanciaMedia: 0,
      desvioPadrao: 0,
      fracaoTransparente: 1,
    );
  }
  final media = soma / n;
  final variancia = (somaQ / n) - media * media;
  return QuadroEstatisticas(
    luminanciaMedia: media,
    desvioPadrao: variancia > 0 ? _raiz(variancia) : 0,
    fracaoTransparente: transparentes / n,
  );
}

double _raiz(double v) {
  var x = v;
  for (var i = 0; i < 20; i++) {
    x = 0.5 * (x + v / x);
  }
  return x;
}

class DiagnosticoOcrDados {
  int capturas = 0;
  int capturasVazias = 0;
  int ocrChamadas = 0;
  int ocrErros = 0;
  int ocrAtivosMax = 0;
  int ultimaLargura = 0;
  int ultimaAltura = 0;
  int msCapturaUltima = 0;
  int msOcrUltimo = 0;
  int msOcrMax = 0;
  int msOcrTotal = 0;
  QuadroEstatisticas? estatisticas;
  Uint8List? ultimoPng;
  List<String> ultimosCandidatos = const [];
  String? ultimoErro;
}

/// Estado observável do painel de diagnóstico.
class DiagnosticoOcr extends ChangeNotifier {
  final dados = DiagnosticoOcrDados();

  void notificar() => notifyListeners();
}

/// Decorator de [PatrimonioOcrService]: delega 100% ao serviço real (sem
/// alterar o resultado) e só mede tempo/erros/candidatos brutos — o
/// orquestrador engole exceções do OCR, então este é o único lugar onde elas
/// ficam visíveis. Nunca cria uma segunda pipeline de OCR.
class PatrimonioOcrServiceDiagnostico implements PatrimonioOcrService {
  PatrimonioOcrServiceDiagnostico(this._interno, this._diag);

  final PatrimonioOcrService _interno;
  final DiagnosticoOcr _diag;
  int _ativos = 0;

  @override
  Future<List<String>> reconhecerCandidatosTombamento({
    required Uint8List imagemPng,
    required int larguraPx,
    required int alturaPx,
    required ui.Rect areaLeituraRelativa,
  }) async {
    final d = _diag.dados;
    final sw = Stopwatch()..start();
    d.ocrChamadas++;
    _ativos++;
    if (_ativos > d.ocrAtivosMax) d.ocrAtivosMax = _ativos;
    try {
      final r = await _interno.reconhecerCandidatosTombamento(
        imagemPng: imagemPng,
        larguraPx: larguraPx,
        alturaPx: alturaPx,
        areaLeituraRelativa: areaLeituraRelativa,
      );
      d.ultimosCandidatos = r;
      return r;
    } catch (e) {
      d.ocrErros++;
      d.ultimoErro = e.toString();
      rethrow;
    } finally {
      _ativos--;
      sw.stop();
      d.msOcrUltimo = sw.elapsedMilliseconds;
      d.msOcrTotal += d.msOcrUltimo;
      if (d.msOcrUltimo > d.msOcrMax) d.msOcrMax = d.msOcrUltimo;
      _diag.notificar();
    }
  }

  @override
  Future<void> dispose() => _interno.dispose();
}

/// Painel de diagnóstico, discreto e colapsável: por padrão só uma pílula
/// de uma linha (não rouba a câmera); ao tocar, expande a miniatura do
/// quadro REALMENTE enviado ao OCR (rotação/enquadramento/vazio) + métricas.
class DiagnosticoOcrPainel extends StatefulWidget {
  const DiagnosticoOcrPainel({
    super.key,
    required this.diag,
    required this.areaRelativa,
  });

  final DiagnosticoOcr diag;
  final Rect areaRelativa;

  @override
  State<DiagnosticoOcrPainel> createState() => _DiagnosticoOcrPainelState();
}

class _DiagnosticoOcrPainelState extends State<DiagnosticoOcrPainel> {
  bool _aberto = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_aberto)
          _DiagnosticoOcrDetalhe(
            diag: widget.diag,
            areaRelativa: widget.areaRelativa,
          ),
        ListenableBuilder(
          listenable: widget.diag,
          builder: (context, _) {
            final d = widget.diag.dados;
            return GestureDetector(
              onTap: () => setState(() => _aberto = !_aberto),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0x99000000),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  "OCR diag ${_aberto ? "-" : "+"}  n=${d.ocrChamadas} "
                  "ult=${d.msOcrUltimo}ms",
                  style: const TextStyle(color: Colors.white70, fontSize: 10),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _DiagnosticoOcrDetalhe extends StatelessWidget {
  const _DiagnosticoOcrDetalhe({
    required this.diag,
    required this.areaRelativa,
  });

  final DiagnosticoOcr diag;
  final Rect areaRelativa;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: diag,
      builder: (context, _) {
        final d = diag.dados;
        final e = d.estatisticas;
        final media = d.ocrChamadas == 0 ? 0 : d.msOcrTotal ~/ d.ocrChamadas;
        final linhas = <String>[
          'OCR DIAG  capt=${d.capturas} vazias=${d.capturasVazias}',
          'frame ${d.ultimaLargura}x${d.ultimaAltura}  '
              'capt ${d.msCapturaUltima}ms',
          if (e != null)
            'lum=${e.luminanciaMedia.toStringAsFixed(0)} '
                'dp=${e.desvioPadrao.toStringAsFixed(1)} '
                'transp=${(e.fracaoTransparente * 100).toStringAsFixed(0)}%'
                '${e.suspeitoVazio ? "  ** VAZIO? **" : ""}',
          'ocr n=${d.ocrChamadas} err=${d.ocrErros} '
              'ult=${d.msOcrUltimo}ms med=${media}ms max=${d.msOcrMax}ms '
              'simult.max=${d.ocrAtivosMax}',
          'cand: ${d.ultimosCandidatos.isEmpty ? "-" : d.ultimosCandidatos.join(" | ")}',
          if (d.ultimoErro != null) 'erro: ${d.ultimoErro}',
        ];
        return IgnorePointer(
          child: Container(
            padding: const EdgeInsets.all(6),
            color: const Color(0xCC000000),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (d.ultimoPng != null)
                  Container(
                    width: 72,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.amber),
                    ),
                    child: AspectRatio(
                      aspectRatio: d.ultimaLargura == 0
                          ? 1
                          : d.ultimaLargura / d.ultimaAltura,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(
                            d.ultimoPng!,
                            fit: BoxFit.fill,
                            gaplessPlayback: true,
                          ),
                          FractionallySizedBox(
                            alignment: Alignment(
                              2 * areaRelativa.left / (1 - areaRelativa.width) -
                                  1,
                              2 * areaRelativa.top / (1 - areaRelativa.height) -
                                  1,
                            ),
                            widthFactor: areaRelativa.width,
                            heightFactor: areaRelativa.height,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(color: Colors.greenAccent),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: Text(
                    linhas.join('\n'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontFamily: 'monospace',
                      height: 1.25,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
