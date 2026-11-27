import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../data/inventario_repository_supabase.dart';
import '../../domain/inventario.dart';
import '../inventario_permissoes.dart';
import '../inventario_providers.dart';
import '../widgets/inventario_comuns.dart';
import 'finalizacao_textos.dart';
import 'integridade_resultado.dart';

/// Consolidação e finalização técnica (Fase 6C.3). Cada ação chama a RPC real;
/// o banco REVALIDA permissão, estado e pendências — a tela só espelha as
/// regras. A aprovação do relatório fica na aba "Documentos".
class FechamentoCard extends ConsumerStatefulWidget {
  const FechamentoCard({super.key, required this.inventario});
  final Inventario inventario;

  @override
  ConsumerState<FechamentoCard> createState() => _FechamentoCardState();
}

class _FechamentoCardState extends ConsumerState<FechamentoCard> {
  bool _ocupado = false;

  String get _id => widget.inventario.id;

  Future<void> _rodar(Future<void> Function() acao, String sucesso) async {
    if (_ocupado) return;
    setState(() => _ocupado = true);
    try {
      final ok = await executarOperacao(context, acao, sucesso: sucesso);
      if (ok && mounted) {
        recarregarInventario(ref, _id);
        ref.invalidate(prontidaoProvider(_id));
        ref.invalidate(resultadoFinalProvider(_id));
      }
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _consolidar() async {
    final obs = await pedirJustificativa(
      context,
      titulo: 'Iniciar consolidação',
      consequencias:
          'A campanha passa a "Em consolidação": novas sessões deixam de ser abertas e a equipe deve concluir e enviar '
          'as conferências pendentes. Nada é apagado e a consolidação pode ser revertida por um ADMIN com justificativa.',
      rotuloCampo: 'Observação (opcional)',
      minimo: 0,
      confirmar: 'Iniciar',
    );
    if (obs == null || !mounted) return;
    await _rodar(
      () => ref.read(inventarioRepositoryProvider).iniciarConsolidacao(_id, observacao: obs.isEmpty ? null : obs),
      'Consolidação iniciada.',
    );
  }

  Future<void> _reverter() async {
    final j = await pedirJustificativa(
      context,
      titulo: 'Reverter consolidação',
      consequencias: 'Somente ADMIN. A campanha volta a "Em andamento" e a equipe pode conferir novamente. Fica registrado em auditoria.',
      confirmar: 'Reverter',
      destrutivo: true,
    );
    if (j == null || !mounted) return;
    await _rodar(() => ref.read(inventarioRepositoryProvider).reverterConsolidacao(_id, j), 'Consolidação revertida.');
  }

  Future<void> _finalizar({required bool excepcional}) async {
    final indicadores = ref.read(indicadoresProvider(_id)).value;
    final cobertura = indicadores == null ? null : CoberturaConferencia.dos(indicadores);
    final texto = await pedirJustificativa(
      context,
      titulo: excepcional ? 'Finalizar excepcionalmente' : 'Finalizar inventário',
      consequencias: consequenciasFinalizacao(excepcional: excepcional, cobertura: cobertura),
      rotuloCampo: excepcional ? 'Justificativa da exceção' : 'Ressalvas (opcional)',
      // O banco exige >= 20 caracteres úteis na justificativa excepcional (finalizar_inventario + CHECK da tabela).
      minimo: excepcional ? 20 : 0,
      confirmar: 'Finalizar',
      destrutivo: true,
      confirmacaoExplicita: confirmacaoFinalizacao(cobertura),
    );
    if (texto == null || !mounted) return;
    await _rodar(
      () => ref.read(inventarioRepositoryProvider).finalizar(
        _id,
        excepcional: excepcional,
        justificativa: excepcional ? texto : null,
        ressalvas: !excepcional && texto.isNotEmpty ? texto : null,
      ),
      excepcional ? 'Inventário finalizado de forma excepcional.' : 'Inventário finalizado.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.inventario.status;
    final gerir = ref.podeGerirInventario;
    final admin = ref.podeAdministrarInventario;
    return SecaoCard(
      titulo: 'Consolidação, finalização e aprovação',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (InventarioStatus.congelado(s))
            _Resultado(id: _id)
          else if (s == InventarioStatus.cancelado)
            const Text('Campanha cancelada: sem fechamento.')
          else ...[
            _Prontidao(id: _id, emConsolidacao: s == InventarioStatus.emConsolidacao),
            const SizedBox(height: AppSpacing.sm),
            if (!gerir)
              const Text('Somente ADMIN/GESTOR autorizados consolidam e finalizam o inventário.')
            else
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  if (s == InventarioStatus.emAndamento)
                    FilledButton.icon(
                      key: const Key('btn-consolidar'),
                      icon: const Icon(Icons.fact_check_outlined),
                      label: const Text('Iniciar consolidação'),
                      onPressed: _ocupado ? null : _consolidar,
                    ),
                  if (s == InventarioStatus.emConsolidacao) ..._acoesConsolidacao(admin),
                ],
              ),
            if (gerir && s == InventarioStatus.emConsolidacao && _motivoSemExcecao(admin) != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(_motivoSemExcecao(admin)!, key: const Key('info-sem-excecao')),
            ],
          ],
        ],
      ),
    );
  }

  List<Widget> _acoesConsolidacao(bool admin) {
    final pronto = ref.watch(prontidaoProvider(_id)).value;
    final podeNormal = pronto?.podeFinalizarNormal ?? false;
    return [
      FilledButton.icon(
        key: const Key('btn-finalizar'),
        icon: const Icon(Icons.lock_outline),
        label: const Text('Finalizar inventário'),
        onPressed: _ocupado || !podeNormal ? null : () => _finalizar(excepcional: false),
      ),
      // A exceção só existe para contornar pendências técnicas: sem elas o servidor recusa (use a normal).
      // Com a prontidão ainda indisponível não há como saber, então não se oferece a ação.
      if (admin && pronto != null && pronto.podeFinalizarExcepcional)
        OutlinedButton.icon(
          key: const Key('btn-finalizar-excepcional'),
          icon: const Icon(Icons.warning_amber_outlined),
          label: const Text('Finalizar excepcionalmente'),
          onPressed: _ocupado ? null : () => _finalizar(excepcional: true),
        ),
      if (admin)
        OutlinedButton.icon(
          key: const Key('btn-reverter-consolidacao'),
          icon: const Icon(Icons.undo),
          label: const Text('Reverter consolidação'),
          onPressed: _ocupado ? null : _reverter,
        ),
    ];
  }

  /// Explica ao ADMIN por que a finalização excepcional não está disponível (ou null quando está / não é ADMIN).
  String? _motivoSemExcecao(bool admin) {
    final pronto = ref.watch(prontidaoProvider(_id)).value;
    if (!admin || pronto == null || pronto.podeFinalizarExcepcional) return null;
    if (pronto.evidenciaFotograficaIndisponivel) {
      return 'Finalização excepcional indisponível: a campanha exige evidências fotográficas que o servidor não consegue verificar, '
          'e nem a exceção contorna essa exigência.';
    }
    return 'Finalização excepcional indisponível: não há pendências técnicas (sessões abertas, envios pendentes ou divergências '
        'não revisadas). O servidor só a aceita quando há pendências; use "Finalizar inventário".';
  }
}

