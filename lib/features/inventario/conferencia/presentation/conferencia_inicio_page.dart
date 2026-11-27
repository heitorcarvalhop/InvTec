import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/responsive/breakpoints.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/page_header.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../auth/presentation/current_permissions_controller.dart';
import '../../../localizacoes/data/localizacao_repository_supabase.dart';
import '../../../localizacoes/domain/localizacao.dart';
import '../../domain/inventario.dart';
import '../../presentation/inventario_detalhe_page.dart';
import '../../presentation/inventario_providers.dart';
import '../../presentation/localizacao_rotulo.dart';
import '../../presentation/widgets/campanha_textos.dart';
import '../../presentation/widgets/inventario_comuns.dart';
import '../data/conferencia_cifra.dart';
import '../domain/conferencia_models.dart';
import 'conferencia_providers.dart';

final _localizacoesDaCampanhaProvider = FutureProvider.autoDispose.family<List<Localizacao>, String>(
  (ref, setorId) => ref.watch(localizacaoRepositoryProvider).listarPorSetor(setorId),
);

/// Entrada da conferência de uma campanha: retoma sessões deste aparelho ou
/// abre uma nova (exige conexão e autorização do servidor).
class ConferenciaInicioPage extends ConsumerWidget {
  const ConferenciaInicioPage({super.key, required this.inventarioId});
  final String inventarioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => InventarioPermissaoGate(
    builder: (context) {
      if (!ref.hasPermission('inventario.conferir')) {
        return const EmptyState(
          icon: Icons.lock_outline,
          message: 'Você não possui permissão para conferir neste inventário.',
        );
      }
      return _Corpo(inventarioId: inventarioId);
    },
  );
}

class _Corpo extends ConsumerStatefulWidget {
  const _Corpo({required this.inventarioId});
  final String inventarioId;
  @override
  ConsumerState<_Corpo> createState() => _CorpoState();
}

class _CorpoState extends ConsumerState<_Corpo> {
  String _pesquisa = 'SOMENTE_GERENCIA';
  String _envio = 'AUTOMATICO';
  Localizacao? _local;
  bool _abrindo = false;
  String? _erro;
  List<SessaoLocal> _sessoes = const [];
  bool _carregouSessoes = false;

  String? _erroLocal;

