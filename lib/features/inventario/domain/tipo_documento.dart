/// Tipos de documento do Inventário que o servidor registra e que o usuário
/// pode listar e baixar na aba Documentos.
///
/// Só o RELATÓRIO GERAL (PDF) passa por aprovação institucional. O JSON e o
/// pacote de análise (TXT) são exportações OFICIAIS geradas pelo servidor a
/// partir do dossiê congelado, mas NÃO são aprovados nem aprováveis; o caderno
/// de evidências é um arquivo enviado pelo aplicativo e NÃO é certificado.
enum TipoDocumentoInventario {
  relatorioGeral(
    codigo: 'RELATORIO_GERAL',
    rotulo: 'Relatório geral',
    formato: 'PDF',
    extensao: 'pdf',
    mime: 'application/pdf',
    prefixoArquivo: 'relatorio_inventario',
    sufixoChave: '',
    aprovavel: true,
    geradoPeloServidor: true,
    descricao: 'Relatório oficial gerado pelo servidor. É o único documento submetido à aprovação institucional.',
  ),
  exportacaoDados(
    codigo: 'EXPORTACAO_DADOS',
    rotulo: 'Exportação de dados',
    formato: 'JSON',
    extensao: 'json',
    mime: 'application/json',
    prefixoArquivo: 'exportacao_dados_inventario',
    sufixoChave: 'json-',
    aprovavel: false,
    geradoPeloServidor: true,
    descricao: 'Dados do dossiê congelado, gerados pelo servidor. Oficial quanto à origem, mas SEM aprovação institucional.',
  ),
  pacoteAnalise(
    codigo: 'PACOTE_ANALISE',
    rotulo: 'Pacote de análise',
    formato: 'TXT',
    extensao: 'txt',
    mime: 'text/plain',
    prefixoArquivo: 'pacote_analise_inventario',
    sufixoChave: 'txt-',
    aprovavel: false,
    geradoPeloServidor: true,
    descricao: 'Texto de apoio à análise, gerado pelo servidor a partir do dossiê. Oficial quanto à origem, mas SEM aprovação institucional.',
  ),
  cadernoEvidencias(
    codigo: 'CADERNO_EVIDENCIAS',
    rotulo: 'Caderno de evidências',
    formato: 'PDF',
    extensao: 'pdf',
    mime: 'application/pdf',
    prefixoArquivo: 'caderno_evidencias_inventario',
    sufixoChave: 'caderno-',
    aprovavel: false,
    geradoPeloServidor: false,
    descricao: 'Arquivo enviado pelo aplicativo. O servidor não verifica o conteúdo: NÃO é certificado e nunca é aprovável.',
  );

  const TipoDocumentoInventario({
    required this.codigo,
    required this.rotulo,
    required this.formato,
    required this.extensao,
    required this.mime,
    required this.prefixoArquivo,
    required this.sufixoChave,
    required this.aprovavel,
    required this.geradoPeloServidor,
    required this.descricao,
  });

  /// Valor gravado em `inventario_documentos.tipo` e aceito por `inventario_versoes_documentais`.
  final String codigo;
  final String rotulo;
  final String formato;
  final String extensao;
  final String mime;
  final String prefixoArquivo;

  /// Prefixo das chaves de widget (o relatório geral mantém as chaves históricas `versao-N`, `btn-baixar-N`).
  final String sufixoChave;

  /// Só o relatório geral é aprovado/devolvido.
  final bool aprovavel;

  /// `true` = conteúdo gerado pelo servidor (oficial quanto à origem); `false` = enviado pelo aplicativo.
  final bool geradoPeloServidor;
  final String descricao;

  String get titulo => '$rotulo ($formato)';

  /// Nome do arquivo baixado: ex.: `exportacao_dados_inventario_rev2.json`.
  String nomeArquivo(int revisao) => '${prefixoArquivo}_rev$revisao.$extensao';

  static TipoDocumentoInventario? porCodigo(String? codigo) {
    for (final t in values) {
      if (t.codigo == codigo) return t;
    }
    return null;
  }
}
