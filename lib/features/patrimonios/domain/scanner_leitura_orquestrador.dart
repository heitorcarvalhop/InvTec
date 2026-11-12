import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'patrimonio_ocr_service.dart';
import 'patrimonio_repository.dart';
import 'patrimonio_scanner.dart';
import 'scanner_estabilizador_leitura.dart';

/// Qual fonte de leitura `ScannerLeituraOrquestrador` processa. Controlado
/// pelo usuário via `trocarModo` — `automatico` é o padrão.
enum ScannerModoLeitura {
  /// Processa código de barras E OCR, sem exigir escolha prévia do
  /// usuário — modo padrão.
  automatico,

  /// Ignora OCR inteiramente: `registrarQuadroParaOcr` é um no-op e NUNCA
  /// aciona `PatrimonioOcrService` (path rápido, sem custo de
  /// processamento de imagem).
  codigoBarras,

  /// Ignora código de barras inteiramente: `registrarDeteccaoCodigoBarras`
  /// é um no-op.
  numero,
}

/// Como a ÚLTIMA consulta ao banco disparada pelo orquestrador foi
/// originada — usado pela coleta em massa para rotular cada item da lista
/// (ver [ScannerLeituraOrquestrador.origemUltimaConsulta]). Só proveniência;
/// nunca muda nenhuma regra de leitura.
enum ScannerOrigemConsulta {
  /// Código de barras estável (com ou sem concordância do OCR).
  codigoBarras,

  /// Número impresso reconhecido por OCR e considerado confiável.
  ocr,

  /// Número do OCR confirmado visualmente pelo usuário
  /// ([ScannerLeituraOrquestrador.confirmarLeituraVisual]).
  confirmacaoVisual,

  /// Digitado/corrigido manualmente (definido por quem usa a entrada manual;
  /// o orquestrador nunca produz este valor sozinho).
  entradaManual,
}

/// Estado observável de `ScannerLeituraOrquestrador` — união fechada
/// (sealed) com 6 casos. A UI observa [ScannerLeituraOrquestrador.estado]
/// (um `ValueNotifier`) e decide o que mostrar para cada caso; o
/// orquestrador nunca decide isso.
sealed class ScannerEstadoLeitura {
  const ScannerEstadoLeitura();
}

/// Nenhuma leitura em andamento resolvida/pendente — câmera/OCR podem
/// continuar alimentando o orquestrador normalmente.
class ScannerEstadoAguardandoEstabilidade extends ScannerEstadoLeitura {
  const ScannerEstadoAguardandoEstabilidade();
}

/// Ver [ScannerVeredictoAmbiguidadeNoFrame] — a UI deve orientar o usuário
/// a reenquadrar a etiqueta. Novos registros continuam sendo processados
/// normalmente neste estado (nunca travado esperando uma ação explícita).
class ScannerEstadoAmbiguidadeNoFrame extends ScannerEstadoLeitura {
  const ScannerEstadoAmbiguidadeNoFrame({required this.origens});

  final Set<ScannerOrigemLeitura> origens;
}

/// Ver [ScannerVeredictoDuvidoso] — só o OCR estabilizou. Só avança para
/// consulta ao banco depois de [ScannerLeituraOrquestrador.confirmarLeituraVisual]
/// explícito; novos registros de código de barras/OCR são ignorados
/// enquanto este estado estiver ativo (ver
/// [ScannerLeituraOrquestrador.tentarNovamente]/
/// [ScannerLeituraOrquestrador.rejeitarLeituraVisual] para sair dele sem
/// confirmar).
class ScannerEstadoConfirmacaoVisualNecessaria extends ScannerEstadoLeitura {
  const ScannerEstadoConfirmacaoVisualNecessaria({required this.valorOcrBruto});

  final String valorOcrBruto;
}

/// Ver [ScannerVeredictoDivergente] — nunca escolhido automaticamente; só
/// [ScannerLeituraOrquestrador.tentarNovamente] sai deste estado (nesta
/// rodada não há um método para "escolher" um dos dois valores — essa
/// decisão de UX fica para a próxima rodada/UI, que pode, por exemplo,
/// pedir uma nova leitura ou abrir a entrada manual já preenchida com um
/// dos dois valores).
class ScannerEstadoDivergencia extends ScannerEstadoLeitura {
  const ScannerEstadoDivergencia({
    required this.codigoBarraBruto,
    required this.ocrBruto,
  });

  final String codigoBarraBruto;
  final String ocrBruto;
}

