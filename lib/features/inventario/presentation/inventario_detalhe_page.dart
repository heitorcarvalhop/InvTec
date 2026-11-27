import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/responsive/breakpoints.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/page_header.dart';
import '../../auth/presentation/current_permissions_controller.dart';
import 'finalizacao/documentos_tab.dart';
import 'inventario_permissoes.dart';
import 'inventario_providers.dart';
import 'widgets/acompanhamento_tab.dart';
import 'widgets/administracao_tabs.dart';
import 'widgets/historico_documentos_tabs.dart';
import 'widgets/inventario_comuns.dart';
import 'widgets/listagens_tabs.dart';
import 'widgets/resumo_tab.dart';

/// Porta de entrada das telas do inventário: aguarda as permissões, recusa
/// com mensagem clara sem `inventario.view` (fail closed) e oferece retry.
class InventarioPermissaoGate extends ConsumerWidget {
  const InventarioPermissaoGate({super.key, required this.builder});
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(currentPermissionsControllerProvider);
    if (perms.isLoading && !perms.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    if (perms.hasError && !perms.hasValue) {
      return EmptyState(
        icon: Icons.error_outline,
        message: 'Não foi possível verificar suas permissões.',
        actionLabel: 'Tentar novamente',
        onAction: () => ref.invalidate(currentPermissionsControllerProvider),
      );
    }
    if (!ref.podeVerInventario) {
      return const EmptyState(
        icon: Icons.lock_outline,
        message: 'Você não possui permissão para visualizar o módulo de Inventário.',
      );
    }
    return builder(context);
  }
}

class InventarioDetalhePage extends ConsumerWidget {
  const InventarioDetalhePage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return InventarioPermissaoGate(builder: (context) => _Corpo(id: id));
  }
}

class _Corpo extends ConsumerWidget {
  const _Corpo({required this.id});
  final String id;

  static const _abas = [
    'Resumo', 'Acompanhamento', 'Divergências', 'Pendentes', 'Leituras',
    'Equipe', 'Escopo', 'Bloqueios', 'Histórico', 'Documentos',
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inv = ref.watch(inventarioProvider(id));
    final tick = ref.watch(inventarioTickProvider(id));
    final mobile = context.screenSize == ScreenSize.mobile;
    // Mantém vivos, enquanto esta campanha está aberta, os filtros aplicados
    // das abas (o TabBarView desmonta a aba ao trocar) e as opções de
    // localização do filtro de Pendentes. Sair da página libera tudo.
    ref.listen(filtroPendentesProvider(id), (_, _) {});
    ref.listen(filtroLeiturasProvider(id), (_, _) {});
    ref.listen(filtroDivergenciasProvider(id), (_, _) {});
    ref.listen(progressoLocalizacaoProvider(id), (_, _) {});

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSpacing.contentMaxWidth),
        child: Padding(
          padding: EdgeInsets.all(mobile ? AppSpacing.md : AppSpacing.lg),
          child: inv.when(
            skipLoadingOnReload: true,
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => EmptyState(
              icon: Icons.error_outline,
              message: mensagemDeErro(e),
              actionLabel: 'Tentar novamente',
              onAction: () => recarregarInventario(ref, id),
            ),
            data: (campanha) => DefaultTabController(
              length: _abas.length,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InvTecPageHeader(
                    title: campanha.nome,
                    subtitle: '${campanha.identificacao} · exercício ${campanha.exercicio}',
                    compact: mobile,
                    onBack: () => context.canPop() ? context.pop() : context.go('/inventario'),
                    actions: [
                      InventarioStatusChip(campanha.status),
                      _IndicadorAoVivo(ativo: inventarioAoVivo(tick)),
                      OutlinedButton.icon(
                        key: const Key('btn-atualizar'),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Atualizar'),
                        onPressed: () => recarregarInventario(ref, id),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [for (final a in _abas) Tab(text: a)]),
                  Expanded(
                    child: TabBarView(
                      children: [
                        ResumoTab(inventario: campanha),
                        AcompanhamentoTab(inventarioId: id),
                        DivergenciasTab(key: ValueKey('div-$id'), inventario: campanha),
                        PendentesTab(key: ValueKey('pend-$id'), inventarioId: id),
                        LeiturasTab(key: ValueKey('leit-$id'), inventarioId: id),
                        EquipeTab(inventario: campanha),
                        EscopoTab(inventario: campanha),
                        BloqueiosTab(inventario: campanha),
                        HistoricoTab(inventarioId: id),
                        DocumentosTab(inventario: campanha),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _IndicadorAoVivo extends StatelessWidget {
  const _IndicadorAoVivo({required this.ativo});
  final bool ativo;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: ativo
        ? 'A tela se atualiza sozinha quando o servidor avisa de mudanças; use "Atualizar" se suspeitar de falta de conexão.'
        : 'Atualização automática indisponível — use "Atualizar".',
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(ativo ? Icons.wifi_tethering : Icons.wifi_off, size: 18, color: ativo ? Colors.green : Colors.orange),
      const SizedBox(width: 4),
      Text(ativo ? 'Atualização automática' : 'Somente manual', key: const Key('ao-vivo')),
    ]),
  );
}