class _Prontidao extends ConsumerWidget {
  const _Prontidao({required this.id, required this.emConsolidacao});
  final String id;
  final bool emConsolidacao;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AsyncCorpo(
    valor: ref.watch(prontidaoProvider(id)),
    onRetry: () => ref.invalidate(prontidaoProvider(id)),
    builder: (p) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Dado('Sessões abertas', '${p.sessoesAbertas}'),
        Dado('Envios pendentes declarados por dispositivos', '${p.leiturasPendentesDeclaradas}'),
        Dado('Divergências pendentes de revisão', '${p.divergenciasPendentesRevisao}'),
        Dado('Divergências em análise', '${p.divergenciasEmAnalise}'),
        const SizedBox(height: AppSpacing.xs),
        if (emConsolidacao) ...[
          // Requisitos técnicos (sessões, envios, divergências) NÃO são cobertura da conferência.
          Text('Requisitos técnicos', style: AppTypography.cardTitle(context)),
          const SizedBox(height: AppSpacing.xs),
          p.podeFinalizarNormal
              ? const StatusChip(label: 'Requisitos técnicos atendidos', kind: AppStatusKind.success)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const StatusChip(label: 'Finalização normal bloqueada', kind: AppStatusKind.warning),
                    const SizedBox(height: AppSpacing.xs),
                    for (final m in p.motivosBloqueio) Text('• $m'),
                  ],
                ),
          const SizedBox(height: AppSpacing.sm),
          _CoberturaConferencia(id: id),
        ] else
          const Text('A finalização normal exige a consolidação: inicie-a para fechar sessões e revisar divergências.'),
        const SizedBox(height: AppSpacing.xs),
        Text(p.avisoSincronizacao),
      ],
    ),
  );
}

