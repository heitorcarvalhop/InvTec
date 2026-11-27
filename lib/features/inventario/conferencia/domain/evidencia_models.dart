/// Evidências fotográficas LOCAIS (Fase 6C.1). A imagem fica cifrada no aparelho;
/// só vira evidência oficial depois que o servidor CONFIRMA o registro.
library;

const tiposEvidencia = {
  'ETIQUETA': 'Etiqueta de tombamento',
  'EQUIPAMENTO': 'Equipamento (visão geral)',
  'DANO': 'Dano ou ocorrência',
  'OUTRA': 'Outra',
};

/// Limites (alinhados ao banco: 5 por leitura, 8 MB, só jpeg/png/webp).
const maxEvidenciasPorLeitura = 5;
const maxBytesEvidencia = 8 * 1024 * 1024;
const mimesEvidencia = {'image/jpeg', 'image/png', 'image/webp'};

enum EstadoEvidencia {
  /// Guardada (cifrada) no aparelho, ainda não enviada.
  pendente,

  /// Upload/registro em andamento (persistido ANTES; após queda volta a [pendente]).
  enviando,

  /// Arquivo no Storage, mas o registro no servidor ainda não foi confirmado
  /// (upload incompleto do ponto de vista do inventário).
  arquivoEnviado,

  /// Registro confirmado pelo servidor.
  confirmada,

  /// Rejeitada/ilegível: exige ação (não é apagada).
  requerAtencao;

  static EstadoEvidencia de(String? s) =>
      EstadoEvidencia.values.firstWhere((e) => e.name == s, orElse: () => EstadoEvidencia.pendente);

  bool get naoConfirmada => this != confirmada;

  String get rotulo => switch (this) {
    EstadoEvidencia.pendente => 'Foto pendente de envio',
    EstadoEvidencia.enviando => 'Enviando foto',
    EstadoEvidencia.arquivoEnviado => 'Upload incompleto (aguardando registro)',
    EstadoEvidencia.confirmada => 'Foto confirmada pelo servidor',
    EstadoEvidencia.requerAtencao => 'Foto requer atenção',
  };
}

class EvidenciaLocal {
  const EvidenciaLocal({
    required this.id,
    required this.leituraId,
    required this.sessaoId,
    required this.inventarioId,
    required this.userId,
    required this.tipo,
    required this.mime,
    required this.tamanhoBytes,
    required this.sha256,
    this.observacao,
    required this.criadaEm,
    this.estado = EstadoEvidencia.pendente,
    this.tentativas = 0,
    this.ultimoErro,
    this.proximaTentativaEm,
    this.posterior = false,
    this.bytesRetidos = true,
  });

  final String id; // UUID estável (idempotência)
  final String leituraId;
  final String sessaoId;
  final String inventarioId;
  final String userId;
  final String tipo;
  final String mime;
  final int tamanhoBytes;
  final String sha256;
  final String? observacao;
  final DateTime criadaEm;
  final EstadoEvidencia estado;
  final int tentativas;
  final String? ultimoErro;
  final DateTime? proximaTentativaEm;
  final bool posterior;

  /// `false` depois da limpeza segura dos bytes locais (só após confirmação).
  final bool bytesRetidos;

  String get extensao => switch (mime) {
    'image/png' => 'png',
    'image/webp' => 'webp',
    _ => 'jpg',
  };

  /// Caminho DETERMINÍSTICO no bucket (o servidor recalcula e confere):
  /// `<inventario>/<leitura>/<evidencia>.<ext>`.
  String get caminho => '$inventarioId/$leituraId/$id.$extensao';

  EvidenciaLocal copyWith({
    EstadoEvidencia? estado,
    int? tentativas,
    String? ultimoErro,
    bool limparErro = false,
    DateTime? proximaTentativaEm,
    bool limparProxima = false,
    bool? posterior,
    bool? bytesRetidos,
    String? observacao,
  }) => EvidenciaLocal(
    id: id,
    leituraId: leituraId,
    sessaoId: sessaoId,
    inventarioId: inventarioId,
    userId: userId,
    tipo: tipo,
    mime: mime,
    tamanhoBytes: tamanhoBytes,
    sha256: sha256,
    observacao: observacao ?? this.observacao,
    criadaEm: criadaEm,
    estado: estado ?? this.estado,
    tentativas: tentativas ?? this.tentativas,
    ultimoErro: limparErro ? null : (ultimoErro ?? this.ultimoErro),
    proximaTentativaEm: limparProxima ? null : (proximaTentativaEm ?? this.proximaTentativaEm),
    posterior: posterior ?? this.posterior,
    bytesRetidos: bytesRetidos ?? this.bytesRetidos,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'leituraId': leituraId,
    'sessaoId': sessaoId,
    'inventarioId': inventarioId,
    'userId': userId,
    'tipo': tipo,
    'mime': mime,
    'tamanhoBytes': tamanhoBytes,
    'sha256': sha256,
    'observacao': observacao,
    'criadaEm': criadaEm.toUtc().toIso8601String(),
    'estado': estado.name,
    'tentativas': tentativas,
    'ultimoErro': ultimoErro,
    'proximaTentativaEm': proximaTentativaEm?.toUtc().toIso8601String(),
    'posterior': posterior,
    'bytesRetidos': bytesRetidos,
  };

