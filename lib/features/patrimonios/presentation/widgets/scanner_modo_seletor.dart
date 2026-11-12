import 'package:flutter/material.dart';

import '../../domain/scanner_leitura_orquestrador.dart';

/// Chips de alternância do modo de leitura do scanner — Automático/Código
/// de barras/Número — espelha `ScannerModoLeitura` (ver
/// `ScannerLeituraOrquestrador.trocarModo`). Widget sem estado próprio: a
/// página é quem guarda qual modo está selecionado (o próprio orquestrador
/// expõe `modo` como um getter simples, não observável).
class ScannerModoSeletor extends StatelessWidget {
  const ScannerModoSeletor({
    super.key,
    required this.modoSelecionado,
    required this.onModoSelecionado,
  });

  final ScannerModoLeitura modoSelecionado;
  final void Function(ScannerModoLeitura modo) onModoSelecionado;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      children: [
        _chip(ScannerModoLeitura.automatico, 'Automático'),
        _chip(ScannerModoLeitura.codigoBarras, 'Código de barras'),
        _chip(ScannerModoLeitura.numero, 'Número impresso'),
      ],
    );
  }

  Widget _chip(ScannerModoLeitura modo, String rotulo) {
    return ChoiceChip(
      label: Text(rotulo, style: const TextStyle(fontSize: 12)),
      selected: modo == modoSelecionado,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: (_) => onModoSelecionado(modo),
    );
  }
}
