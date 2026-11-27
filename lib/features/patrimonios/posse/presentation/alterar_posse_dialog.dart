import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../domain/patrimonio_detalhe.dart';
import '../../presentation/patrimonio_detalhe_providers.dart';
import '../data/posse_repository_supabase.dart';
import '../domain/posse_nome.dart';
import 'posse_providers.dart';
import 'posse_section.dart';

/// Abre o modal. Devolve a mensagem de sucesso (para o SnackBar do chamador)
/// ou `null` se cancelado.
Future<String?> showAlterarPosseDialog(
  BuildContext context, {
  required PatrimonioDetalhe detalhe,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => AlterarPosseDialog(detalhe: detalhe),
  );
}

class AlterarPosseDialog extends ConsumerStatefulWidget {
  const AlterarPosseDialog({super.key, required this.detalhe});

  final PatrimonioDetalhe detalhe;

  @override
  ConsumerState<AlterarPosseDialog> createState() => _AlterarPosseDialogState();
}

class _AlterarPosseDialogState extends ConsumerState<AlterarPosseDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller;
  bool _salvando = false;
  String? _erro;

  String? get _atual => widget.detalhe.patrimonio.posseAtualNome;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _atual ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<bool> _confirmar({required String titulo, required String? nova}) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(titulo),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Patrimônio: ${widget.detalhe.patrimonio.numeroPatrimonio ?? '—'}',
            ),
            const SizedBox(height: AppSpacing.xs),
            Text('Posse anterior: ${_atual ?? posseNaoInformadaLabel}'),
            Text('Nova posse: ${nova ?? posseNaoInformadaLabel}'),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('posse-confirmacao-cancelar'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Voltar'),
          ),
          FilledButton(
            key: const Key('posse-confirmacao-ok'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Confirmar'),
          ),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _executar(String? nova) async {
    setState(() {
      _salvando = true;
      _erro = null;
    });
    try {
      final id = widget.detalhe.patrimonio.id;
      final r = await ref
          .read(posseRepositoryProvider)
          .alterarPosse(
            patrimonioId: id,
            novaPosse: nova,
            posseEsperada: _atual,
          );
      // Atualiza a tela (posse atual e histórico) SÓ após sucesso real.
      ref.invalidate(patrimonioDetalheProvider(id));
      ref.invalidate(posseHistoricoProvider(id));
      if (!mounted) return;
      Navigator.of(context).pop(
        r.alterado
            ? 'Posse atualizada com sucesso.'
            : 'Nenhuma alteração: a posse já era esta.',
      );
    } on AppException catch (e) {
      if (mounted) setState(() => _erro = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _erro = 'Não foi possível alterar a posse. Tente novamente.');
      }
    } finally {
      if (mounted) setState(() => _salvando = false);
    }
  }

  Future<void> _salvar() async {
    if (_salvando) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final nova = normalizarNomePosse(_controller.text)!;
    if (nova == _atual) {
      setState(() => _erro = 'O nome informado é igual à posse atual.');
      return;
    }
    if (!await _confirmar(
      titulo: 'Confirmar alteração de posse?',
      nova: nova,
    )) {
      return;
    }
    await _executar(nova);
  }

  Future<void> _retirar() async {
    if (_salvando) return;
    if (!await _confirmar(
      titulo: 'Retirar a posse deste patrimônio?',
      nova: null,
    )) {
      return;
    }
    await _executar(null);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.detalhe.patrimonio;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Alterar posse do patrimônio',
                  style: AppTypography.cardTitle(context),
                ),
                const SizedBox(height: AppSpacing.md),
                Text('Tombamento', style: AppTypography.auxiliary(context)),
                Text(
                  p.numeroPatrimonio ?? '—',
                  style: AppTypography.body(context),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text('Descrição', style: AppTypography.auxiliary(context)),
                Text(
                  p.descricao ?? widget.detalhe.tipoNome,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.body(context),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Possuidor atual',
                  style: AppTypography.auxiliary(context),
                ),
                Text(
                  _atual ?? posseNaoInformadaLabel,
                  style: AppTypography.body(context),
                ),
                const SizedBox(height: AppSpacing.md),
                TextFormField(
                  key: const Key('posse-campo-nome'),
                  controller: _controller,
                  enabled: !_salvando,
                  maxLength: posseNomeMaxLength,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Novo possuidor',
                    helperText: 'Nome de quem está com o equipamento',
                  ),
                  validator: validarNomePosse,
                  onChanged: (_) {
                    if (_erro != null) setState(() => _erro = null);
                  },
                ),
                if (_erro != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    _erro!,
                    key: const Key('posse-erro'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    if (_atual != null)
                      TextButton(
                        key: const Key('posse-retirar'),
                        onPressed: _salvando ? null : _retirar,
                        child: const Text('Retirar posse'),
                      ),
                    TextButton(
                      key: const Key('posse-cancelar'),
                      onPressed: _salvando
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('Cancelar'),
                    ),
                    FilledButton(
                      key: const Key('posse-confirmar'),
                      onPressed: _salvando ? null : _salvar,
                      child: _salvando
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Confirmar alteração'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
