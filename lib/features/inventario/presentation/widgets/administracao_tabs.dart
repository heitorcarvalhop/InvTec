import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../data/inventario_repository_supabase.dart';
import '../../domain/inventario.dart';
import '../finalizacao/excecoes_card.dart';
import '../inventario_permissoes.dart';
import '../inventario_providers.dart';
import 'inventario_comuns.dart';

bool _equipeEditavel(String status) =>
    status != InventarioStatus.finalizado &&
    status != InventarioStatus.aprovado &&
    status != InventarioStatus.cancelado;

// =============================================================================
// Equipe
// =============================================================================
class EquipeTab extends ConsumerWidget {
  const EquipeTab({super.key, required this.inventario});
  final Inventario inventario;

  Future<void> _adicionar(BuildContext context, WidgetRef ref) async {
    final r = await showDialog<(CandidatoEquipe, String)>(
      context: context,
      builder: (_) => const AdicionarIntegranteDialog(),
    );
    if (r == null || !context.mounted) return;
    final ok = await executarOperacao(
      context,
      () => ref.read(inventarioRepositoryProvider).definirEquipe(
        inventarioId: inventario.id,
        userId: r.$1.userId,
        funcao: r.$2,
        ativo: true,
      ),
      sucesso: 'Integrante adicionado.',
    );
    if (ok) recarregarInventario(ref, inventario.id);
  }

  Future<void> _remover(BuildContext context, WidgetRef ref, EquipeMembro m) async {
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remover integrante'),
        content: Text(
          'Remover ${m.nome} da função ${funcoesEquipe[m.funcao] ?? m.funcao}? '
          'O histórico é preservado e novas leituras desse usuário serão recusadas '
          '(se for conferente). Estar na equipe nunca concede permissões administrativas.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Remover')),
        ],
      ),
    );
    if (confirmou != true || !context.mounted) return;
    final ok = await executarOperacao(
      context,
      () => ref.read(inventarioRepositoryProvider).definirEquipe(
        inventarioId: inventario.id,
        userId: m.userId,
        funcao: m.funcao,
        ativo: false,
      ),
      sucesso: 'Integrante removido.',
    );
    if (ok) recarregarInventario(ref, inventario.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pode = ref.podeGerirInventario && _equipeEditavel(inventario.status);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        SecaoCard(
          titulo: 'Equipe da campanha',
          acoes: [
            if (pode)
              FilledButton.icon(
                key: const Key('btn-add-integrante'),
                icon: const Icon(Icons.person_add_alt_1_outlined),
                label: const Text('Adicionar'),
                onPressed: () => _adicionar(context, ref),
              ),
          ],
          child: AsyncCorpo(
            valor: ref.watch(equipeProvider(inventario.id)),
            onRetry: () => ref.invalidate(equipeProvider(inventario.id)),
            builder: (equipe) => equipe.isEmpty
                ? const EmptyState(message: 'Nenhum integrante cadastrado.')
                : Column(
                    children: [
                      for (final m in equipe)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(m.nome),
                          subtitle: Text('${funcoesEquipe[m.funcao] ?? m.funcao} · perfil ${m.perfil}'),
                          trailing: m.ativo
                              ? (pode
                                    ? IconButton(
                                        tooltip: 'Remover',
                                        icon: const Icon(Icons.person_remove_outlined),
                                        onPressed: () => _remover(context, ref, m),
                                      )
                                    : const StatusChip(label: 'Ativo', kind: AppStatusKind.success))
                              : const StatusChip(label: 'Removido', kind: AppStatusKind.neutral),
                        ),
                    ],
                  ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        const AvisoBox(
          'A função de aprovador na equipe é informativa: a autorização real para aprovar vem do '
          'perfil e da permissão do usuário. Revisor e aprovador exigem perfil ADMIN ou GESTOR.',
        ),
      ],
    );
  }
}

