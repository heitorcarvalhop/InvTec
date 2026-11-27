import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/routing/back_navigation.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/page_header.dart';
import '../../auth/domain/profile.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../auth/presentation/current_permissions_controller.dart';
import '../../movimentacoes/presentation/movimentacao_historico_providers.dart';
import '../../movimentacoes/presentation/widgets/patrimonio_historico_unificado_timeline.dart';
import '../domain/patrimonio_detalhe.dart';
import '../posse/presentation/posse_section.dart';
import 'patrimonio_detalhe_providers.dart';
import 'widgets/patrimonio_edit_dialog.dart';
import 'widgets/patrimonio_status_chip.dart';
import 'widgets/patrimonio_tombamento_historico_timeline.dart';

class PatrimonioDetailPage extends ConsumerWidget {
  const PatrimonioDetailPage({super.key, required this.id});

  final String id;

  Future<void> _editar(
    BuildContext context,
    WidgetRef ref,
    PatrimonioDetalhe detalhe,
  ) async {
    final sucesso = await showPatrimonioEditDialog(context, detalhe: detalhe);
    if (sucesso == true && context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Patrimônio atualizado com sucesso.')),
        );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detalheAsync = ref.watch(patrimonioDetalheProvider(id));

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSpacing.contentMaxWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InvTecPageHeader(
              title: 'Detalhes do patrimônio',
              onBack: () => backOrGo(context, '/patrimonios'),
            ),
            const SizedBox(height: AppSpacing.lg),
            detalheAsync.when(
              data: (detalhe) {
                if (detalhe == null) {
                  return const Card(
                    child: EmptyState(
                      icon: Icons.search_off,
                      message: 'Patrimônio não encontrado.',
                    ),
                  );
                }
                return _Detalhe(
                  detalhe: detalhe,
                  onEditar: () => _editar(context, ref, detalhe),
                );
              },
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (error, stackTrace) => Center(
                child: EmptyState(
                  icon: Icons.error_outline,
                  message:
                      'Não foi possível carregar o patrimônio. Tente novamente.',
                  actionLabel: 'Tentar novamente',
                  onAction: () => ref.invalidate(patrimonioDetalheProvider(id)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Detalhe extends ConsumerWidget {
  const _Detalhe({required this.detalhe, required this.onEditar});

  final PatrimonioDetalhe detalhe;
  final VoidCallback onEditar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final patrimonio = detalhe.patrimonio;
    // Migrado de perfil-direto para permissão efetiva (seção 19 do pedido
    // de Etapa 5) — só gate do botão "Editar" nesta tela.
    final canManage = ref.hasPermission('patrimonio.edit');
    // ADMIN-only — "Ajuste direto de patrimônio" (gerência/localização,
    // efeito imediato, sem fluxo de movimentação/SEI). Dupla trava: perfil
    // ADMIN E a permissão granular `patrimonio.ajuste_direto` — um
    // GESTOR/CONSULTA com a permissão concedida por override individual
    // continua sem ver este botão. Primeira camada de UX só: a autorização
    // real é sempre revalidada no servidor pela RPC.
    final perfil = ref.watch(authControllerProvider).value?.profile?.perfil;
    final canAjustarDireto =
        perfil == ProfilePerfil.admin &&
        ref.hasPermission('patrimonio.ajuste_direto');

    final cabecalho = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          patrimonio.numeroPatrimonio == null
              ? 'Sem número patrimonial'
              : 'Patrimônio ${patrimonio.numeroPatrimonio}',
          style: AppTypography.pageTitle(context),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(detalhe.tipoNome, style: AppTypography.pageSubtitle(context)),
        const SizedBox(height: AppSpacing.sm),
        PatrimonioStatusChip(status: patrimonio.status),
      ],
    );

    final acoes = <Widget>[
      if (canManage)
        FilledButton.icon(
          onPressed: onEditar,
          icon: const Icon(Icons.edit_outlined),
          label: const Text('Editar'),
        ),
      if (canAjustarDireto)
        OutlinedButton.icon(
          key: const Key('patrimonio-detalhe-ajustar-direto'),
          onPressed: () =>
              context.push('/patrimonios/ajuste-direto', extra: detalhe),
          icon: const Icon(Icons.swap_horiz),
          label: const Text('Ajustar gerência/localização'),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (acoes.isEmpty)
          cabecalho
        else
          // Mesmo padrão do `InvTecPageHeader`: título e ações lado a lado
          // quando cabem, empilhados (botões abaixo) em telas estreitas —
          // nenhum botão desta tela fica solto longe do que ele altera.
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: AppSpacing.md,
              children: [
                cabecalho,
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: acoes,
                ),
              ],
            ),
          ),
        const SizedBox(height: AppSpacing.lg),
        Wrap(
          spacing: AppSpacing.lg,
          runSpacing: AppSpacing.lg,
          children: [
            _Section(
              title: 'Identificação',
              icon: Icons.badge_outlined,
              fields: [
                _DetailField(
                  label: 'Número patrimonial',
                  value: patrimonio.numeroPatrimonio ?? '—',
                ),
                _DetailField(label: 'Marca', value: patrimonio.marca ?? '—'),
                _DetailField(label: 'Modelo', value: patrimonio.modelo ?? '—'),
                _DetailField(
                  label: 'Número de série',
                  value: patrimonio.numeroSerie ?? '—',
                ),
              ],
            ),
            _Section(
              title: 'Localização',
              icon: Icons.place_outlined,
              fields: [
                _DetailField(
                  label: 'Gerência',
                  // Sigla cadastrada, nome completo por tooltip (fallback
                  // para o nome quando não há sigla).
                  value: detalhe.setorExibidoCompacto,
                  valueTooltip:
                      detalhe.setorExibidoCompacto == detalhe.setorNome
                      ? null
                      : detalhe.setorNome,
                ),
                _DetailField(
                  label: 'Localização atual',
                  value: detalhe.localizacaoNome ?? 'Sem localização',
                ),
              ],
            ),
            _Section(
              title: 'Responsabilidade',
              icon: Icons.person_outline,
              fields: [
                _DetailField(
                  label: 'Responsável atual',
                  value: patrimonio.responsavelAtual ?? '—',
                ),
                if (detalhe.criadoPorNome != null)
                  _DetailField(
                    label: 'Criado por',
                    value: detalhe.criadoPorNome!,
                  ),
              ],
            ),
            // Posse OPERACIONAL (quem está com o equipamento) — independente
            // de "Responsabilidade" (institucional, via movimentação).
            PosseSection(detalhe: detalhe),
            _Section(
              title: 'Informações patrimoniais',
              icon: Icons.event_outlined,
              fields: [
                _DetailField(
                  label: 'Data de aquisição',
                  value: patrimonio.dataAquisicao == null
                      ? '—'
                      : _formatarData(patrimonio.dataAquisicao!),
                ),
                _DetailField(
                  label: 'Data de cadastro',
                  value: _formatarData(patrimonio.dataCadastro),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        // Observações ocupa a largura toda do conteúdo (nunca disputa
        // coluna com os cards menores acima) — cresce bem tanto com texto
        // curto quanto com descrições longas.
        _Section(
          title: 'Observações',
          icon: Icons.notes_outlined,
          fullWidth: true,
          fields: [
            _DetailField(
              label: 'Descrição',
              value: patrimonio.descricao ?? '—',
              wide: true,
            ),
            _DetailField(
              label: 'Observação',
              value: patrimonio.observacao ?? '—',
              wide: true,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'Histórico de movimentações',
          style: AppTypography.cardTitle(context),
        ),
        const SizedBox(height: AppSpacing.sm),
        _HistoricoCard(patrimonioId: patrimonio.id),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'Histórico de tombamentos',
          style: AppTypography.cardTitle(context),
        ),
        const SizedBox(height: AppSpacing.sm),
        _HistoricoTombamentoCard(patrimonioId: patrimonio.id),
        const SizedBox(height: AppSpacing.lg),
        PosseHistoricoCard(patrimonioId: patrimonio.id),
      ],
    );
  }
}

class _HistoricoTombamentoCard extends ConsumerWidget {
  const _HistoricoTombamentoCard({required this.patrimonioId});

  final String patrimonioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historicoAsync = ref.watch(
      patrimonioHistoricoTombamentosProvider(patrimonioId),
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: historicoAsync.when(
          data: (itens) {
            if (itens.isEmpty) {
              return const EmptyState(
                icon: Icons.history_edu_outlined,
                message:
                    'Nenhum tombamento anterior registrado para este patrimônio.',
              );
            }
            return PatrimonioTombamentoHistoricoTimeline(itens: itens);
          },
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (error, stackTrace) => EmptyState(
            icon: Icons.error_outline,
            message:
                'Não foi possível carregar o histórico de tombamentos. Tente novamente.',
            actionLabel: 'Tentar novamente',
            onAction: () => ref.invalidate(
              patrimonioHistoricoTombamentosProvider(patrimonioId),
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoricoCard extends ConsumerWidget {
  const _HistoricoCard({required this.patrimonioId});

  final String patrimonioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historicoAsync = ref.watch(
      patrimonioHistoricoUnificadoProvider(patrimonioId),
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: historicoAsync.when(
          data: (itens) {
            if (itens.isEmpty) {
              return const EmptyState(
                icon: Icons.history_outlined,
                message:
                    'Nenhuma movimentação registrada para este patrimônio.',
              );
            }
            return PatrimonioHistoricoUnificadoTimeline(eventos: itens);
          },
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (error, stackTrace) => EmptyState(
            icon: Icons.error_outline,
            message: 'Não foi possível carregar o histórico. Tente novamente.',
            actionLabel: 'Tentar novamente',
            onAction: () => ref.invalidate(
              patrimonioHistoricoUnificadoProvider(patrimonioId),
            ),
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.icon,
    required this.fields,
    this.fullWidth = false,
  });

  final String title;
  final IconData icon;
  final List<_DetailField> fields;

  /// `true` para seções que devem ocupar toda a largura do conteúdo (ex.:
  /// Observações) em vez da largura fixa dos demais cards do grid.
  final bool fullWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: fullWidth ? double.infinity : 540,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    size: 18,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.cardTitle(context),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: AppSpacing.lg,
                runSpacing: AppSpacing.md,
                children: fields,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailField extends StatelessWidget {
  const _DetailField({
    required this.label,
    required this.value,
    this.valueTooltip,
    this.wide = false,
  });

  final String label;
  final String value;

  /// quando informado, mostra o `Tooltip` no valor (ex.:
  /// o nome completo de um setor exibido pela sigla).
  final String? valueTooltip;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final valueText = Text(value, style: AppTypography.body(context));
    return SizedBox(
      width: wide ? double.infinity : 220,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: AppTypography.auxiliary(context)),
          const SizedBox(height: 2),
          valueTooltip == null
              ? valueText
              : Tooltip(message: valueTooltip, child: valueText),
        ],
      ),
    );
  }
}

String _formatarData(DateTime data) {
  final local = data.toLocal();
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${pad(local.day)}/${pad(local.month)}/${local.year}';
}
