/// Modelos LOCAIS da conferência (persistidos no aparelho). Nada aqui é
/// "oficial": só o que o servidor aceitou conta no progresso (Fase 3).
library;

import '../../domain/conferencia_remoto.dart';

/// Estado de uma leitura NO APARELHO.
enum EstadoLeitura {
  /// Modo reservado: guardada na lista individual, ainda não solicitada.
  reservada,

  /// Pronta para envio (automático após confirmar; ou reservada já selecionada
  /// e que ainda não foi aceita). Inclui reenvios após falha de rede.
  aguardandoEnvio,

  /// Em trânsito (persistido ANTES do envio; após queda do app volta a
  /// [aguardandoEnvio] — o UUID é o mesmo, o servidor é idempotente).
  enviando,

  /// Aceita pelo servidor (resultado/aceite devolvidos).
  confirmada,

  /// O servidor já tinha esse UUID: resposta idempotente (conta como recebida).
  duplicada,

  /// O servidor REJEITOU (dado inválido/regra): não foi gravada; o usuário
  /// pode corrigir e reenviar, ou remover.
  requerAtencao,

  /// Aceita como evidência posterior (campanha já finalizada/cancelada...):
  /// preservada, mas NÃO conta no resultado.
  evidenciaPosterior,

  /// Descartada conscientemente pelo usuário (nunca enviada). Mantida no
  /// registro local apenas para auditoria do aparelho.
  descartada;

  static EstadoLeitura de(String? s) => EstadoLeitura.values.firstWhere(
    (e) => e.name == s,
    orElse: () => EstadoLeitura.aguardandoEnvio,
  );

  /// Já chegou ao servidor (aceita, duplicada ou evidência).
  bool get noServidor =>
      this == confirmada || this == duplicada || this == evidenciaPosterior;

  /// Pendente de decisão/envio no aparelho.
  bool get pendente =>
      this == reservada || this == aguardandoEnvio || this == enviando || this == requerAtencao;

  String get rotulo => switch (this) {
    reservada => 'Reservada',
    aguardandoEnvio => 'Aguardando envio',
    enviando => 'Enviando',
    confirmada => 'Confirmada pelo servidor',
    duplicada => 'Duplicada (idempotente)',
    requerAtencao => 'Requer atenção',
    evidenciaPosterior => 'Evidência posterior',
    descartada => 'Descartada',
  };
}

/// Resultado devolvido pelo servidor para a leitura (Fase 3).
const rotulosResultadoServidor = {
  'ENCONTRADO': 'Encontrado sem divergência',
  'DIVERGENTE_LOCALIZACAO': 'Encontrado em outra localização',
  'OUTRA_GERENCIA': 'Bem de outra gerência',
  'NAO_IDENTIFICADO': 'Não identificado',
  'FORA_DO_ESCOPO': 'Fora do escopo',
};

const rotulosConservacao = {
  'BOM': 'Bom',
  'REGULAR': 'Regular',
  'RUIM': 'Ruim',
  'POSSIVELMENTE_INSERVIVEL': 'Possivelmente inservível',
  'NAO_AVALIADO': 'Não avaliado',
};

class LeituraLocal {
  const LeituraLocal({
    required this.id,
    required this.sessaoId,
    required this.inventarioId,
    required this.userId,
    required this.tombamento,
    required this.metodo,
    required this.lidoEm,
    this.versaoEscopo,
    this.setorObservadoId,
    this.localizacaoObservadaId,
    this.observacao,
    this.estadoConservacao,
    this.justificativaConservacao,
    required this.estado,
    this.resultado,
    this.aceite,
    this.patrimonioId,
    this.versaoDefasada = false,
    this.conflito = false,
    this.tentativas = 0,
    this.ultimoErro,
    this.proximaTentativaEm,
    this.enviadaEm,
    this.infoNome,
    this.infoGerencia,
    this.infoLocalizacao,
    this.verificacao,
    this.reconferencia = false,
    this.revisaoConfirmada = false,
    this.origem,
    this.retidaMotivo,
  });

  final String id; // UUID estável (idempotência)
  final String sessaoId;
  final String inventarioId;
  final String userId;

