/// Modelos tipados do módulo de Inventário (Fase 6A). Cada `fromJson`
/// espelha o formato REAL devolvido pelas RPCs/tabelas das migrations
/// `20261117100000` … `20261122100000` — ver `docs/inventario-patrimonial.md`.
library;

int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
String _s(Object? v) => v?.toString() ?? '';
String? _sn(Object? v) => v?.toString();
bool _b(Object? v) => v == true;
DateTime? _dt(Object? v) => v == null ? null : DateTime.tryParse(v.toString());
double? _dn(Object? v) => v == null ? null : double.tryParse('$v');
List<String> _ls(Object? v) =>
    v is List ? v.map((e) => e.toString()).toList() : const [];

// ---------------------------------------------------------------------------
// Estados e rótulos
// ---------------------------------------------------------------------------
class InventarioStatus {
  InventarioStatus._();
  static const emAndamento = 'EM_ANDAMENTO';
  static const suspenso = 'SUSPENSO';
  static const emConsolidacao = 'EM_CONSOLIDACAO';
  static const finalizado = 'FINALIZADO';
  static const aprovado = 'APROVADO';
  static const devolvido = 'DEVOLVIDO';
  static const cancelado = 'CANCELADO';

  static const _rotulos = {
    emAndamento: 'Em andamento',
    suspenso: 'Suspenso',
    emConsolidacao: 'Em consolidação',
    finalizado: 'Finalizado',
    aprovado: 'Aprovado',
    devolvido: 'Devolvido',
    cancelado: 'Cancelado',
  };

  static String rotulo(String s) => _rotulos[s] ?? s;

  /// Campanha que ainda aceita as operações normais de acompanhamento.
  static bool ativo(String s) =>
      s == emAndamento || s == suspenso || s == emConsolidacao;

  /// Resultados congelados (finalizado em diante, exceto cancelado).
  static bool congelado(String s) =>
      s == finalizado || s == aprovado || s == devolvido;
}

/// Status reais de `public.patrimonio_status` (critérios de inclusão).
const statusPatrimonioRotulos = {
  'DISPONIVEL': 'Disponível',
  'EM_USO': 'Em uso',
  'EMPRESTADO': 'Emprestado',
  'EM_MANUTENCAO': 'Em manutenção',
  'BAIXADO': 'Baixado',
};

const politicasFotos = {
  'OPCIONAIS': 'Fotografias opcionais',
  'OBRIGATORIAS_SITUACAO_PROBLEMATICA':
      'Obrigatórias em situações problemáticas',
  'OBRIGATORIAS_TODOS': 'Obrigatórias para todos os patrimônios',
};

const politicasConservacao = {
  'OPCIONAL': 'Avaliação opcional',
  'NAO_AVALIADO_COM_JUSTIFICATIVA':
      'Permitir "não avaliado" mediante justificativa',
  'OBRIGATORIA': 'Avaliação obrigatória',
};

const politicasAprovacao = {
  'EXIGE_OUTRO_APROVADOR': 'Exigir aprovador diferente de quem finalizou',
  'PERMITE_AUTOAPROVACAO': 'Permitir que a mesma pessoa finalize e aprove',
};

const funcoesEquipe = {
  'COORDENADOR': 'Coordenador',
  'CONFERENTE': 'Conferente',
  'REVISOR': 'Revisor',
  'APROVADOR': 'Aprovador',
};

const resultadosLeitura = {
  'ENCONTRADO': 'Encontrado',
  'DIVERGENTE_LOCALIZACAO': 'Localização divergente',
  'OUTRA_GERENCIA': 'Outra gerência',
  'NAO_IDENTIFICADO': 'Não identificado',
  'FORA_DO_ESCOPO': 'Fora do escopo',
};

const tiposDivergencia = {
  'LOCALIZACAO_DIVERGENTE': 'Localização divergente',
  'OUTRA_GERENCIA': 'Outra gerência',
  'NAO_IDENTIFICADO': 'Etiqueta não identificada',
  'FORA_DO_ESCOPO': 'Fora do escopo',
  'CONFLITO_ENTRE_CONFERENCIAS': 'Conflito entre conferências',
};

