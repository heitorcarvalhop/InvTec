import "dart:async";
import "dart:typed_data";
import "dart:ui";

import "package:invtec/features/patrimonios/domain/patrimonio_ocr_service.dart";

/// Fake de [PatrimonioOcrService] para testar [ScannerLeituraOrquestrador]
/// (e, por extensao, [ScannerEstabilizadorLeitura] atraves dele) sem
/// NENHUMA dependencia do plugin real do ML Kit.
///
/// [programarResposta] enfileira os candidatos BRUTOS que a PROXIMA
/// chamada a [reconhecerCandidatosTombamento] deve devolver; depois que a
/// fila esgota, toda chamada adicional devolve [respostaPadrao] (lista
/// vazia por padrao, ou seja, nenhum texto plausivel). Isso imita o
/// comportamento real: a UI chama este metodo periodicamente, e a resposta
/// pode variar quadro a quadro (inclusive virar vazia quando a etiqueta sai
/// de quadro).
///
/// [portao], quando definido, suspende QUALQUER chamada em andamento ate
/// ser completado — usado para testar que uma resposta de OCR que chega
/// DEPOIS de um reset (tentarNovamente/trocarModo) e descartada pela
/// geracao do orquestrador, nunca aplicada por engano.
class FakePatrimonioOcrService implements PatrimonioOcrService {
  final List<List<String>> _respostasProgramadas = [];
  int _proximaResposta = 0;

  List<String> respostaPadrao = const [];

  Completer<void>? portao;

  /// Quando definido, [reconhecerCandidatosTombamento] lança em vez de
  /// responder — simula plugin nativo indisponível/falha de I/O.
  Object? erro;

  int chamadasCount = 0;
  bool disposeChamado = false;

  /// Parametros da ULTIMA chamada — usado para provar que a area de
  /// leitura/dimensoes recebidas pelo orquestrador sao exatamente as
  /// repassadas pela UI, sem nenhuma transformacao por fora deste servico.
  Rect? ultimaAreaLeituraRelativa;
  int? ultimaLarguraPx;
  int? ultimaAlturaPx;

  void programarResposta(List<String> candidatos) {
    _respostasProgramadas.add(candidatos);
  }

  @override
  Future<List<String>> reconhecerCandidatosTombamento({
    required Uint8List imagemPng,
    required int larguraPx,
    required int alturaPx,
    required Rect areaLeituraRelativa,
  }) async {
    chamadasCount++;
    ultimaAreaLeituraRelativa = areaLeituraRelativa;
    ultimaLarguraPx = larguraPx;
    ultimaAlturaPx = alturaPx;
    final porta = portao;
    if (porta != null) await porta.future;
    final falha = erro;
    if (falha != null) throw falha;

    if (_proximaResposta < _respostasProgramadas.length) {
      return _respostasProgramadas[_proximaResposta++];
    }
    return respostaPadrao;
  }

  @override
  Future<void> dispose() async {
    disposeChamado = true;
  }
}