  /// Tombamento EXATAMENTE como lido/digitado (trim apenas): zeros à esquerda
  /// e alfanuméricos preservados. Nunca normalizado aqui.
  final String tombamento;
  final String metodo; // CODIGO_BARRAS | MANUAL
  final DateTime lidoEm; // UTC
  final int? versaoEscopo;
  final String? setorObservadoId;
  final String? localizacaoObservadaId;
  final String? observacao;
  final String? estadoConservacao;
  final String? justificativaConservacao;
  final EstadoLeitura estado;

  // devolvido pelo servidor
  final String? resultado;
  final String? aceite;
  final String? patrimonioId;
  final bool versaoDefasada;
  final bool conflito;

  // controle de sincronização
  final int tentativas;
  final String? ultimoErro;
  final DateTime? proximaTentativaEm;
  final DateTime? enviadaEm;

  // informação de EXIBIÇÃO consultada no momento da leitura (não oficial)
  final String? infoNome;
  final String? infoGerencia;
  final String? infoLocalizacao;

  /// Resultado da checagem do tombamento no cadastro NO MOMENTO da captura (não oficial):
  /// `VERIFICADA` (existe no cadastro), `PENDENTE_VERIFICACAO` (sem conexão: não deu para checar),
  /// `NAO_LOCALIZADA` (a checagem terminou sem achar; registrada por decisão do usuário) ou `null`
  /// (leitura antiga/manual, sem checagem). Nunca contabiliza nada: o servidor é quem decide.
  final String? verificacao;

  /// Nova conferência DELIBERADA de um bem já registrado na sessão (gesto explícito do usuário).
  /// Como o valor foi capturado pela câmera: `OCR` (número impresso) ou `null` (código de barras/digitação).
  /// Leitura de origem OCR segue as MESMAS regras do scanner no portão de envio, mesmo gravada como MANUAL.
  final String? origem;

  final bool reconferencia;

  /// O usuário revisou uma leitura retida pela validação e mandou enviá-la mesmo assim.
  final bool revisaoConfirmada;

  /// Motivo pelo qual a validação local RETEVE esta leitura (`TOMBAMENTO_INVALIDO` ou
  /// `DUPLICADA_NA_SESSAO`). Retida = nunca enviada até o usuário decidir.
  final String? retidaMotivo;

  bool get retidaParaRevisao => retidaMotivo != null && !revisaoConfirmada;

  /// Pode ser EDITADA/REMOVIDA localmente? Só se o servidor com certeza NÃO a
  /// tem: nunca tentada, ou rejeitada explicitamente. Uma leitura já tentada
  /// (pode ter chegado e a resposta se perdido) NÃO pode ser alterada — o
  /// servidor mantém o conteúdo original (idempotência) e um sumiço local
  /// esconderia um evento oficial.
  bool get editavelOuRemovivel =>
      estado == EstadoLeitura.reservada && tentativas == 0 ||
      estado == EstadoLeitura.aguardandoEnvio && tentativas == 0 ||
      estado == EstadoLeitura.requerAtencao;

