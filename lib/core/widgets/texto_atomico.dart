import 'package:flutter/material.dart';

/// Texto que NUNCA é quebrado no meio: tombamento, número de série, ID, data
/// e hora (`30/11/2026 13:22`), quantidades. Fica sempre em UMA linha e, se a largura disponível
/// não bastar (tela estreita, fonte ampliada), a fonte é reduzida só o
/// necessário — o valor permanece íntegro e legível, com zeros à esquerda
/// preservados. Quem usa deve reservar uma linha própria para o identificador
/// em vez de espremê-lo ao lado de chips e botões.
class TextoAtomico extends StatelessWidget {
  const TextoAtomico(
    this.texto, {
    super.key,
    this.style,
    this.alignment = AlignmentDirectional.centerStart,
    this.semanticsLabel,
  });

  final String texto;
  final TextStyle? style;
  final AlignmentGeometry alignment;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: alignment,
      child: Text(
        texto,
        style: style,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.visible,
        semanticsLabel: semanticsLabel,
      ),
    );
  }
}