/// Cobertura da conferência: quantos bens previstos ainda não foram conferidos
/// e o que acontece com eles na finalização.
class _CoberturaConferencia extends ConsumerWidget {
  const _CoberturaConferencia({required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final indicadores = ref.watch(indicadoresProvider(id)).value;
    if (indicadores == null) {
      return const AvisoBox('Cobertura da conferência indisponível no momento: confira os indicadores antes de finalizar.');
    }
    final c = CoberturaConferencia.dos(indicadores);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Cobertura da conferência', style: AppTypography.cardTitle(context)),
        const SizedBox(height: AppSpacing.xs),
        Dado('Bens previstos', '${c.previstos}'),
        Dado('Conferidos (encontrados)', '${c.encontrados}'),
        Dado('Não conferidos', '${c.naoConferidos}'),
        const SizedBox(height: AppSpacing.xs),
        if (c.completa)
          const StatusChip(label: 'Todos os bens previstos foram conferidos', kind: AppStatusKind.success)
        else
          AvisoBox(
            key: const Key('aviso-nao-conferidos'),
            avisoNaoConferidos(c),
            icone: Icons.warning_amber_outlined,
            kind: AppStatusKind.warning,
          ),
      ],
    );
  }
}

class _Resultado extends ConsumerWidget {
  const _Resultado({required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AsyncCorpo(
    valor: ref.watch(resultadoFinalProvider(id)),
    onRetry: () => ref.invalidate(resultadoFinalProvider(id)),
    builder: (r) => r == null
        ? const Text('Resultado final não encontrado.')
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Dado('Finalização', r.tipoFinalizacao == 'NORMAL' ? 'Normal' : 'Excepcional'),
              Dado('Finalizado em', formatarDataHora(r.finalizadoEm)),
              Dado('Escopo congelado', 'v${r.versaoEscopo}'),
              Dado(
                'Resultado congelado',
                '${r.indicadores.encontradosUnicos} encontrados de ${r.indicadores.previstos} previstos; '
                    '${r.indicadores.pendentesConferencia} não encontrados',
              ),
              Dado('Evidências posteriores', '${r.evidenciasPosteriores}'),
              if (r.ressalvas != null) Dado('Ressalvas', r.ressalvas!),
              Dado('Hash do resultado', r.hashResultado),
              const SizedBox(height: AppSpacing.xs),
              IntegridadeResultadoIndicador(inventarioId: id),
              const SizedBox(height: AppSpacing.xs),
              const Text('Relatório, registro e aprovação: aba "Documentos".'),
            ],
          ),
  );
}
