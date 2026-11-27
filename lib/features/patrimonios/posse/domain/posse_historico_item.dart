enum PosseTipoOperacao {
  atribuicao('ATRIBUICAO', 'Atribuição'),
  alteracao('ALTERACAO', 'Alteração'),
  remocao('REMOCAO', 'Remoção');

  const PosseTipoOperacao(this.value, this.label);

  final String value;
  final String label;

  static PosseTipoOperacao fromValue(String value) =>
      PosseTipoOperacao.values.firstWhere(
        (t) => t.value == value,
        orElse: () =>
            throw ArgumentError('Tipo de operação de posse inválido: $value'),
      );
}

/// Uma linha imutável de `patrimonio_historico_posse`.
class PosseHistoricoItem {
  const PosseHistoricoItem({
    required this.id,
    required this.patrimonioId,
    required this.tipo,
    this.posseAnterior,
    this.posseNova,
    required this.realizadoPor,
    this.realizadoPorNome,
    required this.realizadoEm,
  });

  factory PosseHistoricoItem.fromJson(Map<String, dynamic> json) {
    final autor = json['realizado_por_profile'] as Map<String, dynamic>?;
    return PosseHistoricoItem(
      id: json['id'] as String,
      patrimonioId: json['patrimonio_id'] as String,
      tipo: PosseTipoOperacao.fromValue(json['tipo_operacao'] as String),
      posseAnterior: json['posse_anterior_nome'] as String?,
      posseNova: json['posse_nova_nome'] as String?,
      realizadoPor: json['realizado_por'] as String,
      // Só vem preenchido quando a RLS de `profiles` permite (ADMIN/GESTOR
      // ou o próprio usuário). Nunca inventado: a UI mostra "não disponível".
      realizadoPorNome: autor?['nome'] as String?,
      // `timestamptz` → instante absoluto; a UI converte para horário local.
      realizadoEm: DateTime.parse(json['realizado_em'] as String),
    );
  }

  final String id;
  final String patrimonioId;
  final PosseTipoOperacao tipo;
  final String? posseAnterior;
  final String? posseNova;
  final String realizadoPor;
  final String? realizadoPorNome;
  final DateTime realizadoEm;
}

/// Retorno estruturado de `alterar_posse_patrimonio`.
class ResultadoAlteracaoPosse {
  const ResultadoAlteracaoPosse({
    required this.alterado,
    this.tipo,
    this.posseAnterior,
    this.posseAtual,
  });

  factory ResultadoAlteracaoPosse.fromJson(Map<String, dynamic> json) {
    final tipo = json['tipo_operacao'] as String?;
    return ResultadoAlteracaoPosse(
      alterado: json['alterado'] as bool,
      tipo: tipo == null ? null : PosseTipoOperacao.fromValue(tipo),
      posseAnterior: json['posse_anterior'] as String?,
      posseAtual: json['posse_atual'] as String?,
    );
  }

  /// `false` = nada mudou (nenhum histórico foi gravado).
  final bool alterado;
  final PosseTipoOperacao? tipo;
  final String? posseAnterior;
  final String? posseAtual;
}