const statusDivergencia = {
  'PENDENTE': 'Pendente de revisão',
  'ENCAMINHADA': 'Em análise (encaminhada)',
  'CONFIRMADA': 'Confirmada',
  'DESCARTADA': 'Descartada',
};

// ---------------------------------------------------------------------------
// Campanha
// ---------------------------------------------------------------------------
class Inventario {
  const Inventario({
    required this.id,
    required this.nome,
    required this.exercicio,
    required this.identificacao,
    this.descricao,
    required this.setorId,
    required this.periodoInicio,
    required this.periodoFim,
    required this.dataReferencia,
    required this.status,
    required this.criteriosStatus,
    required this.versaoEscopoAtual,
    required this.politicaFotos,
    required this.politicaConservacao,
    required this.politicaAprovacao,
    required this.criadoEm,
  });

  final String id;
  final String nome;
  final int exercicio;
  final String identificacao;
  final String? descricao;
  final String setorId;
  final DateTime? periodoInicio;
  final DateTime? periodoFim;
  final DateTime? dataReferencia;
  final String status;
  final List<String> criteriosStatus;
  final int versaoEscopoAtual;
  final String politicaFotos;
  final String politicaConservacao;
  final String politicaAprovacao;
  final DateTime? criadoEm;

  factory Inventario.fromJson(Map<String, dynamic> j) => Inventario(
    id: _s(j['id']),
    nome: _s(j['nome']),
    exercicio: _i(j['exercicio']),
    identificacao: _s(j['identificacao']),
    descricao: _sn(j['descricao']),
    setorId: _s(j['setor_id']),
    periodoInicio: _dt(j['periodo_inicio']),
    periodoFim: _dt(j['periodo_fim']),
    dataReferencia: _dt(j['data_referencia']),
    status: _s(j['status']),
    criteriosStatus: _ls(j['criterios_status']),
    versaoEscopoAtual: _i(j['versao_escopo_atual']),
    politicaFotos: _s(j['politica_fotos']),
    politicaConservacao: _s(j['politica_conservacao']),
    politicaAprovacao: _s(j['politica_aprovacao']),
    criadoEm: _dt(j['criado_em']),
  );
}

// ---------------------------------------------------------------------------
// Indicadores e acompanhamento (Fases 3–5)
// ---------------------------------------------------------------------------
class InventarioIndicadores {
  const InventarioIndicadores({
    required this.status,
    required this.versaoEscopo,
    required this.previstos,
    required this.encontradosUnicos,
    required this.encontradosSemDivergencia,
    required this.encontradosComDivergencia,
    required this.pendentesConferencia,
    this.percentualConferido,
    required this.divergenciasPendentesRevisao,
    required this.divergenciasEmAnalise,
    required this.divergenciasConfirmadas,
    required this.ocorrenciasOutraGerencia,
    required this.ocorrenciasForaDoEscopo,
    required this.naoIdentificados,
    required this.evidenciasPosteriores,
    required this.leiturasValidas,
    required this.leiturasAnuladas,
    required this.sessoesAbertas,
    required this.sessoesEncerradas,
  });

  final String status;
  final int versaoEscopo;
  final int previstos;
  final int encontradosUnicos;
  final int encontradosSemDivergencia;
  final int encontradosComDivergencia;
  final int pendentesConferencia;
  final double? percentualConferido;

  /// "Em análise" = divergências ENCAMINHADAS (contrato da Fase 5).
  final int divergenciasPendentesRevisao;
  final int divergenciasEmAnalise;
  final int divergenciasConfirmadas;
  final int ocorrenciasOutraGerencia;
  final int ocorrenciasForaDoEscopo;
  final int naoIdentificados;
  final int evidenciasPosteriores;
  final int leiturasValidas;
  final int leiturasAnuladas;
  final int sessoesAbertas;
  final int sessoesEncerradas;