/// `resolverCodigoEscaneado` já foi disparado e ainda não respondeu —
/// nenhum novo registro de código de barras/OCR é processado enquanto este
/// estado estiver ativo (trava de "nunca duas consultas simultâneas").
class ScannerEstadoConsultando extends ScannerEstadoLeitura {
  const ScannerEstadoConsultando();
}

/// `resolverCodigoEscaneado` já respondeu — [resultado] reaproveita
/// inteiramente o enum/classe existente (nunca um novo tipo de resultado).
/// Só [ScannerLeituraOrquestrador.tentarNovamente] sai deste estado.
class ScannerEstadoResultado extends ScannerEstadoLeitura {
  const ScannerEstadoResultado(this.resultado);

  final ScannerResultado resultado;
}

/// Orquestrador de leitura combinada do scanner patrimonial — a peça que a
/// UI efetivamente consome. Combina [ScannerModoLeitura], o estabilizador
/// ([ScannerEstabilizadorLeitura]), um [PatrimonioOcrService] injetado e
/// `resolverCodigoEscaneado` + [PatrimonioRepository] (já existentes, não
/// alterados).
///
/// REGRA MAIS IMPORTANTE desta classe: nenhum caminho de código leva de um
/// [ScannerVeredictoAmbiguidadeNoFrame]/[ScannerVeredictoDivergente]/
/// [ScannerVeredictoAguardando] direto para `resolverCodigoEscaneado` — SÓ
/// a partir de [ScannerVeredictoConfiavel] (direto, automático) ou depois
/// de [confirmarLeituraVisual] explícito (a partir de
/// [ScannerVeredictoDuvidoso]/[ScannerEstadoConfirmacaoVisualNecessaria]).
/// Ver [_aplicarVeredito].
///
/// Velocidade: um código de barras estável (mesmo valor visto
/// [ScannerEstabilizadorLeitura.observacoesParaEstabilizar] vezes numa
/// janela curta) consulta o banco na hora, sem esperar nenhum quadro de OCR;
/// o OCR só o contradiz se JÁ tiver visto, de forma repetida, outro
/// tombamento válido (divergência -> confirmação, nunca abre sozinho).
///
/// Nunca duas consultas simultâneas: [_consultando] trava qualquer nova
/// chamada a `resolverCodigoEscaneado` enquanto uma já está em voo — mesma
/// regra que já existe em `PatrimonioScannerPage._processando` (ver esse
/// arquivo, só leitura, nunca editado por este agente).
///
/// Estado observável via [estado] (`ValueNotifier`, de
/// `package:flutter/foundation.dart` — uma primitiva de valor observável,
/// não um widget; escolhida em vez de `Stream` porque a UI só precisa do
/// ÚLTIMO estado a qualquer momento, nunca do histórico de transições, e
/// `ValueListenableBuilder` já é o padrão usado no resto do app para isso
/// — ver `PatrimonioScannerPage` com `MobileScannerController`, que também
/// é um `ValueNotifier`).
class ScannerLeituraOrquestrador {
  ScannerLeituraOrquestrador({
    required PatrimonioRepository repositorio,
    required PatrimonioOcrService ocrService,
    ScannerModoLeitura modoInicial = ScannerModoLeitura.automatico,
    int observacoesParaEstabilizar = 2,
    RelogioScanner? relogio,
  }) : _modo = modoInicial,
       // ignore: prefer_initializing_formals
       _repositorio = repositorio,
       // ignore: prefer_initializing_formals
       _ocrService = ocrService,
       _estabilizador = ScannerEstabilizadorLeitura(
         observacoesParaEstabilizar: observacoesParaEstabilizar,
         relogio: relogio,
       );

  final PatrimonioRepository _repositorio;
  final PatrimonioOcrService _ocrService;
  final ScannerEstabilizadorLeitura _estabilizador;

  ScannerModoLeitura _modo;

  /// Modo de leitura atual.
  ScannerModoLeitura get modo => _modo;

  bool _consultando = false;

  /// Opcional (usado só pelo modo "Em massa"): quando devolve `true` para o
  /// valor bruto de uma leitura [ScannerVeredictoConfiavel], a leitura é
  /// descartada em silêncio — nenhuma consulta ao banco, nenhum estado novo
  /// — e o orquestrador continua aceitando leituras (câmera intacta). Serve
  /// para o MESMO patrimônio parado na frente da câmera nunca ser
  /// reconsultado/re-adicionado. `null` (padrão) = comportamento 2.1 inalterado.
  bool Function(String valorBruto)? ignorarLeituraConfiavel;

  ScannerOrigemConsulta _origemUltimaConsulta = ScannerOrigemConsulta.codigoBarras;

  /// Origem da consulta que produziu o [ScannerEstadoResultado] atual.
  ScannerOrigemConsulta get origemUltimaConsulta => _origemUltimaConsulta;

