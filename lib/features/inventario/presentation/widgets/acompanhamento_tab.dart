import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/status_chip.dart';
import '../inventario_providers.dart';
import '../localizacao_rotulo.dart';
import 'inventario_comuns.dart';

String _pct(double? v) => v == null ? '—' : '${v.toStringAsFixed(2).replaceAll('.', ',')}%';

/// Evolução, progresso por localização e sessões. As duas visões históricas
/// (época × reprocessada) aparecem sempre separadas e rotuladas.
class AcompanhamentoTab extends ConsumerWidget {
  const AcompanhamentoTab({super.key, required this.inventarioId});
  final String inventarioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = inventarioId;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        SecaoCard(
          titulo: 'Progresso por localização',
          child: AsyncCorpo(
            valor: ref.watch(progressoLocalizacaoProvider(id)),
            onRetry: () => ref.invalidate(progressoLocalizacaoProvider(id)),
            builder: (lista) {
              final unidades = ref.watch(unidadesDasLocalizacoesProvider).value ?? const <String, String>{};
              return lista.isEmpty
                ? const EmptyState(message: 'Nenhum bem previsto no escopo vigente.')
                : Column(
                    children: [
                      for (final l in lista)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${rotuloLocalizacao(l.nome, unidades[l.localizacaoId])} — ${l.encontrados}/${l.previstos} encontrados · '
                                '${l.comDivergencia} com divergência · ${l.pendentes} pendentes',
                              ),
                              const SizedBox(height: 4),
                              LinearProgressIndicator(value: l.fracao, minHeight: 6),
                            ],
                          ),
                        ),
                    ],
                  );
            },
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        SecaoCard(
          titulo: 'Versões do escopo — histórico da época × reprocessado',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AvisoBox(
                'Época: o resultado conhecido no encerramento de cada versão (só anulações já '
                'registradas até ali). Reprocessado: o resultado de HOJE, aplicando anulações posteriores. '
                'São visões diferentes — não confunda.',
              ),
              const SizedBox(height: AppSpacing.sm),
              AsyncCorpo(
                valor: ref.watch(evolucaoEscopoProvider(id)),
                onRetry: () => ref.invalidate(evolucaoEscopoProvider(id)),
                builder: (v) => Column(
                  children: [
                    for (final x in v)
                      ListTile(
                        key: Key('escopo-v${x.versao}'),
                        contentPadding: EdgeInsets.zero,
                        title: Text('Versão ${x.versao}${x.vigente ? ' (vigente)' : ''} — ${x.previstos} previstos'),
                        subtitle: Text(
                          'Da época: ${x.encontradosEpoca} encontrados (${_pct(x.percentualEpoca)})\n'
                          'Reprocessado: ${x.encontradosReprocessado} encontrados (${_pct(x.percentualReprocessado)})'
                          '${x.justificativa != null ? '\nMotivo: ${x.justificativa}' : ''}',
                        ),
                        isThreeLine: true,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        SecaoCard(
          titulo: 'Evolução das conferências (por dia, horário local)',
          child: AsyncCorpo(
            valor: ref.watch(evolucaoConferenciaProvider(id)),
            onRetry: () => ref.invalidate(evolucaoConferenciaProvider(id)),
            builder: (pontos) => pontos.isEmpty
                ? const EmptyState(message: 'Ainda não há leituras recebidas pelo servidor.')
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      columns: const [
                        DataColumn(label: Text('Dia')),
                        DataColumn(label: Text('Válidas\n(época)'), numeric: true),
                        DataColumn(label: Text('Acumulado\n(época)'), numeric: true),
                        DataColumn(label: Text('Válidas\n(reproc.)'), numeric: true),
                        DataColumn(label: Text('Novos\n(reproc.)'), numeric: true),
                        DataColumn(label: Text('Acumulado\n(reproc.)'), numeric: true),
                      ],
                      rows: [
                        for (final p in pontos)
                          DataRow(cells: [
                            DataCell(Text(formatarData(p.periodo))),
                            DataCell(Text('${p.leiturasValidasEpoca}')),
                            DataCell(Text('${p.acumuladoEpoca}')),
                            DataCell(Text('${p.leiturasValidasReprocessado}')),
                            DataCell(Text('${p.novosReprocessado}')),
                            DataCell(Text('${p.acumuladoReprocessado}')),
                          ]),
                      ],
                    ),
                  ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        SecaoCard(
          titulo: 'Sessões de conferência',
          child: AsyncCorpo(
            valor: ref.watch(sessoesProvider(id)),
            onRetry: () => ref.invalidate(sessoesProvider(id)),
            builder: (sessoes) => sessoes.isEmpty
                ? const EmptyState(message: 'Nenhuma sessão registrada.')
                : Column(
                    children: [
                      for (final s in sessoes)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(s.funcionario ?? 'Funcionário não identificado'),
                          subtitle: Text(
                            'Início: ${formatarDataHora(s.iniciadaEm)}'
                            '${s.encerradaEm != null ? ' · Fim: ${formatarDataHora(s.encerradaEm)}' : ''}\n'
                            '${s.leiturasEnviadas} leituras enviadas · ${s.leiturasValidas} válidas · '
                            '${s.patrimoniosDistintos} bens distintos · ${s.ocorrencias} ocorrências\n'
                            'Envio ${s.modoEnvio == 'AUTOMATICO' ? 'automático' : 'reservado'} · '
                            'pesquisa ${s.modoPesquisa == 'GERAL' ? 'geral' : 'somente na gerência'}',
                          ),
                          isThreeLine: true,
                          trailing: StatusChip(
                            label: s.aberta ? 'Aberta' : 'Encerrada',
                            kind: s.aberta ? AppStatusKind.info : AppStatusKind.neutral,
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}
