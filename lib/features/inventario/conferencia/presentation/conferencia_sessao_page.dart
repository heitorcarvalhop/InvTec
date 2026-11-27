import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../../core/config/platform_info.dart';
import '../../../../core/errors/app_exception.dart';
import '../../../../core/responsive/breakpoints.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/page_header.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../presentation/widgets/campanha_textos.dart';
import '../../presentation/widgets/inventario_comuns.dart';
import '../data/conferencia_cifra.dart';
import '../domain/conferencia_models.dart';
import '../domain/conferencia_servico.dart';
import '../data/conferencia_store.dart';
import '../domain/debounce_leitura.dart';
import '../domain/evidencia_models.dart';
import '../domain/evidencia_servico.dart';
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
  final _debounce = DebounceLeitura();
  final _manual = TextEditingController();
  final _manualFoco = FocusNode();
  bool _sincronizando = false;
  String? _aviso;
  bool _suspensa = false;
  bool _carregando = true;
  String? _erroCarga;

  @override
  void initState() {
    super.initState();
    _iniciar();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _timer?.cancel();
    _manual.dispose();
    _manualFoco.dispose();
    super.dispose();
  }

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
  Future<void> _registrar(String codigo, String metodo) async {
    final svc = _svc;
    final s = _sessao;
    if (svc == null || s == null || !_ativa) return;
    String? estado;
    String? just;
    final consulta = ref.read(consultaPatrimonioProvider);
    final infoFuture = consulta(codigo.trim());

    Future<LeituraLocal?> tentar() async {
      try {
        return await svc.registrarLeitura(
          sessaoId: s.id,
          tombamento: codigo,
          metodo: metodo,
          estadoConservacao: estado,
          justificativaConservacao: just,
          infoNome: (await infoFuture)?.nome,
          infoGerencia: (await infoFuture)?.gerencia,
          infoLocalizacao: (await infoFuture)?.localizacao,
        );
      } on ConservacaoPendenteException {
        if (!mounted) return null;
        final r = await pedirConservacao(context, politica: s.politicaConservacao, estadoInicial: estado);
        if (r == null) return null;
        estado = r.$1;
        just = r.$2;
        return tentar();
      } on AppException catch (e) {
        _msg(e.message);
        return null;
      }
    }

    final l = await tentar();
    if (l == null || !mounted) return;
    setState(() => _ultima = l);
    await _recarregar();
    if (s.automatico) unawaited(_sincronizar(forcar: true, silencioso: true));
  }

  Future<void> _registrarManual() async {
    final codigo = _manual.text.trim();
    if (codigo.isEmpty) return;
    // Mesmo bem já conferido NESTA sessão: nova conferência é um gesto deliberado.
    final jaTem = _leituras.any((l) => l.tombamento == codigo && l.estado != EstadoLeitura.descartada);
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
    await _registrar(codigo, 'MANUAL');
    if (mounted) _manualFoco.requestFocus();
  }

  void _onDetect(BarcodeCapture capture) {
    if (!_ativa || _sessao?.pausada == true) return;
    for (final v in capture.barcodes.map((b) => b.rawValue).whereType<String>()) {
      if (_debounce.aceitar(v)) unawaited(_registrar(v, 'CODIGO_BARRAS'));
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

    final painelEntrada = _PainelEntrada(
      sessao: s,
      android: android,
      cameraAtiva: camera,
      onDetect: _onDetect,
      manual: _manual,
      foco: _manualFoco,
      onRegistrarManual: _ativa ? _registrarManual : null,
    );
    final painelInfo = _PainelInfo(
      sessao: s,
      contagem: contagem,
      ultima: _ultima,
      aviso: _aviso,
      suspensa: _suspensa || s.statusCampanhaConhecido == 'SUSPENSO',
      onRegistrarNovamente: (_ultima != null && _ativa) ? () => _registrar(_ultima!.tombamento, _ultima!.metodo) : null,
    );

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: ListView(
          padding: EdgeInsets.all(mobile ? AppSpacing.sm : AppSpacing.lg),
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
            if (mobile) ...[painelEntrada, const SizedBox(height: AppSpacing.sm), painelInfo] else
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: painelEntrada),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: painelInfo),
              ]),
            if (_ultima != null && _evSvc != null && _store != null && _ativa) ...[
              const SizedBox(height: AppSpacing.sm),
              EvidenciasPainel(sessao: s, leitura: _ultima!, servico: _evSvc!, store: _store!, evidencias: _evidencias, onMudou: _recarregar),
            ],
            const SizedBox(height: AppSpacing.md),
            Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
              OutlinedButton.icon(
                key: const Key('btn-pausar'),
                icon: Icon(s.pausada ? Icons.play_arrow : Icons.pause),
                label: Text(s.pausada ? 'Retomar conferência' : 'Pausar'),
                onPressed: _ativa ? () => _svc!.pausar(s.id, pausada: !s.pausada) : null,
              ),
              OutlinedButton.icon(
                key: const Key('btn-lista'),
                icon: const Icon(Icons.list_alt),
                label: Text('Lista (${contagem.total})'),
                onPressed: () => context.push('/inventario/${widget.inventarioId}/conferir/${s.id}/lista'),
              ),
              if (s.automatico)
                FilledButton.icon(
                  key: const Key('btn-enviar-agora'),
                  icon: _sincronizando ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_upload_outlined),
                  label: Text('Enviar agora (${contagem.pendentesSincronizacao})'),
                  onPressed: _sincronizando ? null : () => _sincronizar(),
                )
              else
                FilledButton.icon(
                  key: const Key('btn-revisar-enviar'),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text('Revisar e enviar (${contagem.reservadas})'),
                  onPressed: () => context.push('/inventario/${widget.inventarioId}/conferir/${s.id}/lista'),
                ),
              OutlinedButton.icon(
                key: const Key('btn-encerrar'),
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('Encerrar sessão'),
                onPressed: s.estado == EstadoSessaoLocal.ativa ? _encerrar : null,
              ),
            ]),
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
    required this.manual,
    required this.foco,
    required this.onRegistrarManual,
  });
  final SessaoLocal sessao;
  final bool android;
  final bool cameraAtiva;
  final void Function(BarcodeCapture) onDetect;
  final TextEditingController manual;
  final FocusNode foco;
  final VoidCallback? onRegistrarManual;

  @override
  State<_PainelEntrada> createState() => _PainelEntradaState();
}