  factory EvidenciaLocal.fromJson(Map<String, dynamic> j) => EvidenciaLocal(
    id: '${j['id']}',
    leituraId: '${j['leituraId']}',
    sessaoId: '${j['sessaoId']}',
    inventarioId: '${j['inventarioId']}',
    userId: '${j['userId']}',
    tipo: '${j['tipo']}',
    mime: '${j['mime']}',
    tamanhoBytes: (j['tamanhoBytes'] as num).toInt(),
    sha256: '${j['sha256']}',
    observacao: j['observacao'] as String?,
    criadaEm: DateTime.parse('${j['criadaEm']}'),
    estado: EstadoEvidencia.de(j['estado'] as String?),
    tentativas: (j['tentativas'] as num?)?.toInt() ?? 0,
    ultimoErro: j['ultimoErro'] as String?,
    proximaTentativaEm: j['proximaTentativaEm'] == null ? null : DateTime.parse('${j['proximaTentativaEm']}'),
    posterior: j['posterior'] == true,
    bytesRetidos: j['bytesRetidos'] != false,
  );
}

/// Os bytes cifrados de uma evidência não puderam ser lidos (arquivo ausente,
/// corrompido ou chave indisponível). Nunca é tratado como "apagar".
class EvidenciaIlegivelException implements Exception {
  const EvidenciaIlegivelException(this.id);
  final String id;
  @override
  String toString() => 'Arquivo da foto ilegível neste aparelho.';
}

/// Evidência no servidor (metadados de `inventario_listar_evidencias`).
class EvidenciaRemota {
  const EvidenciaRemota({
    required this.id,
    required this.leituraId,
    required this.tipo,
    required this.storagePath,
    required this.mime,
    required this.tamanhoBytes,
    this.observacao,
    required this.posterior,
    required this.leituraAnulada,
    this.tombamentoLido,
    this.registradaEm,
  });
  final String id;
  final String leituraId;
  final String tipo;
  final String storagePath;
  final String mime;
  final int tamanhoBytes;
  final String? observacao;
  final bool posterior;
  final bool leituraAnulada;
  final String? tombamentoLido;
  final DateTime? registradaEm;

  factory EvidenciaRemota.fromJson(Map<String, dynamic> j) => EvidenciaRemota(
    id: '${j['id']}',
    leituraId: '${j['leitura_id']}',
    tipo: '${j['tipo']}',
    storagePath: '${j['storage_path']}',
    mime: '${j['mime']}',
    tamanhoBytes: (j['tamanho_bytes'] as num).toInt(),
    observacao: j['observacao'] as String?,
    posterior: j['posterior'] == true,
    leituraAnulada: j['leitura_anulada'] == true,
    tombamentoLido: j['tombamento_lido'] as String?,
    registradaEm: j['registrada_em'] == null ? null : DateTime.tryParse('${j['registrada_em']}'),
  );
}

/// Exigência de evidência por patrimônio único (servidor: política da campanha).
class ExigenciaEvidencia {
  const ExigenciaEvidencia({
    required this.patrimonioId,
    required this.leituraId,
    this.numeroPatrimonio,
    required this.motivo,
    required this.temEvidencia,
    this.excecaoStatus,
  });
  final String patrimonioId;
  final String leituraId;
  final String? numeroPatrimonio;
  final String motivo;
  final bool temEvidencia;
  final String? excecaoStatus;

  bool get cumprida => temEvidencia || excecaoStatus == 'ACEITA';

  factory ExigenciaEvidencia.fromJson(Map<String, dynamic> j) => ExigenciaEvidencia(
    patrimonioId: '${j['patrimonio_id']}',
    leituraId: '${j['leitura_id']}',
    numeroPatrimonio: j['numero_patrimonio'] as String?,
    motivo: '${j['motivo']}',
    temEvidencia: j['tem_evidencia'] == true,
    excecaoStatus: j['excecao_status'] as String?,
  );
}