  factory InventarioIndicadores.fromJson(Map<String, dynamic> j) =>
      InventarioIndicadores(
        status: _s(j['status']),
        versaoEscopo: _i(j['versao_escopo']),
        previstos: _i(j['previstos']),
        encontradosUnicos: _i(j['encontrados_unicos']),
        encontradosSemDivergencia: _i(j['encontrados_sem_divergencia']),
        encontradosComDivergencia: _i(j['encontrados_com_divergencia']),
        pendentesConferencia: _i(j['pendentes_conferencia']),
        percentualConferido: _dn(j['percentual_conferido']),
        divergenciasPendentesRevisao: _i(j['divergencias_pendentes_revisao']),
        divergenciasEmAnalise: _i(j['divergencias_em_analise']),
        divergenciasConfirmadas: _i(j['divergencias_confirmadas']),
        ocorrenciasOutraGerencia: _i(j['ocorrencias_outra_gerencia']),
        ocorrenciasForaDoEscopo: _i(j['ocorrencias_fora_do_escopo']),
        naoIdentificados: _i(j['nao_identificados']),
        evidenciasPosteriores: _i(j['evidencias_posteriores']),
        leiturasValidas: _i(j['leituras_validas']),
        leiturasAnuladas: _i(j['leituras_anuladas']),
        sessoesAbertas: _i(j['sessoes_abertas']),
        sessoesEncerradas: _i(j['sessoes_encerradas']),
      );
}

class ProgressoLocalizacao {
  const ProgressoLocalizacao({
    this.localizacaoId,
    required this.nome,
    required this.previstos,
    required this.encontrados,
    required this.comDivergencia,
    required this.pendentes,
  });
  final String? localizacaoId;
  final String nome;
  final int previstos;
  final int encontrados;
  final int comDivergencia;
  final int pendentes;

  double get fracao => previstos == 0 ? 0 : encontrados / previstos;

  factory ProgressoLocalizacao.fromJson(Map<String, dynamic> j) =>
      ProgressoLocalizacao(
        localizacaoId: _sn(j['localizacao_id']),
        nome: _s(j['localizacao_nome']),
        previstos: _i(j['previstos']),
        encontrados: _i(j['encontrados']),
        comDivergencia: _i(j['com_divergencia']),
        pendentes: _i(j['pendentes']),
      );
}

class SessaoResumo {
  const SessaoResumo({
    required this.sessaoId,
    required this.userId,
    this.funcionario,
    required this.status,
    required this.modoEnvio,
    required this.modoPesquisa,
    this.iniciadaEm,
    this.encerradaEm,
    required this.leiturasEnviadas,
    required this.leiturasValidas,
    required this.patrimoniosDistintos,
    required this.ocorrencias,
    this.ultimaLeituraEm,
  });
  final String sessaoId;
  final String userId;
  final String? funcionario;
  final String status;
  final String modoEnvio;
  final String modoPesquisa;
  final DateTime? iniciadaEm;
  final DateTime? encerradaEm;
  final int leiturasEnviadas;
  final int leiturasValidas;
  final int patrimoniosDistintos;
  final int ocorrencias;
  final DateTime? ultimaLeituraEm;

  bool get aberta => status == 'ABERTA';

  factory SessaoResumo.fromJson(Map<String, dynamic> j) => SessaoResumo(
    sessaoId: _s(j['sessao_id']),
    userId: _s(j['user_id']),
    funcionario: _sn(j['funcionario']),
    status: _s(j['status']),
    modoEnvio: _s(j['modo_envio']),
    modoPesquisa: _s(j['modo_pesquisa']),
    iniciadaEm: _dt(j['iniciada_em']),
    encerradaEm: _dt(j['encerrada_em']),
    leiturasEnviadas: _i(j['leituras_enviadas']),
    leiturasValidas: _i(j['leituras_validas']),
    patrimoniosDistintos: _i(j['patrimonios_distintos']),
    ocorrencias: _i(j['ocorrencias']),
    ultimaLeituraEm: _dt(j['ultima_leitura_em']),
  );
}

/// Série temporal com as DUAS visões, sempre rotuladas (Fase 5):
/// *época* (o que se sabia naquele momento) × *reprocessado* (com as
/// anulações de hoje). Nunca apresentar uma como se fosse a outra.
class PontoEvolucaoConferencia {
  const PontoEvolucaoConferencia({
    required this.periodo,
    required this.leiturasValidasEpoca,
    required this.acumuladoEpoca,
    required this.leiturasValidasReprocessado,
    required this.novosReprocessado,
    required this.acumuladoReprocessado,
  });
  final DateTime? periodo;
  final int leiturasValidasEpoca;
  final int acumuladoEpoca;
  final int leiturasValidasReprocessado;
  final int novosReprocessado;
  final int acumuladoReprocessado;

