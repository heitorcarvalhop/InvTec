import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/empty_state.dart';
import '../inventario_providers.dart';
import 'inventario_comuns.dart';

const _rotulosEvento = {
  'INVENTARIO_ABERTO': 'Campanha aberta',
  'ESCOPO_REVISADO': 'Critérios de inclusão revisados',
  'EQUIPE_ADICIONADA': 'Integrante adicionado',
  'EQUIPE_REMOVIDA': 'Integrante removido',
  'BLOQUEIO_ATIVADO': 'Bloqueio ativado',
  'BLOQUEIO_SUSPENSO': 'Bloqueio suspenso',
  'EXCECAO_BLOQUEIO_REGISTRADA': 'Exceção ao bloqueio registrada',
  'STATUS_SUSPENSO': 'Campanha suspensa',
  'STATUS_EM_ANDAMENTO': 'Campanha retomada',
  'STATUS_CANCELADO': 'Campanha cancelada',
  'SESSAO_ABERTA': 'Sessão de conferência aberta',
  'SESSAO_ENCERRADA': 'Sessão de conferência encerrada',
  'DIVERGENCIA_REVISADA': 'Divergência revisada',
  'LEITURA_ANULADA': 'Leitura anulada',
  'CONSOLIDACAO_INICIADA': 'Consolidação iniciada',
  'CONSOLIDACAO_REVERTIDA': 'Consolidação revertida',
  'INVENTARIO_FINALIZADO': 'Campanha finalizada',
  'PENDENCIA_SESSAO_DECLARADA': 'Pendência de envio declarada',
  'CORRECAO_POSTERIOR_REGISTRADA': 'Correção posterior registrada',
  'DOCUMENTO_REGISTRADO': 'Documento registrado',
  'DOCUMENTO_INTEGRIDADE_CONFIRMADA': 'Integridade do documento confirmada',
  'DOCUMENTO_INTEGRIDADE_DIVERGENTE': 'Integridade do documento NÃO confirmada',
  'INVENTARIO_APROVADO': 'Relatório aprovado (interno)',
  'REVISAO_DOCUMENTAL_APROVADA': 'Revisão documental aprovada',
  'RELATORIO_DEVOLVIDO': 'Relatório devolvido',
  'REVISAO_SUBMETIDA': 'Revisão submetida',
};

class HistoricoTab extends ConsumerWidget {
  const HistoricoTab({super.key, required this.inventarioId});
  final String inventarioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListView(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
    children: [
      SecaoCard(
        titulo: 'Histórico de eventos',
        child: AsyncCorpo(
          valor: ref.watch(eventosProvider(inventarioId)),
          onRetry: () => ref.invalidate(eventosProvider(inventarioId)),
          builder: (eventos) => eventos.isEmpty
              ? const EmptyState(message: 'Nenhum evento registrado.')
              : Column(
                  children: [
                    for (final e in eventos)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(_rotulosEvento[e.tipo] ?? e.tipo),
                        subtitle: Text(_resumo(e.detalhes)),
                        trailing: Text(formatarDataHora(e.realizadoEm)),
                      ),
                  ],
                ),
        ),
      ),
    ],
  );

  String _resumo(Map<String, dynamic> d) {
    final partes = <String>[];
    for (final k in const ['justificativa', 'motivo', 'observacao']) {
      final v = d[k];
      if (v != null && '$v'.isNotEmpty) partes.add('$v');
    }
    return partes.join(' · ');
  }
}