  /// Incrementado por [tentarNovamente]/[trocarModo] — qualquer resposta
  /// assíncrona pendente (OCR em andamento, consulta ao banco em voo) que
  /// chegar depois de um reset é descartada (nunca sobrescreve um estado
  /// mais novo/resetado com uma resposta obsoleta).
  int _geracao = 0;

  /// Estado observável — ver [ScannerEstadoLeitura]. A UI deve observar
  /// via `ValueListenableBuilder`/`addListener`, nunca ler só uma vez.
  final ValueNotifier<ScannerEstadoLeitura> estado = ValueNotifier(
    const ScannerEstadoAguardandoEstabilidade(),
  );

  /// `true` quando a UI deve capturar/enviar quadros ao OCR: nunca no modo
  /// Código de barras, e nunca enquanto uma consulta/resultado/confirmação
  /// ocupa o orquestrador (nada seria aproveitado).
  bool get aceitaQuadrosOcr =>
      _modo != ScannerModoLeitura.codigoBarras && _podeProcessarNovosRegistros;

  bool get _podeProcessarNovosRegistros {
    if (_consultando) return false;
    final atual = estado.value;
    return atual is ScannerEstadoAguardandoEstabilidade ||
        atual is ScannerEstadoAmbiguidadeNoFrame;
  }

  /// Chamado a cada `onDetect` do `mobile_scanner` — [valoresBrutos] deve
  /// conter o `rawValue` de TODOS os códigos de barras decodificados
  /// naquele frame (nunca só o primeiro: ver
  /// [ScannerEstabilizadorLeitura.registrarCodigoBarra] para como a
  /// ambiguidade de múltiplos códigos no mesmo frame é tratada). No-op em
  /// [ScannerModoLeitura.numero] e enquanto uma consulta estiver em voo ou
  /// o estado exigir ação explícita do usuário (ver
  /// [_podeProcessarNovosRegistros]).
  void registrarDeteccaoCodigoBarras(List<String> valoresBrutos) {
    if (_modo == ScannerModoLeitura.numero) return;
    if (!_podeProcessarNovosRegistros) return;
    _aplicarVeredito(_estabilizador.registrarCodigoBarra(valoresBrutos));
  }

  /// Chamado periodicamente pela UI com um snapshot do preview da câmera
  /// (via `RepaintBoundary.toImage()` — NUNCA de `BarcodeCapture.image`,
  /// ver [PatrimonioOcrService]). No-op em [ScannerModoLeitura.codigoBarras]
  /// (nunca aciona [PatrimonioOcrService] nesse modo) e enquanto uma
  /// consulta estiver em voo ou o estado exigir ação explícita do usuário.
  Future<void> registrarQuadroParaOcr({
    required Uint8List imagemPng,
    required int larguraPx,
    required int alturaPx,
    required Rect areaLeituraRelativa,
  }) async {
    if (_modo == ScannerModoLeitura.codigoBarras) return;
    if (!_podeProcessarNovosRegistros) return;

    final geracaoDaChamada = _geracao;
    // Uma falha do serviço de OCR (plugin nativo indisponível, erro de
    // I/O etc.) é tratada exatamente como "nenhum texto plausível neste
    // quadro" (lista vazia) — OCR ausente/falho NUNCA bloqueia um código de
    // barras estável.
    List<String> candidatos;
    try {
      candidatos = await _ocrService.reconhecerCandidatosTombamento(
        imagemPng: imagemPng,
        larguraPx: larguraPx,
        alturaPx: alturaPx,
        areaLeituraRelativa: areaLeituraRelativa,
      );
    } catch (_) {
      candidatos = const [];
    }
    // O orquestrador pode ter sido resetado (nova tentativa/troca de modo)
    // enquanto o OCR processava — uma resposta obsoleta nunca sobrescreve
    // um estado mais novo.
    if (geracaoDaChamada != _geracao) return;
    if (!_podeProcessarNovosRegistros) return;

    _aplicarVeredito(_estabilizador.registrarOcr(candidatos));
  }

