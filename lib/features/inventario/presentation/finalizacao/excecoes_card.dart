import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../data/inventario_repository_supabase.dart';
import '../../domain/inventario.dart';
import '../inventario_permissoes.dart';
import '../widgets/inventario_comuns.dart';
import 'finalizacao_providers.dart';

/// Exceções administrativas ao bloqueio (somente ADMIN registra; ADMIN/GESTOR
/// com `inventario.manage` auditam). A exceção NÃO desliga o bloqueio nem os
/// gatilhos do banco: apenas autoriza, por tempo limitado, que um ADMIN execute
/// as operações pelos fluxos normais — cada uso fica registrado de forma imutável.
class ExcecoesBloqueioCard extends ConsumerStatefulWidget {
  const ExcecoesBloqueioCard({super.key, required this.inventario});
  final Inventario inventario;

  @override
  ConsumerState<ExcecoesBloqueioCard> createState() => _ExcecoesBloqueioCardState();
}

class _ExcecoesBloqueioCardState extends ConsumerState<ExcecoesBloqueioCard> {
  bool _ocupado = false;

  Future<void> _registrar() async {
    final dados = await showDialog<(String, int)>(context: context, builder: (_) => const _ExcecaoDialog());
    if (dados == null || !mounted) return;
    setState(() => _ocupado = true);
    try {
      final ok = await executarOperacao(
        context,
        () => ref.read(inventarioRepositoryProvider).registrarExcecaoBloqueio(
          inventarioId: widget.inventario.id,
          justificativa: dados.$1,
          minutos: dados.$2,
        ),
        sucesso: 'Exceção registrada por ${dados.$2} minutos.',
      );
      if (ok && mounted) ref.invalidate(excecoesBloqueioProvider(widget.inventario.id));
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = ref.podeAdministrarInventario;
    final ativa = InventarioStatus.ativo(widget.inventario.status);
    return SecaoCard(
      titulo: 'Exceções administrativas ao bloqueio',
      acoes: [
        if (admin && ativa)
          OutlinedButton.icon(
            key: const Key('btn-registrar-excecao'),
            icon: const Icon(Icons.gpp_maybe_outlined),
            label: const Text('Registrar exceção'),
            onPressed: _ocupado ? null : _registrar,
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'A exceção é temporária, exige justificativa e vale somente para o ADMIN que a registrou. Ela NÃO desativa o bloqueio: '
            'a operação é feita pelas telas normais e o banco registra cada uso (imutável) para auditoria.',
          ),
          const SizedBox(height: AppSpacing.sm),
          AsyncCorpo(
            valor: ref.watch(excecoesBloqueioProvider(widget.inventario.id)),
            onRetry: () => ref.invalidate(excecoesBloqueioProvider(widget.inventario.id)),
            builder: (lista) => lista.isEmpty
                ? const Text('Nenhuma exceção registrada.')
                : Column(
                    children: [
                      for (final e in lista)
                        ListTile(
                          key: Key('excecao-${e.id}'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(e.justificativa),
                          subtitle: Text(
                            'Registrada em ${formatarDataHora(e.criadoEm)} · válida até ${formatarDataHora(e.validoAte)} · '
                            '${e.usos} operação(ões) realizada(s)',
                          ),
                          trailing: e.vigente(DateTime.now())
                              ? const StatusChip(label: 'Vigente', kind: AppStatusKind.warning)
                              : const StatusChip(label: 'Expirada', kind: AppStatusKind.neutral),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _ExcecaoDialog extends StatefulWidget {
  const _ExcecaoDialog();

  @override
  State<_ExcecaoDialog> createState() => _ExcecaoDialogState();
}

class _ExcecaoDialogState extends State<_ExcecaoDialog> {
  final _ctrl = TextEditingController();
  int _minutos = 30;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final valido = _ctrl.text.trim().length >= 10;
    return AlertDialog(
      title: const Text('Registrar exceção ao bloqueio'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Somente ADMIN. Autoriza, por tempo limitado, operações patrimoniais suas durante o bloqueio, '
              'com auditoria permanente de cada uso. Use apenas em caso de necessidade real.',
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const Key('campo-justificativa-excecao'),
              controller: _ctrl,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Justificativa (mín. 10 caracteres)', border: OutlineInputBorder()),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.sm),
            DropdownButtonFormField<int>(
              initialValue: _minutos,
              decoration: const InputDecoration(labelText: 'Validade'),
              items: const [
                DropdownMenuItem(value: 15, child: Text('15 minutos')),
                DropdownMenuItem(value: 30, child: Text('30 minutos')),
                DropdownMenuItem(value: 60, child: Text('60 minutos')),
              ],
              onChanged: (v) => setState(() => _minutos = v ?? 30),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          key: const Key('confirmar-excecao'),
          onPressed: valido ? () => Navigator.pop(context, (_ctrl.text.trim(), _minutos)) : null,
          child: const Text('Registrar'),
        ),
      ],
    );
  }
}
