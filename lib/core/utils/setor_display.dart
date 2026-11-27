/// Texto de exibição compacta de um setor — a sigla real cadastrada no
/// InvTec (coluna `setores.sigla`), nunca uma abreviação
/// inventada a partir das iniciais do nome. Sem sigla cadastrada, cai para
/// o nome completo disponível; sem nenhum dos dois, `null` (o chamador
/// decide o fallback visual, ex.: `?? '—'`, igual ao resto do app).
///
/// Usado em todo contexto compacto (tabelas, dropdowns, detalhamentos) —
/// nunca substitui o nome completo em contextos com espaço de sobra
/// (diálogos amplos, tooltips): ali o nome completo continua sendo o mais
/// claro.
String? siglaOuNomeSetor({String? sigla, String? nome}) {
  final siglaAparada = sigla?.trim();
  if (siglaAparada != null && siglaAparada.isNotEmpty) return siglaAparada;

  final nomeAparado = nome?.trim();
  return (nomeAparado == null || nomeAparado.isEmpty) ? null : nomeAparado;
}

/// Rótulo "NOME · GERÊNCIA" de uma localização: o cadastro permite o MESMO nome
/// de local em gerências diferentes (ex.: "SEDE - PARQUE AMAZÔNIA - PISO I" em
/// GELOG e em GETEC), então só o nome não identifica o local. Sem nome devolve
/// `null`; sem gerência conhecida devolve só o nome (nunca bloqueia a tela).
/// Mesmo padrão de `rotuloLocalizacao` do Inventário.
String? rotuloLocalComGerencia({String? nome, String? gerencia}) {
  final n = nome?.trim();
  if (n == null || n.isEmpty) return null;
  final g = gerencia?.trim();
  return (g == null || g.isEmpty) ? n : '$n · $g';
}

/// Gerência dona de uma localização vinda de um embed do Postgrest com o
/// aninhado `localizacoes(nome, setores(nome, sigla))`: a sigla do setor, ou o
/// nome quando não há sigla. `null` quando o embed não trouxe o setor.
String? gerenciaDaLocalizacao(Map<String, dynamic>? localizacao) {
  final setor = localizacao?['setores'] as Map<String, dynamic>?;
  return siglaOuNomeSetor(sigla: setor?['sigla'] as String?, nome: setor?['nome'] as String?);
}