  /// Único ponto de conversão [ScannerVeredito] -> [ScannerEstadoLeitura] —
  /// e único ponto que decide SE dispara `resolverCodigoEscaneado` (ver a
  /// regra mais importante desta classe, no dartdoc acima). Um código de
  /// barras estável consulta IMEDIATAMENTE: nunca há espera fixa pelo OCR
  /// (a única barreira é uma contradição do OCR já observada, tratada pelo
  /// estabilizador como [ScannerVeredictoDivergente]).
  void _aplicarVeredito(ScannerVeredito veredito) {
    switch (veredito) {
      case ScannerVeredictoAguardando():
        estado.value = const ScannerEstadoAguardandoEstabilidade();
      case ScannerVeredictoAmbiguidadeNoFrame(origens: final origens):
        estado.value = ScannerEstadoAmbiguidadeNoFrame(origens: origens);
      case ScannerVeredictoDivergente(
        codigoBarraBruto: final codigoBarraBruto,
        ocrBruto: final ocrBruto,
      ):
        estado.value = ScannerEstadoDivergencia(
          codigoBarraBruto: codigoBarraBruto,
          ocrBruto: ocrBruto,
        );
      case ScannerVeredictoDuvidoso(valorOcrBruto: final valorOcrBruto):
        estado.value = ScannerEstadoConfirmacaoVisualNecessaria(
          valorOcrBruto: valorOcrBruto,
        );
      case ScannerVeredictoConfiavel(
        valorBruto: final valorBruto,
        origem: final origem,
      ):
        if (ignorarLeituraConfiavel?.call(valorBruto) ?? false) {
          // Recomeça a contagem: leituras ignoradas nunca deixam resíduo que
          // contamine a próxima etiqueta.
          _estabilizador.reiniciar();
          estado.value = const ScannerEstadoAguardandoEstabilidade();
          return;
        }
        _origemUltimaConsulta = origem == ScannerOrigemLeitura.ocr
            ? ScannerOrigemConsulta.ocr
            : ScannerOrigemConsulta.codigoBarras;
        unawaited(_consultar(valorBruto));
    }
  }

  Future<void> _consultar(String codigoLido) async {
    if (_consultando) return; // nunca duas consultas simultâneas
    _consultando = true;
    final geracaoDaChamada = _geracao;
    estado.value = const ScannerEstadoConsultando();

    // resolverCodigoEscaneado nunca lança (toda falha já vem classificada
    // como ScannerResultadoTipo.acessoInsuficiente/falhaConsulta) — este
    // catch é só uma segunda camada de defesa, nunca esperado disparar na
    // prática (mesma defesa de PatrimonioScannerPage._processar).
    ScannerResultado resultado;
    try {
      resultado = await resolverCodigoEscaneado(_repositorio, codigoLido);
    } catch (_) {
      resultado = ScannerResultado.falhaConsulta(codigoLido);
    }

    _consultando = false;
    if (geracaoDaChamada != _geracao) return;
    estado.value = ScannerEstadoResultado(resultado);
  }

  /// Só válido a partir de [ScannerEstadoConfirmacaoVisualNecessaria] —
  /// qualquer outro estado é um no-op (nunca dispara uma consulta por
  /// engano). Dispara `resolverCodigoEscaneado` com o valor de OCR já
  /// confirmado pelo usuário.
  void confirmarLeituraVisual() {
    final atual = estado.value;
    if (atual is! ScannerEstadoConfirmacaoVisualNecessaria) return;
    _origemUltimaConsulta = ScannerOrigemConsulta.confirmacaoVisual;
    unawaited(_consultar(atual.valorOcrBruto));
  }

  /// Reseta o estabilizador (código de barras E OCR) e volta para
  /// [ScannerEstadoAguardandoEstabilidade] — usado por "escanear
  /// novamente"/nova tentativa, a partir de QUALQUER estado (inclusive
  /// durante uma consulta em voo: a resposta dela, quando chegar, é
  /// descartada por ser de uma geração antiga — ver [_geracao]).
  void tentarNovamente() {
    _geracao++;
    _consultando = false;
    _estabilizador.reiniciar();
    estado.value = const ScannerEstadoAguardandoEstabilidade();
  }

  /// Alias semântico de [tentarNovamente] para o botão "essa não é a
  /// leitura certa" em [ScannerEstadoConfirmacaoVisualNecessaria] — mesmo
  /// efeito (reseta e volta a aguardar), nome mais claro nesse contexto
  /// para a UI.
  void rejeitarLeituraVisual() => tentarNovamente();

  /// Troca o modo de leitura — sempre reseta o estabilizador (ver
  /// [tentarNovamente]), mesmo que o novo modo seja igual ao atual (idempotente
  /// o suficiente para a UI nunca precisar checar antes de chamar).
  void trocarModo(ScannerModoLeitura novoModo) {
    _modo = novoModo;
    tentarNovamente();
  }

  /// Libera o [PatrimonioOcrService] injetado e o [ValueNotifier] de
  /// [estado]. Chamar uma única vez, quando a UI for descartada.
  Future<void> dispose() async {
    estado.dispose();
    await _ocrService.dispose();
  }
}
