import 'dart:async';
import 'dart:typed_data';

import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_models.dart';
import 'package:invtec/features/inventario/domain/finalizacao.dart';
import 'package:invtec/features/inventario/domain/conferencia_remoto.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/domain/inventario_repository.dart';

/// Fake EM MEMÓRIA do repositório — usado SÓ em testes automatizados. Nenhuma
/// interface de produção usa isto: a integração real com o PostgreSQL de
/// homologação continua pendente.
class FakeInventarioRepository implements InventarioRepository {
  FakeInventarioRepository({
    List<Inventario>? campanhas,
    this.indicadoresDados,
    this.leituras = const [],
    this.pendentes = const [],
    this.divergencias = const [],
    List<EquipeMembro>? equipe,
    List<BloqueioInventario>? bloqueios,
    this.candidatos = const [],
    this.setPrevia,
    this.progresso = const [],
    this.versoes = const [],
    this.sessoes = const [],
    this.pontos = const [],
    this.prontidaoDada,
    this.resultadoFinalDado,
    this.situacaoDoc,
  }) : campanhas = campanhas ?? [],
       equipeAtual = equipe ?? [],
       bloqueiosAtuais = bloqueios ?? [];

  List<Inventario> campanhas;
  InventarioIndicadores? indicadoresDados;
  List<LeituraItem> leituras;
  List<PendenteItem> pendentes;
  List<DivergenciaItem> divergencias;
  List<EquipeMembro> equipeAtual;
  List<BloqueioInventario> bloqueiosAtuais;
  List<CandidatoEquipe> candidatos;
  PreviaEscopo? setPrevia;
  List<ProgressoLocalizacao> progresso;
  List<VersaoEscopoEvolucao> versoes;
  List<SessaoResumo> sessoes;
  List<PontoEvolucaoConferencia> pontos;
  ProntidaoFinalizacao? prontidaoDada;
  ResultadoFinal? resultadoFinalDado;
  SituacaoDocumental? situacaoDoc;

  /// Erro a lançar na PRÓXIMA operação de escrita (e depois limpa).
  Object? erroProximaEscrita;
  /// Erro permanente nas leituras (simula rede caída).
  Object? erroLeituras;

  // ---- registro de chamadas (para asserções)
  int indicadoresCalls = 0;
  int listarCalls = 0;
  final List<Map<String, Object?>> chamadasLeituras = [];
  final List<Map<String, Object?>> escritas = [];
  NovoInventarioInput? ultimaAbertura;

  final _mudancas = StreamController<void>.broadcast();
  int observarCalls = 0;
  void emitirMudanca() => _mudancas.add(null);

  void _checarLeitura() {
    if (erroLeituras != null) throw erroLeituras!;
  }

  void _checarEscrita(String nome, Map<String, Object?> dados) {
    escritas.add({'op': nome, ...dados});
    final e = erroProximaEscrita;
    if (e != null) {
      erroProximaEscrita = null;
      throw e;
    }
  }

  @override
  Future<List<Inventario>> listarInventarios() async {
    listarCalls++;
    _checarLeitura();
    return campanhas;
  }

  @override
  Future<Inventario> buscarInventario(String id) async {
    _checarLeitura();
    return campanhas.firstWhere((c) => c.id == id, orElse: () => throw const AppException('Inventário não encontrado.'));
  }

  @override
  Future<InventarioIndicadores> indicadores(String id) async {
    indicadoresCalls++;
    _checarLeitura();
    return indicadoresDados ?? indicadoresVazio();
  }

  @override
  Future<List<ProgressoLocalizacao>> progressoPorLocalizacao(String id) async => progresso;

  @override
  Future<List<SessaoResumo>> sessoesResumo(String id, {String? status}) async => sessoes;

  @override
  Future<List<PontoEvolucaoConferencia>> evolucaoConferencia(String id, {String intervalo = 'dia'}) async => pontos;

  @override
  Future<List<VersaoEscopoEvolucao>> evolucaoEscopo(String id) async => versoes;

