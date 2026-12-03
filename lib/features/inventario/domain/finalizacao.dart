import 'tipo_documento.dart';

/// Estruturas da finalização, documentos e exceções (Fase 6C.3).
DateTime? _dt(Object? v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();

class VersaoDocumental {
  const VersaoDocumental({
    required this.documentoId,
    required this.revisao,
    required this.statusDocumento,
    required this.estadoAprovacao,
    required this.versaoAprovadaVigente,
    required this.integridadeConfirmada,
    required this.sha256,
    required this.resultadoHash,
    this.registradoEm,
    this.decididoEm,
    this.observacaoDecisao,
    this.natureza = naturezaNaoCertificado,
    this.dossieSha256,
    this.tipo = 'RELATORIO_GERAL',
  });
  static const naturezaOficial = 'OFICIAL_SERVIDOR';
  static const naturezaNaoCertificado = 'NAO_CERTIFICADO';
  final String documentoId;
  final int revisao;
  final String statusDocumento;
  final String estadoAprovacao;
  final bool versaoAprovadaVigente;
  final bool integridadeConfirmada;
  final String sha256;
  final String resultadoHash;
  final DateTime? registradoEm;
  final DateTime? decididoEm;
  final String? observacaoDecisao;

  /// OFICIAL_SERVIDOR = conteúdo GERADO PELO SERVIDOR a partir do dossiê congelado. Qualquer outra coisa
  /// (inclusive servidor antigo que não informa a natureza) é NÃO CERTIFICADA e nunca é decidível.
  final String natureza;

  /// Digest do dossiê congelado de que o documento oficial foi gerado.
  final String? dossieSha256;

  /// Código do tipo (`inventario_documentos.tipo`). A RPC de versões é consultada por tipo e não o devolve:
  /// o repositório o preenche com o tipo consultado. Padrão: RELATORIO_GERAL.
  final String tipo;

  /// Tipo conhecido; `null` se o servidor devolver um tipo que este aplicativo não conhece.
  TipoDocumentoInventario? get tipoDocumento => TipoDocumentoInventario.porCodigo(tipo);

  bool get oficial => natureza == naturezaOficial;

  /// Só o RELATÓRIO GERAL passa por aprovação institucional; JSON, TXT e caderno nunca são decididos.
  bool get aprovavel => tipoDocumento?.aprovavel ?? false;

  /// Só um documento OFICIAL, REGISTRADO e com integridade confirmada pode ser decidido (o banco revalida tudo).
  /// Além disso, só o relatório geral é decidível: exportações (JSON/TXT) não têm aprovação institucional.
  bool get decidivel => aprovavel && oficial && statusDocumento == 'REGISTRADO' && integridadeConfirmada;

  factory VersaoDocumental.fromJson(Map<String, dynamic> j) => VersaoDocumental(
    tipo: '${j['tipo'] ?? 'RELATORIO_GERAL'}',
    documentoId: '${j['documento_id']}',
    revisao: (j['revisao'] as num).toInt(),
    statusDocumento: '${j['status_documento']}',
    estadoAprovacao: '${j['estado_aprovacao'] ?? ''}',
    versaoAprovadaVigente: j['versao_aprovada_vigente'] == true,
    integridadeConfirmada: j['integridade_confirmada'] == true,
    sha256: '${j['sha256']}',
    resultadoHash: '${j['resultado_hash']}',
    registradoEm: _dt(j['registrado_em']),
    decididoEm: _dt(j['decidido_em']),
    observacaoDecisao: j['observacao_decisao'] as String?,
    natureza: j['natureza'] == VersaoDocumental.naturezaOficial ? VersaoDocumental.naturezaOficial : VersaoDocumental.naturezaNaoCertificado,
    dossieSha256: j['dossie_sha256'] as String?,
  );
}

/// Resposta da Edge Function de registro (hash calculado NO BACKEND).
class DocumentoRegistrado {
  const DocumentoRegistrado({
    required this.documentoId,
    required this.revisao,
    required this.sha256,
    required this.confirmado,
    required this.repetida,
    this.natureza = VersaoDocumental.naturezaNaoCertificado,
  });
  final String documentoId;
  final int revisao;
  final String sha256;
  final bool confirmado;
  final bool repetida;
  final String natureza;

  bool get oficial => natureza == VersaoDocumental.naturezaOficial;

  factory DocumentoRegistrado.fromJson(Map<String, dynamic> j) => DocumentoRegistrado(
    documentoId: '${j['documento_id']}',
    revisao: (j['revisao'] as num?)?.toInt() ?? 0,
    sha256: '${j['sha256'] ?? ''}',
    confirmado: j['confirmado'] == true,
    repetida: j['repetida'] == true,
    natureza: j['natureza'] == VersaoDocumental.naturezaOficial ? VersaoDocumental.naturezaOficial : VersaoDocumental.naturezaNaoCertificado,
  );
}

class ExcecaoBloqueio {
  const ExcecaoBloqueio({
    required this.id,
    required this.justificativa,
    required this.criadoEm,
    required this.validoAte,
    required this.usos,
    this.adminId,
  });
  final String id;
  final String justificativa;
  final DateTime? criadoEm;
  final DateTime? validoAte;
  final int usos;
  final String? adminId;
  bool vigente(DateTime agora) => validoAte != null && validoAte!.isAfter(agora);

  factory ExcecaoBloqueio.fromJson(Map<String, dynamic> j) {
    final u = j['inventario_excecoes_uso'];
    var usos = 0;
    if (u is List && u.isNotEmpty && u.first is Map) usos = ((u.first as Map)['count'] as num?)?.toInt() ?? 0;
    return ExcecaoBloqueio(
      id: '${j['id']}',
      justificativa: '${j['justificativa']}',
      criadoEm: _dt(j['criado_em']),
      validoAte: _dt(j['valido_ate']),
      usos: usos,
      adminId: j['admin_id'] as String?,
    );
  }
}