  LeituraLocal copyWith({
    EstadoLeitura? estado,
    String? observacao,
    String? estadoConservacao,
    String? justificativaConservacao,
    bool limparConservacao = false,
    String? resultado,
    String? aceite,
    String? patrimonioId,
    bool? versaoDefasada,
    bool? conflito,
    int? tentativas,
    String? ultimoErro,
    bool limparErro = false,
    DateTime? proximaTentativaEm,
    bool limparProxima = false,
    DateTime? enviadaEm,
    bool? revisaoConfirmada,
    String? retidaMotivo,
    bool limparRetida = false,
  }) => LeituraLocal(
    id: id,
    sessaoId: sessaoId,
    inventarioId: inventarioId,
    userId: userId,
    tombamento: tombamento,
    metodo: metodo,
    lidoEm: lidoEm,
    versaoEscopo: versaoEscopo,
    setorObservadoId: setorObservadoId,
    localizacaoObservadaId: localizacaoObservadaId,
    observacao: observacao ?? this.observacao,
    estadoConservacao: limparConservacao ? null : (estadoConservacao ?? this.estadoConservacao),
    justificativaConservacao: limparConservacao ? null : (justificativaConservacao ?? this.justificativaConservacao),
    estado: estado ?? this.estado,
    resultado: resultado ?? this.resultado,
    aceite: aceite ?? this.aceite,
    patrimonioId: patrimonioId ?? this.patrimonioId,
    versaoDefasada: versaoDefasada ?? this.versaoDefasada,
    conflito: conflito ?? this.conflito,
    tentativas: tentativas ?? this.tentativas,
    ultimoErro: limparErro ? null : (ultimoErro ?? this.ultimoErro),
    proximaTentativaEm: limparProxima ? null : (proximaTentativaEm ?? this.proximaTentativaEm),
    enviadaEm: enviadaEm ?? this.enviadaEm,
    infoNome: infoNome,
    infoGerencia: infoGerencia,
    infoLocalizacao: infoLocalizacao,
    verificacao: verificacao,
    reconferencia: reconferencia,
    origem: origem,
    revisaoConfirmada: revisaoConfirmada ?? this.revisaoConfirmada,
    retidaMotivo: limparRetida ? null : (retidaMotivo ?? this.retidaMotivo),
  );

  LeituraParaEnvio paraEnvio() => LeituraParaEnvio(
    id: id,
    tombamento: tombamento,
    metodo: metodo,
    lidoEm: lidoEm,
    versaoEscopo: versaoEscopo,
    setorObservadoId: setorObservadoId,
    localizacaoObservadaId: localizacaoObservadaId,
    estadoConservacao: estadoConservacao,
    justificativaConservacao: justificativaConservacao,
    observacao: observacao,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'sessaoId': sessaoId,
    'inventarioId': inventarioId,
    'userId': userId,
    'tombamento': tombamento,
    'metodo': metodo,
    'lidoEm': lidoEm.toUtc().toIso8601String(),
    'versaoEscopo': versaoEscopo,
    'setorObservadoId': setorObservadoId,
    'localizacaoObservadaId': localizacaoObservadaId,
    'observacao': observacao,
    'estadoConservacao': estadoConservacao,
    'justificativaConservacao': justificativaConservacao,
    'estado': estado.name,
    'resultado': resultado,
    'aceite': aceite,
    'patrimonioId': patrimonioId,
    'versaoDefasada': versaoDefasada,
    'conflito': conflito,
    'tentativas': tentativas,
    'ultimoErro': ultimoErro,
    'proximaTentativaEm': proximaTentativaEm?.toUtc().toIso8601String(),
    'enviadaEm': enviadaEm?.toUtc().toIso8601String(),
    'infoNome': infoNome,
    'infoGerencia': infoGerencia,
    'infoLocalizacao': infoLocalizacao,
    'verificacao': verificacao,
    'reconferencia': reconferencia,
    'origem': origem,
    'revisaoConfirmada': revisaoConfirmada,
    'retidaMotivo': retidaMotivo,
  };

  factory LeituraLocal.fromJson(Map<String, dynamic> j) => LeituraLocal(
    id: '${j['id']}',
    sessaoId: '${j['sessaoId']}',
    inventarioId: '${j['inventarioId']}',
    userId: '${j['userId']}',
    tombamento: '${j['tombamento']}',
    metodo: '${j['metodo']}',
    lidoEm: DateTime.parse('${j['lidoEm']}'),
    versaoEscopo: j['versaoEscopo'] as int?,
    setorObservadoId: j['setorObservadoId'] as String?,
    localizacaoObservadaId: j['localizacaoObservadaId'] as String?,
    observacao: j['observacao'] as String?,
    estadoConservacao: j['estadoConservacao'] as String?,
    justificativaConservacao: j['justificativaConservacao'] as String?,
    estado: EstadoLeitura.de(j['estado'] as String?),
    resultado: j['resultado'] as String?,
    aceite: j['aceite'] as String?,
    patrimonioId: j['patrimonioId'] as String?,
    versaoDefasada: j['versaoDefasada'] == true,
    conflito: j['conflito'] == true,
    tentativas: (j['tentativas'] as num?)?.toInt() ?? 0,
    ultimoErro: j['ultimoErro'] as String?,
    proximaTentativaEm: j['proximaTentativaEm'] == null ? null : DateTime.parse('${j['proximaTentativaEm']}'),
    enviadaEm: j['enviadaEm'] == null ? null : DateTime.parse('${j['enviadaEm']}'),
    infoNome: j['infoNome'] as String?,
    infoGerencia: j['infoGerencia'] as String?,
    infoLocalizacao: j['infoLocalizacao'] as String?,
    verificacao: j['verificacao'] as String?,
    reconferencia: j['reconferencia'] == true,
    origem: j['origem'] as String?,
    revisaoConfirmada: j['revisaoConfirmada'] == true,
    retidaMotivo: j['retidaMotivo'] as String?,
  );
}

