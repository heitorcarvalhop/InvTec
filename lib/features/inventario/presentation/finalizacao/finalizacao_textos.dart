import '../../domain/inventario.dart';

/// Cobertura da conferência no momento da finalização: quantos dos bens
/// previstos ainda não têm leitura aceita. É um espelho dos indicadores; o
/// resultado congelado é calculado pelo banco (bens sem leitura válida ficam
/// como NAO_ENCONTRADO) e esta classe não decide nada.
class CoberturaConferencia {
  const CoberturaConferencia({required this.previstos, required this.encontrados, required this.naoConferidos});

  factory CoberturaConferencia.dos(InventarioIndicadores i) => CoberturaConferencia(
    previstos: i.previstos,
    encontrados: i.encontradosUnicos,
    naoConferidos: i.pendentesConferencia,
  );

  final int previstos;
  final int encontrados;
  final int naoConferidos;

  bool get completa => naoConferidos == 0;
}

String _bens(int n) => n == 1 ? '1 bem' : '$n bens';

/// Aviso sobre os bens não conferidos (vazio quando a cobertura está completa).
String avisoNaoConferidos(CoberturaConferencia c) {
  final n = c.naoConferidos;
  final sujeito = n == 1 ? 'permanece' : 'permanecem';
  return '${_bens(n)} de ${c.previstos} previstos $sujeito sem conferência. Se a campanha for finalizada assim, '
      '${n == 1 ? 'ele será registrado' : 'eles serão registrados'} como NAO_ENCONTRADO ("não encontrado na conferência") '
      'no resultado congelado. NAO_ENCONTRADO não significa automaticamente extravio: indica apenas que '
      '${n == 1 ? 'o bem não teve' : 'os bens não tiveram'} leitura aceita até a finalização. '
      'A finalização é irreversível.';
}

/// Consequências exibidas no diálogo de finalização.
String consequenciasFinalizacao({required bool excepcional, CoberturaConferencia? cobertura}) {
  final base = excepcional
      ? 'EXCEÇÃO (somente ADMIN): finaliza mesmo com pendências (sessões abertas, envios pendentes ou divergências '
          'não revisadas). A justificativa e as pendências existentes ficam registradas de forma permanente no resultado congelado. '
          'IRREVERSÍVEL: o resultado é congelado, os bloqueios de movimentação são liberados e leituras tardias passam a ser evidência posterior.'
      : 'IRREVERSÍVEL: o resultado do inventário é CONGELADO (escopo, leituras, divergências e indicadores) e os bloqueios '
          'de movimentação desta campanha são liberados. Alterações posteriores no cadastro não mudam o resultado. '
          'Em seguida o relatório poderá ser gerado, registrado e aprovado.';
  if (cobertura == null) {
    return '$base\n\nNão foi possível confirmar a cobertura da conferência: confira os indicadores do Resumo antes de finalizar.';
  }
  if (cobertura.completa) {
    return '$base\n\nCobertura da conferência: todos os ${cobertura.previstos} bens previstos foram conferidos.';
  }
  return '$base\n\nCobertura da conferência: ${avisoNaoConferidos(cobertura)}';
}

/// Texto da caixa de confirmação explícita do diálogo de finalização.
String confirmacaoFinalizacao(CoberturaConferencia? cobertura) {
  if (cobertura == null || cobertura.completa) {
    return 'Entendo que a finalização é irreversível e congela o resultado desta campanha.';
  }
  final n = cobertura.naoConferidos;
  return 'Entendo que ${_bens(n)} não conferido${n == 1 ? '' : 's'} '
      '${n == 1 ? 'será registrado' : 'serão registrados'} como NAO_ENCONTRADO no resultado congelado '
      '(o que não significa extravio) e que a finalização é irreversível.';
}
