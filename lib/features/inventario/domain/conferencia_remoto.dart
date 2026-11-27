/// Contratos REMOTOS da conferência (Fase 3 do banco): formato real de
/// `abrir_sessao_inventario` e `enviar_leituras_inventario`.
library;

import '../../../core/errors/app_exception.dart';

int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
String? _sn(Object? v) => v?.toString();

/// Campanha SUSPENSA recusa o lote inteiro (55000 / `INVENTARIO_SUSPENSO`):
/// o dispositivo mantém os dados locais e tenta de novo depois.
class InventarioSuspensoException extends AppException {
  const InventarioSuspensoException(super.message, {super.cause});
}

/// Sem conexão (ou serviço inalcançável): tentar de novo mais tarde.
class SemConexaoException extends AppException {
  const SemConexaoException(super.message, {super.cause});
}

class SessaoRemota {
  const SessaoRemota({required this.sessaoId, required this.status, required this.repetida});
  final String sessaoId;
  final String status;
  final bool repetida;

  factory SessaoRemota.fromJson(Map<String, dynamic> j) => SessaoRemota(
    sessaoId: '${j['sessao_id']}',
    status: '${j['status']}',
    repetida: j['repetida'] == true,
  );
}

/// Item enviado ao servidor (contrato: `id, tombamento, metodo, lido_em,
/// versao_escopo?, setor_observado_id?, localizacao_observada_id?,
/// estado_conservacao?, justificativa_conservacao?, observacao?`).
class LeituraParaEnvio {
  const LeituraParaEnvio({
    required this.id,
    required this.tombamento,
    required this.metodo,
    required this.lidoEm,
    this.versaoEscopo,
    this.setorObservadoId,
    this.localizacaoObservadaId,
    this.estadoConservacao,
    this.justificativaConservacao,
    this.observacao,
  });

  final String id;
  final String tombamento; // EXATAMENTE como lido (zeros preservados)
  final String metodo;
  final DateTime lidoEm;
  final int? versaoEscopo;
  final String? setorObservadoId;
  final String? localizacaoObservadaId;
  final String? estadoConservacao;
  final String? justificativaConservacao;
  final String? observacao;

  Map<String, Object?> toJson() => {
    'id': id,
    'tombamento': tombamento,
    'metodo': metodo,
    'lido_em': lidoEm.toUtc().toIso8601String(),
    if (versaoEscopo != null) 'versao_escopo': versaoEscopo,
    if (setorObservadoId != null) 'setor_observado_id': setorObservadoId,
    // `localizacao_observada_id` presente (mesmo nulo) = o servidor usa o valor
    // do item; ausente = usa o da sessão. Só enviamos quando há valor.
    if (localizacaoObservadaId != null) 'localizacao_observada_id': localizacaoObservadaId,
    if (estadoConservacao != null) 'estado_conservacao': estadoConservacao,
    if (justificativaConservacao != null) 'justificativa_conservacao': justificativaConservacao,
    if (observacao != null) 'observacao': observacao,
  };
}

/// Resultado de UM item do lote.
class ResultadoEnvioItem {
  const ResultadoEnvioItem({
    required this.id,
    required this.status,
    this.resultado,
    this.aceite,
    this.patrimonioId,
    this.versaoEscopoRecebimento,
    this.versaoDefasada = false,
    this.conflito = false,
    this.motivo,
  });

  final String id;

  /// `ACEITA`, `DUPLICADA` ou `REJEITADA`.
  final String status;
  final String? resultado;
  final String? aceite;
  final String? patrimonioId;
  final int? versaoEscopoRecebimento;
  final bool versaoDefasada;
  final bool conflito;
  final String? motivo;

  bool get aceita => status == 'ACEITA';
  bool get duplicada => status == 'DUPLICADA';
  bool get rejeitada => status == 'REJEITADA';

  factory ResultadoEnvioItem.fromJson(Map<String, dynamic> j) => ResultadoEnvioItem(
    id: '${j['id']}',
    status: '${j['status']}',
    resultado: _sn(j['resultado']),
    aceite: _sn(j['aceite']),
    patrimonioId: _sn(j['patrimonio_id']),
    versaoEscopoRecebimento: j['versao_escopo_recebimento'] == null ? null : _i(j['versao_escopo_recebimento']),
    versaoDefasada: j['versao_defasada'] == true,
    conflito: j['conflito'] == true,
    motivo: _sn(j['motivo']),
  );
}

class ResultadoEnvioLote {
  const ResultadoEnvioLote({
    required this.recebidas,
    required this.aceitas,
    required this.duplicadas,
    required this.rejeitadas,
    required this.versaoEscopo,
    required this.statusInventario,
    required this.resultados,
  });

  final int recebidas;
  final int aceitas;
  final int duplicadas;
  final int rejeitadas;
  final int versaoEscopo;
  final String statusInventario;
  final List<ResultadoEnvioItem> resultados;

  factory ResultadoEnvioLote.fromJson(Map<String, dynamic> j) => ResultadoEnvioLote(
    recebidas: _i(j['recebidas']),
    aceitas: _i(j['aceitas']),
    duplicadas: _i(j['duplicadas']),
    rejeitadas: _i(j['rejeitadas']),
    versaoEscopo: _i(j['versao_escopo']),
    statusInventario: '${j['status_inventario'] ?? ''}',
    resultados: j['resultados'] is List
        ? (j['resultados'] as List)
              .map((e) => ResultadoEnvioItem.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList()
        : const [],
  );
}

/// Limite do contrato do banco por chamada de `enviar_leituras_inventario`.
const limiteLeiturasPorEnvio = 500;

class ResultadoRegistroEvidencia {
  const ResultadoRegistroEvidencia({required this.evidenciaId, required this.repetida, required this.posterior});
  final String evidenciaId;
  final bool repetida;
  final bool posterior;
  factory ResultadoRegistroEvidencia.fromJson(Map<String, dynamic> j) => ResultadoRegistroEvidencia(
    evidenciaId: '${j['evidencia_id']}',
    repetida: j['repetida'] == true,
    posterior: j['posterior'] == true,
  );
}