/// Escolha de integrante + função. Reutilizado na criação (modo "local") e
/// na administração. Candidatos vêm da RPC `inventario_candidatos_equipe`.
class AdicionarIntegranteDialog extends ConsumerStatefulWidget {
  const AdicionarIntegranteDialog({super.key});
  @override
  ConsumerState<AdicionarIntegranteDialog> createState() => _AdicionarIntegranteDialogState();
}

class _AdicionarIntegranteDialogState extends ConsumerState<AdicionarIntegranteDialog> {
  CandidatoEquipe? _cand;
  String _funcao = 'CONFERENTE';

  @override
  Widget build(BuildContext context) {
    final cands = ref.watch(candidatosEquipeProvider);
    return AlertDialog(
      title: const Text('Adicionar integrante'),
      content: SizedBox(
        width: 420,
        child: cands.when(
          loading: () => const SizedBox(height: 80, child: Center(child: CircularProgressIndicator())),
          error: (e, _) => Text(mensagemDeErro(e)),
          data: (lista) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<CandidatoEquipe>(
                key: const Key('dd-candidato'),
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Usuário'),
                items: [
                  for (final c in lista)
                    DropdownMenuItem(value: c, child: Text('${c.nome} (${c.perfil})', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (c) => setState(() {
                  _cand = c;
                  if (c != null && !c.podeRevisarOuAprovar && (_funcao == 'REVISOR' || _funcao == 'APROVADOR')) {
                    _funcao = 'CONFERENTE';
                  }
                }),
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<String>(
                key: const Key('dd-funcao'),
                initialValue: _funcao,
                decoration: const InputDecoration(labelText: 'Função'),
                items: [
                  for (final f in funcoesEquipe.entries)
                    DropdownMenuItem(
                      value: f.key,
                      enabled: (f.key != 'REVISOR' && f.key != 'APROVADOR') || (_cand?.podeRevisarOuAprovar ?? true),
                      child: Text(f.value),
                    ),
                ],
                onChanged: (v) => setState(() => _funcao = v ?? _funcao),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _cand == null ? null : () => Navigator.pop(context, (_cand!, _funcao)),
          child: const Text('Adicionar'),
        ),
      ],
    );
  }
}

// =============================================================================
// Escopo (versões + revisão, somente ADMIN)
// =============================================================================
class EscopoTab extends ConsumerWidget {
  const EscopoTab({super.key, required this.inventario});
  final Inventario inventario;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = inventario.id;
    final pode = ref.podeAdministrarInventario &&
        (inventario.status == InventarioStatus.emAndamento || inventario.status == InventarioStatus.suspenso);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        SecaoCard(
          titulo: 'Critérios de inclusão vigentes (v${inventario.versaoEscopoAtual})',
          acoes: [
            if (pode)
              FilledButton.icon(
                key: const Key('btn-revisar-escopo'),
                icon: const Icon(Icons.tune),
                label: const Text('Revisar critérios'),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (_) => RevisarEscopoDialog(inventario: inventario),
                  );
                  if (ok == true) recarregarInventario(ref, id);
                },
              ),
          ],
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(inventario.criteriosStatus.map((s) => statusPatrimonioRotulos[s] ?? s).join(', ')),
            const SizedBox(height: AppSpacing.sm),
            Text(
              ref.podeAdministrarInventario
                  ? 'Cada revisão exige justificativa, mostra a prévia de impacto e cria uma nova versão do escopo; nada é apagado.'
                  : 'Somente ADMIN pode revisar os critérios de inclusão depois da abertura.',
            ),
          ]),
        ),
        const SizedBox(height: AppSpacing.md),
        SecaoCard(
          titulo: 'Histórico de versões do escopo',
          child: AsyncCorpo(
            valor: ref.watch(evolucaoEscopoProvider(id)),
            onRetry: () => ref.invalidate(evolucaoEscopoProvider(id)),
            builder: (v) => Column(
              children: [
                for (final x in v.reversed)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Versão ${x.versao}${x.vigente ? ' (vigente)' : ''} — ${formatarDataHora(x.criadoEm)}'),
                    subtitle: Text(
                      '${x.previstos} previstos · +${x.adicionados} / −${x.retirados} · '
                      '${x.criteriosStatus.map((s) => statusPatrimonioRotulos[s] ?? s).join(', ')}'
                      '${x.justificativa != null ? '\nJustificativa: ${x.justificativa}' : ''}',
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

class RevisarEscopoDialog extends ConsumerStatefulWidget {
  const RevisarEscopoDialog({super.key, required this.inventario});
  final Inventario inventario;
  @override
  ConsumerState<RevisarEscopoDialog> createState() => _RevisarEscopoDialogState();
}

class _RevisarEscopoDialogState extends ConsumerState<RevisarEscopoDialog> {
  late final Set<String> _criterios = {...widget.inventario.criteriosStatus};
  final _just = TextEditingController();
  PreviaRevisaoEscopo? _previa;
  String? _erro;
  bool _ocupado = false;

  @override
  void dispose() {
    _just.dispose();
    super.dispose();
  }

  Future<void> _calcular() async {
    setState(() { _ocupado = true; _erro = null; });
    try {
      final p = await ref.read(inventarioRepositoryProvider).previaRevisaoEscopo(
        inventarioId: widget.inventario.id,
        criterios: _criterios.toList(),
      );
      if (mounted) setState(() => _previa = p);
    } catch (e) {
      if (mounted) setState(() => _erro = mensagemDeErro(e));
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _confirmar() async {
    setState(() { _ocupado = true; _erro = null; });
    try {
      await ref.read(inventarioRepositoryProvider).revisarEscopo(
        inventarioId: widget.inventario.id,
        criterios: _criterios.toList(),
        justificativa: _just.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() { _erro = mensagemDeErro(e); _ocupado = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _previa;
    return AlertDialog(
      title: const Text('Revisar critérios de inclusão'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final e in statusPatrimonioRotulos.entries)
              CheckboxListTile(
                key: Key('crit-${e.key}'),
                dense: true,
                value: _criterios.contains(e.key),
                title: Text(e.value),
                onChanged: _ocupado ? null : (v) => setState(() { v == true ? _criterios.add(e.key) : _criterios.remove(e.key); _previa = null; }),
              ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton(
              key: const Key('btn-previa-revisao'),
              onPressed: _ocupado || _criterios.isEmpty ? null : _calcular,
              child: const Text('Calcular impacto'),
            ),
            if (p != null) ...[
              const SizedBox(height: AppSpacing.sm),
              AvisoBox(
                'Impacto: +${p.adicionados} bem(ns) entram, −${p.retirados} saem. '
                'Previstos após a revisão: ${p.previstosApos}. As conferências anteriores NÃO são apagadas; '
                'leituras de bens retirados continuam auditáveis, mas deixam de contar.',
                kind: AppStatusKind.warning,
                icone: Icons.warning_amber_outlined,
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                key: const Key('just-revisao'),
                controller: _just,
                maxLines: 3,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Justificativa (mín. 10 caracteres)'),
              ),
            ],
            if (_erro != null) ...[
              const SizedBox(height: AppSpacing.sm),
              AvisoBox(_erro!, kind: AppStatusKind.error, icone: Icons.error_outline),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _ocupado ? null : () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(
          key: const Key('btn-confirmar-revisao'),
          onPressed: (p != null && !_ocupado && _just.text.trim().length >= 10) ? _confirmar : null,
          child: const Text('Confirmar revisão'),
        ),
      ],
    );
  }
}

// =============================================================================
// Bloqueios
// =============================================================================
class BloqueiosTab extends ConsumerWidget {
  const BloqueiosTab({super.key, required this.inventario});
  final Inventario inventario;

  Future<void> _ativar(BuildContext context, WidgetRef ref, String escopo) async {
    final global = escopo == 'GLOBAL';
    final just = await pedirJustificativa(
      context,
      titulo: global ? 'Ativar bloqueio global' : 'Ativar bloqueio da gerência',
      consequencias: global
          ? 'Enquanto ativo, TODA movimentação patrimonial de TODAS as gerências será recusada pelo banco '
              '(inclusive SEI, importações e ajustes). Só é liberado ao suspender o bloqueio, finalizar ou cancelar a campanha.'
          : 'Enquanto ativo, movimentações que envolvam a gerência da campanha (entrada, saída ou alteração) '
              'serão recusadas pelo banco, inclusive em versões antigas do aplicativo.',
      minimo: 0,
      confirmar: 'Ativar',
      destrutivo: true,
    );
    if (just == null || !context.mounted) return;
    final ok = await executarOperacao(
      context,
      () => ref.read(inventarioRepositoryProvider).ativarBloqueio(
        inventarioId: inventario.id, escopo: escopo, justificativa: just.isEmpty ? null : just,
      ),
      sucesso: 'Bloqueio ativado.',
    );
    if (ok) recarregarInventario(ref, inventario.id);
  }

  Future<void> _suspender(BuildContext context, WidgetRef ref, BloqueioInventario b) async {
    final motivo = await pedirJustificativa(
      context,
      titulo: 'Suspender bloqueio',
      consequencias: 'As movimentações voltam a ser permitidas${b.global ? ' em todas as gerências' : ' para a gerência'}, '
          'mesmo com a campanha em andamento. Suspender o bloqueio é diferente de suspender a campanha.',
      rotuloCampo: 'Motivo',
      confirmar: 'Suspender',
      destrutivo: true,
    );
    if (motivo == null || !context.mounted) return;
    final ok = await executarOperacao(
      context,
      () => ref.read(inventarioRepositoryProvider).suspenderBloqueio(bloqueioId: b.id, motivo: motivo),
      sucesso: 'Bloqueio suspenso.',
    );
    if (ok) recarregarInventario(ref, inventario.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ativa = InventarioStatus.ativo(inventario.status);
    final gerir = ref.podeGerirInventario && ativa;
    final global = ref.podeBloqueioGlobalInventario && ativa;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        SecaoCard(
          titulo: 'Bloqueio de movimentações',
          acoes: [
            if (gerir)
              OutlinedButton(key: const Key('btn-bloq-gerencia'), onPressed: () => _ativar(context, ref, 'GERENCIA'), child: const Text('Bloquear gerência')),
            if (global)
              OutlinedButton(key: const Key('btn-bloq-global'), onPressed: () => _ativar(context, ref, 'GLOBAL'), child: const Text('Bloqueio global')),
          ],
          child: AsyncCorpo(
            valor: ref.watch(bloqueiosProvider(inventario.id)),
            onRetry: () => ref.invalidate(bloqueiosProvider(inventario.id)),
            builder: (lista) => lista.isEmpty
                ? const EmptyState(message: 'Nenhum bloqueio registrado para esta campanha.')
                : Column(
                    children: [
                      for (final b in lista)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(b.global ? 'Bloqueio global' : 'Bloqueio da gerência'),
                          subtitle: Text(
                            'Ativado em ${formatarDataHora(b.ativadoEm)}'
                            '${b.justificativa != null ? '\n${b.justificativa}' : ''}'
                            '${!b.ativo ? '\nLiberado em ${formatarDataHora(b.suspensoEm)}${b.motivoSuspensao != null ? ' — ${b.motivoSuspensao}' : ''}' : ''}',
                          ),
                          isThreeLine: true,
                          trailing: b.ativo
                              ? ((b.global ? global : gerir)
                                    ? TextButton(key: Key('suspender-bloq-${b.id}'), onPressed: () => _suspender(context, ref, b), child: const Text('Suspender'))
                                    : const StatusChip(label: 'Ativo', kind: AppStatusKind.error))
                              : const StatusChip(label: 'Liberado', kind: AppStatusKind.neutral),
                        ),
                    ],
                  ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        const AvisoBox(
          'O bloqueio é aplicado no banco de dados (não só nesta tela). Cancelar ou finalizar a campanha '
          'libera apenas os bloqueios dela.',
        ),
        if (ref.podeGerirInventario) ...[
          const SizedBox(height: AppSpacing.sm),
          ExcecoesBloqueioCard(inventario: inventario),
        ],
      ],
    );
  }
}