  Future<void> _carregarSessoes() async {
    final List<SessaoLocal> todas;
    try {
      final s = await ref.read(conferenciaServicoProvider.future);
      if (s == null) return;
      todas = await s.sessoes();
    } catch (e) {
      // Sem log (regra do módulo): o TIPO da exceção vai na mensagem para o suporte identificar a causa.
      if (mounted) {
        setState(() {
          _erroLocal = e is ChaveLocalIndisponivelException
              ? e.toString()
              : 'Não foi possível ler os dados locais da conferência neste aparelho (${e.runtimeType}). '
                  'Nenhum dado foi apagado. Feche e abra o aplicativo; se persistir, informe este código ao suporte.';
          _carregouSessoes = true;
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _sessoes = todas.where((x) => x.inventarioId == widget.inventarioId).toList();
      _carregouSessoes = true;
    });
  }

  @override
  void initState() {
    super.initState();
    _carregarSessoes();
  }

  Future<void> _abrir(Inventario inv) async {
    if (_local == null) {
      setState(() => _erro = 'Selecione a localização física onde fará a conferência.');
      return;
    }
    setState(() { _abrindo = true; _erro = null; });
    try {
      final svc = await ref.read(conferenciaServicoProvider.future);
      if (svc == null) throw const AppException('Faça login para conferir.');
      final s = await svc.abrirSessao(
        inventario: inv,
        modoPesquisa: _pesquisa,
        modoEnvio: _envio,
        localizacaoId: _local!.id,
        localizacaoNome: _local!.nome,
      );
      if (!mounted) return;
      context.go('/inventario/${inv.id}/conferir/${s.id}');
    } on AppException catch (e) {
      if (mounted) setState(() => _erro = e.message);
    } catch (e) {
      // Falha inesperada (ex.: armazenamento local): nunca silenciosa.
      if (mounted) {
        setState(() => _erro = e is ChaveLocalIndisponivelException
            ? e.toString()
            : 'Não foi possível abrir a sessão (${e.runtimeType}). Nenhuma sessão foi criada. Tente novamente; se persistir, informe este código ao suporte.');
      }
    } finally {
      if (mounted) setState(() => _abrindo = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mobile = context.screenSize == ScreenSize.mobile;
    final inv = ref.watch(inventarioProvider(widget.inventarioId));
    final outros = ref.watch(pendenciasOutrosUsuariosProvider).value ?? 0;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: ListView(
          padding: EdgeInsets.all(mobile ? AppSpacing.md : AppSpacing.lg),
          children: [
            InvTecPageHeader(
              title: 'Conferência de inventário',
              subtitle: 'Registre as leituras de uma sessão; só o que o servidor aceitar conta no progresso.',
              compact: mobile,
              onBack: () => context.canPop() ? context.pop() : context.go('/inventario/${widget.inventarioId}'),
            ),
            const SizedBox(height: AppSpacing.md),
            if (outros > 0) ...[
              AvisoBox(
                'Há $outros leitura(s) pendente(s) neste aparelho deixadas por OUTRO usuário. '
                'Elas não foram apagadas: entre com a conta correspondente para enviá-las.',
                kind: AppStatusKind.warning, icone: Icons.people_outline,
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            if (_erroLocal != null) ...[
              AvisoBox(_erroLocal!, kind: AppStatusKind.error, icone: Icons.lock_outline),
              const SizedBox(height: AppSpacing.md),
            ],
            AsyncCorpo(
              valor: inv,
              onRetry: () => ref.invalidate(inventarioProvider(widget.inventarioId)),
              builder: (campanha) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SecaoCard(
                    titulo: campanha.nome,
                    child: Row(children: [InventarioStatusChip(campanha.status)]),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SecaoCard(
                    titulo: 'Sessões neste aparelho',
                    child: !_carregouSessoes
                        ? const LinearProgressIndicator()
                        : _sessoes.isEmpty
                            ? const Text('Nenhuma sessão iniciada neste aparelho para esta campanha.')
                            : Column(children: [
                                for (final s in _sessoes)
                                  ListTile(
                                    key: Key('sessao-${s.id}'),
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(s.localizacaoNome ?? 'Sem localização'),
                                    subtitle: Text(
                                      'Iniciada em ${formatarDataHora(s.iniciadaEm)} · '
                                      '${s.automatico ? 'envio automático' : 'envio reservado'} · '
                                      '${switch (s.estado) { EstadoSessaoLocal.ativa => 'em andamento', EstadoSessaoLocal.encerradaComPendencias => 'encerrada, com leituras a enviar', EstadoSessaoLocal.encerrada => 'encerrada' }}',
                                    ),
                                    trailing: FilledButton(
                                      onPressed: () => context.go('/inventario/${campanha.id}/conferir/${s.id}'),
                                      child: Text(s.estado == EstadoSessaoLocal.ativa ? 'Continuar' : 'Abrir'),
                                    ),
                                  ),
                              ]),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _NovaSessao(
                    campanha: campanha,
                    pesquisa: _pesquisa,
                    envio: _envio,
                    local: _local,
                    abrindo: _abrindo,
                    erro: _erro,
                    onPesquisa: (v) => setState(() => _pesquisa = v),
                    onEnvio: (v) => setState(() => _envio = v),
                    onLocal: (l) => setState(() => _local = l),
                    onAbrir: () => _abrir(campanha),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NovaSessao extends ConsumerWidget {
  const _NovaSessao({
    required this.campanha,
    required this.pesquisa,
    required this.envio,
    required this.local,
    required this.abrindo,
    required this.erro,
    required this.onPesquisa,
    required this.onEnvio,
    required this.onLocal,
    required this.onAbrir,
  });
  final Inventario campanha;
  final String pesquisa;
  final String envio;
  final Localizacao? local;
  final bool abrindo;
  final String? erro;
  final ValueChanged<String> onPesquisa;
  final ValueChanged<String> onEnvio;
  final ValueChanged<Localizacao?> onLocal;
  final VoidCallback onAbrir;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ativa = campanha.status == InventarioStatus.emAndamento;
    final locs = ref.watch(_localizacoesDaCampanhaProvider(campanha.setorId));
    final unidades = ref.watch(unidadesDasLocalizacoesProvider).value ?? const <String, String>{};
    return SecaoCard(
      titulo: 'Nova sessão',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!ativa)
          AvisoBox(avisoCampanhaSemNovaSessao(campanha.status), kind: AppStatusKind.warning),
        const AvisoBox(
          'Abrir uma sessão NOVA exige conexão e autorização do servidor. Depois de aberta, a conferência '
          'continua funcionando offline, e as leituras são enviadas quando houver conexão.',
        ),
        const SizedBox(height: AppSpacing.sm),
        const Text('Pesquisa'),
        RadioGroup<String>(
          groupValue: pesquisa,
          onChanged: (v) => onPesquisa(v ?? pesquisa),
          child: const Column(children: [
            RadioListTile<String>(key: Key('pesq-gerencia'), dense: true, value: 'SOMENTE_GERENCIA', title: Text('Somente a gerência da campanha'), subtitle: Text('Bens de outras gerências geram alerta')),
            RadioListTile<String>(key: Key('pesq-geral'), dense: true, value: 'GERAL', title: Text('Pesquisa geral'), subtitle: Text('Também registra ocorrências de bens externos ao escopo')),
          ]),
        ),
        const SizedBox(height: AppSpacing.sm),
        locs.when(
          loading: () => const LinearProgressIndicator(),
          error: (e, _) => AvisoBox(mensagemDeErro(e), kind: AppStatusKind.error, icone: Icons.error_outline),
          data: (lista) => DropdownButtonFormField<Localizacao>(
            key: const Key('dd-local'),
            isExpanded: true,
            initialValue: local,
            decoration: const InputDecoration(labelText: 'Localização física da conferência'),
            items: [for (final l in lista) DropdownMenuItem(value: l, child: Text(rotuloLocalizacao(l.nome, unidades[l.id]), overflow: TextOverflow.ellipsis))],
            onChanged: onLocal,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        const Text('Envio das leituras'),
        RadioGroup<String>(
          groupValue: envio,
          onChanged: (v) => onEnvio(v ?? envio),
          child: const Column(children: [
            RadioListTile<String>(key: Key('envio-auto'), dense: true, value: 'AUTOMATICO', title: Text('Automático'), subtitle: Text('Cada leitura é enviada ao confirmar (com conexão)')),
            RadioListTile<String>(key: Key('envio-reservado'), dense: true, value: 'RESERVADO', title: Text('Reservado'), subtitle: Text('Fica numa lista para revisar e enviar depois (total ou parcial)')),
          ]),
        ),
        if (erro != null) ...[
          const SizedBox(height: AppSpacing.sm),
          AvisoBox(erro!, kind: AppStatusKind.error, icone: Icons.error_outline),
        ],
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const Key('btn-abrir-sessao'),
            icon: abrindo ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow),
            label: const Text('Abrir sessão'),
            onPressed: (!ativa || abrindo) ? null : onAbrir,
          ),
        ),
      ]),
    );
  }
}
