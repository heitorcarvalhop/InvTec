import 'package:flutter/material.dart';

import '../utils/setor_display.dart';

/// Widget único de apresentação compacta de um setor/gerência —
/// reaproveitado em toda tela que mostra um setor num contexto apertado
/// (célula de tabela, dropdown, resumo/detalhamento): mostra a sigla
/// cadastrada quando existe, com o nome completo disponível por `Tooltip`
/// no hover; cai para o nome completo (sem tooltip redundante, já que o
/// texto visível já é o nome completo) quando não há sigla.
///
/// Nunca decide o valor REAL de nenhum filtro/formulário — é só
/// apresentação; quem usa continua enviando `setor.id` para a lógica.
class SetorCompactText extends StatelessWidget {
  const SetorCompactText({
    super.key,
    required this.nome,
    this.sigla,
    this.style,
    this.overflow = TextOverflow.ellipsis,
    this.maxLines,
    this.fallback = '—',
    this.tooltipSempre = false,
  });

  final String? nome;
  final String? sigla;
  final TextStyle? style;
  final TextOverflow overflow;
  final int? maxLines;
  final String fallback;

  /// Em contexto onde o texto pode ser cortado (célula de tabela, `maxLines`),
  /// mostra o nome completo por tooltip MESMO quando o texto visível já é o
  /// próprio nome (setor sem sigla) — senão o corte seria irrecuperável.
  final bool tooltipSempre;

  @override
  Widget build(BuildContext context) {
    final texto = siglaOuNomeSetor(sigla: sigla, nome: nome) ?? fallback;
    final nomeAparado = nome?.trim();
    // Só mostra tooltip quando o texto visível é de fato uma ABREVIAÇÃO do
    // nome (a sigla) — evitar um tooltip que repete o próprio texto já
    // visível (quando cai no fallback do nome completo).
    final temNome = nomeAparado != null && nomeAparado.isNotEmpty;
    final mostrandoSigla = temNome && texto != nomeAparado;

    final textWidget = Text(
      texto,
      style: style,
      overflow: overflow,
      maxLines: maxLines,
    );
    if (!mostrandoSigla && !(tooltipSempre && temNome)) return textWidget;
    return Tooltip(message: nomeAparado, child: textWidget);
  }
}