class _PainelEntradaState extends State<_PainelEntrada> {
  MobileScannerController? _controller;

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

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (widget.android)
        AspectRatio(
          aspectRatio: 4 / 3,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: widget.cameraAtiva
                ? MobileScanner(
                    controller: _controller,
                    onDetect: widget.onDetect,
                    errorBuilder: (context, error) => const _CameraIndisponivel(),
                  )
                : Container(
                    color: Colors.black12,
                    alignment: Alignment.center,
                    child: Text(
                      widget.sessao.estado != EstadoSessaoLocal.ativa
                          ? 'Sessão encerrada: a câmera não é usada.'
                          : 'Conferência pausada (câmera parada).',
                      key: const Key('camera-parada'),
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
      Row(children: [
        Expanded(
          child: TextField(
            key: const Key('campo-tombamento'),
            controller: widget.manual,
            focusNode: widget.foco,
            autofocus: !widget.android,
            enabled: widget.onRegistrarManual != null,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => widget.onRegistrarManual?.call(),
            decoration: const InputDecoration(
              labelText: 'Tombamento (digitação)',
              helperText: 'Exatamente como na etiqueta: zeros à esquerda são preservados.',
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        FilledButton(
          key: const Key('btn-registrar-manual'),
          onPressed: widget.onRegistrarManual,
          child: const Text('Registrar'),
        ),
      ]),
    ]);
  }
}

class _CameraIndisponivel extends StatelessWidget {
  const _CameraIndisponivel();
  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(
      padding: EdgeInsets.all(AppSpacing.md),
      child: Text('Câmera indisponível ou sem permissão. Use a digitação do tombamento.', textAlign: TextAlign.center),
    ),
  );
}

class _PainelInfo extends StatelessWidget {
  const _PainelInfo({
    required this.sessao,
    required this.contagem,
    required this.ultima,
    required this.aviso,
    required this.suspensa,
    required this.onRegistrarNovamente,
  });
  final SessaoLocal sessao;
  final ContagemSessao contagem;
  final LeituraLocal? ultima;
  final String? aviso;
  final bool suspensa;
  final VoidCallback? onRegistrarNovamente;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SecaoCard(titulo: 'Sessão', child: ContagemPainel(contagem: contagem)),
      const SizedBox(height: AppSpacing.sm),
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
      if (ultima != null)
        UltimaLeituraCard(leitura: ultima!, localSessao: sessao.localizacaoNome, onRegistrarNovamente: onRegistrarNovamente)
      else
        const AvisoBox('Aponte a câmera para a etiqueta ou digite o tombamento. Leituras locais só contam depois que o servidor as aceitar.'),
    ]);
  }
}
