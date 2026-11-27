import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../patrimonios/ajuste_direto/domain/ajuste_direto_patrimonio.dart';
import '../../domain/evento_historico_patrimonio.dart';
import '../../domain/movimentacao.dart';
import '../../domain/movimentacao_historico_item.dart';

/// Timeline UNIFICADA de histórico de um patrimônio: movimentações normais
/// (ciclo completo de movimentação/aceite/SEI) mescladas com ajustes
/// diretos administrativos (correção de setor/localização SEM esse ciclo —
/// ver [AjusteDiretoPatrimonio]). Somente leitura, como o histórico de
/// movimentações: nenhuma ação de editar/excluir uma entrada.
class PatrimonioHistoricoUnificadoTimeline extends StatelessWidget {
  const PatrimonioHistoricoUnificadoTimeline({super.key, required this.eventos});

  final List<EventoHistoricoPatrimonio> eventos;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < eventos.length; i++)
          _EventoEntry(evento: eventos[i], isLast: i == eventos.length - 1),
      ],
    );
  }
}

class _EventoEntry extends StatelessWidget {
  const _EventoEntry({required this.evento, required this.isLast});

  final EventoHistoricoPatrimonio evento;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ehAjusteDireto = evento is EventoHistoricoAjusteDireto;
    final corPonto = ehAjusteDireto
        ? theme.statusColors.warningForeground
        : theme.colorScheme.primary;

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 10,
                height: 10,
                margin: const EdgeInsets.only(top: 4),
                decoration: BoxDecoration(color: corPonto, shape: BoxShape.circle),
              ),
              if (!isLast)
                Expanded(
                  child: Container(width: 2, color: theme.colorScheme.outlineVariant),
                ),
            ],
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.lg),
              child: switch (evento) {
                EventoHistoricoMovimentacao(item: final item) => _MovimentacaoConteudo(item: item),
                EventoHistoricoAjusteDireto(ajuste: final ajuste) => _AjusteDiretoConteudo(ajuste: ajuste),
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MovimentacaoConteudo extends StatelessWidget {
  const _MovimentacaoConteudo({required this.item});

  final MovimentacaoHistoricoItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final origem = item.setorOrigemExibidoCompacto ?? '—';
    final destino = item.setorDestinoExibidoCompacto ?? '—';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.tipo.label.toUpperCase(),
          style: AppTypography.label(context)?.copyWith(color: theme.colorScheme.primary),
        ),
        const SizedBox(height: 2),
        Text('$origem → $destino', style: AppTypography.body(context)),
        if (item.localizacaoDestinoRotulo != null)
          Text(
            'Localização: ${item.localizacaoDestinoRotulo}',
            style: AppTypography.auxiliary(context),
          ),
        if (item.responsavelDestino != null)
          Text('Responsável: ${item.responsavelDestino}', style: AppTypography.auxiliary(context)),
        const SizedBox(height: 2),
        Text(_formatarDataHora(item.dataMovimentacao), style: AppTypography.caption(context)),
        if (item.motivo != null && item.motivo!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(item.motivo!, style: AppTypography.auxiliary(context)),
          ),
      ],
    );
  }
}

class _AjusteDiretoConteudo extends StatelessWidget {
  const _AjusteDiretoConteudo({required this.ajuste});

  final AjusteDiretoPatrimonio ajuste;

  @override
  Widget build(BuildContext context) {
    final localizacaoAnterior = ajuste.localizacaoAnteriorRotulo ?? 'sem localização';
    final localizacaoNova = ajuste.localizacaoNovoRotulo ?? 'sem localização';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StatusChip(
          label: 'AJUSTE DIRETO ADMINISTRATIVO',
          kind: AppStatusKind.warning,
          icon: Icons.admin_panel_settings_outlined,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Setor: ${ajuste.setorAnteriorNome} → ${ajuste.setorNovoNome}',
          style: AppTypography.body(context),
        ),
        Text(
          'Localização: $localizacaoAnterior → $localizacaoNova',
          style: AppTypography.auxiliary(context),
        ),
        // `realizadoPor` hoje é só o uuid do administrador — a UI nunca
        // inventa um nome que não foi resolvido pelo repositório.
        Text('Responsável: Administrador', style: AppTypography.auxiliary(context)),
        const SizedBox(height: 2),
        Text(_formatarDataHora(ajuste.realizadoEm), style: AppTypography.caption(context)),
        if (ajuste.observacao != null && ajuste.observacao!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(ajuste.observacao!, style: AppTypography.auxiliary(context)),
          ),
      ],
    );
  }
}

String _formatarDataHora(DateTime data) {
  final local = data.toLocal();
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${pad(local.day)}/${pad(local.month)}/${local.year} às ${pad(local.hour)}:${pad(local.minute)}';
}