/// Situação LOCAL da sessão. O servidor é a fonte do estado oficial.
enum EstadoSessaoLocal {
  /// Em uso no aparelho (aberta no servidor).
  ativa,

  /// Encerrada NO SERVIDOR; ainda há leituras locais a enviar.
  encerradaComPendencias,

  /// Encerrada no servidor e sem pendências locais.
  encerrada;

  static EstadoSessaoLocal de(String? s) =>
      EstadoSessaoLocal.values.firstWhere((e) => e.name == s, orElse: () => EstadoSessaoLocal.ativa);
}

class SessaoLocal {
  const SessaoLocal({
    required this.id,
    required this.inventarioId,
    required this.inventarioNome,
    required this.userId,
    this.userNome,
    required this.setorObservadoId,
    this.localizacaoId,
    this.localizacaoNome,
    required this.modoPesquisa,
    required this.modoEnvio,
    required this.iniciadaEm,
    this.encerradaEm,
    required this.estado,
    required this.politicaConservacao,
    required this.politicaFotos,
    this.versaoEscopoConhecida,
    this.statusCampanhaConhecido,
    this.pausada = false,
    this.bloqueioEnvio,
  });

  final String id; // UUID = id da sessão no servidor
  final String inventarioId;
  final String inventarioNome;
  final String userId;
  final String? userNome;
  final String setorObservadoId;
  final String? localizacaoId;
  final String? localizacaoNome;
  final String modoPesquisa; // SOMENTE_GERENCIA | GERAL
  final String modoEnvio; // AUTOMATICO | RESERVADO
  final DateTime iniciadaEm;
  final DateTime? encerradaEm;
  final EstadoSessaoLocal estado;
  final String politicaConservacao;
  final String politicaFotos;
  final int? versaoEscopoConhecida;
  final String? statusCampanhaConhecido;

  /// Pausa local da conferência (câmera parada); não é um estado do servidor.
  final bool pausada;

  /// Motivo pelo qual o ENVIO está travado (ex.: sem permissão); a leitura
  /// local continua possível.
  final String? bloqueioEnvio;

  bool get automatico => modoEnvio == 'AUTOMATICO';

  SessaoLocal copyWith({
    EstadoSessaoLocal? estado,
    DateTime? encerradaEm,
    int? versaoEscopoConhecida,
    String? statusCampanhaConhecido,
    bool? pausada,
    String? bloqueioEnvio,
    bool limparBloqueio = false,
  }) => SessaoLocal(
    id: id,
    inventarioId: inventarioId,
    inventarioNome: inventarioNome,
    userId: userId,
    userNome: userNome,
    setorObservadoId: setorObservadoId,
    localizacaoId: localizacaoId,
    localizacaoNome: localizacaoNome,
    modoPesquisa: modoPesquisa,
    modoEnvio: modoEnvio,
    iniciadaEm: iniciadaEm,
    encerradaEm: encerradaEm ?? this.encerradaEm,
    estado: estado ?? this.estado,
    politicaConservacao: politicaConservacao,
    politicaFotos: politicaFotos,
    versaoEscopoConhecida: versaoEscopoConhecida ?? this.versaoEscopoConhecida,
    statusCampanhaConhecido: statusCampanhaConhecido ?? this.statusCampanhaConhecido,
    pausada: pausada ?? this.pausada,
    bloqueioEnvio: limparBloqueio ? null : (bloqueioEnvio ?? this.bloqueioEnvio),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'inventarioId': inventarioId,
    'inventarioNome': inventarioNome,
    'userId': userId,
    'userNome': userNome,
    'setorObservadoId': setorObservadoId,
    'localizacaoId': localizacaoId,
    'localizacaoNome': localizacaoNome,
    'modoPesquisa': modoPesquisa,
    'modoEnvio': modoEnvio,
    'iniciadaEm': iniciadaEm.toUtc().toIso8601String(),
    'encerradaEm': encerradaEm?.toUtc().toIso8601String(),
    'estado': estado.name,
    'politicaConservacao': politicaConservacao,
    'politicaFotos': politicaFotos,
    'versaoEscopoConhecida': versaoEscopoConhecida,
    'statusCampanhaConhecido': statusCampanhaConhecido,
    'pausada': pausada,
    'bloqueioEnvio': bloqueioEnvio,
  };

