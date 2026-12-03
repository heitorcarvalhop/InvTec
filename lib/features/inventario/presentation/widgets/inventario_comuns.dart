import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../../core/widgets/texto_atomico.dart';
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

/// Aviso informativo com RESUMO sempre visível e detalhes expansíveis ("Ver detalhes"):
/// poupa altura no celular sem esconder o essencial. Use só para texto de apoio —
/// alertas críticos (leituras não sincronizadas, evidência não oficial, operação
/// irreversível, erro) continuam em [AvisoBox], sempre completos.
class AvisoExpansivel extends StatefulWidget {
  const AvisoExpansivel({super.key, required this.resumo, required this.detalhes, this.icone = Icons.info_outline, this.kind = AppStatusKind.info});
  final String resumo;
  final String detalhes;
  final IconData icone;
  final AppStatusKind kind;

  @override
  State<AvisoExpansivel> createState() => _AvisoExpansivelState();
}

class _AvisoExpansivelState extends State<AvisoExpansivel> {
  bool _aberto = false;

  @override
  Widget build(BuildContext context) {
    final cores = Theme.of(context).statusColors;
    final (bg, fg) = switch (widget.kind) {
      AppStatusKind.warning => (cores.warningBackground, cores.warningForeground),
      AppStatusKind.error => (cores.errorBackground, cores.errorForeground),
      _ => (cores.infoBackground, cores.infoForeground),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(AppSpacing.smd, AppSpacing.smd, AppSpacing.smd, AppSpacing.xs),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(widget.icone, size: 18, color: fg),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: Text(widget.resumo, style: TextStyle(color: fg))),
            ],
          ),
          if (_aberto)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: AppSpacing.sm),
              child: Text(widget.detalhes, key: const Key('aviso-detalhes'), style: TextStyle(color: fg)),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('aviso-alternar'),
              style: TextButton.styleFrom(
                foregroundColor: fg,
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.only(left: 26, right: AppSpacing.sm),
              ),
              onPressed: () => setState(() => _aberto = !_aberto),
              child: Text(_aberto ? 'Ocultar detalhes' : 'Ver detalhes'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Cartão de um registro de lista (leitura, pendente, divergência...): identificador
/// íntegro em linha própria + situação, data/hora em linha própria, detalhes e ações.
/// Em largura estreita (ou fonte ampliada) a situação desce para sua própria linha em
/// vez de disputar espaço com o identificador — nunca quebra números no meio.
class CartaoRegistro extends StatelessWidget {
  const CartaoRegistro({
    super.key,
    required this.titulo,
    this.situacao,
    this.dataHora,
    this.detalhes = const [],
    this.acoes = const [],
  });

  /// Tombamento/identificador (renderizado em uma linha só, reduzindo a fonte se preciso).
  final String titulo;
  final Widget? situacao;
  final String? dataHora;

  /// Linhas de apoio; cada uma pode quebrar entre palavras, mas nunca o identificador acima.
  final List<String> detalhes;

  /// Botões de ação (alvo de toque de 48 dp), alinhados à direita.
  final List<Widget> acoes;

  @override
  Widget build(BuildContext context) {
    final tema = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.smd, AppSpacing.smd, AppSpacing.smd, AppSpacing.sm),
        child: LayoutBuilder(
          builder: (context, box) {
            final escala = MediaQuery.textScalerOf(context).scale(1);
            final empilhar = box.maxWidth < 260 || (escala >= 1.3 && box.maxWidth < 340);
            final id = TextoAtomico(
              titulo,
              style: tema.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              semanticsLabel: 'Tombamento $titulo',
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (situacao == null)
                  id
                else if (empilhar) ...[
                  id,
                  const SizedBox(height: AppSpacing.xs),
                  Align(alignment: Alignment.centerLeft, child: situacao),
                ] else
                  Row(children: [Expanded(child: id), const SizedBox(width: AppSpacing.sm), Flexible(flex: 0, child: situacao!)]),
                if (dataHora != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  TextoAtomico(dataHora!, style: AppTypography.auxiliary(context)),
                ],
                for (final d in detalhes)
                  Padding(padding: const EdgeInsets.only(top: 2), child: Text(d, style: tema.textTheme.bodyMedium)),
                if (acoes.isNotEmpty)
                  Align(alignment: Alignment.centerRight, child: Wrap(spacing: AppSpacing.xs, children: acoes)),
              ],
            );
          },
        ),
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
