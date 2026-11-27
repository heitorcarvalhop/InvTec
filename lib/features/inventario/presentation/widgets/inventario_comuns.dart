import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../domain/inventario.dart';

/// Texto amigável de qualquer erro de consulta.
String mensagemDeErro(Object e) =>
    e is AppException ? e.message : 'Não foi possível carregar os dados.';

AppStatusKind tipoDoStatus(String s) => switch (s) {
  InventarioStatus.emAndamento => AppStatusKind.info,
  InventarioStatus.suspenso => AppStatusKind.warning,
  InventarioStatus.emConsolidacao => AppStatusKind.warning,
  InventarioStatus.finalizado => AppStatusKind.success,
  InventarioStatus.aprovado => AppStatusKind.success,
  InventarioStatus.devolvido => AppStatusKind.warning,
  InventarioStatus.cancelado => AppStatusKind.error,
  _ => AppStatusKind.neutral,
};

class InventarioStatusChip extends StatelessWidget {
  const InventarioStatusChip(this.status, {super.key});
  final String status;

  @override
  Widget build(BuildContext context) =>
      StatusChip(label: InventarioStatus.rotulo(status), kind: tipoDoStatus(status));
}

String formatarData(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  return '${l.day.toString().padLeft(2, '0')}/${l.month.toString().padLeft(2, '0')}/${l.year}';
}

String formatarDataHora(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  final h = '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  return '${formatarData(d)} $h';
}

/// Corpo assíncrono padrão: carregando, erro com "tentar de novo" e dados.
/// Durante uma RECARGA (evento ao vivo) mantém os dados na tela — sem piscar.
class AsyncCorpo<T> extends StatelessWidget {
  const AsyncCorpo({
    super.key,
    required this.valor,
    required this.builder,
    this.onRetry,
  });

  final AsyncValue<T> valor;
  final Widget Function(T dados) builder;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => valor.when(
    skipLoadingOnReload: true,
    loading: () => const Padding(
      padding: EdgeInsets.all(AppSpacing.xl),
      child: Center(child: CircularProgressIndicator()),
    ),
    error: (e, _) => EmptyState(
      icon: Icons.error_outline,
      message: mensagemDeErro(e),
      actionLabel: onRetry == null ? null : 'Tentar novamente',
      onAction: onRetry,
    ),
    data: builder,
  );
}

/// Cartão de seção com título e conteúdo.
class SecaoCard extends StatelessWidget {
  const SecaoCard({super.key, required this.titulo, required this.child, this.acoes});
  final String titulo;
  final Widget child;
  final List<Widget>? acoes;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titulo, style: AppTypography.cardTitle(context)),
          if (acoes != null && acoes!.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: acoes!),
          ],
          const SizedBox(height: AppSpacing.sm),
          child,
        ],
      ),
    ),
  );
}

/// Aviso informativo/de indisponibilidade (nunca finge que algo funciona).
class AvisoBox extends StatelessWidget {
  const AvisoBox(this.texto, {super.key, this.icone = Icons.info_outline, this.kind = AppStatusKind.info});
  final String texto;
  final IconData icone;
  final AppStatusKind kind;

  @override
  Widget build(BuildContext context) {
    final cores = Theme.of(context).statusColors;
    final (bg, fg) = switch (kind) {
      AppStatusKind.warning => (cores.warningBackground, cores.warningForeground),
      AppStatusKind.error => (cores.errorBackground, cores.errorForeground),
      _ => (cores.infoBackground, cores.infoForeground),
    };
    return Container(
      padding: const EdgeInsets.all(AppSpacing.smd),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icone, size: 18, color: fg),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(texto, style: TextStyle(color: fg))),
        ],
      ),
    );
  }
}

/// Linha rótulo/valor.
class Dado extends StatelessWidget {
  const Dado(this.rotulo, this.valor, {super.key});
  final String rotulo;
  final String valor;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Wrap(
      children: [
        Text('$rotulo: ', style: AppTypography.auxiliary(context)),
        Text(valor, style: AppTypography.body(context)),
      ],
    ),
  );
}

/// Diálogo de CONFIRMAÇÃO com justificativa obrigatória, usado nas operações
/// sensíveis. Mostra as consequências ANTES de confirmar; devolve o texto
/// digitado ou `null` se cancelado.
Future<String?> pedirJustificativa(
  BuildContext context, {
  required String titulo,
  required String consequencias,
  String rotuloCampo = 'Justificativa',
  int minimo = 10,
  String confirmar = 'Confirmar',
  bool destrutivo = false,
  String? confirmacaoExplicita,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _JustificativaDialog(
      titulo: titulo,
      consequencias: consequencias,
      rotuloCampo: rotuloCampo,
      minimo: minimo,
      confirmar: confirmar,
      destrutivo: destrutivo,
      confirmacaoExplicita: confirmacaoExplicita,
    ),
  );
}

class _JustificativaDialog extends StatefulWidget {
  const _JustificativaDialog({
    required this.titulo,
    required this.consequencias,
    required this.rotuloCampo,
    required this.minimo,
    required this.confirmar,
    required this.destrutivo,
    this.confirmacaoExplicita,
  });
  final String titulo;
  final String consequencias;
  final String rotuloCampo;
  final int minimo;
  final String confirmar;
  final bool destrutivo;

  /// Quando informada, o botão de confirmar só habilita depois que o usuário
  /// marca a caixa com este texto (confirmação consciente de ação irreversível).
  final String? confirmacaoExplicita;

  @override
  State<_JustificativaDialog> createState() => _JustificativaDialogState();
}

class _JustificativaDialogState extends State<_JustificativaDialog> {
  final _c = TextEditingController();
  bool _ciente = false;
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ok = _c.text.trim().length >= widget.minimo &&
        (widget.confirmacaoExplicita == null || _ciente);
    return AlertDialog(
      title: Text(widget.titulo),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AvisoBox(widget.consequencias, icone: Icons.warning_amber_outlined, kind: AppStatusKind.warning),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _c,
                autofocus: true,
                maxLines: 3,
                maxLength: 500,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: widget.rotuloCampo,
                  helperText: 'Mínimo de ${widget.minimo} caracteres.',
                ),
              ),
              if (widget.confirmacaoExplicita != null)
                CheckboxListTile(
                  key: const Key('chk-confirmo-ciente'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _ciente,
                  onChanged: (v) => setState(() => _ciente = v ?? false),
                  title: Text(widget.confirmacaoExplicita!),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          style: widget.destrutivo
              ? FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error)
              : null,
          onPressed: ok ? () => Navigator.pop(context, _c.text.trim()) : null,
          child: Text(widget.confirmar),
        ),
      ],
    );
  }
}

/// Executa [acao] mostrando o resultado em SnackBar; mensagens do servidor
/// (validação do banco) são exibidas como vieram, já em PT-BR.
Future<bool> executarOperacao(
  BuildContext context,
  Future<void> Function() acao, {
  required String sucesso,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await acao();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(sucesso)));
    return true;
  } on AppException catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(e.message), duration: const Duration(seconds: 6)));
    return false;
  } catch (_) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Erro inesperado. Tente novamente.')));
    return false;
  }
}
