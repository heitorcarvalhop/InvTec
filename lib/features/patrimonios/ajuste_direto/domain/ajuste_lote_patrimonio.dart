/// Um patrimônio do lote enviado a `ajustar_patrimonios_admin_lote` —
/// [atualizadoEmEsperado] é a versão que o cliente viu: se o servidor
/// encontrar outra, o lote inteiro é recusado (controle de concorrência).
class ItemAjusteLote {
  const ItemAjusteLote({required this.patrimonioId, this.atualizadoEmEsperado});

  final String patrimonioId;
  final DateTime? atualizadoEmEsperado;

  Map<String, dynamic> toJson() => {
    'id': patrimonioId,
    if (atualizadoEmEsperado != null)
      'atualizado_em': atualizadoEmEsperado!.toUtc().toIso8601String(),
  };
}

/// Novo estado de UM patrimônio efetivamente alterado pelo lote.
class ItemAjusteLoteAplicado {
  const ItemAjusteLoteAplicado({
    required this.patrimonioId,
    required this.setorAtualId,
    required this.localizacaoAtualId,
    this.atualizadoEm,
  });

  factory ItemAjusteLoteAplicado.fromJson(Map<String, dynamic> json) {
    final atualizadoEm = json['atualizado_em'] as String?;
    return ItemAjusteLoteAplicado(
      patrimonioId: json['id'] as String,
      setorAtualId: json['setor_atual_id'] as String,
      localizacaoAtualId: json['localizacao_atual_id'] as String?,
      atualizadoEm: atualizadoEm == null ? null : DateTime.parse(atualizadoEm),
    );
  }

  final String patrimonioId;
  final String setorAtualId;
  final String? localizacaoAtualId;
  final DateTime? atualizadoEm;
}

/// Resultado tipado de `ajustar_patrimonios_admin_lote`.
class ResultadoAjusteLote {
  const ResultadoAjusteLote({
    required this.total,
    required this.alterados,
    required this.ignoradosJaIguais,
    required this.ids,
    this.itens = const [],
  });

  factory ResultadoAjusteLote.fromJson(Map<String, dynamic> json) {
    final itens = (json['itens'] as List<dynamic>? ?? const [])
        .map((e) => ItemAjusteLoteAplicado.fromJson(e as Map<String, dynamic>))
        .toList();
    return ResultadoAjusteLote(
      total: (json['total'] as num).toInt(),
      alterados: (json['alterados'] as num).toInt(),
      ignoradosJaIguais: (json['ignorados_ja_iguais'] as num).toInt(),
      ids: (json['ids'] as List<dynamic>? ?? const [])
          .map((e) => e as String)
          .toList(),
      itens: itens,
    );
  }

  final int total;
  final int alterados;
  final int ignoradosJaIguais;

  /// Ids dos patrimônios EFETIVAMENTE alterados (os já iguais ficam de fora).
  final List<String> ids;
  final List<ItemAjusteLoteAplicado> itens;
}