  factory PontoEvolucaoConferencia.fromJson(Map<String, dynamic> j) =>
      PontoEvolucaoConferencia(
        periodo: _dt(j['periodo']),
        leiturasValidasEpoca: _i(j['leituras_validas_epoca']),
        acumuladoEpoca: _i(j['acumulado_encontrados_epoca']),
        leiturasValidasReprocessado: _i(j['leituras_validas_reprocessado']),
        novosReprocessado: _i(j['novos_encontrados_reprocessado']),
        acumuladoReprocessado: _i(j['acumulado_encontrados_reprocessado']),
      );
}

class VersaoEscopoEvolucao {
  const VersaoEscopoEvolucao({
    required this.versao,
    required this.vigente,
    this.criadoEm,
    this.justificativa,
    required this.criteriosStatus,
    required this.adicionados,
    required this.retirados,
    required this.previstos,
    required this.encontradosEpoca,
    this.percentualEpoca,
    required this.encontradosReprocessado,
    this.percentualReprocessado,
  });
  final int versao;
  final bool vigente;
  final DateTime? criadoEm;
  final String? justificativa;
  final List<String> criteriosStatus;
  final int adicionados;
  final int retirados;
  final int previstos;
  final int encontradosEpoca;
  final double? percentualEpoca;
  final int encontradosReprocessado;
  final double? percentualReprocessado;

  factory VersaoEscopoEvolucao.fromJson(Map<String, dynamic> j) =>
      VersaoEscopoEvolucao(
        versao: _i(j['versao']),
        vigente: _b(j['vigente']),
        criadoEm: _dt(j['criado_em']),
        justificativa: _sn(j['justificativa']),
        criteriosStatus: _ls(j['criterios_status']),
        adicionados: _i(j['adicionados']),
        retirados: _i(j['retirados']),
        previstos: _i(j['previstos']),
        encontradosEpoca: _i(j['encontrados_epoca']),
        percentualEpoca: _dn(j['percentual_epoca']),
        encontradosReprocessado: _i(j['encontrados_reprocessado']),
        percentualReprocessado: _dn(j['percentual_reprocessado']),
      );
}

// ---------------------------------------------------------------------------
// Listagens paginadas por cursor (timestamps mantidos como TEXTO original)
// ---------------------------------------------------------------------------
class Pagina<T> {
  const Pagina(this.itens, {required this.temMais});
  final List<T> itens;
  final bool temMais;
}

class LeituraItem {
  const LeituraItem({
    required this.id,
    required this.sessaoId,
    required this.userId,
    required this.tombamentoLido,
    this.patrimonioId,
    required this.resultado,
    required this.aceite,
    required this.metodo,
    this.lidoEm,
    required this.recebidoEmCursor,
    this.estadoConservacao,
    this.versaoEscopoDispositivo,
    required this.versaoEscopoRecebimento,
    required this.anulada,
  });
  final String id;
  final String sessaoId;
  final String userId;
  final String tombamentoLido;
  final String? patrimonioId;
  final String resultado;
  final String aceite;
  final String metodo;
  final DateTime? lidoEm;

  /// Valor EXATO devolvido pelo servidor (microssegundos). É o cursor da
  /// próxima página: nunca converter para `DateTime`.
  final String recebidoEmCursor;
  final String? estadoConservacao;
  final int? versaoEscopoDispositivo;
  final int versaoEscopoRecebimento;
  final bool anulada;

  bool get evidenciaPosterior => aceite == 'EVIDENCIA_POSTERIOR';

  factory LeituraItem.fromJson(Map<String, dynamic> j) => LeituraItem(
    id: _s(j['id']),
    sessaoId: _s(j['sessao_id']),
    userId: _s(j['user_id']),
    tombamentoLido: _s(j['tombamento_lido']),
    patrimonioId: _sn(j['patrimonio_id']),
    resultado: _s(j['resultado']),
    aceite: _s(j['aceite']),
    metodo: _s(j['metodo']),
    lidoEm: _dt(j['lido_em']),
    recebidoEmCursor: _s(j['recebido_em']),
    estadoConservacao: _sn(j['estado_conservacao']),
    versaoEscopoDispositivo: j['versao_escopo_dispositivo'] == null
        ? null
        : _i(j['versao_escopo_dispositivo']),
    versaoEscopoRecebimento: _i(j['versao_escopo_recebimento']),
    anulada: _b(j['anulada']),
  );
}

