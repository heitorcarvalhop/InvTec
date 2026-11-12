import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../auth/presentation/current_permissions_controller.dart';
import '../ajuste_direto/presentation/ajuste_direto_permissao.dart';
import '../data/patrimonio_repository_supabase.dart';
import '../domain/patrimonio_ocr_service.dart';
import '../domain/patrimonio_scanner.dart';
import '../domain/scanner_leitura_orquestrador.dart';
import 'coleta/ajuste_lote_sheet.dart';
import 'coleta/scanner_coleta_controller.dart';
import 'patrimonio_scanner_providers.dart';
import 'scanner_diagnostico_ocr.dart';
import 'widgets/coleta_lista_panel.dart';
import 'widgets/scanner_estado_paineis.dart';
import 'widgets/scanner_modo_coleta_seletor.dart';
import 'widgets/scanner_moldura_leitura.dart';
import 'widgets/scanner_modo_seletor.dart';

/// Leitor de etiquetas patrimoniais pela câmera (Android — InvTec). Combina
/// código de barras E OCR do número impresso através de
/// [ScannerLeituraOrquestrador] (câmera/OCR só estabilizam uma leitura
/// depois de alguns quadros consecutivos consistentes — ver esse arquivo,
/// de domínio, nunca alterado por esta página), e pesquisa primeiro pelo
/// tombamento ATUAL, depois pelo ANTERIOR (ver [resolverCodigoEscaneado]);
/// nunca cadastra/altera nada sozinha — só decide o que mostrar. Inclui
/// entrada manual como alternativa sempre visível (câmera indisponível,
/// etiqueta ilegível/danificada, ou só para testar sem uma etiqueta física
/// em mãos) — a entrada manual é sempre uma consulta DIRETA, sem exigir
/// nenhuma estabilização (é texto já digitado pelo usuário).
class PatrimonioScannerPage extends ConsumerStatefulWidget {
  const PatrimonioScannerPage({super.key});

  @override
  ConsumerState<PatrimonioScannerPage> createState() =>
      _PatrimonioScannerPageState();
}

