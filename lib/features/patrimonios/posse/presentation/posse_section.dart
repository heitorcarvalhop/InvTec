import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../domain/patrimonio_detalhe.dart';
import '../domain/posse_historico_item.dart';
import 'alterar_posse_dialog.dart';
import 'posse_permissao.dart';
import 'posse_providers.dart';

const posseNaoInformadaLabel = 'Posse não informada';

/// Card "Posse do equipamento" da tela de detalhe. Somente leitura para
/// quem não pode alterar (CONSULTA); botão "Atribuir/Alterar posse" para os
/// demais. Registro OPERACIONAL — não substitui termo de responsabilidade.
class PosseSection extends ConsumerWidget {
  const PosseSection({super.key, required this.detalhe});

  final PatrimonioDetalhe detalhe;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final posse = detalhe.patrimonio.posseAtualNome;
    final pode = ref.podeAlterarPosse;
    final theme = Theme.of(context);

    return SizedBox(
      width: 540,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.person_pin_outlined,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      'Posse do equipamento',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.cardTitle(context),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Text('Posse atual', style: AppTypography.auxiliary(context)),
              const SizedBox(height: 2),
              Text(
                posse ?? posseNaoInformadaLabel,
                key: const Key('posse-atual-texto'),
                style: posse == null
                    ? AppTypography.body(
                        context,
                      )?.copyWith(color: theme.colorScheme.onSurfaceVariant)
                    : AppTypography.cardTitle(context),
              ),
              if (pode) ...[
                const SizedBox(height: AppSpacing.md),
                OutlinedButton.icon(
                  key: const Key('posse-alterar-botao'),
                  onPressed: () => _abrir(context),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(
                    posse == null ? 'Atribuir posse' : 'Alterar posse',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _abrir(BuildContext context) async {
    final mensagem = await showAlterarPosseDialog(context, detalhe: detalhe);
    if (mensagem != null && context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(mensagem)));
    }
  }
}

/// Seção expansível "Histórico de posse" (carrega só ao expandir).
class PosseHistoricoCard extends ConsumerWidget {
  const PosseHistoricoCard({super.key, required this.patrimonioId});

  final String patrimonioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Card(
      child: ExpansionTile(
        key: const Key('posse-historico-expansion'),
        shape: const Border(),
        collapsedShape: const Border(),
        leading: const Icon(Icons.history_outlined),
        title: Text(
          'Histórico de posse',
          style: AppTypography.cardTitle(context),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          0,
          AppSpacing.md,
          AppSpacing.md,
        ),
        children: [_Corpo(patrimonioId: patrimonioId)],
      ),
    );
  }
}

class _Corpo extends ConsumerWidget {
  const _Corpo({required this.patrimonioId});

  final String patrimonioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(posseHistoricoProvider(patrimonioId));
    return async.when(
      data: (itens) {
        if (itens.isEmpty) {
          return const EmptyState(
            icon: Icons.history_outlined,
            message: 'Nenhuma alteração de posse registrada.',
          );
        }
        return Column(
          children: [for (final item in itens) PosseHistoricoLinha(item: item)],
        );
      },
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (_, _) => EmptyState(
        icon: Icons.error_outline,
        message: 'Não foi possível carregar o histórico de posse.',
        actionLabel: 'Tentar novamente',
        onAction: () => ref.invalidate(posseHistoricoProvider(patrimonioId)),
      ),
    );
  }
}

/// `dd/MM/aaaa — HH:mm` no horário LOCAL do usuário (o banco guarda
/// `timestamptz`).
String formatarDataHoraLocal(DateTime instante) {
  final l = instante.toLocal();
  String p(int n) => n.toString().padLeft(2, '0');
  return '${p(l.day)}/${p(l.month)}/${l.year} — ${p(l.hour)}:${p(l.minute)}';
}

class PosseHistoricoLinha extends StatelessWidget {
  const PosseHistoricoLinha({super.key, required this.item});

  final PosseHistoricoItem item;

  @override
  Widget build(BuildContext context) {
    final anterior = item.posseAnterior ?? posseNaoInformadaLabel;
    final nova = item.posseNova ?? posseNaoInformadaLabel;
    // Nunca inventa autor: sem nome legível (RLS de `profiles`) → "não disponível".
    final autor = item.realizadoPorNome ?? 'não disponível';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${formatarDataHoraLocal(item.realizadoEm)}  •  ${item.tipo.label}',
              style: AppTypography.auxiliary(context),
            ),
            const SizedBox(height: 2),
            Text('$anterior → $nova', style: AppTypography.body(context)),
            const SizedBox(height: 2),
            Text(
              'Alterado por: $autor',
              style: AppTypography.auxiliary(context),
            ),
          ],
        ),
      ),
    );
  }
}