class PendenteItem {
  const PendenteItem({
    required this.patrimonioId,
    this.numeroPatrimonio,
    this.descricao,
    this.tipoNome,
    this.marca,
    this.modelo,
    required this.status,
    this.localizacaoId,
    this.localizacaoNome,
    this.responsavelAtual,
    this.posseAtualNome,
  });
  final String patrimonioId;
  final String? numeroPatrimonio;
  final String? descricao;
  final String? tipoNome;
  final String? marca;
  final String? modelo;
  final String status;

  /// Localização da fotografia inicial: a gerência é resolvida POR ESTE ID (nunca pelo nome, que pode se repetir).
  final String? localizacaoId;
  final String? localizacaoNome;
  final String? responsavelAtual;
  final String? posseAtualNome;

  factory PendenteItem.fromJson(Map<String, dynamic> j) => PendenteItem(
    patrimonioId: _s(j['patrimonio_id']),
    numeroPatrimonio: _sn(j['numero_patrimonio']),
    descricao: _sn(j['descricao']),
    tipoNome: _sn(j['tipo_nome']),
    marca: _sn(j['marca']),
    modelo: _sn(j['modelo']),
    status: _s(j['status']),
    localizacaoId: _sn(j['localizacao_id']),
    localizacaoNome: _sn(j['localizacao_nome']),
    responsavelAtual: _sn(j['responsavel_atual']),
    posseAtualNome: _sn(j['posse_atual_nome']),
  );
}

class DivergenciaItem {
  const DivergenciaItem({
    required this.id,
    required this.tipo,
    required this.status,
    this.patrimonioId,
    required this.leituraId,
    this.detalhes = const {},
    required this.criadoEmCursor,
    this.revisadaEm,
    required this.leituraAnulada,
  });
  final String id;
  final String tipo;
  final String status;
  final String? patrimonioId;
  final String leituraId;
  final Map<String, dynamic> detalhes;
  final String criadoEmCursor;
  final DateTime? revisadaEm;
  final bool leituraAnulada;

  String? get tombamentoLido => _sn(detalhes['tombamento_lido']) ?? _sn(detalhes['tombamento']);
  bool get pendente => status == 'PENDENTE';

  factory DivergenciaItem.fromJson(Map<String, dynamic> j) => DivergenciaItem(
    id: _s(j['id']),
    tipo: _s(j['tipo']),
    status: _s(j['status']),
    patrimonioId: _sn(j['patrimonio_id']),
    leituraId: _s(j['leitura_id']),
    detalhes: j['detalhes'] is Map
        ? Map<String, dynamic>.from(j['detalhes'] as Map)
        : const {},
    criadoEmCursor: _s(j['criado_em']),
    revisadaEm: _dt(j['revisada_em']),
    leituraAnulada: _b(j['leitura_anulada']),
  );
}

// ---------------------------------------------------------------------------
// Administração
// ---------------------------------------------------------------------------
class EquipeMembro {
  const EquipeMembro({
    required this.id,
    required this.userId,
    required this.nome,
    required this.perfil,
    required this.funcao,
    required this.ativo,
  });
  final String id;
  final String userId;
  final String nome;
  final String perfil;
  final String funcao;
  final bool ativo;

  factory EquipeMembro.fromJson(Map<String, dynamic> j) => EquipeMembro(
    id: _s(j['id']),
    userId: _s(j['user_id']),
    nome: _s(j['nome']),
    perfil: _s(j['perfil']),
    funcao: _s(j['funcao']),
    ativo: _b(j['ativo']),
  );
}

class CandidatoEquipe {
  const CandidatoEquipe({
    required this.userId,
    required this.nome,
    required this.perfil,
  });
  final String userId;
  final String nome;
  final String perfil;

  /// Revisor e aprovador exigem ADMIN/GESTOR (regra do banco).
  bool get podeRevisarOuAprovar => perfil == 'ADMIN' || perfil == 'GESTOR';

  factory CandidatoEquipe.fromJson(Map<String, dynamic> j) => CandidatoEquipe(
    userId: _s(j['user_id']),
    nome: _s(j['nome']),
    perfil: _s(j['perfil']),
  );
}

