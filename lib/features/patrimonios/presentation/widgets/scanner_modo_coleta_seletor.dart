import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../coleta/scanner_coleta_controller.dart';

/// Alternância compacta Individual | Em massa do scanner.
class ScannerModoColetaSeletor extends StatelessWidget {
  const ScannerModoColetaSeletor({
    super.key,
    required this.modo,
    required this.onModo,
  });

  final ScannerModoColeta modo;
  final void Function(ScannerModoColeta modo) onModo;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        0,
        AppSpacing.md,
        AppSpacing.xs,
      ),
      child: SizedBox(
        height: 36,
        width: double.infinity,
        child: SegmentedButton<ScannerModoColeta>(
          key: const Key('scanner-modo-coleta'),
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          segments: const [
            ButtonSegment(
              value: ScannerModoColeta.individual,
              label: Text('Individual'),
              icon: Icon(Icons.qr_code_scanner, size: 18),
            ),
            ButtonSegment(
              value: ScannerModoColeta.emMassa,
              label: Text('Em massa'),
              icon: Icon(Icons.playlist_add_check, size: 18),
            ),
          ],
          selected: {modo},
          onSelectionChanged: (selecao) => onModo(selecao.first),
        ),
      ),
    );
  }
}
