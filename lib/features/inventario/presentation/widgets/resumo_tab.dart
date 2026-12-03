import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/stat_card.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../auth/presentation/current_permissions_controller.dart';
import '../../data/inventario_repository_supabase.dart';
import '../../domain/inventario.dart';
import '../finalizacao/fechamento_card.dart';
import '../inventario_permissoes.dart';
import '../inventario_providers.dart';
import 'campanha_textos.dart';
import 'inventario_comuns.dart';

/// Grade responsiva de cards: 2 colunas no celular, 1 coluna quando a largura é muito
/// pequena ou o texto está bem ampliado (cards em linha, legíveis), 3 no tablet, 4 no
/// desktop. No celular as linhas têm ALTURA IGUAL (o card mais alto da linha define a
/// altura dos vizinhos): sem cards curtos ao lado de cards longos nem "buracos".
class GradeCards extends StatelessWidget {
  const GradeCards({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final escala = MediaQuery.textScalerOf(context).scale(1);
      final celular = c.maxWidth < 600;
      final cols = celular
          ? ((c.maxWidth < 300 || (escala >= 1.3 && c.maxWidth < 430)) ? 1 : 2)
          : (c.maxWidth < 1000 ? 3 : 4);
      const gap = AppSpacing.sm;
      if (celular) {
        // `Table` com células que PREENCHEM a altura: cada linha tem a altura do card mais
        // alto (e, ao contrário de IntrinsicHeight, aceita cards com LayoutBuilder).
        final linhas = <TableRow>[];
        for (var i = 0; i < children.length; i += cols) {
          linhas.add(
            TableRow(
              children: [
                for (var j = 0; j < cols; j++)
                  Padding(
                    padding: EdgeInsets.only(
                      left: j > 0 ? gap / 2 : 0,
                      right: j < cols - 1 ? gap / 2 : 0,
                      bottom: (i + cols) < children.length ? gap : 0,
                    ),
                    child: (i + j) < children.length ? children[i + j] : const SizedBox.shrink(),
                  ),
              ],
            ),
          );
        }
        return Table(defaultVerticalAlignment: TableCellVerticalAlignment.fill, children: linhas);
      }
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final ch in children) SizedBox(width: w, child: ch)],
      );
    },
  );
}

class ResumoTab extends ConsumerWidget {
  const ResumoTab({super.key, required this.inventario});
  final Inventario inventario;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = inventario.id;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        const AvisoExpansivel(
          resumo: 'Os números contam somente leituras já ENVIADAS e aceitas pelo servidor; leituras reservadas '
              'ou offline nos aparelhos não aparecem aqui. A aprovação institucional definitiva do relatório '
              'ainda NÃO está liberada (somente testes de integração).',
          detalhes: 'As fotografias são anexadas às leituras na conferência (conforme a política da campanha) e o '
              'relatório é gerado e registrado na aba "Documentos", depois da finalização.',
        ),
        const SizedBox(height: AppSpacing.md),
        AsyncCorpo(
          valor: ref.watch(indicadoresProvider(id)),
          onRetry: () => ref.invalidate(indicadoresProvider(id)),
          builder: (i) => IndicadoresView(indicadores: i),
        ),
        const SizedBox(height: AppSpacing.md),
        _InformacoesGerais(inventario: inventario),
        const SizedBox(height: AppSpacing.md),
        ConferenciaCard(inventario: inventario),
        const SizedBox(height: AppSpacing.md),
        EstadoCampanhaCard(inventario: inventario),
        const SizedBox(height: AppSpacing.md),
        FechamentoCard(inventario: inventario),
      ],
    );
  }
}

class IndicadoresView extends StatelessWidget {
  const IndicadoresView({super.key, required this.indicadores});
  final InventarioIndicadores indicadores;