  @override
  Future<Pagina<LeituraItem>> listarLeituras(
    String id, {
    FiltroLeituras filtro = const FiltroLeituras(),
    String? cursorRecebidoEm,
    String? cursorId,
    int limite = 50,
  }) async {
    _checarLeitura();
    chamadasLeituras.add({'resultado': filtro.resultado, 'aceite': filtro.aceite, 'prefixo': filtro.tombamentoPrefixo, 'anuladas': filtro.incluirAnuladas, 'cursorEm': cursorRecebidoEm, 'cursorId': cursorId, 'limite': limite});
    var base = leituras.where((l) =>
        (filtro.resultado == null || l.resultado == filtro.resultado) &&
        (filtro.aceite == null || l.aceite == filtro.aceite) &&
        (filtro.incluirAnuladas || !l.anulada)).toList();
    var inicio = 0;
    if (cursorId != null) {
      final i = base.indexWhere((l) => l.id == cursorId);
      inicio = i < 0 ? base.length : i + 1;
    }
    final fatia = base.skip(inicio).take(limite).toList();
    return Pagina(fatia, temMais: inicio + fatia.length < base.length && fatia.length >= limite);
  }

  @override
  Future<Pagina<PendenteItem>> listarPendentes(
    String id, {
    FiltroPendentes filtro = const FiltroPendentes(),
    String? cursorNumero,
    String? cursorPatrimonioId,
    int limite = 50,
  }) async {
    _checarLeitura();
    // Como a RPC: filtros (localização, situação, prefixo do tombamento), ordem por tombamento+id e cursor keyset.
    final prefixo = (filtro.tombamentoPrefixo ?? '').trim().toUpperCase();
    var base = pendentes
        .where((p) =>
            (filtro.status == null || p.status == filtro.status) &&
            (filtro.localizacaoId == null || p.localizacaoId == filtro.localizacaoId) &&
            (prefixo.isEmpty || (p.numeroPatrimonio ?? '').toUpperCase().startsWith(prefixo)))
        .toList()
      ..sort((a, b) {
        final c = (a.numeroPatrimonio ?? '').compareTo(b.numeroPatrimonio ?? '');
        return c != 0 ? c : a.patrimonioId.compareTo(b.patrimonioId);
      });
    if (cursorPatrimonioId != null) {
      base = base.where((p) {
        final c = (p.numeroPatrimonio ?? '').compareTo(cursorNumero ?? '');
        return c > 0 || (c == 0 && p.patrimonioId.compareTo(cursorPatrimonioId) > 0);
      }).toList();
    }
    return Pagina(base.take(limite).toList(), temMais: base.length > limite);
  }

  @override
  Future<Pagina<DivergenciaItem>> listarDivergencias(
    String id, {
    FiltroDivergencias filtro = const FiltroDivergencias(),
    String? cursorCriadoEm,
    String? cursorId,
    int limite = 50,
  }) async {
    _checarLeitura();
    final base = divergencias.where((d) =>
        (filtro.tipo == null || d.tipo == filtro.tipo) && (filtro.status == null || d.status == filtro.status)).toList();
    return Pagina(base.take(limite).toList(), temMais: false);
  }

  @override
  Future<List<EquipeMembro>> listarEquipe(String id) async => equipeAtual;

  @override
  Future<List<CandidatoEquipe>> candidatosEquipe() async => candidatos;

  @override
  Future<List<BloqueioInventario>> listarBloqueios(String id) async => bloqueiosAtuais;

  @override
  Future<List<EventoInventario>> listarEventos(String id, {int limite = 100}) async => const [];

  @override
  Future<ProntidaoFinalizacao> prontidao(String id) async =>
      prontidaoDada ??
      const ProntidaoFinalizacao(
        status: 'EM_ANDAMENTO',
        podeFinalizarNormal: false,
        motivosBloqueio: ['INVENTARIO_NAO_ESTA_EM_CONSOLIDACAO'],
        sessoesAbertas: 0,
        leiturasPendentesDeclaradas: 0,
        divergenciasPendentesRevisao: 0,
        divergenciasEmAnalise: 0,
        avisoSincronizacao: 'O servidor conhece apenas o que foi enviado.',
      );

  @override
  Future<ResultadoFinal?> resultadoFinal(String id) async => resultadoFinalDado;

  /// Verificação de integridade devolvida. `null` + resultado congelado => ÍNTEGRO (padrão que preserva os
  /// testes existentes); `null` sem resultado => campanha sem resultado.
  VerificacaoIntegridade? integridadeDada;
  /// Erro lançado pela verificação (rede, permissão, função ausente).
  Object? erroIntegridade;
  /// Resposta que NUNCA chega (simula consulta pendente).
  Completer<VerificacaoIntegridade?>? integridadePendente;
  int verificacoesIntegridade = 0;

