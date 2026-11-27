import 'dart:typed_data';

import '../conferencia/domain/evidencia_models.dart';
import 'conferencia_remoto.dart';
import 'finalizacao.dart';
import 'inventario.dart';

/// Filtros da listagem de leituras (`inventario_listar_leituras`).
class FiltroLeituras {
  const FiltroLeituras({
    this.resultado,
    this.aceite,
    this.tombamentoPrefixo,
    this.userId,
    this.incluirAnuladas = false,
  });
  final String? resultado;
  final String? aceite;
  final String? tombamentoPrefixo;
  final String? userId;
  final bool incluirAnuladas;

  @override
  bool operator ==(Object other) =>
      other is FiltroLeituras &&
      other.resultado == resultado &&
      other.aceite == aceite &&
      other.tombamentoPrefixo == tombamentoPrefixo &&
      other.userId == userId &&
      other.incluirAnuladas == incluirAnuladas;

  @override
  int get hashCode =>
      Object.hash(resultado, aceite, tombamentoPrefixo, userId, incluirAnuladas);
}

class FiltroPendentes {
  const FiltroPendentes({this.localizacaoId, this.status, this.tombamentoPrefixo});
  final String? localizacaoId;
  final String? status;
  final String? tombamentoPrefixo;

  @override
  bool operator ==(Object other) =>
      other is FiltroPendentes &&
      other.localizacaoId == localizacaoId &&
      other.status == status &&
      other.tombamentoPrefixo == tombamentoPrefixo;

  @override
  int get hashCode => Object.hash(localizacaoId, status, tombamentoPrefixo);
}

class FiltroDivergencias {
  const FiltroDivergencias({this.tipo, this.status});
  final String? tipo;
  final String? status;

  @override
  bool operator ==(Object other) =>
      other is FiltroDivergencias && other.tipo == tipo && other.status == status;

  @override
  int get hashCode => Object.hash(tipo, status);
}

/// Contrato de acesso ao módulo de Inventário. Toda autorização REAL fica no
/// PostgreSQL (RPCs/RLS); a interface só reflete. Qualquer recusa chega como
/// `AppException` com mensagem segura em PT-BR.
abstract class InventarioRepository {
  // ---- Leitura: campanhas
  Future<List<Inventario>> listarInventarios();
  Future<Inventario> buscarInventario(String id);

  // ---- Leitura: acompanhamento (Fases 3–5)
  Future<InventarioIndicadores> indicadores(String id);
  Future<List<ProgressoLocalizacao>> progressoPorLocalizacao(String id);
  Future<List<SessaoResumo>> sessoesResumo(String id, {String? status});
  Future<List<PontoEvolucaoConferencia>> evolucaoConferencia(
    String id, {
    String intervalo = 'dia',
  });
  Future<List<VersaoEscopoEvolucao>> evolucaoEscopo(String id);

  /// [cursorRecebidoEm] é o texto EXATO devolvido pelo servidor.
  Future<Pagina<LeituraItem>> listarLeituras(
    String id, {
    FiltroLeituras filtro = const FiltroLeituras(),
    String? cursorRecebidoEm,
    String? cursorId,
    int limite = 50,
  });
  Future<Pagina<PendenteItem>> listarPendentes(
    String id, {
    FiltroPendentes filtro = const FiltroPendentes(),
    String? cursorNumero,
    String? cursorPatrimonioId,
    int limite = 50,
  });
  Future<Pagina<DivergenciaItem>> listarDivergencias(
    String id, {
    FiltroDivergencias filtro = const FiltroDivergencias(),
    String? cursorCriadoEm,
    String? cursorId,
    int limite = 50,
  });

  // ---- Leitura: administração e fechamento
  Future<List<EquipeMembro>> listarEquipe(String id);
  Future<List<CandidatoEquipe>> candidatosEquipe();
  Future<List<BloqueioInventario>> listarBloqueios(String id);
  Future<List<EventoInventario>> listarEventos(String id, {int limite = 100});
  Future<ProntidaoFinalizacao> prontidao(String id);
  Future<ResultadoFinal?> resultadoFinal(String id);

  /// Verificação SOMENTE LEITURA da integridade do resultado congelado
  /// (`inventario_verificar_integridade_resultado`). `null` = campanha ainda
  /// sem resultado. Falha de consulta LANÇA: nunca devolve "íntegro" por omissão.
  Future<VerificacaoIntegridade?> verificarIntegridadeResultado(String id);
  Future<SituacaoDocumental> situacaoDocumental(String id);

  // ---- Operações
  Future<PreviaEscopo> previaEscopo({
    required String setorId,
    required List<String> criterios,
  });
  Future<ResultadoAberturaInventario> abrirInventario(NovoInventarioInput input);
  Future<void> definirEquipe({
    required String inventarioId,
    required String userId,
    required String funcao,
    required bool ativo,
  });
  Future<PreviaRevisaoEscopo> previaRevisaoEscopo({
    required String inventarioId,
    required List<String> criterios,
  });
  Future<void> revisarEscopo({
    required String inventarioId,
    required List<String> criterios,
    required String justificativa,
  });
  Future<void> ativarBloqueio({
    required String inventarioId,
    required String escopo,
    String? justificativa,
  });
  Future<void> suspenderBloqueio({
    required String bloqueioId,
    required String motivo,
  });

