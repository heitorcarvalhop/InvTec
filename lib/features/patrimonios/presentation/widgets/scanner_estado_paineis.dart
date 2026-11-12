import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';

/// Painéis inline (nunca diálogos modais — regra do pedido: preferir
/// painéis a popups) para os estados intermediários de
/// `ScannerEstadoLeitura` que não são [ScannerEstadoResultado] (esse
/// continua reaproveitando `_ResultadoView`, já existente antes desta
/// rodada).

/// Aviso leve e NÃO bloqueante para `ScannerEstadoAmbiguidadeNoFrame` — o
/// orquestrador continua processando novos quadros normalmente nesse
/// estado (ver dartdoc da classe), então este painel nunca oferece nenhuma
/// ação própria, só orienta a reenquadrar a etiqueta.
class AvisoAmbiguidadeNoFrame extends StatelessWidget {
  const AvisoAmbiguidadeNoFrame({super.key});

  @override
  Widget build(BuildContext context) {
    final status = Theme.of(context).statusColors;
    return _FaixaAviso(
      icon: Icons.warning_amber_outlined,
      background: status.warningBackground,
      foreground: status.warningForeground,
      mensagem:
          'Mais de um código ou número visível — aproxime só da etiqueta.',
    );
  }
}

/// `ScannerEstadoConsultando` — distinto da moldura (que só muda de cor e indica
/// "aguardando estabilidade"): aqui a leitura já estabilizou e a consulta
/// ao servidor está em voo.
class PainelConsultandoPatrimonio extends StatelessWidget {
  const PainelConsultandoPatrimonio({super.key});

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
          SizedBox(width: AppSpacing.sm),
          Text('Consultando patrimônio...'),
        ],
      ),
    );
  }
}

/// `ScannerEstadoConfirmacaoVisualNecessaria` — a leitura é SÓ do OCR (o
/// código de barras não estabilizou nesse período, ex. etiqueta com código
/// de barras danificado). NUNCA abre o patrimônio sozinho: só avança para a
/// consulta depois de [onConfirmar] explícito.
class PainelConfirmacaoVisual extends StatelessWidget {
  const PainelConfirmacaoVisual({
    super.key,
    required this.valorLido,
    required this.onConfirmar,
    required this.onRejeitar,
    this.onCorrigir,
  });

  final String valorLido;
  final VoidCallback onConfirmar;
  final VoidCallback onRejeitar;

  /// Opcional: pré-preenche a entrada manual com [valorLido] para o usuário
  /// corrigir e confirmar (nunca confirma sozinho).
  final VoidCallback? onCorrigir;

  @override
  Widget build(BuildContext context) {
    final status = Theme.of(context).statusColors;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.text_fields, color: status.infoForeground),
                const SizedBox(width: AppSpacing.sm),
                const Expanded(
                  child: Text(
                    'O código de barras não foi lido — identificamos este '
                    'número impresso na etiqueta:',
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Center(
              child: Text(
                valorLido,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            const Text('É este o número do patrimônio?'),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                FilledButton.icon(
                  onPressed: onConfirmar,
                  icon: const Icon(Icons.check),
                  label: const Text('Sim, é esse número'),
                ),
                OutlinedButton(
                  onPressed: onRejeitar,
                  child: const Text('Não, tentar de novo'),
                ),
                if (onCorrigir != null)
                  TextButton(
                    key: const Key('scanner-corrigir-numero'),
                    onPressed: onCorrigir,
                    child: const Text('Corrigir número'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// `ScannerEstadoDivergencia` — código de barras e número impresso
/// estabilizaram em valores diferentes. NUNCA escolhe um dos dois
/// automaticamente: [onUsarCodigoBarras]/[onUsarOcr] só pré-preenchem a
/// entrada manual (já existente na tela) para revisão do usuário, que
/// ainda precisa confirmar explicitamente ao tocar "Buscar".
class PainelDivergencia extends StatelessWidget {
  const PainelDivergencia({
    super.key,
    required this.codigoBarraBruto,
    required this.ocrBruto,
    required this.onTentarNovamente,
    required this.onUsarCodigoBarras,
    required this.onUsarOcr,
  });

  final String codigoBarraBruto;
  final String ocrBruto;
  final VoidCallback onTentarNovamente;
  final void Function(String valor) onUsarCodigoBarras;
  final void Function(String valor) onUsarOcr;

  @override
  Widget build(BuildContext context) {
    final status = Theme.of(context).statusColors;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.error_outline, color: status.errorForeground),
                const SizedBox(width: AppSpacing.sm),
                const Expanded(
                  child: Text(
                    'O código de barras e o número impresso não coincidem:',
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text('Código de barras: $codigoBarraBruto'),
            Text('Número impresso: $ocrBruto'),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                OutlinedButton(
                  onPressed: () => onUsarCodigoBarras(codigoBarraBruto),
                  child: const Text('Usar código de barras'),
                ),
                OutlinedButton(
                  onPressed: () => onUsarOcr(ocrBruto),
                  child: const Text('Usar número impresso'),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            OutlinedButton(
              onPressed: onTentarNovamente,
              child: const Text('Tentar novamente'),
            ),
          ],
        ),
      ),
    );
  }
}

class _FaixaAviso extends StatelessWidget {
  const _FaixaAviso({
    required this.icon,
    required this.background,
    required this.foreground,
    required this.mensagem,
  });

  final IconData icon;
  final Color background;
  final Color foreground;
  final String mensagem;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        child: Row(
          children: [
            Icon(icon, color: foreground, size: 18),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(mensagem, style: TextStyle(color: foreground)),
            ),
          ],
        ),
      ),
    );
  }
}