  @override
  Future<VerificacaoIntegridade?> verificarIntegridadeResultado(String id) async {
    verificacoesIntegridade++;
    if (integridadePendente != null) return integridadePendente!.future;
    if (erroIntegridade != null) throw erroIntegridade!;
    if (integridadeDada != null) return integridadeDada;
    if (resultadoFinalDado == null) return null;
    return VerificacaoIntegridade(
      integro: true, falhas: const [], hashGravado: resultadoFinalDado!.hashResultado,
      hashRecalculado: resultadoFinalDado!.hashResultado, itens: resultadoFinalDado!.indicadores.previstos,
    );
  }

  @override
  Future<SituacaoDocumental> situacaoDocumental(String id) async =>
      situacaoDoc ?? const SituacaoDocumental(totalVersoes: 0, haRevisaoPendente: false);

  @override
  Future<PreviaEscopo> previaEscopo({required String setorId, required List<String> criterios}) async {
    _checarLeitura();
    return setPrevia ?? const PreviaEscopo(totalGerencia: 10, totalNoEscopo: 7, totalForaDoEscopo: 3, porStatus: {'DISPONIVEL': 5, 'EM_USO': 2, 'BAIXADO': 3});
  }

  @override
  Future<ResultadoAberturaInventario> abrirInventario(NovoInventarioInput input) async {
    ultimaAbertura = input;
    _checarEscrita('abrir', {});
    return ResultadoAberturaInventario(inventarioId: 'novo-id', qtdPrevistos: setPrevia?.totalNoEscopo ?? 7);
  }

  @override
  Future<void> definirEquipe({required String inventarioId, required String userId, required String funcao, required bool ativo}) async =>
      _checarEscrita('equipe', {'userId': userId, 'funcao': funcao, 'ativo': ativo});

  @override
  Future<PreviaRevisaoEscopo> previaRevisaoEscopo({required String inventarioId, required List<String> criterios}) async =>
      const PreviaRevisaoEscopo(versaoAtual: 1, adicionados: 2, retirados: 1, previstosApos: 8);

  @override
  Future<void> revisarEscopo({required String inventarioId, required List<String> criterios, required String justificativa}) async =>
      _checarEscrita('revisarEscopo', {'criterios': criterios, 'justificativa': justificativa});

  @override
  Future<void> ativarBloqueio({required String inventarioId, required String escopo, String? justificativa}) async =>
      _checarEscrita('ativarBloqueio', {'escopo': escopo, 'justificativa': justificativa});

  @override
  Future<void> suspenderBloqueio({required String bloqueioId, required String motivo}) async =>
      _checarEscrita('suspenderBloqueio', {'id': bloqueioId, 'motivo': motivo});

  @override
  Future<void> alterarStatus({required String inventarioId, required String acao, required String justificativa}) async =>
      _checarEscrita('status', {'acao': acao, 'justificativa': justificativa});

  @override
  Future<void> revisarDivergencia({required String divergenciaId, required String decisao, required String observacao}) async =>
      _checarEscrita('revisarDiv', {'id': divergenciaId, 'decisao': decisao, 'obs': observacao});

  // ---- conferência (fake programável)
  final List<Map<String, Object?>> sessoesAbertas = [];
  final List<String> sessoesEncerradas = [];
  final List<(String, int)> pendenciasDeclaradas = [];
  final List<List<LeituraParaEnvio>> lotesEnviados = [];

  /// Decide a resposta de cada item (por padrão: ACEITA/ENCONTRADO).
  ResultadoEnvioItem Function(LeituraParaEnvio l)? respostaItem;
  /// Erro lançado em [enviarLeituras] (rede/suspensa/permissão) — não consumido.
  Object? erroEnvio;
  /// Se true, o servidor "recebe e grava" mas a resposta se perde (timeout).
  bool perderRespostaNoProximoEnvio = false;
  final Map<String, ResultadoEnvioItem> gravadasNoServidor = {};
  int versaoEscopoServidor = 1;
  String statusInventario = 'EM_ANDAMENTO';
  Object? erroAbrirSessao;
  Object? erroEncerrar;
  Completer<void>? bloqueioEnvio;