class _PatrimonioScannerPageState extends ConsumerState<PatrimonioScannerPage>
    with WidgetsBindingObserver {
  /// `detectionSpeed`/`detectionTimeoutMs` ficam no padrão
  /// (`DetectionSpeed.normal`, 250ms) DE PROPÓSITO: o estabilizador (ver
  /// `ScannerEstabilizadorLeitura`) confirma o código de barras vendo o
  /// mesmo valor 2 vezes numa janela de ~700ms — `DetectionSpeed.noDuplicates`
  /// suprimiria justamente essas repetições e nunca deixaria a leitura
  /// estabilizar.
  ///
  /// `cameraResolution` sobe de propósito para 1280x720 (acima do padrão
  /// 640x480 do Android) — resolução maior ajuda a leitura de OCR de texto
  /// pequeno impresso na etiqueta; é só um pedido de melhor esforço (o
  /// Android pode cair para a resolução mais próxima disponível).
  final _controller = MobileScannerController(
    cameraResolution: const Size(1280, 720),
  );
  final _manualController = TextEditingController();

  late final ScannerLeituraOrquestrador _orquestrador;

  /// Mesma área (coordenadas relativas 0..1) usada para desenhar a moldura
  /// central sobre o preview E para recortar a região de OCR passada a
  /// [ScannerLeituraOrquestrador.registrarQuadroParaOcr] — nunca duas áreas
  /// diferentes, para que o que o usuário vê enquadrado seja exatamente o
  /// que é processado.
  static const _areaLeituraRelativa = Rect.fromLTWH(0.08, 0.32, 0.84, 0.26);

  final _previewBoundaryKey = GlobalKey();

  /// Só não-nulo em build de validação (`--dart-define=OCR_DIAGNOSTICO=true`).
  final DiagnosticoOcr? _diagnostico = scannerDiagnosticoOcrAtivo
      ? DiagnosticoOcr()
      : null;
  StreamSubscription<void>? _ocrTickSubscription;
  bool _processandoFrameOcr = false;

  /// `true` enquanto o app está em primeiro plano (ver
  /// [didChangeAppLifecycleState]) — a câmera só roda de fato quando isto E
  /// [_desejaCameraAtiva] são ambos `true` (ver [_aplicarEstadoCamera]).
  bool _appEmPrimeiroPlano = true;

  ScannerModoLeitura _modoSelecionado = ScannerModoLeitura.automatico;

  /// `true` entre o envio da entrada manual e a resposta do servidor —
  /// enquanto isso, a câmera/orquestrador são suspensos (ver
  /// [_aplicarEstadoCamera]) para nunca misturar um resultado da câmera com
  /// um resultado da entrada manual na mesma área da tela.
  bool _manualProcessando = false;
  ScannerResultado? _manualResultado;

  /// `true` enquanto uma rota empilhada sobre o scanner (detalhe, ajuste,
  /// cadastro) está aberta — único caso, além do segundo plano, em que a
  /// câmera é parada de propósito.
  bool _navegando = false;

  /// Aviso de ambiguidade com histerese: só aparece depois de
  /// [_atrasoMostrarAviso] de ambiguidade contínua e some só depois de
  /// [_atrasoEsconderAviso] sem ela — nunca pisca a cada quadro.
  bool _avisoAmbiguidadeVisivel = false;
  Timer? _timerMostrarAviso;
  Timer? _timerEsconderAviso;
  Timer? _timerAvisoDiscreto;
  String? _avisoDiscreto;
  static const _atrasoMostrarAviso = Duration(milliseconds: 1200);
  static const _atrasoEsconderAviso = Duration(milliseconds: 1500);

  /// Fábrica da fonte de "tiques" de captura de OCR — lida UMA vez em
  /// [initState] (ver [patrimonio_scanner_providers.dart]); em produção,
  /// sempre `Stream.periodic` real (450ms); testes de widget sobrescrevem
  /// para uma fonte 100% controlada pelo próprio teste.
  late final Stream<void> Function() _fonteTiquesOcr;

  /// Captura de UM quadro do preview — lida UMA vez em [initState]; `null`
  /// em produção (usa [RenderRepaintBoundary.toImage] real, via
  /// [_previewBoundaryKey]); testes de widget sobrescrevem para uma função
  /// sintética (ver [patrimonio_scanner_providers.dart]).
  late final Future<ScannerQuadroPreview?> Function()? _capturaQuadroOverride;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _fonteTiquesOcr = ref.read(scannerFonteTiquesOcrProvider);
    _capturaQuadroOverride = ref.read(scannerCapturaQuadroPreviewProvider);
    _orquestrador = ScannerLeituraOrquestrador(
      repositorio: ref.read(patrimonioRepositoryProvider),
      ocrService: _envolverOcrParaDiagnostico(
        ref.read(patrimonioOcrServiceFactoryProvider)(),
      ),
      relogio: ref.read(scannerRelogioProvider),
    );
    // Em modo Em massa, o mesmo patrimônio parado na frente da câmera nunca
    // é reconsultado/re-adicionado (ver ScannerColetaController).
    _orquestrador.ignorarLeituraConfiavel = (valor) {
      final coleta = ref.read(scannerColetaControllerProvider);
      return coleta.emMassa &&
          ref
              .read(scannerColetaControllerProvider.notifier)
              .deveIgnorarLeitura(valor);
    };
    _orquestrador.estado.addListener(_onEstadoOrquestradorAlterado);
    _atualizarTimerOcr();
  }

  bool get _emMassa => ref.read(scannerColetaControllerProvider).emMassa;

  ScannerColetaController get _coleta =>
      ref.read(scannerColetaControllerProvider.notifier);

  PatrimonioOcrService _envolverOcrParaDiagnostico(PatrimonioOcrService ocr) {
    final diag = _diagnostico;
    return diag == null ? ocr : PatrimonioOcrServiceDiagnostico(ocr, diag);
  }

  @override
  void dispose() {
    _diagnostico?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_ocrTickSubscription?.cancel());
    _timerMostrarAviso?.cancel();
    _timerEsconderAviso?.cancel();
    _timerAvisoDiscreto?.cancel();
    _manualController.dispose();
    _orquestrador.estado.removeListener(_onEstadoOrquestradorAlterado);
    unawaited(_orquestrador.dispose());
    _controller.dispose();
    super.dispose();
  }

  /// Encerra a câmera quando o app vai para segundo plano e a religa ao
  /// voltar — SEM isso, [MobileScanner] com um controller explícito (como
  /// aqui) nunca faz esse gerenciamento por conta própria. MESMA lógica que
  /// o próprio `mobile_scanner` usa quando é ele quem cuida do ciclo de
  /// vida: para só em [AppLifecycleState.inactive] (primeira transição ao
  /// perder foco) e religa só em [AppLifecycleState.resumed] (última
  /// transição ao voltar) — `paused`/`hidden`/`detached` são sempre
  /// precedidos/seguidos por `inactive`, reagir a eles também seria
  /// redundante.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive:
        _appEmPrimeiroPlano = false;
        _aplicarEstadoCamera();
      case AppLifecycleState.resumed:
        _appEmPrimeiroPlano = true;
        _aplicarEstadoCamera();
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        return;
    }
  }

  /// `true` quando, do ponto de vista de negócio (ignorando o ciclo de vida
  /// do app), a câmera deveria estar rodando: SEMPRE, exceto enquanto uma
  /// rota empilhada cobre o scanner. Consultando/Resultado/Confirmação/
  /// Divergência/entrada manual NÃO param a câmera (o preview não fica
  /// preto); nesses momentos os novos quadros são apenas ignorados (ver
  /// [_onDetectBarcode]/[_capturarQuadroOcr]).
  bool get _desejaCameraAtiva => !_navegando;

  /// `true` enquanto a entrada manual está consultando ou exibindo
  /// resultado — a câmera segue visível, mas nada que ela leia é processado.
  bool get _entradaManualAtiva =>
      _manualProcessando || _manualResultado != null;

  /// Único ponto que efetivamente liga/desliga a câmera física e o timer de
  /// captura de quadros para OCR — chamado sempre que algo que influencia
  /// [_desejaCameraAtiva]/[_appEmPrimeiroPlano] muda. `start`/`stop` do
  /// [MobileScannerController] já são no-op quando chamados num estado em
  /// que não fariam nada (ver `mobile_scanner_controller.dart`), então
  /// chamar os dois incondicionalmente aqui é seguro.
  void _aplicarEstadoCamera() {
    final deveRodar = _appEmPrimeiroPlano && _desejaCameraAtiva;
    if (deveRodar) {
      // `start()` lança "controllerInitializing" se uma partida anterior
      // ainda está em andamento (ex.: voltar do detalhe religa a câmera e,
      // logo em seguida, o orquestrador é reiniciado) — não há nada a fazer.
      final estadoCamera = _controller.value;
      if (!estadoCamera.isRunning && !estadoCamera.isStarting) {
        unawaited(_controller.start());
      }
    } else {
      unawaited(_controller.stop());
    }
    _atualizarTimerOcr();
  }

  void _atualizarTimerOcr() {
    final deveCapturar =
        _appEmPrimeiroPlano &&
        _desejaCameraAtiva &&
        _orquestrador.modo != ScannerModoLeitura.codigoBarras;
    if (deveCapturar && _ocrTickSubscription == null) {
      // Throttle deliberado (600ms em produção) — frequente o suficiente
      // para o estabilizador acumular os quadros exigidos em poucos
      // segundos, sem gerar um OCR por frame de câmera (custo alto demais).
      // Só roda fora do modo Código de barras. Ver [_fonteTiquesOcr].
      _ocrTickSubscription = _fonteTiquesOcr().listen(
        (_) => unawaited(_capturarQuadroOcr()),
      );
    } else if (!deveCapturar && _ocrTickSubscription != null) {
      unawaited(_ocrTickSubscription!.cancel());
      _ocrTickSubscription = null;
    }
  }

  /// Produz um [ScannerQuadroPreview] real via
  /// [RenderRepaintBoundary.toImage]/`toByteData` — NUNCA de
  /// `BarcodeCapture.image` (só preenchido quando um código de barras já
  /// foi decodificado, o que tornaria o OCR inútil justamente no caso em
  /// que é necessário: etiqueta com código de barras ilegível/danificado).
  /// `pixelRatio: 1` é deliberado: moderado o suficiente para o
  /// reconhecimento de texto, sem o custo de processar uma imagem maior a
  /// cada tique. Substituída inteiramente por [_capturaQuadroOverride] em
  /// teste (ver [patrimonio_scanner_providers.dart]) — nunca chamada
  /// nesse caso.
  Future<ScannerQuadroPreview?> _obterQuadroPreview() async {
    final override = _capturaQuadroOverride;
    if (override != null) return override();

    final boundary = _previewBoundaryKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    final diag = _diagnostico;
    final sw = Stopwatch()..start();
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      QuadroEstatisticas? stats;
      if (diag != null) stats = await calcularEstatisticasQuadro(image);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return null;
      final png = bytes.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      );
      if (diag != null) {
        final d = diag.dados;
        d.capturas++;
        if (stats != null && stats.suspeitoVazio) d.capturasVazias++;
        d.estatisticas = stats;
        d.ultimaLargura = image.width;
        d.ultimaAltura = image.height;
        d.msCapturaUltima = sw.elapsedMilliseconds;
        d.ultimoPng = png;
        diag.notificar();
      }
      return (bytes: png, largura: image.width, altura: image.height);
    } finally {
      image.dispose();
    }
  }

  void _onEstadoOrquestradorAlterado() {
    _aplicarEstadoCamera();
    final estado = _orquestrador.estado.value;
    _atualizarAvisoAmbiguidade(estado is ScannerEstadoAmbiguidadeNoFrame);
    if (estado is ScannerEstadoResultado) {
      _tratarResultadoAutomatico(estado.resultado);
    }
  }

  void _atualizarAvisoAmbiguidade(bool ambiguo) {
    if (ambiguo) {
      _timerEsconderAviso?.cancel();
      _timerEsconderAviso = null;
      if (!_avisoAmbiguidadeVisivel && _timerMostrarAviso == null) {
        _timerMostrarAviso = Timer(_atrasoMostrarAviso, () {
          _timerMostrarAviso = null;
          if (mounted) setState(() => _avisoAmbiguidadeVisivel = true);
        });
      }
    } else {
      _timerMostrarAviso?.cancel();
      _timerMostrarAviso = null;
      if (_avisoAmbiguidadeVisivel && _timerEsconderAviso == null) {
        _timerEsconderAviso = Timer(_atrasoEsconderAviso, () {
          _timerEsconderAviso = null;
          if (mounted) setState(() => _avisoAmbiguidadeVisivel = false);
        });
      }
    }
  }

  /// Empilha [rota] parando a câmera enquanto ela estiver aberta e
  /// religando-a (com o orquestrador já pronto para uma nova leitura) ao
  /// voltar.
  Future<void> _abrirRota(String rota, {Object? extra}) async {
    _navegando = true;
    _aplicarEstadoCamera();
    try {
      await context.push(rota, extra: extra);
    } finally {
      _navegando = false;
      if (mounted) _aplicarEstadoCamera();
    }
  }

  /// Executa [acao] (modal/diálogo) com a câmera parada — nada que ela leia
  /// altera a lista/seleção enquanto o usuário decide — e a religa ao voltar.
  Future<T> _comCameraPausada<T>(Future<T> Function() acao) async {
    _navegando = true;
    _aplicarEstadoCamera();
    try {
      return await acao();
    } finally {
      _navegando = false;
      if (mounted) _aplicarEstadoCamera();
    }
  }

  static bool _encontradoUnico(ScannerResultado resultado) =>
      resultado.tipo == ScannerResultadoTipo.encontradoAtual ||
      resultado.tipo == ScannerResultadoTipo.encontradoAnterior;

  /// Individual: um único patrimônio encontrado (correspondência exata,
  /// confiável ou já confirmada pelo usuário) abre DIRETO o detalhe, para
  /// qualquer perfil — o Ajuste Direto só existe dentro do detalhe (ADMIN).
  /// Em massa: o patrimônio vai para a lista, sem navegar. Qualquer outro
  /// resultado (ambíguo, não encontrado...) continua com os painéis.
  void _tratarResultadoAutomatico(ScannerResultado resultado) {
    final origem = _orquestrador.origemUltimaConsulta;
    if (_emMassa) {
      // Fora do callback do ValueNotifier: o tratamento pode reiniciar o
      // orquestrador (nova leitura), o que reatribuiria `estado` em plena
      // notificação.
      unawaited(
        Future.microtask(() {
          if (mounted) _tratarResultadoMassa(resultado, origem);
        }),
      );
      return;
    }
    if (!_encontradoUnico(resultado)) return;
    final id = resultado.encontrados.single.patrimonio.id;
    unawaited(_navegarParaDetalheEResetar(id));
  }

  /// [manual] = resultado da entrada manual (nunca reinicia o orquestrador
  /// por conta própria além do necessário, ver [_retomarAposEntradaManual]).
  void _tratarResultadoMassa(
    ScannerResultado resultado,
    ScannerOrigemConsulta origem, {
    bool manual = false,
  }) {
    void retomar() {
      if (manual) {
        _retomarAposEntradaManual();
      } else {
        _orquestrador.tentarNovamente();
      }
    }

    if (_encontradoUnico(resultado)) {
      final detalhe = resultado.encontrados.single;
      final adicao = _coleta.adicionar(
        detalhe,
        origem,
        codigoLido: resultado.codigoLido,
      );
      if (adicao == ResultadoAdicaoColeta.adicionado) {
        unawaited(HapticFeedback.lightImpact());
      } else if (manual) {
        _avisar(
          'Nº ${detalhe.patrimonio.numeroPatrimonio ?? '-'} já está na lista.',
        );
      }
      retomar();
      return;
    }

    final mensagem = switch (resultado.tipo) {
      ScannerResultadoTipo.naoEncontrado =>
        'Nº "${resultado.codigoLido}" não encontrado — não foi adicionado.',
      ScannerResultadoTipo.acessoInsuficiente =>
        'Sem acesso para consultar "${resultado.codigoLido}" — não foi adicionado.',
      ScannerResultadoTipo.falhaConsulta =>
        'Falha ao consultar "${resultado.codigoLido}". Tente de novo.',
      ScannerResultadoTipo.codigoInvalido =>
        'Código lido inválido — não foi adicionado.',
      _ => null,
    };
    if (mensagem == null) return; // ambíguo: o painel pede a escolha manual
    _coleta.registrarSemResultado(
      resultado.codigoLido,
      cooldown: resultado.tipo == ScannerResultadoTipo.falhaConsulta
          ? ScannerColetaController.cooldownFalha
          : ScannerColetaController.cooldownNaoEncontrado,
    );
    _avisar(mensagem);
    retomar();
  }

  /// Aviso discreto sobre a câmera (modo Em massa): some sozinho e nunca
  /// cobre a lista nem a entrada manual.
  void _avisar(String mensagem) {
    _timerAvisoDiscreto?.cancel();
    setState(() => _avisoDiscreto = mensagem);
    _timerAvisoDiscreto = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _avisoDiscreto = null);
    });
  }

  /// Ambíguo em massa: o usuário escolheu qual candidato adicionar
  /// (confirmação manual).
  void _adicionarCandidato(
    ScannerResultado resultado,
    String id, {
    required bool manual,
  }) {
    final detalhe = resultado.encontrados.firstWhere(
      (d) => d.patrimonio.id == id,
    );
    if (_coleta.adicionar(
          detalhe,
          ScannerOrigemConsulta.entradaManual,
          codigoLido: resultado.codigoLido,
        ) ==
        ResultadoAdicaoColeta.adicionado) {
      unawaited(HapticFeedback.lightImpact());
    }
    if (manual) {
      _retomarAposEntradaManual();
    } else {
      _orquestrador.tentarNovamente();
    }
  }

  void _selecionarModoColeta(ScannerModoColeta modo) {
    _coleta.definirModo(modo);
    setState(() => _manualResultado = null);
    _orquestrador.tentarNovamente();
  }

  /// Abre o detalhe/edição de um item da lista — a lista (provider) é
  /// preservada; ao voltar, o item é recarregado (pode ter sido editado/
  /// ajustado) e a câmera pode ler de novo.
  Future<void> _abrirItemDaColeta(String patrimonioId) async {
    await _abrirRota('/patrimonios/$patrimonioId');
    if (!mounted) return;
    try {
      final atualizado = await ref
          .read(patrimonioRepositoryProvider)
          .buscarDetalhePorId(patrimonioId);
      if (mounted && atualizado != null) _coleta.atualizarDetalhe(atualizado);
    } catch (_) {
      // Mantém os dados já exibidos; nunca quebra a lista por isso.
    }
    if (mounted) _orquestrador.tentarNovamente();
  }

  Future<void> _confirmarLimparLista() async {
    final confirmou = await _comCameraPausada(
      () => showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Limpar lista?'),
          content: const Text(
            'Todos os patrimônios escaneados serão removidos da lista. '
            'Nenhum patrimônio é alterado.',
          ),
          actions: [
            TextButton(
              key: const Key('coleta-limpar-cancelar'),
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              key: const Key('coleta-limpar-confirmar'),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Limpar'),
            ),
          ],
        ),
      ),
    );
    if (confirmou == true && mounted) {
      _coleta.limpar();
      _orquestrador.tentarNovamente();
    }
  }

  Future<void> _abrirAjusteLote() async {
    final selecionados = ref.read(scannerColetaControllerProvider).selecionados;
    if (selecionados.isEmpty) return;
    await _comCameraPausada(
      () => mostrarAjusteLoteSheet(context, itens: selecionados),
    );
    if (mounted) _orquestrador.tentarNovamente();
  }

  Future<void> _navegarParaDetalheEResetar(String patrimonioId) async {
    await _abrirRota('/patrimonios/$patrimonioId');
    if (!mounted) return;
    // Ao voltar do detalhe, a tela já está pronta para uma nova leitura —
    // nunca mostra o resultado anterior "preso" na tela.
    _orquestrador.tentarNovamente();
  }

  /// Chamado a cada `onDetect` do `mobile_scanner` — passa TODOS os
  /// `rawValue` decodificados no quadro (nunca só o primeiro: múltiplos
  /// códigos no mesmo quadro é exatamente o que
  /// `ScannerEstadoAmbiguidadeNoFrame` existe para sinalizar).
  void _onDetectBarcode(BarcodeCapture capture) {
    if (_entradaManualAtiva) return;
    final valores = capture.barcodes
        .map((b) => b.rawValue)
        .whereType<String>()
        .toList();
    _orquestrador.registrarDeteccaoCodigoBarras(valores);
  }

  /// Dispara uma tentativa de captura+OCR de UM quadro — chamado a cada
  /// evento de [_tiquesOcr] (nunca diretamente por nenhum `Timer`: ver
  /// [_atualizarTimerOcr]). [_processandoFrameOcr] garante que nunca haja
  /// duas capturas/OCRs concorrentes — um tique é simplesmente pulado se
  /// o anterior ainda não terminou.
  Future<void> _capturarQuadroOcr() async {
    if (_processandoFrameOcr ||
        _entradaManualAtiva ||
        !_orquestrador.aceitaQuadrosOcr) {
      return;
    }
    _processandoFrameOcr = true;
    try {
      final quadro = await _obterQuadroPreview();
      if (quadro == null || !mounted) return;
      await _orquestrador.registrarQuadroParaOcr(
        imagemPng: quadro.bytes,
        larguraPx: quadro.largura,
        alturaPx: quadro.altura,
        areaLeituraRelativa: _areaLeituraRelativa,
      );
    } catch (_) {
      // Quadro descartado (ex.: boundary ainda sem layout válido) — o
      // próximo tique tenta de novo; nunca propaga erro à UI.
    } finally {
      _processandoFrameOcr = false;
    }
  }

  void _selecionarModo(ScannerModoLeitura modo) {
    if (modo == _modoSelecionado) return;
    setState(() => _modoSelecionado = modo);
    _orquestrador.trocarModo(modo);
    _atualizarTimerOcr();
  }

  Future<void> _ajustarZoom(double valor) async {
    try {
      await _controller.setZoomScale(valor.clamp(0, 1));
    } on MobileScannerException {
      // Câmera ainda não inicializada/sem suporte a zoom — ignora
      // silenciosamente (nunca quebra a tela por um ajuste de zoom).
    }
  }

  Future<void> _redefinirZoom() async {
    try {
      await _controller.resetZoomScale();
    } on MobileScannerException {
      // Mesma defesa de [_ajustarZoom].
    }
  }

  void _preencherEntradaManual(String valor) {
    _manualController.text = valor;
    _manualController.selection = TextSelection.collapsed(offset: valor.length);
  }

  /// Usado pelo painel de divergência — só PRÉ-PREENCHE a entrada manual
  /// (nunca decide automaticamente qual dos dois valores é o correto) e
  /// reseta o orquestrador para uma nova tentativa de leitura pela câmera,
  /// enquanto o usuário revisa/confirma manualmente.
  void _usarValorDivergente(String valor) {
    _preencherEntradaManual(valor);
    _orquestrador.tentarNovamente();
  }

  Future<void> _enviarCodigoManual() async {
    final codigo = _manualController.text.trim();
    if (codigo.isEmpty) return;
    _manualController.clear();
    setState(() {
      _manualProcessando = true;
      _manualResultado = null;
    });
    _aplicarEstadoCamera();

    // resolverCodigoEscaneado nunca lança (toda falha já vem classificada
    // como ScannerResultadoTipo.acessoInsuficiente/falhaConsulta) — este
    // catch é só uma segunda camada de defesa, nunca esperado disparar na
    // prática.
    ScannerResultado resultado;
    try {
      final repositorio = ref.read(patrimonioRepositoryProvider);
      resultado = await resolverCodigoEscaneado(repositorio, codigo);
    } catch (_) {
      resultado = ScannerResultado.falhaConsulta(codigo);
    }
    if (!mounted) return;

    if (_emMassa) {
      if (resultado.tipo == ScannerResultadoTipo.ambiguo) {
        setState(() {
          _manualResultado = resultado;
          _manualProcessando = false;
        });
        return;
      }
      setState(() => _manualProcessando = false);
      _tratarResultadoMassa(
        resultado,
        ScannerOrigemConsulta.entradaManual,
        manual: true,
      );
      return;
    }

    if (_encontradoUnico(resultado)) {
      setState(() => _manualProcessando = false);
      final id = resultado.encontrados.single.patrimonio.id;
      await _abrirRota('/patrimonios/$id');
      if (!mounted) return;
      _retomarAposEntradaManual();
      return;
    }

    setState(() {
      _manualResultado = resultado;
      _manualProcessando = false;
    });
  }

  void _retomarAposEntradaManual() {
    setState(() {
      _manualResultado = null;
      _manualProcessando = false;
    });
    _orquestrador.tentarNovamente();
    _aplicarEstadoCamera();
  }

  void _cadastrarComTombamento(String codigoLido) {
    unawaited(
      _abrirRota(
        '/patrimonios/novo?tombamento=${Uri.encodeQueryComponent(codigoLido)}',
      ),
    );
  }

  Color _corMoldura(ScannerEstadoLeitura estado, ThemeData theme) {
    final status = theme.statusColors;
    return switch (estado) {
      ScannerEstadoAguardandoEstabilidade() => Colors.white,
      ScannerEstadoAmbiguidadeNoFrame() => status.warningForeground,
      ScannerEstadoConfirmacaoVisualNecessaria() => status.infoForeground,
      ScannerEstadoDivergencia() => status.errorForeground,
      ScannerEstadoConsultando() => theme.colorScheme.primary,
      ScannerEstadoResultado() => theme.colorScheme.primary,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canCadastrar = ref.hasPermission('patrimonio.create');
    // Dupla trava (ADMIN + `patrimonio.ajuste_direto`): só controla o botão
    // de alteração coletiva — um GESTOR/CONSULTA com a permissão concedida
    // por override individual continua sem ele.
    final podeAjusteLote = ref.podeAjusteDireto;
    // Só o modo é observado aqui (nunca a lista inteira): a câmera não é
    // reconstruída a cada patrimônio adicionado.
    final emMassa = ref.watch(
      scannerColetaControllerProvider.select((s) => s.emMassa),
    );
    final alturaTela = MediaQuery.sizeOf(context).height;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Escanear patrimônio'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: ScannerModoColetaSeletor(
            modo: emMassa
                ? ScannerModoColeta.emMassa
                : ScannerModoColeta.individual,
            onModo: _selecionarModoColeta,
          ),
        ),
        actions: [
          ValueListenableBuilder<MobileScannerState>(
            valueListenable: _controller,
            builder: (context, state, _) {
              if (state.torchState == TorchState.unavailable) {
                return const SizedBox.shrink();
              }
              final ligada = state.torchState == TorchState.on;
              return IconButton(
                onPressed: _controller.toggleTorch,
                tooltip: ligada ? 'Desligar lanterna' : 'Ligar lanterna',
                icon: Icon(ligada ? Icons.flash_on : Icons.flash_off),
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _buildAreaCamera(
              context,
              theme,
              painelSobreCamera: emMassa
                  ? _buildConteudoPainel(context, canCadastrar, emMassa: true)
                  : null,
            ),
          ),
          SafeArea(
            top: false,
            child: emMassa
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ColetaListaPanel(
                        alturaMaximaLista: alturaTela * 0.24,
                        onAbrirItem: (id) => unawaited(_abrirItemDaColeta(id)),
                        onPedirLimpar: () => unawaited(_confirmarLimparLista()),
                        onAlterarLocalizacao: podeAjusteLote
                            ? () => unawaited(_abrirAjusteLote())
                            : null,
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.sm,
                          AppSpacing.xs,
                          AppSpacing.sm,
                          AppSpacing.sm,
                        ),
                        child: _buildEntradaManual(),
                      ),
                    ],
                  )
                : Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.sm,
                      AppSpacing.xs,
                      AppSpacing.sm,
                      AppSpacing.sm,
                    ),
                    child: _buildPainelInferior(context, canCadastrar),
                  ),
          ),
        ],
      ),
    );
  }

  /// `MobileScanner` é SEMPRE um filho direto do `Stack` externo, construído
  /// na fase normal de build (nunca dentro do callback de um
  /// `LayoutBuilder`, que só roda durante o LAYOUT, depois que a fase de
  /// build já terminou para o resto da árvore): `MobileScanner.initState`
  /// chama `MobileScannerController.start()`, que muda `value`
  /// SINCRONAMENTE (`notifyListeners`) — os `ValueListenableBuilder` que
  /// também observam o MESMO `_controller` em outras partes da árvore
  /// (lanterna no `AppBar`, slider de zoom) já foram construídos na fase de
  /// build normal deste MESMO frame; se `MobileScanner` fosse construído só
  /// durante o layout (como antes desta correção), essa notificação síncrona
  /// tentaria reconstruir widgets fora da fase de build, violando
  /// "setState() or markNeedsBuild() called during build" — confirmado:
  /// quebrava o PRIMEIRO frame sempre (não só em teste; o assert do
  /// framework roda em debug/profile normalmente, incluindo em um
  /// dispositivo real).
  ///
  /// Só os `Positioned` que precisam de `areaPx` em pixels (moldura e aviso
  /// de ambiguidade) ficam dentro de um `LayoutBuilder` ANINHADO — este sim
  /// nunca chama nada com efeito colateral síncrono, e o `Positioned` abaixo
  /// dele é filho direto de um `Stack` interno (nunca filho direto do
  /// `LayoutBuilder`, que não é um `Stack` — isso quebraria
  /// `StackParentData`).
  Widget _buildAreaCamera(
    BuildContext context,
    ThemeData theme, {
    Widget? painelSobreCamera,
  }) {
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            key: _previewBoundaryKey,
            child: MobileScanner(
              controller: _controller,
              onDetect: _onDetectBarcode,
              errorBuilder: (context, error) => _ErroCameraView(error: error),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final areaPx = Rect.fromLTWH(
                _areaLeituraRelativa.left * constraints.maxWidth,
                _areaLeituraRelativa.top * constraints.maxHeight,
                _areaLeituraRelativa.width * constraints.maxWidth,
                _areaLeituraRelativa.height * constraints.maxHeight,
              );
              return Stack(
                children: [
                  ValueListenableBuilder<ScannerEstadoLeitura>(
                    valueListenable: _orquestrador.estado,
                    builder: (context, estado, _) {
                      return Positioned.fromRect(
                        rect: areaPx,
                        child: ScannerMolduraLeitura(
                          cor: _corMoldura(estado, theme),
                        ),
                      );
                    },
                  ),
                  if (_avisoAmbiguidadeVisivel)
                    Positioned(
                      left: AppSpacing.md,
                      right: AppSpacing.md,
                      top: areaPx.bottom + AppSpacing.sm,
                      child: const AvisoAmbiguidadeNoFrame(),
                    ),
                ],
              );
            },
          ),
          Positioned(
            left: AppSpacing.xs,
            right: AppSpacing.xs,
            top: AppSpacing.xs,
            child: ScannerModoSeletor(
              modoSelecionado: _modoSelecionado,
              onModoSelecionado: _selecionarModo,
            ),
          ),
          if (_avisoDiscreto != null)
            Positioned(
              left: AppSpacing.md,
              right: AppSpacing.md,
              top: 44,
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.smd,
                      vertical: AppSpacing.xs,
                    ),
                    child: Text(
                      _avisoDiscreto!,
                      key: const Key('scanner-aviso-discreto'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
              ),
            ),
          if (_diagnostico != null)
            Positioned(
              left: AppSpacing.xs,
              right: AppSpacing.xs,
              bottom: 44,
              child: DiagnosticoOcrPainel(
                diag: _diagnostico,
                areaRelativa: _areaLeituraRelativa,
              ),
            ),
          if (painelSobreCamera != null)
            Positioned(
              left: AppSpacing.xs,
              right: AppSpacing.xs,
              bottom: 48,
              child: painelSobreCamera,
            ),
          Positioned(
            left: AppSpacing.xs,
            right: AppSpacing.xs,
            bottom: AppSpacing.xs,
            child: _buildControleZoom(),
          ),
        ],
      ),
    );
  }

  Widget _buildControleZoom() {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(24),
      ),
      child: ValueListenableBuilder<MobileScannerState>(
        valueListenable: _controller,
        builder: (context, state, _) {
          return Row(
            children: [
              IconButton(
                tooltip: 'Diminuir zoom',
                visualDensity: VisualDensity.compact,
                color: Colors.white,
                icon: const Icon(Icons.zoom_out),
                onPressed: () => _ajustarZoom(state.zoomScale - 0.1),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 12,
                    ),
                  ),
                  child: Slider(
                    value: state.zoomScale.clamp(0.0, 1.0),
                    onChanged: _ajustarZoom,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Aumentar zoom',
                visualDensity: VisualDensity.compact,
                color: Colors.white,
                icon: const Icon(Icons.zoom_in),
                onPressed: () => _ajustarZoom(state.zoomScale + 0.1),
              ),
              IconButton(
                tooltip: 'Redefinir zoom',
                visualDensity: VisualDensity.compact,
                color: Colors.white,
                icon: const Icon(Icons.restart_alt),
                onPressed: _redefinirZoom,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPainelInferior(BuildContext context, bool canCadastrar) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildConteudoPainel(context, canCadastrar, emMassa: false),
        const SizedBox(height: AppSpacing.sm),
        _buildEntradaManual(),
      ],
    );
  }

  Widget _buildEntradaManual() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _manualController,
            decoration: const InputDecoration(
              labelText: 'Digitar número do patrimônio',
              border: OutlineInputBorder(),
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.sm,
              ),
            ),
            onSubmitted: (_) => _enviarCodigoManual(),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        FilledButton(
          onPressed: _enviarCodigoManual,
          child: const Text('Buscar'),
        ),
      ],
    );
  }

  /// Painel de estado da leitura. Em massa ([emMassa]), é desenhado POR CIMA
  /// da câmera (nunca empurra o preview) e não mostra "consultando" nem
  /// resultados que já são tratados sozinhos (adicionado/não encontrado).
  Widget _buildConteudoPainel(
    BuildContext context,
    bool canCadastrar, {
    required bool emMassa,
  }) {
    if (_manualProcessando) {
      return emMassa
          ? const SizedBox.shrink()
          : const PainelConsultandoPatrimonio();
    }
    final resultadoManual = _manualResultado;
    if (resultadoManual != null) {
      return _ResultadoView(
        resultado: resultadoManual,
        canCadastrar: canCadastrar,
        emMassa: emMassa,
        onCadastrar: _cadastrarComTombamento,
        onAbrirPatrimonio: (id) => emMassa
            ? _adicionarCandidato(resultadoManual, id, manual: true)
            : unawaited(_abrirRota('/patrimonios/$id')),
        onEscanearNovamente: _retomarAposEntradaManual,
      );
    }

    return ValueListenableBuilder<ScannerEstadoLeitura>(
      valueListenable: _orquestrador.estado,
      builder: (context, estado, _) {
        return switch (estado) {
          ScannerEstadoAguardandoEstabilidade() => const SizedBox.shrink(),
          ScannerEstadoAmbiguidadeNoFrame() => const SizedBox.shrink(),
          ScannerEstadoConsultando() =>
            emMassa
                ? const SizedBox.shrink()
                : const PainelConsultandoPatrimonio(),
          ScannerEstadoConfirmacaoVisualNecessaria(
            valorOcrBruto: final valorOcrBruto,
          ) =>
            PainelConfirmacaoVisual(
              valorLido: valorOcrBruto,
              onConfirmar: _orquestrador.confirmarLeituraVisual,
              onRejeitar: _orquestrador.rejeitarLeituraVisual,
              onCorrigir: () => _usarValorDivergente(valorOcrBruto),
            ),
          ScannerEstadoDivergencia(
            codigoBarraBruto: final codigoBarraBruto,
            ocrBruto: final ocrBruto,
          ) =>
            PainelDivergencia(
              codigoBarraBruto: codigoBarraBruto,
              ocrBruto: ocrBruto,
              onTentarNovamente: _orquestrador.tentarNovamente,
              onUsarCodigoBarras: _usarValorDivergente,
              onUsarOcr: _usarValorDivergente,
            ),
          ScannerEstadoResultado(resultado: final resultado) => _ResultadoView(
            resultado: resultado,
            canCadastrar: canCadastrar,
            emMassa: emMassa,
            onCadastrar: _cadastrarComTombamento,
            onAbrirPatrimonio: (id) => emMassa
                ? _adicionarCandidato(resultado, id, manual: false)
                : unawaited(_abrirRota('/patrimonios/$id')),
            onEscanearNovamente: _orquestrador.tentarNovamente,
          ),
        };
      },
    );
  }
}