  /// [acao]: `SUSPENDER`, `RETOMAR` ou `CANCELAR`.
  Future<void> alterarStatus({
    required String inventarioId,
    required String acao,
    required String justificativa,
  });
  Future<void> revisarDivergencia({
    required String divergenciaId,
    required String decisao,
    required String observacao,
  });

  // ---- Conferência (Fase 6B): sessões e envio de leituras
  /// `abrir_sessao_inventario` — IDEMPOTENTE pelo [sessaoId] gerado no aparelho.
  Future<SessaoRemota> abrirSessao({
    required String sessaoId,
    required String inventarioId,
    String? dispositivo,
    String? localizacaoId,
    required String modoPesquisa,
    required String modoEnvio,
    DateTime? iniciadaEm,
    String? setorObservadoId,
  });

  /// `encerrar_sessao_inventario` (idempotente). Exige conexão.
  Future<void> encerrarSessao({required String sessaoId, String? observacao});

  /// `enviar_leituras_inventario`: até [limiteLeiturasPorEnvio] por chamada;
  /// cada item é independente. Lança [InventarioSuspensoException] se a campanha
  /// estiver suspensa e [SemConexaoException] sem rede.
  Future<ResultadoEnvioLote> enviarLeituras(
    String sessaoId,
    List<LeituraParaEnvio> leituras,
  );

  /// `declarar_pendencias_sessao`: informa ao servidor quantas leituras ainda
  /// existem SÓ no aparelho (declaração do dispositivo; não comprova nada).
  Future<void> declararPendencias({required String sessaoId, required int quantidade});

  // ---- Evidências fotográficas (Fase 6C.1) — Storage PRIVADO + RPCs
  /// Envia o arquivo ao bucket privado, no caminho DETERMINÍSTICO. Idempotente:
  /// "já existe" não é erro. Nunca usa service_role (policies de Storage por usuário).
  Future<void> enviarArquivoEvidencia({required String caminho, required Uint8List bytes, required String mime});

  /// `registrar_evidencia_inventario` (idempotente pelo id).
  Future<ResultadoRegistroEvidencia> registrarEvidencia({
    required String id,
    required String leituraId,
    required String tipo,
    required String mime,
    required int tamanhoBytes,
    required String sha256,
    String? observacao,
  });

  Future<void> justificarAusenciaEvidencia({required String leituraId, required String justificativa});
  Future<void> revisarExcecaoEvidencia({required String excecaoId, required String decisao, required String observacao});
  Future<List<EvidenciaRemota>> listarEvidencias(String inventarioId, {String? leituraId});
  Future<List<ExigenciaEvidencia>> listarExigenciasEvidencia(String inventarioId, {bool apenasPendentes = true});

  /// Baixa o arquivo (só quem passa na policy de leitura do Storage).
  Future<Uint8List> baixarEvidencia(String caminho);

  // ---- Dados do relatório (Fase 6C.2) — SOMENTE do resultado congelado
  /// `inventario_relatorio_cabecalho` (jsonb).
  Future<Map<String, dynamic>> relatorioCabecalho(String inventarioId);

  /// Uma página de `inventario_relatorio_{itens|leituras|divergencias|movimentacoes|posse}`.
  /// [cursor] é o MAPA do último item (devolvido por [cursorRelatorio]); null = 1ª página.
  Future<List<Map<String, dynamic>>> relatorioPagina(
    String inventarioId,
    String tipo, {
    Map<String, dynamic>? cursor,
    int limite = 500,
  });

  // ---- Consolidação, finalização, documentos e aprovação (Fase 6C.3)
  Future<void> iniciarConsolidacao(String inventarioId, {String? observacao});
  Future<void> reverterConsolidacao(String inventarioId, String justificativa);

  /// Finalização técnica. [excepcional] = somente ADMIN, com justificativa.
  Future<Map<String, dynamic>> finalizar(String inventarioId, {bool excepcional = false, String? justificativa, String? ressalvas});
  Future<List<VersaoDocumental>> versoesDocumentais(String inventarioId, {String tipo = 'RELATORIO_GERAL'});

  /// Pede ao SERVIDOR que GERE o documento oficial (RELATORIO_GERAL, EXPORTACAO_DADOS ou PACOTE_ANALISE) a partir do dossiê
  /// congelado. NÃO envia conteúdo: o cliente não influencia o documento, e nenhuma "atestação" do cliente existe.
  Future<DocumentoRegistrado> registrarDocumentoOficial({required String inventarioId, required String tipo});

  /// Upload de arquivo do cliente (hoje só CADERNO_EVIDENCIAS): fica NÃO CERTIFICADO e nunca é aprovável.
  Future<DocumentoRegistrado> registrarDocumento({required String inventarioId, required String tipo, required Uint8List bytes});

  /// Baixa um documento verificado e CONFERE o SHA-256 contra o registrado.
  Future<Uint8List> baixarDocumento(String documentoId);
  Future<void> aprovar({required String inventarioId, required String documentoId, String? observacao});
  Future<void> devolver({required String inventarioId, required String documentoId, required String observacao});
  Future<void> submeterRevisao(String inventarioId);
  Future<void> registrarExcecaoBloqueio({required String inventarioId, required String justificativa, int minutos = 30});
  Future<List<ExcecaoBloqueio>> listarExcecoesBloqueio(String inventarioId);

  /// Sinal (sem payload) de que algo relevante mudou. O consumidor refaz as
  /// consultas; nunca reconstrói estado a partir do evento. Emite também ao
  /// (re)conectar, para recarregar após queda de rede.
  Stream<void> observarMudancas(String inventarioId);
}
