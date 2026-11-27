import '../../../../core/utils/setor_display.dart';

/// Uma linha de auditoria de `public.patrimonio_ajustes_diretos` — gravada
/// automaticamente pelo servidor (`ajustar_patrimonio_admin`) a cada ajuste
/// direto de gerência/localização feito por um ADMIN, nunca pelo cliente.
///
/// Mesclado, pelo domínio de movimentações/SEI, na mesma linha do tempo do
/// histórico geral de um patrimônio — nunca uma seção isolada e nunca uma
/// movimentação de verdade (não há `movimentacao_id` aqui: este ajuste é
/// deliberadamente SEM o fluxo de movimentação/transferência/aceite/SEI).
class AjusteDiretoPatrimonio {
  const AjusteDiretoPatrimonio({
    required this.patrimonioId,
    this.numeroPatrimonioSnapshot,
    required this.realizadoPor,
    required this.realizadoEm,
    required this.setorAnteriorId,
    required this.setorAnteriorNome,
    required this.setorNovoId,
    required this.setorNovoNome,
    this.localizacaoAnteriorId,
    this.localizacaoAnteriorNome,
    this.localizacaoNovoId,
    this.localizacaoNovoNome,
    this.localizacaoAnteriorGerencia,
    this.localizacaoNovoGerencia,
    this.observacao,
  });

  factory AjusteDiretoPatrimonio.fromJson(Map<String, dynamic> json) {
    return AjusteDiretoPatrimonio(
      patrimonioId: json['patrimonio_id'] as String,
      numeroPatrimonioSnapshot: json['numero_patrimonio_snapshot'] as String?,
      realizadoPor: json['realizado_por'] as String,
      realizadoEm: DateTime.parse(json['realizado_em'] as String),
      setorAnteriorId: json['setor_anterior_id'] as String,
      setorAnteriorNome: json['setor_anterior_nome'] as String,
      setorNovoId: json['setor_novo_id'] as String,
      setorNovoNome: json['setor_novo_nome'] as String,
      localizacaoAnteriorId: json['localizacao_anterior_id'] as String?,
      localizacaoAnteriorNome: json['localizacao_anterior_nome'] as String?,
      localizacaoNovoId: json['localizacao_novo_id'] as String?,
      localizacaoNovoNome: json['localizacao_novo_nome'] as String?,
      // Gerência dona da localização, resolvida pelo ID gravado no evento
      // (embed `localizacoes!localizacao_*_id(setores(nome, sigla))`) — nunca
      // pelo nome, que se repete entre gerências. Sem ID ou sem embed: null.
      localizacaoAnteriorGerencia: gerenciaDaLocalizacao(json['localizacao_anterior'] as Map<String, dynamic>?),
      localizacaoNovoGerencia: gerenciaDaLocalizacao(json['localizacao_novo'] as Map<String, dynamic>?),
      observacao: json['observacao'] as String?,
    );
  }

  final String patrimonioId;

  /// Preservado BRUTO no momento do ajuste (nunca o valor atual, que pode
  /// ter mudado desde então por uma retificação/tombamento novo).
  final String? numeroPatrimonioSnapshot;
  final String realizadoPor;
  final DateTime realizadoEm;
  final String setorAnteriorId;
  final String setorAnteriorNome;
  final String setorNovoId;
  final String setorNovoNome;
  final String? localizacaoAnteriorId;
  final String? localizacaoAnteriorNome;
  final String? localizacaoNovoId;
  final String? localizacaoNovoNome;

  /// Sigla (ou nome) da gerência dona de cada localização, obtida pelo ID do
  /// evento. `null` quando o evento não tem ID de localização ou o dado não
  /// veio — o rótulo cai para só o nome, sem inventar associação.
  final String? localizacaoAnteriorGerencia;
  final String? localizacaoNovoGerencia;
  final String? observacao;

  /// "NOME · GERÊNCIA" (ver [rotuloLocalComGerencia]); o nome é o snapshot
  /// preservado no momento do ajuste.
  String? get localizacaoAnteriorRotulo =>
      rotuloLocalComGerencia(nome: localizacaoAnteriorNome, gerencia: localizacaoAnteriorGerencia);
  String? get localizacaoNovoRotulo =>
      rotuloLocalComGerencia(nome: localizacaoNovoNome, gerencia: localizacaoNovoGerencia);
}
