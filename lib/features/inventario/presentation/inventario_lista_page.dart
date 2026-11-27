import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/responsive/breakpoints.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/page_header.dart';
import '../domain/inventario.dart';
import 'inventario_detalhe_page.dart';
import 'inventario_permissoes.dart';
import 'inventario_providers.dart';
import 'widgets/inventario_comuns.dart';

/// Visão geral: campanhas existentes, estados e progresso.
class InventarioListaPage extends ConsumerWidget {
  const InventarioListaPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      InventarioPermissaoGate(builder: (context) => const _Lista());
}

class _Lista extends ConsumerWidget {
  const _Lista();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mobile = context.screenSize == ScreenSize.mobile;
    final lista = ref.watch(inventariosProvider);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSpacing.contentMaxWidth),
        child: ListView(
          padding: EdgeInsets.all(mobile ? AppSpacing.md : AppSpacing.lg),
          children: [
            InvTecPageHeader(
              title: 'Inventário',
              subtitle: 'Campanhas de inventário patrimonial',
              compact: mobile,
              actions: [
                OutlinedButton.icon(
                  key: const Key('btn-atualizar-lista'),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Atualizar'),
                  onPressed: () => ref.invalidate(inventariosProvider),
                ),
                if (ref.podeGerirInventario)
                  FilledButton.icon(
                    key: const Key('btn-nova-campanha'),
                    icon: const Icon(Icons.add),
                    label: const Text('Nova campanha'),
                    onPressed: () => context.push('/inventario/novo'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            const AvisoBox(
              'A conferência da campanha (com envio reservado ou automático, diário local cifrado e fotografias) e o '
              'relatório (aba "Documentos", após a finalização) já estão disponíveis; a aprovação institucional '
              'definitiva do relatório ainda não foi liberada. O "Inventário rápido" de Patrimônios continua funcionando normalmente.',
            ),
            const SizedBox(height: AppSpacing.md),
            AsyncCorpo(
              valor: lista,
              onRetry: () => ref.invalidate(inventariosProvider),
              builder: (campanhas) => campanhas.isEmpty
                  ? EmptyState(
                      icon: Icons.fact_check_outlined,
                      message: ref.podeGerirInventario
                          ? 'Nenhuma campanha de inventário ainda. Crie a primeira.'
                          : 'Nenhuma campanha de inventário disponível.',
                    )
                  : Column(children: [for (final c in campanhas) _CampanhaCard(campanha: c)]),
            ),
          ],
        ),
      ),
    );
  }
}

class _CampanhaCard extends ConsumerWidget {
  const _CampanhaCard({required this.campanha});
  final Inventario campanha;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ind = InventarioStatus.cancelado == campanha.status
        ? null
        : ref.watch(indicadoresResumoProvider(campanha.id)).value;
    return Card(
      key: Key('campanha-${campanha.id}'),
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: InkWell(
        onTap: () => context.push('/inventario/${campanha.id}'),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(child: Text(campanha.nome, style: AppTypography.cardTitle(context))),
                InventarioStatusChip(campanha.status),
              ]),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '${campanha.identificacao} · exercício ${campanha.exercicio} · '
                '${formatarData(campanha.periodoInicio)} a ${formatarData(campanha.periodoFim)}',
                style: AppTypography.auxiliary(context),
              ),
              if (ind != null) ...[
                const SizedBox(height: AppSpacing.sm),
                LinearProgressIndicator(value: ind.previstos == 0 ? 0 : ind.encontradosUnicos / ind.previstos),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '${ind.encontradosUnicos} de ${ind.previstos} encontrados · ${ind.pendentesConferencia} pendentes · '
                  '${ind.encontradosComDivergencia} com divergência',
                  style: AppTypography.caption(context),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