class BloqueioInventario {
  const BloqueioInventario({
    required this.id,
    required this.escopo,
    required this.ativo,
    this.justificativa,
    this.ativadoEm,
    this.suspensoEm,
    this.motivoSuspensao,
  });
  final String id;
  final String escopo;
  final bool ativo;
  final String? justificativa;
  final DateTime? ativadoEm;
  final DateTime? suspensoEm;
  final String? motivoSuspensao;

  bool get global => escopo == 'GLOBAL';

  factory BloqueioInventario.fromJson(Map<String, dynamic> j) =>
      BloqueioInventario(
        id: _s(j['id']),
        escopo: _s(j['escopo']),
        ativo: _b(j['ativo']),
        justificativa: _sn(j['justificativa']),
        ativadoEm: _dt(j['ativado_em']),
        suspensoEm: _dt(j['suspenso_em']),
        motivoSuspensao: _sn(j['motivo_suspensao']),
      );
}

class EventoInventario {
  const EventoInventario({
    required this.id,
    required this.tipo,
    this.detalhes = const {},
    this.realizadoEm,
  });
  final String id;
  final String tipo;
  final Map<String, dynamic> detalhes;
  final DateTime? realizadoEm;

  factory EventoInventario.fromJson(Map<String, dynamic> j) => EventoInventario(
    id: _s(j['id']),
    tipo: _s(j['tipo']),
    detalhes: j['detalhes'] is Map
        ? Map<String, dynamic>.from(j['detalhes'] as Map)
        : const {},
    realizadoEm: _dt(j['realizado_em']),
  );
}

class PreviaEscopo {
  const PreviaEscopo({
    required this.totalGerencia,
    required this.totalNoEscopo,
    required this.totalForaDoEscopo,
    required this.porStatus,
  });
  final int totalGerencia;
  final int totalNoEscopo;
  final int totalForaDoEscopo;
  final Map<String, int> porStatus;

  factory PreviaEscopo.fromJson(Map<String, dynamic> j) => PreviaEscopo(
    totalGerencia: _i(j['total_gerencia']),
    totalNoEscopo: _i(j['total_no_escopo']),
    totalForaDoEscopo: _i(j['total_fora_do_escopo']),
    porStatus: j['por_status_na_gerencia'] is Map
        ? (j['por_status_na_gerencia'] as Map).map((k, v) => MapEntry('$k', _i(v)))
        : const {},
  );
}

class PreviaRevisaoEscopo {
  const PreviaRevisaoEscopo({
    required this.versaoAtual,
    required this.adicionados,
    required this.retirados,
    required this.previstosApos,
  });
  final int versaoAtual;
  final int adicionados;
  final int retirados;
  final int previstosApos;

  factory PreviaRevisaoEscopo.fromJson(Map<String, dynamic> j) =>
      PreviaRevisaoEscopo(
        versaoAtual: _i(j['versao_atual']),
        adicionados: _i(j['adicionados']),
        retirados: _i(j['retirados']),
        previstosApos: _i(j['previstos_apos']),
      );
}

// ---------------------------------------------------------------------------
// Fechamento e documentos (SOMENTE LEITURA nesta fase)
// ---------------------------------------------------------------------------
class ProntidaoFinalizacao {
  const ProntidaoFinalizacao({
    required this.status,
    required this.podeFinalizarNormal,
    required this.motivosBloqueio,
    required this.sessoesAbertas,
    required this.leiturasPendentesDeclaradas,
    required this.divergenciasPendentesRevisao,
    required this.divergenciasEmAnalise,
    required this.avisoSincronizacao,
  });
  final String status;
  final bool podeFinalizarNormal;
  final List<String> motivosBloqueio;
  final int sessoesAbertas;
  final int leiturasPendentesDeclaradas;
  final int divergenciasPendentesRevisao;
  final int divergenciasEmAnalise;
  final String avisoSincronizacao;

  /// Espelha `v_bloqueada` de `finalizar_inventario`: sessão aberta, envio pendente declarado ou divergência
  /// pendente de revisão. Divergência "em análise" (encaminhada) NÃO conta. Só com pendências o servidor aceita a
  /// finalização EXCEPCIONAL; sem elas recusa (22023) e manda usar a normal.
  bool get temPendenciasTecnicas => sessoesAbertas > 0 || leiturasPendentesDeclaradas > 0 || divergenciasPendentesRevisao > 0;