  @override
  Widget build(BuildContext context) {
    final i = indicadores;
    final pct = i.percentualConferido;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SecaoCard(
          titulo: 'Progresso (escopo v${i.versaoEscopo})',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                pct == null
                    ? 'Sem bens previstos no escopo vigente.'
                    : '${pct.toStringAsFixed(2).replaceAll('.', ',')}% conferido — '
                          '${i.encontradosUnicos} de ${i.previstos} bens previstos',
                key: const Key('texto-progresso'),
              ),
              const SizedBox(height: AppSpacing.sm),
              LinearProgressIndicator(
                value: i.previstos == 0 ? 0 : i.encontradosUnicos / i.previstos,
                minHeight: 10,
              ),
              const SizedBox(height: AppSpacing.xs),
              const Text(
                'Conta somente leituras enviadas e aceitas pelo servidor; cada patrimônio '
                'é contado uma única vez. Divergências não são somadas de novo.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        GradeCards(
          children: [
            InvTecStatCard(label: 'Previstos', value: i.previstos, icon: Icons.fact_check_outlined),
            InvTecStatCard(label: 'Encontrados (únicos)', value: i.encontradosUnicos, icon: Icons.check_circle_outline, kind: AppStatusKind.success),
            InvTecStatCard(label: 'Sem divergência', value: i.encontradosSemDivergencia, icon: Icons.verified_outlined, kind: AppStatusKind.success),
            InvTecStatCard(label: 'Com divergência', value: i.encontradosComDivergencia, icon: Icons.warning_amber_outlined, kind: AppStatusKind.warning),
            InvTecStatCard(label: 'Pendentes de conferência', value: i.pendentesConferencia, icon: Icons.hourglass_empty, kind: AppStatusKind.neutral),
            InvTecStatCard(label: 'Divergências pendentes', value: i.divergenciasPendentesRevisao, icon: Icons.rule, kind: AppStatusKind.warning),
            InvTecStatCard(label: 'Em análise (encaminhadas)', value: i.divergenciasEmAnalise, icon: Icons.manage_search, kind: AppStatusKind.info),
            InvTecStatCard(label: 'Divergências confirmadas', value: i.divergenciasConfirmadas, icon: Icons.gavel_outlined, kind: AppStatusKind.error),
            InvTecStatCard(label: 'Outra gerência', value: i.ocorrenciasOutraGerencia, icon: Icons.swap_horiz, kind: AppStatusKind.info),
            InvTecStatCard(label: 'Fora do escopo', value: i.ocorrenciasForaDoEscopo, icon: Icons.block_outlined, kind: AppStatusKind.info),
            InvTecStatCard(label: 'Não identificados', value: i.naoIdentificados, icon: Icons.help_outline, kind: AppStatusKind.info),
            InvTecStatCard(label: 'Evidências posteriores', value: i.evidenciasPosteriores, icon: Icons.history_toggle_off, kind: AppStatusKind.neutral),
            InvTecStatCard(label: 'Leituras válidas', value: i.leiturasValidas, icon: Icons.qr_code_scanner, kind: AppStatusKind.neutral),
            InvTecStatCard(label: 'Leituras anuladas', value: i.leiturasAnuladas, icon: Icons.undo, kind: AppStatusKind.neutral),
            InvTecStatCard(label: 'Sessões abertas', value: i.sessoesAbertas, icon: Icons.play_circle_outline, kind: AppStatusKind.info),
            InvTecStatCard(label: 'Sessões encerradas', value: i.sessoesEncerradas, icon: Icons.stop_circle_outlined, kind: AppStatusKind.neutral),
          ],
        ),
      ],
    );
  }
}

class _InformacoesGerais extends ConsumerWidget {
  const _InformacoesGerais({required this.inventario});
  final Inventario inventario;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i = inventario;
    return SecaoCard(
      titulo: 'Informações gerais',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Dado('Identificação', '${i.identificacao} (exercício ${i.exercicio})'),
          Dado('Período', '${formatarData(i.periodoInicio)} a ${formatarData(i.periodoFim)}'),
          Dado('Data de referência', formatarData(i.dataReferencia)),
          Dado('Critérios de inclusão', i.criteriosStatus.map((s) => statusPatrimonioRotulos[s] ?? s).join(', ')),
          Dado('Versão do escopo', 'v${i.versaoEscopoAtual}'),
          Dado('Fotografias', politicasFotos[i.politicaFotos] ?? i.politicaFotos),
          Dado('Conservação', politicasConservacao[i.politicaConservacao] ?? i.politicaConservacao),
          Dado('Aprovação', politicasAprovacao[i.politicaAprovacao] ?? i.politicaAprovacao),
          if (i.descricao != null && i.descricao!.isNotEmpty) Dado('Descrição', i.descricao!),
        ],
      ),
    );
  }
}

/// Suspender / retomar / cancelar. A interface só reflete as permissões; o
/// banco decide.
class EstadoCampanhaCard extends ConsumerWidget {
  const EstadoCampanhaCard({super.key, required this.inventario});
  final Inventario inventario;