class _ErroCameraView extends StatelessWidget {
  const _ErroCameraView({required this.error});

  final MobileScannerException error;

  @override
  Widget build(BuildContext context) {
    final mensagem = switch (error.errorCode) {
      MobileScannerErrorCode.permissionDenied =>
        'Permissão de câmera negada. Ative a permissão de câmera do InvTec '
            'nas configurações do Android, ou use a entrada manual abaixo.',
      MobileScannerErrorCode.unsupported =>
        'Este dispositivo não tem uma câmera compatível. Use a entrada '
            'manual abaixo.',
      _ => 'Não foi possível abrir a câmera. Use a entrada manual abaixo.',
    };
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.no_photography_outlined,
                color: Colors.white,
                size: 40,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                mensagem,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Painel do resultado final de uma leitura ([ScannerEstadoResultado], ou o
/// equivalente da entrada manual) — reaproveita inteiramente a lógica já
/// existente antes desta rodada (permissões, ambíguo/não encontrado/acesso
/// insuficiente/falha, Ajuste Direto etc.), só modernizada visualmente.
class _ResultadoView extends StatelessWidget {
  const _ResultadoView({
    required this.resultado,
    required this.canCadastrar,
    required this.emMassa,
    required this.onCadastrar,
    required this.onAbrirPatrimonio,
    required this.onEscanearNovamente,
  });

  final ScannerResultado resultado;
  final bool canCadastrar;
  final bool emMassa;
  final void Function(String codigoLido) onCadastrar;
  final void Function(String patrimonioId) onAbrirPatrimonio;
  final VoidCallback onEscanearNovamente;

  @override
  Widget build(BuildContext context) {
    switch (resultado.tipo) {
      case ScannerResultadoTipo.encontradoAtual:
      case ScannerResultadoTipo.encontradoAnterior:
        // Um único patrimônio encontrado nunca pede escolha: no modo
        // Individual a página abre o detalhe sozinha; em massa adiciona à
        // lista. Nada a mostrar aqui.
        return const SizedBox.shrink();

      case ScannerResultadoTipo.codigoInvalido:
        return _Aviso(
          icon: Icons.error_outline,
          mensagem: 'Código lido inválido (vazio ou só zeros).',
          onEscanearNovamente: onEscanearNovamente,
        );

      case ScannerResultadoTipo.acessoInsuficiente:
        // NUNCA oferece cadastro aqui — não se sabe se o patrimônio
        // existe, só que esta sessão não tem permissão para confirmar.
        return _Aviso(
          icon: Icons.lock_outline,
          mensagem:
              'Você não tem permissão para confirmar se este patrimônio '
              'existe. Fale com um administrador.',
          onEscanearNovamente: onEscanearNovamente,
        );

      case ScannerResultadoTipo.falhaConsulta:
        // NUNCA oferece cadastro aqui — a consulta não terminou, não é
        // uma resposta "não encontrado".
        return _Aviso(
          icon: Icons.error_outline,
          mensagem:
              'Não foi possível consultar o patrimônio agora. Verifique a '
              'conexão e tente novamente.',
          onEscanearNovamente: onEscanearNovamente,
        );

      case ScannerResultadoTipo.naoEncontrado:
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Nenhum patrimônio encontrado para '
                  '"${resultado.codigoLido}" entre os que você pode acessar.',
                ),
                const SizedBox(height: AppSpacing.sm),
                if (canCadastrar)
                  FilledButton.icon(
                    onPressed: () => onCadastrar(resultado.codigoLido),
                    icon: const Icon(Icons.add),
                    label: const Text('Cadastrar patrimônio'),
                  )
                else
                  Text(
                    'Você não tem permissão para cadastrar novos patrimônios.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                const SizedBox(height: AppSpacing.xs),
                OutlinedButton(
                  onPressed: onEscanearNovamente,
                  child: const Text('Escanear novamente'),
                ),
              ],
            ),
          ),
        );

      case ScannerResultadoTipo.ambiguo:
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Mais de um patrimônio corresponde a '
                  '"${resultado.codigoLido}" — selecione qual ${emMassa ? 'adicionar' : 'abrir'}:',
                ),
                const SizedBox(height: AppSpacing.sm),
                for (final item in resultado.encontrados)
                  ListTile(
                    dense: true,
                    title: Text(
                      'Nº ${item.patrimonio.numeroPatrimonio ?? '-'}',
                    ),
                    subtitle: Text(item.tipoNome),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => onAbrirPatrimonio(item.patrimonio.id),
                  ),
                const SizedBox(height: AppSpacing.xs),
                OutlinedButton(
                  onPressed: onEscanearNovamente,
                  child: const Text('Escanear novamente'),
                ),
              ],
            ),
          ),
        );
    }
  }
}

class _Aviso extends StatelessWidget {
  const _Aviso({
    required this.icon,
    required this.mensagem,
    required this.onEscanearNovamente,
  });

  final IconData icon;
  final String mensagem;
  final VoidCallback onEscanearNovamente;

  @override
  Widget build(BuildContext context) {
    final status = Theme.of(context).statusColors;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(icon, color: status.errorForeground),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: Text(mensagem)),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            OutlinedButton(
              onPressed: onEscanearNovamente,
              child: const Text('Tentar novamente'),
            ),
          ],
        ),
      ),
    );
  }
}