  factory SessaoLocal.fromJson(Map<String, dynamic> j) => SessaoLocal(
    id: '${j['id']}',
    inventarioId: '${j['inventarioId']}',
    inventarioNome: '${j['inventarioNome']}',
    userId: '${j['userId']}',
    userNome: j['userNome'] as String?,
    setorObservadoId: '${j['setorObservadoId']}',
    localizacaoId: j['localizacaoId'] as String?,
    localizacaoNome: j['localizacaoNome'] as String?,
    modoPesquisa: '${j['modoPesquisa']}',
    modoEnvio: '${j['modoEnvio']}',
    iniciadaEm: DateTime.parse('${j['iniciadaEm']}'),
    encerradaEm: j['encerradaEm'] == null ? null : DateTime.parse('${j['encerradaEm']}'),
    estado: EstadoSessaoLocal.de(j['estado'] as String?),
    politicaConservacao: '${j['politicaConservacao'] ?? 'OPCIONAL'}',
    politicaFotos: '${j['politicaFotos'] ?? 'OPCIONAIS'}',
    versaoEscopoConhecida: j['versaoEscopoConhecida'] as int?,
    statusCampanhaConhecido: j['statusCampanhaConhecido'] as String?,
    pausada: j['pausada'] == true,
    bloqueioEnvio: j['bloqueioEnvio'] as String?,
  );
}

/// Contagens exibidas na tela de conferência.
class ContagemSessao {
  const ContagemSessao({
    required this.total,
    required this.confirmadas,
    required this.reservadas,
    required this.pendentesSincronizacao,
    required this.requerAtencao,
    required this.evidenciasPosteriores,
    required this.divergencias,
  });

  final int total; // exclui descartadas
  final int confirmadas; // confirmada + duplicada (aceitas pelo servidor)
  final int reservadas;
  final int pendentesSincronizacao; // aguardandoEnvio + enviando
  final int requerAtencao;
  final int evidenciasPosteriores;
  final int divergencias; // aceitas com resultado ≠ ENCONTRADO

  /// Total de leituras ainda só no aparelho.
  int get soNoAparelho => reservadas + pendentesSincronizacao + requerAtencao;

  factory ContagemSessao.de(Iterable<LeituraLocal> leituras) {
    var total = 0, conf = 0, res = 0, pend = 0, atencao = 0, evid = 0, div = 0;
    for (final l in leituras) {
      if (l.estado == EstadoLeitura.descartada) continue;
      total++;
      switch (l.estado) {
        case EstadoLeitura.confirmada:
        case EstadoLeitura.duplicada:
          conf++;
          if (l.resultado != null && l.resultado != 'ENCONTRADO') div++;
        case EstadoLeitura.evidenciaPosterior:
          evid++;
        case EstadoLeitura.reservada:
          res++;
        case EstadoLeitura.aguardandoEnvio:
        case EstadoLeitura.enviando:
          pend++;
        case EstadoLeitura.requerAtencao:
          atencao++;
        case EstadoLeitura.descartada:
          break;
      }
    }
    return ContagemSessao(
      total: total,
      confirmadas: conf,
      reservadas: res,
      pendentesSincronizacao: pend,
      requerAtencao: atencao,
      evidenciasPosteriores: evid,
      divergencias: div,
    );
  }
}