  @override
  Future<SessaoRemota> abrirSessao({required String sessaoId, required String inventarioId, String? dispositivo, String? localizacaoId, required String modoPesquisa, required String modoEnvio, DateTime? iniciadaEm, String? setorObservadoId}) async {
    if (erroAbrirSessao != null) throw erroAbrirSessao!;
    sessoesAbertas.add({'id': sessaoId, 'inv': inventarioId, 'loc': localizacaoId, 'pesq': modoPesquisa, 'envio': modoEnvio});
    return SessaoRemota(sessaoId: sessaoId, status: 'ABERTA', repetida: false);
  }

  @override
  Future<void> encerrarSessao({required String sessaoId, String? observacao}) async {
    if (erroEncerrar != null) throw erroEncerrar!;
    sessoesEncerradas.add(sessaoId);
  }

  @override
  Future<ResultadoEnvioLote> enviarLeituras(String sessaoId, List<LeituraParaEnvio> leituras) async {
    if (bloqueioEnvio != null) await bloqueioEnvio!.future;
    if (erroEnvio != null) throw erroEnvio!;
    assert(leituras.length <= limiteLeiturasPorEnvio, 'lote acima de 500');
    lotesEnviados.add(leituras);
    final itens = <ResultadoEnvioItem>[];
    for (final l in leituras) {
      final anterior = gravadasNoServidor[l.id];
      if (anterior != null) {
        itens.add(ResultadoEnvioItem(id: l.id, status: 'DUPLICADA', resultado: anterior.resultado, aceite: anterior.aceite, patrimonioId: anterior.patrimonioId));
        continue;
      }
      final padrao = ResultadoEnvioItem(
        id: l.id, status: 'ACEITA', resultado: 'ENCONTRADO', aceite: 'CONTABILIZAVEL',
        patrimonioId: 'pat-${l.tombamento}', versaoEscopoRecebimento: versaoEscopoServidor,
        versaoDefasada: (l.versaoEscopo ?? versaoEscopoServidor) < versaoEscopoServidor,
      );
      final r = respostaItem == null ? padrao : respostaItem!(l);
      if (!r.rejeitada) gravadasNoServidor[l.id] = r;
      itens.add(r);
    }
    if (perderRespostaNoProximoEnvio) {
      perderRespostaNoProximoEnvio = false;
      throw const SemConexaoException('Não foi possível conectar. Verifique sua conexão e tente novamente.');
    }
    return ResultadoEnvioLote(
      recebidas: leituras.length,
      aceitas: itens.where((i) => i.aceita).length,
      duplicadas: itens.where((i) => i.duplicada).length,
      rejeitadas: itens.where((i) => i.rejeitada).length,
      versaoEscopo: versaoEscopoServidor,
      statusInventario: statusInventario,
      resultados: itens,
    );
  }

  @override
  Future<void> declararPendencias({required String sessaoId, required int quantidade}) async =>
      pendenciasDeclaradas.add((sessaoId, quantidade));

  // ---- evidências (fake programável)
  final Map<String, Uint8List> storage = {};
  final Map<String, ResultadoRegistroEvidencia> registradas = {};
  final List<String> uploads = [];
  Object? erroUpload;
  Object? erroRegistroEvidencia;
  /// Se true: o arquivo sobe mas a resposta se perde (upload incompleto).
  bool perderRespostaUpload = false;
  final List<(String, String)> justificativas = [];
  List<ExigenciaEvidencia> exigencias = [];
  List<EvidenciaRemota> evidenciasRemotas = [];

  @override
  Future<void> enviarArquivoEvidencia({required String caminho, required Uint8List bytes, required String mime}) async {
    if (erroUpload != null) throw erroUpload!;
    uploads.add(caminho);
    storage[caminho] = bytes;
    if (perderRespostaUpload) {
      perderRespostaUpload = false;
      throw const SemConexaoException('Não foi possível conectar. Verifique sua conexão e tente novamente.');
    }
  }

  @override
  Future<ResultadoRegistroEvidencia> registrarEvidencia({required String id, required String leituraId, required String tipo, required String mime, required int tamanhoBytes, required String sha256, String? observacao}) async {
    if (erroRegistroEvidencia != null) throw erroRegistroEvidencia!;
    final anterior = registradas[id];
    if (anterior != null) return ResultadoRegistroEvidencia(evidenciaId: id, repetida: true, posterior: anterior.posterior);
    final existe = storage.values.any((b) => b.length == tamanhoBytes);
    if (!existe) throw const AppException('Arquivo não encontrado no Storage com o tamanho e o tipo informados');
    return registradas[id] = ResultadoRegistroEvidencia(evidenciaId: id, repetida: false, posterior: statusInventario != 'EM_ANDAMENTO' && statusInventario != 'EM_CONSOLIDACAO');
  }