  /// Campanha exige fotos e o armazenamento não pode verificá-las: o servidor recusa QUALQUER finalização (inclusive a excepcional).
  bool get evidenciaFotograficaIndisponivel => motivosBloqueio.contains('EVIDENCIA_FOTOGRAFICA_INDISPONIVEL');

  /// A finalização excepcional só é oferecida quando o servidor vai aceitá-la (ADMIN é verificado à parte).
  bool get podeFinalizarExcepcional => temPendenciasTecnicas && !evidenciaFotograficaIndisponivel;

  factory ProntidaoFinalizacao.fromJson(Map<String, dynamic> j) {
    final p = j['pendencias'] is Map
        ? Map<String, dynamic>.from(j['pendencias'] as Map)
        : <String, dynamic>{};
    return ProntidaoFinalizacao(
      status: _s(j['status']),
      podeFinalizarNormal: _b(j['pode_finalizar_normal']),
      motivosBloqueio: _ls(j['motivos_bloqueio']),
      sessoesAbertas: _i(p['sessoes_abertas']),
      leiturasPendentesDeclaradas: _i(p['leituras_pendentes_declaradas']),
      divergenciasPendentesRevisao: _i(p['divergencias_pendentes_revisao']),
      divergenciasEmAnalise: _i(p['divergencias_em_analise']),
      avisoSincronizacao: _s(j['aviso_sincronizacao']),
    );
  }
}

class ResultadoFinal {
  const ResultadoFinal({
    required this.tipoFinalizacao,
    this.finalizadoEm,
    required this.versaoEscopo,
    required this.hashResultado,
    this.ressalvas,
    required this.indicadores,
    required this.evidenciasPosteriores,
  });
  final String tipoFinalizacao;
  final DateTime? finalizadoEm;
  final int versaoEscopo;
  final String hashResultado;
  final String? ressalvas;
  final InventarioIndicadores indicadores;
  final int evidenciasPosteriores;

  factory ResultadoFinal.fromJson(Map<String, dynamic> j) => ResultadoFinal(
    tipoFinalizacao: _s(j['tipo_finalizacao']),
    finalizadoEm: _dt(j['finalizado_em']),
    versaoEscopo: _i(j['versao_escopo']),
    hashResultado: _s(j['hash_resultado']),
    ressalvas: _sn(j['ressalvas']),
    indicadores: InventarioIndicadores.fromJson(
      j['indicadores'] is Map
          ? Map<String, dynamic>.from(j['indicadores'] as Map)
          : const {},
    ),
    evidenciasPosteriores: _i(j['evidencias_posteriores_atuais']),
  );
}

/// Rótulos (PT-BR) dos códigos de falha devolvidos por
/// `inventario_verificar_integridade_resultado`. Código desconhecido é exibido
/// como tal: nunca é ignorado.
const rotulosFalhaIntegridade = {
  'HASH_DIVERGENTE': 'o hash recalculado a partir dos itens gravados não confere com o hash congelado',
  'ITENS_NAO_RECONCILIAM': 'os itens gravados não batem com os indicadores congelados',
  'ITENS_VERSAO_DIVERGENTE': 'há itens de outra versão do escopo',
  'EVENTO_FINALIZACAO_DIVERGENTE': 'o registro de finalização cita outro hash de resultado (ou não existe)',
  'DOCUMENTO_HASH_DIVERGENTE': 'um relatório registrado cita outro hash de resultado',
  'APROVACAO_HASH_DIVERGENTE': 'uma aprovação registrada cita outro hash de resultado',
  'SELO_DIVERGENTE':
      'o conteúdo do resultado (itens, setor, localização, conservação, justificativas ou ressalvas) difere do selo gravado na finalização',
  'SELO_AUSENTE': 'o resultado não tem o selo de integridade gravado na finalização',
  'RESULTADO_INEXISTENTE': 'o resultado congelado não existe',
};

