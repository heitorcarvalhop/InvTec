import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/responsive/breakpoints.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/page_header.dart';
import '../../auth/presentation/current_permissions_controller.dart';
import '../domain/inventario.dart';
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

  List<Widget> _paginas(Inventario campanha) => [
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
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inv = ref.watch(inventarioProvider(id));
    final tick = ref.watch(inventarioTickProvider(id));
    final mobile = context.screenSize == ScreenSize.mobile;
    // O cabeçalho colapsável usa NestedScrollView, que coordena a rolagem com as listas das
    // abas via PrimaryScrollController. Isso só acontece por padrão nas plataformas de celular;
    // numa janela estreita do Windows mantemos a composição empilhada (sem rolagem aninhada).
    final colapsavel =
        mobile && PrimaryScrollController.shouldInherit(context, Axis.vertical);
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
          padding: mobile
              ? const EdgeInsets.symmetric(horizontal: AppSpacing.smd)
              : const EdgeInsets.all(AppSpacing.lg),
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
              child: colapsavel
                  ? NestedScrollView(
                      key: const Key('campanha-rolagem'),
                      headerSliverBuilder: (context, _) => [
                        // Expandido só no começo da página: rola junto com o conteúdo e libera a tela.
                        SliverToBoxAdapter(
                          child: _CabecalhoCampanha(campanha: campanha, aoVivo: inventarioAoVivo(tick)),
                        ),
                        // Abas SEMPRE acessíveis: faixa fixa de 48 dp com o botão de atualizar.
                        SliverPersistentHeader(
                          pinned: true,
                          delegate: _BarraAbasDelegate(
                            abas: _abas,
                            fundo: Theme.of(context).scaffoldBackgroundColor,
                            onAtualizar: () => recarregarInventario(ref, id),
                          ),
                        ),
                      ],
                      body: TabBarView(children: _paginas(campanha)),
                    )
                  : Column(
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
                        Expanded(child: TabBarView(children: _paginas(campanha))),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Título expandido da campanha (celular): nome completo, identificação, situação e
/// indicador de atualização automática. Rola junto com o conteúdo.
class _CabecalhoCampanha extends StatelessWidget {
  const _CabecalhoCampanha({required this.campanha, required this.aoVivo});
  final Inventario campanha;
  final bool aoVivo;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm, bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(campanha.nome, style: AppTypography.pageTitle(context)),
          const SizedBox(height: AppSpacing.xs),
          Text('${campanha.identificacao} · exercício ${campanha.exercicio}', style: AppTypography.pageSubtitle(context)),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.smd,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [InventarioStatusChip(campanha.status), _IndicadorAoVivo(ativo: aoVivo)],
          ),
        ],
      ),
    );
  }
}

/// Faixa fixa (pinned) com as abas e o botão de atualizar; altura constante, então nunca
/// há sobreposição entre cabeçalho, abas e conteúdo.
class _BarraAbasDelegate extends SliverPersistentHeaderDelegate {
  _BarraAbasDelegate({required this.abas, required this.fundo, required this.onAtualizar});
  final List<String> abas;
  final Color fundo;
  final VoidCallback onAtualizar;

  static const double _altura = 48;

  @override
  double get minExtent => _altura;

  @override
  double get maxExtent => _altura;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final tema = Theme.of(context);
    return Material(
      color: fundo,
      elevation: overlapsContent ? 1 : 0,
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: tema.colorScheme.outlineVariant))),
        child: Row(
          children: [
            Expanded(
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                dividerHeight: 0,
                labelPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                labelStyle: tema.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                unselectedLabelStyle: tema.textTheme.titleSmall,
                unselectedLabelColor: tema.colorScheme.onSurfaceVariant,
                indicatorWeight: 3,
                tabs: [for (final a in abas) Tab(text: a, height: _altura - 3)],
              ),
            ),
            IconButton(
              key: const Key('btn-atualizar'),
              tooltip: 'Atualizar',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.refresh),
              onPressed: onAtualizar,
            ),
          ],
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _BarraAbasDelegate old) => old.fundo != fundo || old.abas != abas || old.onAtualizar != onAtualizar;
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
      // Flexible: com fonte ampliada em tela estreita o texto quebra em 2 linhas em vez de estourar a linha.
      Flexible(child: Text(ativo ? 'Atualização automática' : 'Somente manual', key: const Key('ao-vivo'))),
    ]),
  );
}