  Future<void> _alterar(
    BuildContext context,
    WidgetRef ref, {
    required String acao,
    required String titulo,
    required String consequencias,
    required String sucesso,
    bool destrutivo = false,
  }) async {
    final just = await pedirJustificativa(
      context,
      titulo: titulo,
      consequencias: consequencias,
      destrutivo: destrutivo,
      confirmar: titulo.split(' ').first,
    );
    if (just == null || !context.mounted) return;
    final ok = await executarOperacao(
      context,
      () => ref.read(inventarioRepositoryProvider).alterarStatus(
        inventarioId: inventario.id,
        acao: acao,
        justificativa: just,
      ),
      sucesso: sucesso,
    );
    if (ok) recarregarInventario(ref, inventario.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = inventario.status;
    final gerir = ref.podeGerirInventario;
    final admin = ref.podeAdministrarInventario;
    final botoes = <Widget>[
      if (gerir && s == InventarioStatus.emAndamento)
        OutlinedButton.icon(
          key: const Key('btn-suspender'),
          icon: const Icon(Icons.pause_circle_outline),
          label: const Text('Suspender campanha'),
          onPressed: () => _alterar(
            context, ref,
            acao: 'SUSPENDER',
            titulo: 'Suspender campanha',
            consequencias: consequenciasSuspensao,
            sucesso: 'Campanha suspensa.',
          ),
        ),
      if (gerir && s == InventarioStatus.suspenso)
        FilledButton.icon(
          key: const Key('btn-retomar'),
          icon: const Icon(Icons.play_circle_outline),
          label: const Text('Retomar campanha'),
          onPressed: () => _alterar(
            context, ref,
            acao: 'RETOMAR',
            titulo: 'Retomar campanha',
            consequencias: consequenciasRetomada,
            sucesso: 'Campanha retomada.',
          ),
        ),
      if (admin &&
          (s == InventarioStatus.emAndamento ||
              s == InventarioStatus.suspenso ||
              s == InventarioStatus.emConsolidacao ||
              s == InventarioStatus.devolvido))
        OutlinedButton.icon(
          key: const Key('btn-cancelar'),
          icon: Icon(Icons.cancel_outlined, color: Theme.of(context).colorScheme.error),
          label: Text('Cancelar campanha', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          onPressed: () => _alterar(
            context, ref,
            acao: 'CANCELAR',
            titulo: 'Cancelar campanha',
            consequencias:
                'IRREVERSÍVEL: uma campanha cancelada nunca volta a ser ativa. Todos os bloqueios '
                'de movimentação desta campanha são liberados (os de outras campanhas permanecem). '
                'O histórico e as leituras são preservados; leituras tardias viram evidência posterior.',
            sucesso: 'Campanha cancelada.',
            destrutivo: true,
          ),
        ),
    ];
    return SecaoCard(
      titulo: 'Estado da campanha',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [InventarioStatusChip(s)]),
          const SizedBox(height: AppSpacing.sm),
          if (botoes.isEmpty)
            Text(
              gerir
                  ? 'Nenhuma transição de estado disponível neste momento.'
                  : 'Somente ADMIN/GESTOR autorizados alteram o estado da campanha.',
            )
          else
            Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: botoes),
        ],
      ),
    );
  }
}

/// Ponto de entrada da conferência (scanner/digitação, sessões e listas).
class ConferenciaCard extends ConsumerWidget {
  const ConferenciaCard({super.key, required this.inventario});
  final Inventario inventario;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pode = ref.hasPermission('inventario.conferir');
    final status = inventario.status;
    final suspensa = status == InventarioStatus.suspenso;
    return SecaoCard(
      titulo: 'Conferência patrimonial',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(!pode
              ? 'Você não possui permissão para realizar conferências nesta campanha.'
              : textoCartaoConferencia(status)),
          if (pode) ...[
            const SizedBox(height: AppSpacing.sm),
            FilledButton.icon(
              key: const Key('btn-conferir'),
              icon: Icon(suspensa ? Icons.folder_open_outlined : Icons.qr_code_scanner),
              label: Text(rotuloBotaoConferencia(status)),
              onPressed: () => context.push('/inventario/${inventario.id}/conferir'),
            ),
          ],
        ],
      ),
    );
  }
}