/// Resposta da verificação de integridade do resultado congelado (somente
/// leitura no servidor). SÓ é "íntegro" quando o servidor disse explicitamente
/// `INTEGRO`, sem nenhuma falha e com o hash conferido; qualquer outra combinação
/// é "comprometido". Resposta malformada NÃO vira íntegro: lança
/// [FormatException] (o repositório a converte em falha de consulta).
class VerificacaoIntegridade {
  const VerificacaoIntegridade({
    required this.integro,
    required this.falhas,
    required this.hashGravado,
    required this.hashRecalculado,
    required this.itens,
    this.verificadoEm,
  });
  final bool integro;
  final List<String> falhas;
  final String hashGravado;
  final String? hashRecalculado;
  final int itens;
  final DateTime? verificadoEm;

  factory VerificacaoIntegridade.fromJson(Map<String, dynamic> j) {
    final falhas = j['falhas'];
    final estado = j['estado'];
    if (estado is! String || falhas is! List || j['integro'] is! bool || j['hash_confere'] is! bool) {
      throw const FormatException('Resposta de verificação de integridade inválida');
    }
    final lista = falhas.map((e) => '$e').toList();
    // `selo_confere` (selo v2: cobertura integral do conteúdo): quando o servidor o informa, precisa ser true.
    // Ausente = servidor sem o selo (versão anterior da migration): vale a verificação que ele faz.
    final seloOk = !j.containsKey('selo_confere') || j['selo_confere'] == true;
    final integro = estado == 'INTEGRO' && j['integro'] == true && lista.isEmpty && j['hash_confere'] == true && seloOk;
    return VerificacaoIntegridade(
      integro: integro,
      falhas: lista,
      hashGravado: _s(j['hash_gravado']),
      hashRecalculado: _sn(j['hash_recalculado']),
      itens: _i(j['itens']),
      verificadoEm: _dt(j['verificado_em']),
    );
  }
}

class SituacaoDocumental {
  const SituacaoDocumental({
    required this.totalVersoes,
    this.revisaoVigente,
    required this.haRevisaoPendente,
    this.revisaoPendente,
  });
  final int totalVersoes;
  final int? revisaoVigente;
  final bool haRevisaoPendente;
  final int? revisaoPendente;

  factory SituacaoDocumental.fromJson(Map<String, dynamic> j) {
    final v = j['versao_aprovada_vigente'];
    final p = j['revisao_pendente'];
    return SituacaoDocumental(
      totalVersoes: _i(j['total_versoes']),
      revisaoVigente: v is Map ? _i(v['revisao']) : null,
      haRevisaoPendente: _b(j['ha_revisao_pendente']),
      revisaoPendente: p is Map ? _i(p['revisao']) : null,
    );
  }
}

// ---------------------------------------------------------------------------
// Entrada: abertura de campanha
// ---------------------------------------------------------------------------
class IntegranteEquipeInput {
  const IntegranteEquipeInput({required this.userId, required this.funcao});
  final String userId;
  final String funcao;
  Map<String, String> toJson() => {'user_id': userId, 'funcao': funcao};
}

class NovoInventarioInput {
  const NovoInventarioInput({
    required this.nome,
    required this.exercicio,
    required this.identificacao,
    this.descricao,
    required this.setorId,
    required this.periodoInicio,
    required this.periodoFim,
    required this.dataReferencia,
    required this.criteriosStatus,
    required this.politicaFotos,
    required this.politicaConservacao,
    required this.politicaAprovacao,
    this.equipe = const [],
    this.bloqueio = 'NENHUM',
  });
  final String nome;
  final int exercicio;
  final String identificacao;
  final String? descricao;
  final String setorId;
  final DateTime periodoInicio;
  final DateTime periodoFim;
  final DateTime dataReferencia;
  final List<String> criteriosStatus;
  final String politicaFotos;
  final String politicaConservacao;
  final String politicaAprovacao;
  final List<IntegranteEquipeInput> equipe;

  /// `NENHUM`, `GERENCIA` ou `GLOBAL` — o bloqueio é ativado por RPC própria
  /// DEPOIS da abertura (a RPC de abertura não o recebe).
  final String bloqueio;
}

class ResultadoAberturaInventario {
  const ResultadoAberturaInventario({
    required this.inventarioId,
    required this.qtdPrevistos,
    this.avisoBloqueio,
  });
  final String inventarioId;
  final int qtdPrevistos;

  /// Preenchido quando a campanha foi criada mas o bloqueio pedido falhou.
  final String? avisoBloqueio;
}