  @override
  Future<void> justificarAusenciaEvidencia({required String leituraId, required String justificativa}) async =>
      justificativas.add((leituraId, justificativa));

  @override
  Future<void> revisarExcecaoEvidencia({required String excecaoId, required String decisao, required String observacao}) async =>
      _checarEscrita('revisarExcecaoEvidencia', {'id': excecaoId, 'decisao': decisao});

  @override
  Future<List<EvidenciaRemota>> listarEvidencias(String inventarioId, {String? leituraId}) async => evidenciasRemotas;

  @override
  Future<List<ExigenciaEvidencia>> listarExigenciasEvidencia(String inventarioId, {bool apenasPendentes = true}) async =>
      apenasPendentes ? exigencias.where((e) => !e.cumprida).toList() : exigencias;

  @override
  Future<Uint8List> baixarEvidencia(String caminho) async {
    final b = storage[caminho];
    if (b == null) throw const AppException('Arquivo não encontrado.');
    return b;
  }

  // ---- finalização / documentos (fake programável)
  List<VersaoDocumental> versoesDocs = [];
  List<ExcecaoBloqueio> excecoes = [];
  DocumentoRegistrado? registroDado;
  Uint8List? documentoBaixado;
  Map<String, dynamic> resultadoFinalizacao = const {};

  @override
  Future<void> iniciarConsolidacao(String inventarioId, {String? observacao}) async =>
      _checarEscrita('iniciarConsolidacao', {'obs': observacao});

  @override
  Future<void> reverterConsolidacao(String inventarioId, String justificativa) async =>
      _checarEscrita('reverterConsolidacao', {'justificativa': justificativa});

  @override
  Future<Map<String, dynamic>> finalizar(String inventarioId, {bool excepcional = false, String? justificativa, String? ressalvas}) async {
    _checarEscrita('finalizar', {'excepcional': excepcional, 'justificativa': justificativa, 'ressalvas': ressalvas});
    return resultadoFinalizacao;
  }

  @override
  Future<List<VersaoDocumental>> versoesDocumentais(String inventarioId, {String tipo = 'RELATORIO_GERAL'}) async {
    _checarLeitura();
    final erro = errosVersoesPorTipo[tipo];
    if (erro != null) throw erro;
    return versoesDocs.where((v) => v.tipo == tipo).toList();
  }

  /// Falha simulada na consulta de versões de UM tipo de documento (ex.: 'EXPORTACAO_DADOS').
  final Map<String, Object> errosVersoesPorTipo = {};

  /// Falha simulada ao baixar um documento (qualquer exceção, inclusive não-AppException).
  Object? erroBaixarDocumento;

  /// Documentos baixados, na ordem (ids).
  final List<String> documentosBaixados = [];

  /// Conteúdo por id de documento; sem entrada usa [documentoBaixado].
  final Map<String, Uint8List> conteudoPorDocumento = {};

  @override
  Future<DocumentoRegistrado> registrarDocumentoOficial({required String inventarioId, required String tipo}) async {
    _checarEscrita('registrarDocumentoOficial', {'tipo': tipo});
    return registroDado ?? DocumentoRegistrado(documentoId: 'doc-novo', revisao: versoesDocs.length + 1, sha256: 'a' * 64, confirmado: true, repetida: false, natureza: VersaoDocumental.naturezaOficial);
  }

  @override
  Future<DocumentoRegistrado> registrarDocumento({required String inventarioId, required String tipo, required Uint8List bytes}) async {
    _checarEscrita('registrarDocumento', {'tipo': tipo, 'bytes': bytes.length});
    return registroDado ?? DocumentoRegistrado(documentoId: 'doc-novo', revisao: versoesDocs.length + 1, sha256: 'a' * 64, confirmado: true, repetida: false);
  }

  @override
  Future<Uint8List> baixarDocumento(String documentoId) async {
    _checarLeitura();
    documentosBaixados.add(documentoId);
    final erro = erroBaixarDocumento;
    if (erro != null) throw erro;
    return conteudoPorDocumento[documentoId] ?? documentoBaixado ?? Uint8List.fromList([37, 80, 68, 70]);
  }

