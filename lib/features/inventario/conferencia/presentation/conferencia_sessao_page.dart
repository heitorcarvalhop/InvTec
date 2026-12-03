import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../../core/config/platform_info.dart';
import '../../../../core/diagnostico/desempenho.dart';
import '../../../../core/errors/app_exception.dart';
import '../../../../core/responsive/breakpoints.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/page_header.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../presentation/widgets/campanha_textos.dart';
import '../../presentation/widgets/inventario_comuns.dart';
import '../../../patrimonios/domain/patrimonio_ocr_service.dart';
import '../../../patrimonios/presentation/patrimonio_scanner_providers.dart';
import '../data/conferencia_cifra.dart';
import '../domain/captura_tombamento.dart';
import '../domain/conferencia_models.dart';
import '../domain/conferencia_servico.dart';
import '../data/conferencia_store.dart';
import '../domain/evidencia_models.dart';
import '../domain/evidencia_servico.dart';
import 'captura_feedback.dart';
import 'evidencias_painel.dart';
import 'conferencia_providers.dart';
import 'conferencia_widgets.dart';

/// Intervalo da sincronização automática (modo automático), respeitando o
/// backoff de cada leitura.
const intervaloAutoSincronizacao = Duration(seconds: 10);

/// Tela de conferência em campo. Android: câmera + digitação; Windows (ou sem
/// câmera): digitação manual é o caminho principal.
class ConferenciaSessaoPage extends ConsumerStatefulWidget {
  const ConferenciaSessaoPage({super.key, required this.inventarioId, required this.sessaoId});
  final String inventarioId;
  final String sessaoId;

  @override
  ConsumerState<ConferenciaSessaoPage> createState() => _ConferenciaSessaoPageState();
}

class _ConferenciaSessaoPageState extends ConsumerState<ConferenciaSessaoPage> {
  ConferenciaServico? _svc;
  EvidenciaServico? _evSvc;
  ConferenciaStore? _store;
  List<EvidenciaLocal> _evidencias = const [];
  SessaoLocal? _sessao;
  List<LeituraLocal> _leituras = const [];
  LeituraLocal? _ultima;
  StreamSubscription<void>? _sub;
  Timer? _timer;
  final _manual = TextEditingController();
  final _manualFoco = FocusNode();
  bool _sincronizando = false;
  String? _aviso;
  bool _suspensa = false;
  bool _carregando = true;
  String? _erroCarga;

  // ---- captura por câmera (ver captura_tombamento.dart) ----
  /// Área do quadro onde o OCR procura o número impresso (mesma do scanner de Patrimônios).
  static const _areaLeituraOcr = Rect.fromLTWH(0.08, 0.32, 0.84, 0.26);
  late final CapturaConferencia _captura;
  late final Stream<void> Function() _fonteTiquesOcr;
  late final Future<ScannerQuadroPreview?> Function()? _capturaQuadroOverride;
  final _previewKey = GlobalKey();
  PatrimonioOcrService? _ocr;
  StreamSubscription<void>? _ocrSub;
  StreamSubscription<List<String>>? _deteccoesTeste;
  bool _ocrOcupado = false;
  bool _cameraLigada = false;

  /// Fila de eventos de captura: UM de cada vez (processamento exclusivo), na ordem em que chegaram.
  final List<Future<void> Function()> _fila = [];
  bool _drenando = false;
  FeedbackCaptura? _feedback;

  @override
  void initState() {
    super.initState();
    _captura = CapturaConferencia(
      relogio: ref.read(scannerRelogioProvider),
      jaRegistradoNaSessao: _jaRegistradoNaSessao,
    );
    _fonteTiquesOcr = ref.read(scannerFonteTiquesOcrProvider);
    _capturaQuadroOverride = ref.read(scannerCapturaQuadroPreviewProvider);
    _deteccoesTeste = ref.read(conferenciaDeteccoesProvider)?.listen(_alimentarBarras);
    _iniciar();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _timer?.cancel();
    unawaited(_ocrSub?.cancel());
    unawaited(_deteccoesTeste?.cancel());
    final ocr = _ocr;
    if (ocr != null) unawaited(ocr.dispose());
    _manual.dispose();
    _manualFoco.dispose();
    super.dispose();
  }

  bool _jaRegistradoNaSessao(String chave) =>
      _leituras.any((l) => l.estado != EstadoLeitura.descartada && chaveDoTombamento(l.tombamento) == chave);

