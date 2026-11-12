import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';

import '../domain/patrimonio_ocr_service.dart';
import '../domain/tombamento_normalizacao.dart';

/// Implementação concreta de [PatrimonioOcrService] com
/// `google_mlkit_text_recognition`. Escreve os bytes recebidos num arquivo
/// temporário (via `path_provider`) e usa `InputImage.fromFilePath` — mais
/// simples e mais confiável do que montar `InputImage.fromBytes` com
/// metadata NV21/YUV manualmente; o custo de I/O de um arquivo pequeno (um
/// screenshot do preview, não um frame de câmera bruto a 30fps) é
/// desprezível frente à latência do próprio reconhecimento nativo. O
/// arquivo temporário é SEMPRE apagado no `finally`, inclusive em erro.
///
/// Granularidade escolhida: [TextLine] (não [TextBlock]). Um [TextBlock]
/// pode agrupar várias linhas (ex.: um rótulo "Patrimônio" numa linha e o
/// número gravado na linha de baixo) num ÚNICO `boundingBox`, que
/// ultrapassa a área de leitura só por causa do rótulo; comparar linha a
/// linha evita incluir esse rótulo apenas porque compartilha bloco com o
/// número — dá uma interseção com a área de leitura muito mais fiel ao que
/// está fisicamente dentro do retângulo mostrado ao usuário.
///
/// Mantém uma única instância de `TextRecognizer` (quando [processarImagem]
/// não é informado), nunca recriada por chamada — reutilizada até
/// [dispose]. NUNCA loga o texto reconhecido nem os bytes da imagem (regra
/// do projeto: nunca logar números completos de patrimônio nem imagens em
/// produção).
class PatrimonioOcrServiceMlkit implements PatrimonioOcrService {
  /// [processarImagem] permite substituir completamente a chamada ao ML
  /// Kit (ex.: em testes, que nunca podem acionar o `MethodChannel` real
  /// de [TextRecognizer]) — quando informado, NENHUM [TextRecognizer] é
  /// criado internamente, então [dispose] não tem nada próprio para
  /// fechar. Quando omitido (uso normal em produção), um [TextRecognizer]
  /// é criado e mantido internamente, e [dispose] o fecha.
  ///
  /// [fracaoMinimaDentroDaArea] é repassado para
  /// [ocrCaixaEstaDentroDaArea] (padrão 50%).
  PatrimonioOcrServiceMlkit({
    Future<RecognizedText> Function(InputImage imagem)? processarImagem,
    Future<Directory> Function()? obterDiretorioTemporario,
    double fracaoMinimaDentroDaArea = 0.5,
  }) : _processarImagemOverride = processarImagem,
       _recognizer = processarImagem == null ? TextRecognizer() : null,
       _obterDiretorioTemporario =
           obterDiretorioTemporario ?? getTemporaryDirectory,
       _fracaoMinimaDentroDaArea = fracaoMinimaDentroDaArea,
       assert(fracaoMinimaDentroDaArea > 0 && fracaoMinimaDentroDaArea <= 1);

  final Future<RecognizedText> Function(InputImage imagem)?
  _processarImagemOverride;
  final TextRecognizer? _recognizer;
  final Future<Directory> Function() _obterDiretorioTemporario;
  final double _fracaoMinimaDentroDaArea;

  Future<RecognizedText> _processarImagem(InputImage imagem) {
    final override = _processarImagemOverride;
    if (override != null) return override(imagem);
    return _recognizer!.processImage(imagem);
  }

  @override
  Future<List<String>> reconhecerCandidatosTombamento({
    required Uint8List imagemPng,
    required int larguraPx,
    required int alturaPx,
    required Rect areaLeituraRelativa,
  }) async {
    final diretorio = await _obterDiretorioTemporario();
    final arquivo = File(
      '${diretorio.path}${Platform.pathSeparator}'
      'patrimonio_scanner_ocr_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    try {
      await arquivo.writeAsBytes(imagemPng, flush: true);
      final reconhecido = await _processarImagem(
        InputImage.fromFilePath(arquivo.path),
      );

      final areaPx = ocrAreaLeituraRelativaParaPixels(
        areaLeituraRelativa,
        larguraPx: larguraPx,
        alturaPx: alturaPx,
      );

      final candidatos = <String>[];
      final chaves = <String>{};
      for (final bloco in reconhecido.blocks) {
        for (final linha in bloco.lines) {
          if (!ocrCaixaEstaDentroDaArea(
            linha.boundingBox,
            areaPx,
            fracaoMinima: _fracaoMinimaDentroDaArea,
          )) {
            continue;
          }
          for (final bruto in ocrExtrairCandidatosTombamentoDaLinha(
            linha.text,
          )) {
            // Mesma equivalência usada em todo o projeto: 03637097 e
            // 3637097 são o MESMO candidato.
            final chave = normalizarTombamentoParaComparacao(
              bruto,
            ).chaveComparacao;
            if (chave != null && chaves.add(chave)) candidatos.add(bruto);
          }
        }
      }
      return candidatos;
    } finally {
      if (await arquivo.exists()) {
        await arquivo.delete();
      }
    }
  }

  @override
  Future<void> dispose() async {
    await _recognizer?.close();
  }
}