  @override
  Future<void> aprovar({required String inventarioId, required String documentoId, String? observacao}) async =>
      _checarEscrita('aprovar', {'documentoId': documentoId, 'obs': observacao});

  @override
  Future<void> devolver({required String inventarioId, required String documentoId, required String observacao}) async =>
      _checarEscrita('devolver', {'documentoId': documentoId, 'obs': observacao});

  @override
  Future<void> submeterRevisao(String inventarioId) async => _checarEscrita('submeterRevisao', {});

  @override
  Future<void> registrarExcecaoBloqueio({required String inventarioId, required String justificativa, int minutos = 30}) async =>
      _checarEscrita('excecaoBloqueio', {'justificativa': justificativa, 'minutos': minutos});

  @override
  Future<List<ExcecaoBloqueio>> listarExcecoesBloqueio(String inventarioId) async {
    _checarLeitura();
    return excecoes;
  }

  // ---- relatório (fake programável)
  Map<String, dynamic> cabecalhoRelatorio = {};
  final Map<String, List<Map<String, dynamic>>> paginasRelatorio = {};
  final List<(String, Map<String, dynamic>?)> chamadasRelatorio = [];

  @override
  Future<Map<String, dynamic>> relatorioCabecalho(String inventarioId) async {
    _checarLeitura();
    return cabecalhoRelatorio;
  }

  @override
  Future<List<Map<String, dynamic>>> relatorioPagina(String inventarioId, String tipo, {Map<String, dynamic>? cursor, int limite = 500}) async {
    _checarLeitura();
    chamadasRelatorio.add((tipo, cursor));
    final todas = paginasRelatorio[tipo] ?? const [];
    var ini = 0;
    if (cursor != null) {
      final chave = cursor['id'] ?? cursor['patrimonio_id'];
      final i = todas.indexWhere((m) => (m['id'] ?? m['patrimonio_id']) == chave);
      ini = i < 0 ? todas.length : i + 1;
    }
    return todas.skip(ini).take(limite).toList();
  }

  @override
  Stream<void> observarMudancas(String inventarioId) {
    observarCalls++;
    return _mudancas.stream;
  }

  void dispose() => _mudancas.close();
}

InventarioIndicadores indicadoresVazio() => const InventarioIndicadores(
  status: 'EM_ANDAMENTO', versaoEscopo: 1, previstos: 0, encontradosUnicos: 0,
  encontradosSemDivergencia: 0, encontradosComDivergencia: 0, pendentesConferencia: 0,
  divergenciasPendentesRevisao: 0, divergenciasEmAnalise: 0, divergenciasConfirmadas: 0,
  ocorrenciasOutraGerencia: 0, ocorrenciasForaDoEscopo: 0, naoIdentificados: 0,
  evidenciasPosteriores: 0, leiturasValidas: 0, leiturasAnuladas: 0, sessoesAbertas: 0, sessoesEncerradas: 0,
);

Inventario campanhaExemplo({String id = 'inv-1', String status = 'EM_ANDAMENTO', String nome = 'Inventário GETEC 2026'}) => Inventario(
  id: id, nome: nome, exercicio: 2026, identificacao: 'INV-2026-01', setorId: 'setor-getec',
  periodoInicio: DateTime(2026, 11, 1), periodoFim: DateTime(2026, 12, 31), dataReferencia: DateTime(2026, 11, 20),
  status: status, criteriosStatus: const ['DISPONIVEL', 'EM_USO'], versaoEscopoAtual: 1,
  politicaFotos: 'OPCIONAIS', politicaConservacao: 'OPCIONAL', politicaAprovacao: 'EXIGE_OUTRO_APROVADOR',
  criadoEm: DateTime.utc(2026, 11, 1),
);

InventarioIndicadores indicadoresExemplo() => const InventarioIndicadores(
  status: 'EM_ANDAMENTO', versaoEscopo: 1, previstos: 7, encontradosUnicos: 4,
  encontradosSemDivergencia: 2, encontradosComDivergencia: 2, pendentesConferencia: 3, percentualConferido: 57.14,
  divergenciasPendentesRevisao: 4, divergenciasEmAnalise: 1, divergenciasConfirmadas: 1,
  ocorrenciasOutraGerencia: 1, ocorrenciasForaDoEscopo: 1, naoIdentificados: 1,
  evidenciasPosteriores: 2, leiturasValidas: 6, leiturasAnuladas: 1, sessoesAbertas: 1, sessoesEncerradas: 1,
);
