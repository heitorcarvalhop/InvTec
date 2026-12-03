import 'package:flutter/material.dart';

import '../responsive/breakpoints.dart';
import '../theme/app_colors.dart';
import '../theme/app_radius.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';
import 'status_chip.dart';
import 'texto_atomico.dart';

/// Card de métrica (ícone + valor + descrição) usado no Dashboard. [kind]
/// tinge só o pequeno badge do ícone com uma cor contextual discreta
/// (nunca o card inteiro), coerente com o resto dos status da aplicação.
///
/// [onTap] é opcional: quando informado, o card todo fica clicável (cursor
/// de ponteiro + highlight de hover/toque, via [InkWell]) — usado pelos
/// cards do Dashboard que têm uma rota de destino natural (ex.: "Patrimônios"
/// → `/patrimonios`). Sem destino, o card permanece estático: nunca fica
/// com aparência clicável sem navegar para lugar nenhum.
class InvTecStatCard extends StatelessWidget {
  const InvTecStatCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    this.kind = AppStatusKind.info,
    this.onTap,
  });

  final String label;
  final int value;
  final IconData icon;
  final AppStatusKind kind;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final statusColors = Theme.of(context).statusColors;
    final (tintBackground, tintForeground) = switch (kind) {
      AppStatusKind.success => (
        statusColors.successBackground,
        statusColors.successForeground,
      ),
      AppStatusKind.warning => (
        statusColors.warningBackground,
        statusColors.warningForeground,
      ),
      AppStatusKind.error => (
        statusColors.errorBackground,
        statusColors.errorForeground,
      ),
      AppStatusKind.info => (
        statusColors.infoBackground,
        statusColors.infoForeground,
      ),
      AppStatusKind.neutral => (
        statusColors.neutralBackground,
        statusColors.neutralForeground,
      ),
    };

    // Card "principal" de destaque do Dashboard: raio um pouco maior
    // (AppRadius.lg) que o padrão de card do app (AppRadius.md, usado em
    // formulários/tabelas/dialogs) para reforçar a hierarquia visual sem
    // alterar o `cardTheme` global. Mesma cor/borda do tema, só o raio muda.
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      side: BorderSide(color: Theme.of(context).surfaceColors.border),
    );

    // Mobile (Fase 2 — densidade): o mesmo card em 2 colunas numa tela de
    // ~390px fica alto demais com o padding/ícone do desktop — aqui só o
    // "chrome" ao redor (padding, caixa do ícone, gaps) encolhe; o número
    // (`AppTypography.metric`) e o rótulo continuam do mesmo tamanho de
    // fonte, legibilidade preservada.
    final mobile = context.screenSize == ScreenSize.mobile;
    final iconBoxSize = mobile ? 24.0 : 36.0;
    final iconSize = mobile ? 13.0 : 18.0;

    // Celular: composição própria. Ícone e número lado a lado (o número em linha única,
    // reduzindo a fonte só se faltar largura) e o rótulo logo abaixo, em letra normal
    // (sem o espaçamento largo do "eyebrow", que quebrava rótulos longos em 4-5 linhas) e
    // legível. Cards largos (coluna única) ganham a forma de linha: ícone | rótulo | número.
    if (mobile) {
      final tema = Theme.of(context);
      final numero = TextoAtomico(
        '$value',
        style: tema.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        alignment: AlignmentDirectional.centerStart,
      );
      final caixaIcone = Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(color: tintBackground, borderRadius: BorderRadius.circular(AppRadius.sm)),
        alignment: Alignment.center,
        child: Icon(icon, size: 18, color: tintForeground),
      );
      final rotulo = Text(label, style: tema.textTheme.bodyMedium?.copyWith(color: tema.colorScheme.onSurfaceVariant), maxLines: 3, overflow: TextOverflow.ellipsis);
      final conteudoMobile = LayoutBuilder(
        builder: (context, box) {
          final largo = box.maxWidth >= 260;
          return Padding(
            padding: const EdgeInsets.all(AppSpacing.smd),
            child: Semantics(
              container: true,
              label: '$label: $value',
              excludeSemantics: true,
              child: largo
                  ? Row(children: [
                      caixaIcone,
                      const SizedBox(width: AppSpacing.smd),
                      Expanded(child: rotulo),
                      const SizedBox(width: AppSpacing.sm),
                      ConstrainedBox(constraints: const BoxConstraints(maxWidth: 110), child: TextoAtomico('$value', style: tema.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700), alignment: AlignmentDirectional.centerEnd)),
                    ])
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [caixaIcone, const SizedBox(width: AppSpacing.sm), Expanded(child: numero)]),
                        const SizedBox(height: AppSpacing.sm),
                        rotulo,
                      ],
                    ),
            ),
          );
        },
      );
      return Card(
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: onTap == null ? conteudoMobile : InkWell(onTap: onTap, child: conteudoMobile),
      );
    }

    final conteudo = Padding(
      padding: EdgeInsets.all(mobile ? AppSpacing.sm : AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: iconBoxSize,
            height: iconBoxSize,
            decoration: BoxDecoration(
              color: tintBackground,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: iconSize, color: tintForeground),
          ),
          SizedBox(height: mobile ? AppSpacing.xs : AppSpacing.sm),
          Text('$value', style: AppTypography.metric(context)),
          const SizedBox(height: AppSpacing.xs),
          // Label em estilo "eyebrow" (menor, tracking amplo) — fica
          // acima/abaixo do número como metadado discreto, sem precisar de
          // caixa alta (o rótulo em português tende a ficar mais longo que
          // o padrão de referência e perde legibilidade em CAPS).
          Text(label, style: AppTypography.eyebrow(context)),
        ],
      ),
    );

    return Card(
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? conteudo
          : InkWell(
              onTap: onTap,
              mouseCursor: SystemMouseCursors.click,
              child: conteudo,
            ),
    );
  }
}