  Future<void> _iniciar() async {
    try {
      final svc = await ref.read(conferenciaServicoProvider.future);
      if (svc == null) throw const AppException('Faça login para conferir.');
      _svc = svc;
      _evSvc = await ref.read(evidenciaServicoProvider.future);
      _store = await ref.read(conferenciaStoreProvider.future);
      _sub = svc.mudancas.listen((_) => _recarregar());
      _evSvc?.mudancas.listen((_) => _recarregar());
      await _recarregar();
      _timer = Timer.periodic(intervaloAutoSincronizacao, (_) => _autoSincronizar());
      unawaited(_autoSincronizar());
    } on AppException catch (e) {
      if (mounted) setState(() => _erroCarga = e.message);
    } on ChaveLocalIndisponivelException catch (e) {
      if (mounted) setState(() => _erroCarga = e.toString());
    } catch (e) {
      // Sem log (regra do módulo): o TIPO da exceção vai na mensagem para o suporte identificar a causa.
      if (mounted) {
        setState(() => _erroCarga = 'Não foi possível abrir os dados locais desta sessão (${e.runtimeType}). '
            'Nenhum dado foi apagado e a sessão continua aberta no servidor. Feche e abra o aplicativo; '
            'se persistir, informe este código ao suporte.');
      }
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<void> _recarregar() async {
    final svc = _svc;
    if (svc == null) return;
    final s = await svc.sessao(widget.sessaoId);
    final l = await svc.leituras(widget.sessaoId);
    final ev = await (_evSvc?.evidencias(widget.sessaoId) ?? Future.value(<EvidenciaLocal>[]));
    if (!mounted) return;
    setState(() {
      _sessao = s;
      _leituras = l;
      _evidencias = ev;
      if (_ultima != null) {
        // O cartão da "última leitura" só mostra uma leitura ATIVA: se ela foi descartada ou removida do aparelho
        // (não conta no inventário), o cartão é limpo em vez de ficar exibindo "Descartada" como se fosse um resultado.
        final atual = l.where((x) => x.id == _ultima!.id).firstOrNull;
        _ultima = (atual == null || atual.estado == EstadoLeitura.descartada) ? null : atual;
      }
    });
  }

  bool get _ativa => _sessao?.estado == EstadoSessaoLocal.ativa;

  Future<void> _autoSincronizar() async {
    final s = _sessao;
    if (s == null || s.bloqueioEnvio != null) return;
    if (s.automatico && !_sincronizando) await _sincronizar(forcar: false, silencioso: true);
    await _evSvc?.sincronizar(widget.sessaoId); // fotos: independente do modo de envio das leituras
  }

  Future<void> _sincronizar({Set<String>? apenasIds, bool forcar = true, bool silencioso = false}) async {
    final svc = _svc;
    if (svc == null || _sincronizando) return;
    setState(() => _sincronizando = true);
    try {
      final r = await svc.sincronizar(widget.sessaoId, apenasIds: apenasIds, forcar: forcar);
      if (!mounted) return;
      setState(() {
        _suspensa = r.campanhaSuspensa;
        _aviso = r.semPermissao
            ? r.mensagem
            : r.campanhaSuspensa
                ? mensagemEnvioBloqueadoPorSuspensao
                : (r.falhaRede ? 'Sem conexão: as leituras continuam salvas e serão reenviadas.' : null);
      });
      if (r.retidas > 0) {
        // Mesmo no envio automático/silencioso: nada inválido ou duplicado sai sem que a pessoa saiba.
        _msg('${r.retidas} leitura(s) NÃO foram enviadas: inválida(s) ou repetida(s). Revise na lista da sessão.');
      }
      if (!silencioso && r.ok && (r.enviadas > 0)) {
        _msg('${r.aceitas} aceita(s), ${r.duplicadas} já recebida(s), ${r.rejeitadas} requer(em) atenção'
            '${r.evidenciasPosteriores > 0 ? ', ${r.evidenciasPosteriores} evidência(s) posterior(es)' : ''}.');
      }
    } finally {
      if (mounted) setState(() => _sincronizando = false);
    }
  }

  void _msg(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  // ---------------------------------------------------------------- registrar
  /// Grava UMA leitura. [automatica] = veio da câmera (o serviço valida o tombamento e recusa
  /// duplicata); [reconferencia] = o usuário pediu, deliberadamente, nova conferência do mesmo bem.
  Future<LeituraLocal?> _registrar(
    String codigo,
    String metodo, {
    bool automatica = false,
    bool reconferencia = false,
    String? observacao,
    ResultadoConsultaPatrimonio? consultado,
    String? verificacao,
    String? origem,
  }) async {
    final svc = _svc;
    final s = _sessao;
    if (svc == null || s == null || !_ativa) return null;
    String? estado;
    String? just;
    final cons = consultado ?? await ref.read(consultaPatrimonioProvider)(codigo.trim());

    Future<LeituraLocal?> tentar() async {
      try {
        return await svc.registrarLeitura(
          sessaoId: s.id,
          tombamento: codigo,
          metodo: metodo,
          observacao: observacao,
          estadoConservacao: estado,
          justificativaConservacao: just,
          infoNome: cons.info?.nome,
          infoGerencia: cons.info?.gerencia,
          infoLocalizacao: cons.info?.localizacao,
          automatica: automatica,
          reconferencia: reconferencia,
          verificacao: verificacao ?? cons.codigo,
          origem: origem,
        );
      } on ConservacaoPendenteException {
        if (!mounted) return null;
        final r = await pedirConservacao(context, politica: s.politicaConservacao, estadoInicial: estado);
        if (r == null) return null;
        estado = r.$1;
        just = r.$2;
        return tentar();
      } on TombamentoInvalidoException catch (e) {
        _mostrar(FeedbackCaptura(EstadoCaptura.invalido, valor: codigo, detalhe: e.motivo.mensagem));
        return null;
      } on LeituraDuplicadaException {
        _mostrar(FeedbackCaptura(EstadoCaptura.jaRegistrada, valor: codigo, detalhe: 'Nenhuma leitura nova foi criada.'));
        return null;
      } on AppException catch (e) {
        _msg(e.message);
        return null;
      }
    }

    final l = await tentar();
    if (l == null || !mounted) return null;
    // Retorno tátil imediato (o sistema respeita a preferência de vibração do usuário).
    unawaited(HapticFeedback.mediumImpact());
    setState(() => _ultima = l);
    await _recarregar();
    if (s.automatico) unawaited(_sincronizar(forcar: true, silencioso: true));
    return l;
  }

  Future<void> _registrarManual() async {
    final codigo = _manual.text.trim();
    if (codigo.isEmpty) return;
    // Mesmo bem já conferido NESTA sessão: nova conferência é um gesto deliberado.
    final chave = chaveDoTombamento(codigo);
    final jaTem = chave != null && _jaRegistradoNaSessao(chave);
    if (jaTem) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Bem já conferido nesta sessão'),
          content: const Text(
            'Registrar outra conferência deste bem fica no histórico, mas o patrimônio continua contando UMA vez no inventário.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancelar')),
            FilledButton(key: const Key('btn-confirma-nova'), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Registrar nova conferência')),
          ],
        ),
      );
      if (ok != true) return;
    }
    _manual.clear();
    await _registrar(
      codigo,
      'MANUAL',
      reconferencia: jaTem,
      observacao: jaTem ? 'Reconferência deliberada pelo usuário.' : null,
    );
    if (mounted) _manualFoco.requestFocus();
  }

  /// "Registrar novamente" do cartão da última leitura: nova conferência EXPLÍCITA do mesmo bem.
  Future<void> _registrarNovamente() async {
    final u = _ultima;
    if (u == null) return;
    await _registrar(u.tombamento, u.metodo, reconferencia: true, origem: u.origem, observacao: 'Reconferência deliberada pelo usuário.');
  }

  // ------------------------------------------------------------ captura (câmera)
  void _onDetect(BarcodeCapture capture) => _alimentarQuadro(codigosDoQuadro(capture));

  /// Gancho de teste: quadro só com os valores (sem posição).
  void _alimentarBarras(List<String> valores) => _alimentarQuadro([for (final v in valores) CodigoNoQuadro(v)]);

  /// Um quadro do detector de código de barras. Toda a decisão (estabilidade, bloqueio do alvo,
  /// duplicata, prioridade da região central) é da [CapturaConferencia]; aqui só se enfileira.
  void _alimentarQuadro(List<CodigoNoQuadro> codigos) {
    if (!_ativa || _sessao?.pausada == true || codigos.isEmpty) return;
    _tratarEvento(_captura.registrarCodigosNoQuadro(codigos));
  }

  void _tratarEvento(EventoCaptura e) {
    if (e is CapturaNenhuma) return;
    _tratarEventoDireto(() => _executar(e));
  }

  /// Processamento EXCLUSIVO: nunca dois eventos ao mesmo tempo (callbacks da câmera não se sobrepõem).
  Future<void> _drenar() async {
    if (_drenando) return;
    _drenando = true;
    try {
      while (_fila.isNotEmpty && mounted) {
        await _fila.removeAt(0)();
      }
    } finally {
      _drenando = false;
    }
  }

  void _mostrar(FeedbackCaptura f) {
    if (!mounted) return;
    setState(() => _feedback = f);
  }

  Future<void> _executar(EventoCaptura e) async {
    switch (e) {
      case CapturaNenhuma():
        return;
      case CapturaInvalida(:final bruto, :final motivo):
        unawaited(HapticFeedback.lightImpact());
        _mostrar(FeedbackCaptura(EstadoCaptura.invalido, valor: bruto, detalhe: motivo.mensagem));
      case CapturaJaRegistrada(:final bruto):
        unawaited(HapticFeedback.lightImpact());
        _mostrar(FeedbackCaptura(
          EstadoCaptura.jaRegistrada,
          valor: bruto,
          detalhe: 'Nenhuma leitura nova foi criada. Para conferir de novo, use "Registrar novamente" na lista.',
        ));
      case CapturaAmbigua():
        _mostrar(const FeedbackCaptura(
          EstadoCaptura.revisao,
          detalhe: 'Mais de um número válido na imagem. Enquadre só uma etiqueta.',
        ));
      case CapturaDivergente(:final codigoBarras, :final ocr):
        unawaited(HapticFeedback.lightImpact());
        _mostrar(FeedbackCaptura(
          EstadoCaptura.revisao,
          valor: codigoBarras,
          detalhe: 'O número impresso ($ocr) não coincide com o código de barras. Prevalece o código de barras; '
              'confira a etiqueta e remova a leitura na lista se estiver errada.',
        ));
      case CapturaConfirmacaoVisual(:final valor):
        unawaited(HapticFeedback.lightImpact());
        _mostrar(FeedbackCaptura(
          EstadoCaptura.revisao,
          valor: valor,
          detalhe: 'Só o texto impresso foi reconhecido (sem código de barras). Confira na etiqueta antes de registrar.',
          acaoRotulo: 'Confirmar $valor',
          acao: () => _confirmarVisual(valor),
        ));
      case CapturaOcrEstavel(:final valor):
        // Registro AUTOMÁTICO pelo número impresso: só segue se o cadastro confirmar o bem de forma inequívoca.
        await _registrarCapturado(
          valor,
          metodo: 'MANUAL', // o servidor só conhece CODIGO_BARRAS|MANUAL; a origem OCR fica na leitura
          origem: 'OCR',
          exigirCadastro: true,
          observacao: 'Registrado automaticamente pelo número impresso (OCR), confirmado no cadastro.',
        );
      case CapturaCandidata(:final valor, :final ocrDivergente):
        await _registrarCapturado(valor, metodo: 'CODIGO_BARRAS', ocrDivergente: ocrDivergente);
    }
  }

  void _confirmarVisual(String valor) {
    final c = _captura.confirmarVisual(valor);
    // OCR confirmado por uma pessoa: a origem registrada é a de digitação/confirmação manual.
    _tratarEventoDireto(() => _registrarCapturado(
      c.valor,
      metodo: 'MANUAL',
      origem: 'OCR',
      observacao: 'Confirmado visualmente pelo usuário (texto impresso).',
    ));
  }

  void _tratarEventoDireto(Future<void> Function() acao) {
    _fila.add(acao);
    unawaited(_drenar());
  }

  /// Passos de uma captura estável e válida: identifica → confere no cadastro → registra (ou pede decisão).
  Future<void> _registrarCapturado(
    String valor, {
    required String metodo,
    String? observacao,
    String? origem,
    bool aceitarNaoLocalizado = false,
    bool exigirCadastro = false,
    String? ocrDivergente,
  }) async {
    _mostrar(FeedbackCaptura(EstadoCaptura.identificado, valor: valor));
    final cons = await ref.read(consultaPatrimonioProvider)(valor);
    if (!mounted) return;
    if (!aceitarNaoLocalizado &&
        (cons.verificacao == VerificacaoCadastro.naoLocalizado || cons.verificacao == VerificacaoCadastro.ambiguo)) {
      unawaited(HapticFeedback.lightImpact());
      final ambiguo = cons.verificacao == VerificacaoCadastro.ambiguo;
      _mostrar(FeedbackCaptura(
        ambiguo ? EstadoCaptura.revisao : EstadoCaptura.naoLocalizado,
        valor: valor,
        detalhe: ambiguo
            ? 'Há mais de um patrimônio com este tombamento no cadastro. Nada foi registrado.'
            : 'Nada foi registrado. Se o bem realmente está aqui, registre mesmo assim: a leitura fica marcada como "não localizada no cadastro".',
        acaoRotulo: 'Registrar mesmo assim',
        acao: () => _tratarEventoDireto(() => _registrarCapturado(
          valor,
          metodo: metodo,
          origem: origem,
          observacao: 'Registrado após confirmação do usuário: ${ambiguo ? 'tombamento ambíguo no cadastro' : 'não localizado no cadastro'}.',
          aceitarNaoLocalizado: true,
        )),
      ));
      return;
    }
    if (exigirCadastro && cons.verificacao != VerificacaoCadastro.encontrado) {
      // OCR sem como confirmar o bem (offline/erro): nunca registra sozinho — a pessoa confere a etiqueta.
      unawaited(HapticFeedback.lightImpact());
      _mostrar(FeedbackCaptura(
        EstadoCaptura.revisao,
        valor: valor,
        detalhe: 'Número lido só pelo texto impresso e o cadastro não pôde ser consultado. Confira a etiqueta antes de registrar.',
        acaoRotulo: 'Confirmar $valor',
        acao: () => _tratarEventoDireto(() => _registrarCapturado(
          valor,
          metodo: metodo,
          origem: origem,
          observacao: 'Confirmado pelo usuário sem verificação do cadastro (texto impresso).',
        )),
      ));
      return;
    }
    final l = await _registrar(
      valor,
      metodo,
      automatica: true,
      observacao: observacao,
      consultado: cons,
      origem: origem,
    );
    if (l == null || !mounted) return;
    if (ocrDivergente != null) {
      unawaited(HapticFeedback.lightImpact());
      _mostrar(FeedbackCaptura(
        EstadoCaptura.revisao,
        valor: valor,
        detalhe: 'Leitura registrada pelo código de barras, mas o número impresso lido ($ocrDivergente) é diferente. '
            'Confira a etiqueta e remova a leitura na lista se estiver errada.',
      ));
    } else if (cons.verificacao == VerificacaoCadastro.indisponivel) {
      _mostrar(FeedbackCaptura(
        EstadoCaptura.offline,
        valor: valor,
        detalhe: 'Leitura guardada neste aparelho, pendente de verificação. Só conta depois que o servidor a aceitar.',
      ));
    } else {
      _mostrar(FeedbackCaptura(
        EstadoCaptura.registrada,
        valor: valor,
        detalhe: 'Guardada neste aparelho; só conta depois que o servidor a aceitar.',
      ));
    }
  }

  // ------------------------------------------------------------------- OCR
  /// Liga/desliga a captura periódica de quadros para OCR junto com a câmera. Pausar, encerrar ou sair
  /// da página reinicia a estabilização (o alvo já tratado continua protegido pela sessão).
  void _ajustarCamera(bool ligada) {
    if (ligada == _cameraLigada) return;
    _cameraLigada = ligada;
    _captura.reiniciar();
    if (ligada) {
      _ocrSub ??= _fonteTiquesOcr().listen((_) => unawaited(_tickOcr()));
    } else {
      unawaited(_ocrSub?.cancel());
      _ocrSub = null;
    }
  }

  Future<ScannerQuadroPreview?> _obterQuadro() async {
    final override = _capturaQuadroOverride;
    if (override != null) return override();
    final boundary = _previewKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return null;
      return (
        bytes: bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        largura: image.width,
        altura: image.height,
      );
    } finally {
      image.dispose();
    }
  }

  Future<void> _tickOcr() async {
    if (_ocrOcupado || !_cameraLigada || !_ativa || _sessao?.pausada == true) return;
    _ocrOcupado = true;
    try {
      Desempenho.contar('ocr.tique');
      final q = await Desempenho.medir('ocr.quadro(toImage+PNG)', _obterQuadro);
      if (q == null || !mounted || !_cameraLigada) return;
      final ocr = _ocr ??= ref.read(patrimonioOcrServiceFactoryProvider)();
      final candidatos = await Desempenho.medir(
        'ocr.mlkit(arquivo+reconhecer)',
        () => ocr.reconhecerCandidatosTombamento(
          imagemPng: q.bytes,
          larguraPx: q.largura,
          alturaPx: q.altura,
          areaLeituraRelativa: _areaLeituraOcr,
        ),
      );
      if (!mounted || !_cameraLigada) return;
      _tratarEvento(_captura.registrarCandidatosOcr(candidatos));
    } catch (_) {
      // OCR é só um reforço: qualquer falha dele nunca impede a leitura por código de barras.
    } finally {
      _ocrOcupado = false;
    }
  }

  // ---------------------------------------------------------------- encerrar
  Future<void> _encerrar() async {
    final svc = _svc;
    if (svc == null) return;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Encerrar sessão no servidor'),
          content: const Text(
            'Encerrar a sessão informa ao servidor que você terminou esta conferência. '
            'Não é o mesmo que pausar ou parar a câmera. Exige conexão.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancelar')),
            FilledButton(key: const Key('btn-confirma-encerrar'), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Encerrar')),
          ],
        ),
      );
      if (ok != true) return;
      await svc.encerrarSessao(widget.sessaoId);
      _msg('Sessão encerrada no servidor.');
    } on PendenciasLocaisException catch (e) {
      if (!mounted) return;
      final manter = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Há leituras ainda não enviadas'),
          content: Text(
            '${e.quantidade} leitura(s) existem SÓ neste aparelho e não contam no inventário. '
            'Se você encerrar agora, elas serão MANTIDAS aqui (a sessão fica "encerrada, com leituras a enviar") e o '
            'servidor será informado da pendência. Você pode enviá-las depois, ou revisá-las na lista. '
            'Nenhuma leitura será descartada.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Voltar')),
            FilledButton(key: const Key('btn-encerrar-com-pendencias'), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Encerrar mantendo as leituras')),
          ],
        ),
      );
      if (manter != true) return;
      try {
        await svc.encerrarSessao(widget.sessaoId, aceitarPendencias: true);
        _msg('Sessão encerrada. As leituras pendentes foram mantidas neste aparelho.');
      } on AppException catch (e2) {
        _msg(e2.message);
      }
    } on AppException catch (e) {
      _msg(e.message);
    }
  }

  // -------------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    if (_carregando) return const Center(child: CircularProgressIndicator());
    if (_erroCarga != null || _sessao == null) {
      return EmptyState(icon: Icons.error_outline, message: _erroCarga ?? 'Sessão não encontrada neste aparelho.');
    }
    final s = _sessao!;
    final mobile = context.screenSize == ScreenSize.mobile;
    final android = ref.watch(isAndroidProvider);
    final contagem = ContagemSessao.de(_leituras);
    final camera = android && _ativa && !s.pausada;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ajustarCamera(camera);
    });

    final painelEntrada = _PainelEntrada(
      sessao: s,
      android: android,
      cameraAtiva: camera,
      onDetect: _onDetect,
      previewKey: _previewKey,
      manual: _manual,
      foco: _manualFoco,
      onRegistrarManual: _ativa ? _registrarManual : null,
      onRetomar: (_ativa && s.pausada) ? () => _svc!.pausar(s.id, pausada: false) : null,
    );
    final suspensa = _suspensa || s.statusCampanhaConhecido == 'SUSPENSO';
    final onRegistrarNovamente = (_ultima != null && _ativa) ? _registrarNovamente : null;
    // Resultado da última leitura e avisos vêm LOGO ABAIXO do campo de tombamento (feedback imediato, sem rolar);
    // as contagens da sessão ficam depois.
    final painelResultado = _PainelResultado(
      sessao: s,
      ultima: _ultima,
      aviso: _aviso,
      suspensa: suspensa,
      onRegistrarNovamente: onRegistrarNovamente,
      captura: _feedback,
      onDispensarCaptura: () => setState(() => _feedback = null),
    );
    final painelContagens = SecaoCard(titulo: 'Sessão', child: ContagemPainel(contagem: contagem));

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            mobile ? AppSpacing.smd : AppSpacing.lg,
            mobile ? AppSpacing.sm : AppSpacing.lg,
            mobile ? AppSpacing.smd : AppSpacing.lg,
            AppSpacing.md,
          ),
          children: [
            InvTecPageHeader(
              title: s.inventarioNome,
              subtitle: '${s.userNome ?? 'Usuário'} · ${s.localizacaoNome ?? 'sem localização'}',
              compact: mobile,
              onBack: () => context.canPop() ? context.pop() : context.go('/inventario/${widget.inventarioId}/conferir'),
              actions: [
                StatusChip(label: s.automatico ? 'Envio automático' : 'Envio reservado', kind: s.automatico ? AppStatusKind.info : AppStatusKind.warning),
                if (s.estado != EstadoSessaoLocal.ativa)
                  StatusChip(label: s.estado == EstadoSessaoLocal.encerrada ? 'Encerrada' : 'Encerrada, com leituras a enviar', kind: AppStatusKind.neutral),
              ],
            ),
            if ((_svc?.registrosEmQuarentena ?? 0) > 0) ...[
              const SizedBox(height: AppSpacing.sm),
              AvisoBox(
                '${_svc!.registrosEmQuarentena} registro(s) do armazenamento local estavam ilegíveis e foram ISOLADOS (não apagados). '
                'Confira a lista da sessão; se faltar alguma leitura, refaça-a.',
                kind: AppStatusKind.error, icone: Icons.report_problem_outlined,
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            if (mobile) ...[
              painelEntrada,
              const SizedBox(height: AppSpacing.sm),
              painelResultado,
              const SizedBox(height: AppSpacing.sm),
              painelContagens,
            ] else
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: painelEntrada),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    painelContagens,
                    const SizedBox(height: AppSpacing.sm),
                    painelResultado,
                  ]),
                ),
              ]),
            if (_ultima != null && _evSvc != null && _store != null && _ativa) ...[
              const SizedBox(height: AppSpacing.sm),
              EvidenciasPainel(sessao: s, leitura: _ultima!, servico: _evSvc!, store: _store!, evidencias: _evidencias, onMudou: _recarregar),
            ],
            const SizedBox(height: AppSpacing.md),
            // Ação principal em destaque (largura total), secundárias lado a lado e "Encerrar" separado,
            // identificável (vermelho + ícone + texto) e ainda protegido por confirmação.
            LayoutBuilder(
              builder: (context, box) {
                final principal = s.automatico
                    ? FilledButton.icon(
                        key: const Key('btn-enviar-agora'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        icon: _sincronizando ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_upload_outlined),
                        label: Text('Enviar agora (${contagem.pendentesSincronizacao})'),
                        onPressed: _sincronizando ? null : () => _sincronizar(),
                      )
                    : FilledButton.icon(
                        key: const Key('btn-revisar-enviar'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        icon: const Icon(Icons.fact_check_outlined),
                        label: Text('Revisar e enviar (${contagem.reservadas})'),
                        onPressed: () => context.push('/inventario/${widget.inventarioId}/conferir/${s.id}/lista'),
                      );
                final pausar = OutlinedButton.icon(
                  key: const Key('btn-pausar'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  icon: Icon(s.pausada ? Icons.play_arrow : Icons.pause),
                  label: Text(s.pausada ? 'Retomar' : 'Pausar', maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: _ativa ? () => _svc!.pausar(s.id, pausada: !s.pausada) : null,
                );
                final lista = OutlinedButton.icon(
                  key: const Key('btn-lista'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  icon: const Icon(Icons.list_alt),
                  label: Text('Lista (${contagem.total})', maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: () => context.push('/inventario/${widget.inventarioId}/conferir/${s.id}/lista'),
                );
                final erro = Theme.of(context).colorScheme.error;
                final encerrar = OutlinedButton.icon(
                  key: const Key('btn-encerrar'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    foregroundColor: erro,
                    side: BorderSide(color: erro.withValues(alpha: 0.6)),
                  ),
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('Encerrar sessão'),
                  onPressed: s.estado == EstadoSessaoLocal.ativa ? _encerrar : null,
                );
                final largo = box.maxWidth >= 520;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    principal,
                    const SizedBox(height: AppSpacing.sm),
                    // Duas colunas só se couberem; em tela muito estreita/fonte grande ficam empilhadas.
                    if (box.maxWidth < 300 || MediaQuery.textScalerOf(context).scale(1) >= 1.5) ...[
                      pausar,
                      const SizedBox(height: AppSpacing.sm),
                      lista,
                    ] else
                      Row(children: [Expanded(child: pausar), const SizedBox(width: AppSpacing.sm), Expanded(child: lista)]),
                    const SizedBox(height: AppSpacing.md),
                    const Divider(height: 1),
                    const SizedBox(height: AppSpacing.md),
                    Align(alignment: largo ? Alignment.centerLeft : Alignment.center, child: SizedBox(width: largo ? 280 : double.infinity, child: encerrar)),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _PainelEntrada extends StatefulWidget {
  const _PainelEntrada({
    required this.sessao,
    required this.android,
    required this.cameraAtiva,
    required this.onDetect,
    required this.previewKey,
    required this.manual,
    required this.foco,
    required this.onRegistrarManual,
    this.onRetomar,
  });
  final SessaoLocal sessao;
  final bool android;
  final bool cameraAtiva;
  final void Function(BarcodeCapture) onDetect;

  /// Chave do `RepaintBoundary` que envolve o preview: dele sai o quadro usado no OCR.
  final GlobalKey previewKey;
  final TextEditingController manual;
  final FocusNode foco;
  final VoidCallback? onRegistrarManual;

  /// Só quando a conferência está pausada: botão "Retomar" dentro da área da câmera.
  final VoidCallback? onRetomar;

  @override
  State<_PainelEntrada> createState() => _PainelEntradaState();
}

class _PainelEntradaState extends State<_PainelEntrada> {
  MobileScannerController? _controller;

  /// Teclado do campo: numérico por padrão (tombamento é numérico), com troca para texto
  /// para o caso de um tombamento alfanumérico — nada é bloqueado.
  bool _tecladoTexto = false;

  @override
  void initState() {
    super.initState();
    if (widget.android) _controller = MobileScannerController();
  }

  @override
  void didUpdateWidget(covariant _PainelEntrada old) {
    super.didUpdateWidget(old);
    final c = _controller;
    if (c == null) return;
    if (old.cameraAtiva && !widget.cameraAtiva) unawaited(c.stop());
    if (!old.cameraAtiva && widget.cameraAtiva) unawaited(c.start());
  }

  @override
  void dispose() {
    final c = _controller;
    if (c != null) {
      unawaited(c.stop().whenComplete(c.dispose));
    }
    super.dispose();
  }

  /// Altura da câmera proporcional à tela (nunca fixa): ~30% da altura útil, limitada a 3:4 da
  /// largura. Em celular retrato sobra espaço para o campo, o botão e o resultado sem rolar.
  double _alturaCamera(BuildContext context, double largura) {
    final alturaTela = MediaQuery.sizeOf(context).height;
    return (alturaTela * 0.30).clamp(150.0, 320.0).clamp(0.0, largura * 0.75).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final tema = Theme.of(context);
    final ativa = widget.onRegistrarManual != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (widget.android)
        LayoutBuilder(
          builder: (context, box) => SizedBox(
            height: _alturaCamera(context, box.maxWidth),
            width: double.infinity,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: widget.cameraAtiva
                  ? Stack(fit: StackFit.expand, children: [
                      RepaintBoundary(
                        key: widget.previewKey,
                        child: MobileScanner(
                          controller: _controller,
                          onDetect: widget.onDetect,
                          placeholderBuilder: (context) => const _CameraMensagem(
                            key: Key('camera-iniciando'),
                            icone: Icons.videocam_outlined,
                            texto: 'Iniciando a câmera…',
                            carregando: true,
                          ),
                          errorBuilder: (context, error) => _CameraIndisponivel(erro: error),
                        ),
                      ),
                      // Moldura da área onde o número impresso é lido (fora do RepaintBoundary: não entra no OCR).
                      const IgnorePointer(child: _MolduraLeitura()),
                    ])
                  : _CameraMensagem(
                      key: const Key('camera-parada'),
                      icone: Icons.pause_circle_outline,
                      texto: widget.sessao.estado != EstadoSessaoLocal.ativa
                          ? 'Sessão encerrada: a câmera não é usada.'
                          : 'Conferência pausada (câmera parada).',
                      acaoRotulo: widget.onRetomar == null ? null : 'Retomar conferência',
                      onAcao: widget.onRetomar,
                    ),
            ),
          ),
        )
      else
        const AvisoBox(
          'Leitura por câmera indisponível nesta plataforma: digite o tombamento (ou use um leitor de código de barras USB que digita no campo).',
          icone: Icons.keyboard_outlined,
        ),
      const SizedBox(height: AppSpacing.sm),
      // Campo e botão alinhados pelo TOPO do campo (o texto de ajuda fica embaixo do campo, não entre os dois).
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: TextField(
            key: const Key('campo-tombamento'),
            controller: widget.manual,
            focusNode: widget.foco,
            autofocus: !widget.android,
            enabled: ativa,
            keyboardType: _tecladoTexto ? TextInputType.text : TextInputType.number,
            textInputAction: TextInputAction.done,
            // Espaço extra ao rolar para o campo focado: o botão "Registrar" e o resultado ficam acima do teclado.
            scrollPadding: const EdgeInsets.only(bottom: 160),
            onSubmitted: (_) => widget.onRegistrarManual?.call(),
            style: tema.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            decoration: InputDecoration(
              labelText: 'Tombamento (digitação)',
              helperText: 'Como na etiqueta; zeros à esquerda são preservados.',
              helperMaxLines: 2,
              suffixIcon: IconButton(
                key: const Key('btn-alternar-teclado'),
                tooltip: _tecladoTexto ? 'Usar teclado numérico' : 'Usar teclado de letras',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                icon: Icon(_tecladoTexto ? Icons.dialpad : Icons.keyboard_alt_outlined),
                onPressed: () => setState(() => _tecladoTexto = !_tecladoTexto),
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        FilledButton(
          key: const Key('btn-registrar-manual'),
          style: FilledButton.styleFrom(minimumSize: const Size(96, 56)),
          onPressed: widget.onRegistrarManual,
          child: const Text('Registrar'),
        ),
      ]),
    ]);
  }
}

/// Mensagem centralizada dentro da área da câmera (carregando, pausada, indisponível).
class _CameraMensagem extends StatelessWidget {
  const _CameraMensagem({super.key, required this.icone, required this.texto, this.carregando = false, this.acaoRotulo, this.onAcao});
  final IconData icone;
  final String texto;
  final bool carregando;
  final String? acaoRotulo;
  final VoidCallback? onAcao;

  @override
  Widget build(BuildContext context) {
    final tema = Theme.of(context);
    return Container(
      color: tema.colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (carregando)
              const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3))
            else
              Icon(icone, size: 32, color: tema.colorScheme.onSurfaceVariant),
            const SizedBox(height: AppSpacing.sm),
            Text(texto, textAlign: TextAlign.center, style: tema.textTheme.bodyMedium),
            if (acaoRotulo != null) ...[
              const SizedBox(height: AppSpacing.sm),
              FilledButton.tonal(
                key: const Key('btn-camera-retomar'),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onAcao,
                child: Text(acaoRotulo!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CameraIndisponivel extends StatelessWidget {
  const _CameraIndisponivel({required this.erro});
  final MobileScannerException erro;

  @override
  Widget build(BuildContext context) {
    final negada = erro.errorCode == MobileScannerErrorCode.permissionDenied;
    return _CameraMensagem(
      key: Key(negada ? 'camera-permissao-negada' : 'camera-indisponivel'),
      icone: negada ? Icons.no_photography_outlined : Icons.videocam_off_outlined,
      texto: negada
          ? 'Permissão de câmera negada. Ative a câmera para o InvTec nas configurações do Android ou digite o tombamento abaixo.'
          : 'Câmera indisponível. Use a digitação do tombamento.',
    );
  }
}

/// Resultado da última leitura + avisos de envio. Fica logo abaixo do campo de tombamento no celular.
class _PainelResultado extends StatelessWidget {
  const _PainelResultado({
    required this.sessao,
    required this.ultima,
    required this.aviso,
    required this.suspensa,
    required this.onRegistrarNovamente,
    this.captura,
    this.onDispensarCaptura,
  });
  final SessaoLocal sessao;
  final LeituraLocal? ultima;
  final String? aviso;
  final bool suspensa;
  final VoidCallback? onRegistrarNovamente;
  final FeedbackCaptura? captura;
  final VoidCallback? onDispensarCaptura;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (suspensa)
        const Padding(
          padding: EdgeInsets.only(bottom: AppSpacing.sm),
          child: AvisoBox(mensagemEnvioBloqueadoPorSuspensao, kind: AppStatusKind.warning, icone: Icons.pause_circle_outline),
        ),
      if (sessao.bloqueioEnvio != null)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: AvisoBox('Envio bloqueado: ${sessao.bloqueioEnvio}', kind: AppStatusKind.error, icone: Icons.block),
        ),
      if (aviso != null && !suspensa && sessao.bloqueioEnvio == null)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: AvisoBox(aviso!, kind: AppStatusKind.warning, icone: Icons.cloud_off),
        ),
      if (captura != null)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: CartaoCaptura(feedback: captura!, onFechar: onDispensarCaptura),
        ),
      if (ultima != null)
        UltimaLeituraCard(leitura: ultima!, localSessao: sessao.localizacaoNome, onRegistrarNovamente: onRegistrarNovamente)
      else
        const AvisoBox('Aponte a câmera para a etiqueta ou digite o tombamento. Leituras locais só contam depois que o servidor as aceitar.'),
    ]);
  }
}

/// Moldura (fração do quadro) onde o número impresso é procurado pelo OCR.
class _MolduraLeitura extends StatelessWidget {
  const _MolduraLeitura();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Stack(children: [
      Positioned(
        left: box.maxWidth * 0.08,
        top: box.maxHeight * 0.32,
        width: box.maxWidth * 0.84,
        height: box.maxHeight * 0.26,
        child: DecoratedBox(
          key: const Key('moldura-leitura'),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white.withValues(alpha: 0.85), width: 2),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      ),
    ]),
  );
}

/// Converte um quadro do detector em códigos com o centro normalizado (0..1) quando há cantos e tamanho.
/// Sem essas informações o centro fica `null` e a posição simplesmente não é usada.
List<CodigoNoQuadro> codigosDoQuadro(BarcodeCapture capture) {
  final w = capture.size.width, h = capture.size.height;
  return [
    for (final b in capture.barcodes)
      if (b.rawValue != null)
        CodigoNoQuadro(
          b.rawValue!,
          (w > 0 && h > 0 && b.corners.isNotEmpty)
              ? Offset(
                  b.corners.map((o) => o.dx).reduce((a, c) => a + c) / b.corners.length / w,
                  b.corners.map((o) => o.dy).reduce((a, c) => a + c) / b.corners.length / h,
                )
              : null,
        ),
  ];
}
