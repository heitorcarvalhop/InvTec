import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'relatorio_dados.dart';
import 'relatorio_exportacao.dart';
import 'relatorio_pdf.dart' show rotulosConservacao, rotulosDivergenciaStatus, rotulosDivergenciaTipo, rotulosResultado, rotulosStatusPatrimonio;

/// Tipo MIME de uma planilha Excel (.xlsx).
const mimeXlsx = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

/// Formato da planilha — registrado na aba Informações.
const versaoFormatoPlanilha = 1;

/// Limite de caracteres por célula do Excel.
const _limiteCelula = 32767;

/// Limite de linhas por planilha do Excel (a primeira é o cabeçalho).
const _limiteLinhas = 1048576;

/// Aviso fixo: a planilha é uma exportação LOCAL, nunca um documento institucional.
const avisoPlanilhaLocal =
    'EXPORTAÇÃO LOCAL gerada pelo aplicativo a partir do resultado congelado. NÃO é documento institucional, '
    'NÃO é assinada e NÃO foi aprovada. Para fins oficiais use o relatório geral aprovado.';

/// Planilha Excel (.xlsx) do resultado CONGELADO e verificado da campanha.
///
/// * Fonte: exclusivamente [DadosRelatorio] (RPCs `inventario_relatorio_*` do resultado congelado) — nunca o
///   cadastro atual, que pode mudar depois da finalização. Campo ausente fica em branco: nada é inventado.
/// * Tombamentos, números de série e demais identificadores são gravados como TEXTO (formato `@`): zeros à esquerda
///   são preservados e o Excel não os converte em número.
/// * Todo texto vai como string compartilhada (`t="s"`), nunca como fórmula; textos que começam com `= + - @` ainda
///   recebem `quotePrefix`, de modo que nem uma edição posterior os transforma em fórmula.
/// * Caracteres inválidos em XML são substituídos por U+FFFD e textos acima do limite do Excel são truncados; as
///   duas ocorrências são contadas e informadas na aba Informações (nada é perdido em silêncio).
/// * Escrita direta do OOXML com `archive`: sem dependência nova e sem montar a planilha em memória duas vezes.
Uint8List gerarPlanilhaXlsx(DadosRelatorio d) {
  if (d.itens.length + 1 > _limiteLinhas || d.leituras.length + 1 > _limiteLinhas) {
    throw StateError('Volume acima do limite de linhas do Excel ($_limiteLinhas).');
  }
  final ctx = _Contexto();
  final pendentes = d.itens.where((i) => i['resultado_final'] == 'NAO_ENCONTRADO').toList();

  final abas = <_Aba>[
    _montarResumo(d, ctx),
    _tabela(ctx, 'Patrimônios', _colsPatrimonios, d.itens),
    _tabela(ctx, 'Conferências', _colsConferencias, d.leituras),
    _tabela(ctx, 'Divergências', _colsDivergencias, d.divergencias),
    _tabela(ctx, 'Pendências', _colsPendencias, pendentes),
  ];
  abas.add(_montarInformacoes(d, ctx, linhas: {
    'Patrimônios': d.itens.length,
    'Conferências': d.leituras.length,
    'Divergências': d.divergencias.length,
    'Pendências': pendentes.length,
  }));
  return _empacotar(d, ctx, abas);
}

// ============================================================ colunas
enum _Natureza { texto, inteiro }

typedef _Valor = Object? Function(Map<String, dynamic> linha);

class _Col {
  const _Col(this.titulo, this.largura, this.valor, {this.natureza = _Natureza.texto});
  final String titulo;
  final double largura;
  final _Valor valor;
  final _Natureza natureza;
}

_Valor _c(String chave) => (l) => l[chave];

_Valor _rot(String chave, Map<String, String> rotulos) => (l) {
  final v = l[chave];
  if (v == null) return null;
  return rotulos['$v'] ?? '$v';
};

Object? _simNao(Object? v) => v == null ? null : (v == true ? 'SIM' : 'NÃO');

final _colsPatrimonios = <_Col>[
  _Col('Tombamento', 16, _c('numero_patrimonio')),
  _Col('Descrição', 42, _c('descricao')),
  _Col('Tipo', 22, _c('tipo_nome')),
  _Col('Marca', 16, _c('marca')),
  _Col('Modelo', 18, _c('modelo')),
  _Col('Número de série', 20, _c('numero_serie')),
  _Col('Situação cadastral', 18, _rot('status_cadastral', rotulosStatusPatrimonio)),
  _Col('Gerência', 28, _c('gerencia_nome')),
  _Col('Localização cadastral', 34, _c('localizacao_cadastral')),
  _Col('Posse na fotografia', 26, _c('posse_atual_nome')),
  _Col('Data de aquisição', 16, _c('data_aquisicao')),
  _Col('Resultado da conferência', 30, _rot('resultado_final', rotulosResultado)),
  _Col('Qtd. de conferências', 12, _c('qtd_conferencias'), natureza: _Natureza.inteiro),
  _Col('Primeira conferência', 26, _c('primeira_lido_em')),
  _Col('Última conferência', 26, _c('ultima_lido_em')),
  _Col('Localização observada', 34, _c('localizacao_observada')),
  _Col('Conservação', 22, _rot('estado_conservacao', rotulosConservacao)),
  _Col('Observação', 40, _c('observacao_leitura')),
  _Col('Conferente', 26, _c('conferente_nome')),
  _Col('ID do patrimônio', 38, _c('patrimonio_id')),
];

final _colsConferencias = <_Col>[
  _Col('Tombamento lido', 18, _c('tombamento_lido')),
  _Col('Resultado', 30, _rot('resultado', rotulosResultado)),
  _Col('Aceite', 16, _c('aceite')),
  _Col('Funcionário', 26, _c('usuario_nome')),
  _Col('Método', 14, _c('metodo')),
  _Col('Lido em', 26, _c('lido_em')),
  _Col('Recebido em', 26, _c('recebido_em')),
  _Col('Localização observada', 34, _c('localizacao_observada')),
  _Col('Conservação', 22, _rot('estado_conservacao', rotulosConservacao)),
  _Col('Observação', 40, _c('observacao')),
  _Col('Leitura anulada', 12, (l) => _simNao(l['anulada'])),
  _Col('ID da leitura', 38, _c('id')),
  _Col('ID da sessão', 38, _c('sessao_id')),
];

final _colsDivergencias = <_Col>[
  _Col('Tipo', 28, _rot('tipo', rotulosDivergenciaTipo)),
  _Col('Situação', 22, _rot('status', rotulosDivergenciaStatus)),
  _Col('Tombamento', 16, _c('numero_patrimonio')),
  _Col('Tombamento lido', 18, _c('tombamento_lido')),
  _Col('Leitura anulada', 12, (l) => _simNao(l['leitura_anulada'])),
  _Col('Decisão', 22, _c('decisao')),
  _Col('Revisado por', 26, _c('revisado_por_nome')),
  _Col('Revisado em', 26, _c('revisado_em')),
  _Col('Observação da revisão', 44, _c('observacao_revisao')),
  _Col('ID da divergência', 38, _c('id')),
];

final _colsPendencias = <_Col>[
  _Col('Tombamento', 16, _c('numero_patrimonio')),
  _Col('Descrição', 42, _c('descricao')),
  _Col('Tipo', 22, _c('tipo_nome')),
  _Col('Marca', 16, _c('marca')),
  _Col('Modelo', 18, _c('modelo')),
  _Col('Número de série', 20, _c('numero_serie')),
  _Col('Situação cadastral', 18, _rot('status_cadastral', rotulosStatusPatrimonio)),
  _Col('Gerência', 28, _c('gerencia_nome')),
  _Col('Localização cadastral', 34, _c('localizacao_cadastral')),
  _Col('Posse na fotografia', 26, _c('posse_atual_nome')),
  _Col('Resultado da conferência', 30, _rot('resultado_final', rotulosResultado)),
  _Col('ID do patrimônio', 38, _c('patrimonio_id')),
];

// ============================================================ contexto / células
/// Estilos (índices em `cellXfs`, ver [_estilos]).
class _E {
  static const cabecalho = 1;
  static const texto = 2;
  static const textoAspas = 3;
  static const inteiro = 4;
  static const titulo = 5;
  static const rotulo = 6;
  static const valor = 7;
  static const aviso = 8;
  static const valorAspas = 9;
  static const inteiroEsquerda = 10;
}

class _Contexto {
  final Map<String, int> _indice = {};
  final List<String> textos = [];
  int referencias = 0;

  /// Quantas ocorrências foram alteradas para caber no formato (informadas na aba Informações).
  int invalidosSubstituidos = 0;
  int celulasTruncadas = 0;

  int texto(String s) {
    referencias++;
    return _indice.putIfAbsent(s, () {
      textos.add(s);
      return textos.length - 1;
    });
  }
}

// Caracteres proibidos em XML 1.0 + substitutos desemparelhados.
final _invalidoXml = RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F￾￿]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]');
final _quebras = RegExp(r'\r\n?');

String _limpar(_Contexto ctx, String s) {
  var t = s;
  if (t.contains('\r')) t = t.replaceAll(_quebras, '\n');
  t = t.replaceAllMapped(_invalidoXml, (_) {
    ctx.invalidosSubstituidos++;
    return '�';
  });
  if (t.length > _limiteCelula) {
    var corte = _limiteCelula;
    final u = t.codeUnitAt(corte - 1);
    if (u >= 0xD800 && u <= 0xDBFF) corte--; // não parte um par substituto
    t = t.substring(0, corte);
    ctx.celulasTruncadas++;
  }
  return t;
}

String _paraTexto(Object v) => v is Map || v is List ? jsonEncode(v) : '$v';

bool _comecaComoFormula(String s) => s.isNotEmpty && '=+-@\t'.contains(s[0]);

String _ref(int coluna, int linha) {
  var c = coluna, n = '';
  do {
    n = String.fromCharCode(65 + c % 26) + n;
    c = c ~/ 26 - 1;
  } while (c >= 0);
  return '$n$linha';
}

/// Escreve uma célula. `null` = em branco (célula omitida). Número só quando [numero]; nunca converte texto em número.
void _celula(StringBuffer b, _Contexto ctx, int coluna, int linha, Object? valor, {bool numero = false, bool largo = false}) {
  if (valor == null) return;
  if (numero && valor is num && valor.isFinite) {
    final estilo = largo ? _E.inteiroEsquerda : _E.inteiro;
    b.write('<c r="${_ref(coluna, linha)}" s="$estilo"><v>${valor is int ? valor : valor.toString()}</v></c>');
    return;
  }
  final t = _limpar(ctx, _paraTexto(valor));
  if (t.isEmpty) return;
  final aspas = _comecaComoFormula(t);
  final estilo = largo ? (aspas ? _E.valorAspas : _E.valor) : (aspas ? _E.textoAspas : _E.texto);
  b.write('<c r="${_ref(coluna, linha)}" s="$estilo" t="s"><v>${ctx.texto(t)}</v></c>');
}

void _celulaEstilo(StringBuffer b, _Contexto ctx, int coluna, int linha, String texto, int estilo) {
  b.write('<c r="${_ref(coluna, linha)}" s="$estilo" t="s"><v>${ctx.texto(_limpar(ctx, texto))}</v></c>');
}

// ============================================================ abas
class _Aba {
  _Aba(this.nome, this.xml, {this.filtro});
  final String nome;
  final String xml;

  /// Intervalo do autofiltro (ex.: `A1:T11451`); `null` = sem filtro.
  final String? filtro;
}

String _cols(List<double> larguras) {
  final b = StringBuffer('<cols>');
  for (var i = 0; i < larguras.length; i++) {
    b.write('<col min="${i + 1}" max="${i + 1}" width="${larguras[i]}" customWidth="1"/>');
  }
  return (b..write('</cols>')).toString();
}

_Aba _tabela(_Contexto ctx, String nome, List<_Col> colunas, List<Map<String, dynamic>> linhas) {
  final b = StringBuffer();
  b.write('<row r="1" ht="32" customHeight="1">');
  for (var c = 0; c < colunas.length; c++) {
    _celulaEstilo(b, ctx, c, 1, colunas[c].titulo, _E.cabecalho);
  }
  b.write('</row>');
  var r = 1;
  for (final l in linhas) {
    r++;
    b.write('<row r="$r">');
    for (var c = 0; c < colunas.length; c++) {
      final col = colunas[c];
      _celula(b, ctx, c, r, col.valor(l), numero: col.natureza == _Natureza.inteiro);
    }
    b.write('</row>');
  }
  final ultimaCol = _ref(colunas.length - 1, r);
  final filtro = 'A1:$ultimaCol';
  final xml = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n')
    ..write('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
    ..write('<dimension ref="$filtro"/>')
    ..write('<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>'
        '<selection pane="bottomLeft" activeCell="A2" sqref="A2"/></sheetView></sheetViews>')
    ..write('<sheetFormatPr defaultRowHeight="15"/>')
    ..write(_cols([for (final c in colunas) c.largura]))
    ..write('<sheetData>')
    ..write(b)
    ..write('</sheetData>')
    ..write('<autoFilter ref="$filtro"/>')
    ..write('<pageMargins left="0.5" right="0.5" top="0.75" bottom="0.75" header="0.3" footer="0.3"/>')
    ..write('<pageSetup orientation="landscape" fitToHeight="0"/>')
    // identificadores numéricos gravados como TEXTO de propósito: sem o triângulo verde de "número armazenado como texto"
    ..write('<ignoredErrors><ignoredError sqref="A1:$ultimaCol" numberStoredAsText="1"/></ignoredErrors>')
    ..write('</worksheet>');
  return _Aba(nome, xml.toString(), filtro: filtro);
}

/// Aba de duas colunas (rótulo/valor) montada linha a linha.
class _Chaves {
  _Chaves(this.ctx);
  final _Contexto ctx;
  final StringBuffer _b = StringBuffer();
  int linha = 0;

  void titulo(String t) {
    linha++;
    _b.write('<row r="$linha" ht="24" customHeight="1">');
    _celulaEstilo(_b, ctx, 0, linha, t, _E.titulo);
    _b.write('</row>');
  }

  void aviso(String t, {double altura = 48}) {
    linha++;
    _b.write('<row r="$linha" ht="$altura" customHeight="1">');
    _celulaEstilo(_b, ctx, 0, linha, t, _E.aviso);
    _b.write('<c r="${_ref(1, linha)}" s="${_E.aviso}"/>');
    _b.write('</row>');
    _mesclar.add('A$linha:B$linha');
  }

  void vazio() => linha++;

  void secao(String t, {String? segundaColuna}) {
    linha++;
    _b.write('<row r="$linha">');
    _celulaEstilo(_b, ctx, 0, linha, t, _E.cabecalho);
    _celulaEstilo(_b, ctx, 1, linha, segundaColuna ?? '', _E.cabecalho);
    _b.write('</row>');
  }

  /// Linha rótulo/valor. Valor ausente (`null` ou vazio) → a linha NÃO é escrita (nada é inventado).
  void par(String rotulo, Object? valor, {bool numero = false}) {
    if (valor == null || (valor is String && valor.trim().isEmpty)) return;
    linha++;
    _b.write('<row r="$linha">');
    _celulaEstilo(_b, ctx, 0, linha, rotulo, _E.rotulo);
    _celula(_b, ctx, 1, linha, valor, numero: numero, largo: true);
    _b.write('</row>');
  }

  final List<String> _mesclar = [];

  _Aba pronta(String nome, {double larguraRotulo = 40, double larguraValor = 90}) {
    final xml = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n')
      ..write('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
      ..write('<dimension ref="A1:B${linha < 1 ? 1 : linha}"/>')
      ..write('<sheetViews><sheetView showGridLines="0" workbookViewId="0"/></sheetViews>')
      ..write('<sheetFormatPr defaultRowHeight="15"/>')
      ..write(_cols([larguraRotulo, larguraValor]))
      ..write('<sheetData>')
      ..write(_b)
      ..write('</sheetData>');
    if (_mesclar.isNotEmpty) {
      xml.write('<mergeCells count="${_mesclar.length}">');
      for (final m in _mesclar) {
        xml.write('<mergeCell ref="$m"/>');
      }
      xml.write('</mergeCells>');
    }
    xml
      ..write('<pageMargins left="0.5" right="0.5" top="0.75" bottom="0.75" header="0.3" footer="0.3"/>')
      ..write('<pageSetup orientation="portrait" fitToHeight="0"/>')
      ..write('</worksheet>');
    return _Aba(nome, xml.toString());
  }
}

const _indicadores = <(String, String)>[
  ('previstos', 'Previstos (bens do escopo)'),
  ('encontrados_unicos', 'Encontrados (únicos)'),
  ('encontrados_sem_divergencia', 'Encontrados sem divergência'),
  ('encontrados_com_divergencia', 'Encontrados com divergência'),
  ('pendentes_conferencia', 'Pendentes (não encontrados na conferência)'),
  ('ocorrencias_fora_do_escopo', 'Ocorrências fora do escopo'),
  ('ocorrencias_outra_gerencia', 'Ocorrências de outra gerência'),
  ('nao_identificados', 'Etiquetas não identificadas'),
  ('divergencias_pendentes_revisao', 'Divergências pendentes de revisão'),
  ('divergencias_em_analise', 'Divergências em análise'),
  ('divergencias_confirmadas', 'Divergências confirmadas'),
  ('leituras_validas', 'Leituras válidas'),
  ('leituras_anuladas', 'Leituras anuladas'),
  ('evidencias_posteriores', 'Evidências posteriores ao encerramento'),
  ('sessoes_encerradas', 'Sessões encerradas'),
  ('sessoes_abertas', 'Sessões abertas'),
];

_Aba _montarResumo(DadosRelatorio d, _Contexto ctx) {
  final c = d.campanha, r = d.resultado, ind = d.indicadores;
  final k = _Chaves(ctx);
  k.titulo('Inventário patrimonial — Resumo');
  k.aviso(avisoPlanilhaLocal);
  k.vazio();
  k.secao('Campanha', segundaColuna: '');
  k.par('Campanha', c['nome']);
  k.par('Identificação', c['identificacao']);
  k.par('Exercício', c['exercicio']);
  final gNome = c['gerencia_nome'], gSigla = c['gerencia_sigla'];
  k.par('Gerência', gNome != null && gSigla != null && '$gSigla'.isNotEmpty ? '$gNome ($gSigla)' : (gNome ?? gSigla));
  k.par('Período — início', c['periodo_inicio']);
  k.par('Período — fim', c['periodo_fim']);
  k.par('Data de referência', c['data_referencia']);
  k.par('Criada por', c['criado_por_nome']);
  k.par('Criada em', c['criado_em']);
  k.vazio();
  k.secao('Resultado congelado', segundaColuna: '');
  k.par('Versão do escopo', r['versao_escopo']);
  k.par('Tipo de finalização', r['tipo_finalizacao']);
  k.par('Finalizado por', r['finalizado_por_nome']);
  k.par('Finalizado em', r['finalizado_em']);
  k.par('Justificativa', r['justificativa']);
  k.par('Ressalvas', r['ressalvas']);
  k.par('Ressalva de sincronização', r['ressalva_sincronizacao']);
  k.par('Hash do resultado (SHA-256)', d.hashResultado.isEmpty ? null : d.hashResultado);
  k.vazio();
  k.secao('Indicadores congelados', segundaColuna: 'Valor');
  for (final (chave, rotulo) in _indicadores) {
    final v = ind[chave];
    k.par(rotulo, v, numero: v is num);
  }
  k.vazio();
  final t = totaisDosItens(d);
  k.secao('Totais recalculados a partir dos itens', segundaColuna: 'Valor');
  k.par('Previstos (itens do escopo)', t['previstos'], numero: true);
  k.par('Encontrados (únicos)', t['encontrados_unicos'], numero: true);
  k.par('Encontrados sem divergência', t['encontrados_sem_divergencia'], numero: true);
  k.par('Encontrados com divergência', t['encontrados_com_divergencia'], numero: true);
  k.par('Não encontrados na conferência', t['nao_encontrados'], numero: true);
  final rec = reconciliar(d);
  k.par('Reconciliação com os indicadores congelados', rec.isEmpty ? 'Consistente: os totais dos itens batem com o resultado congelado.' : 'INCONSISTENTE — ${rec.join('; ')}');
  return k.pronta('Resumo');
}

_Aba _montarInformacoes(DadosRelatorio d, _Contexto ctx, {required Map<String, int> linhas}) {
  final k = _Chaves(ctx);
  final c = d.campanha;
  k.titulo('Informações da exportação');
  k.aviso(avisoPlanilhaLocal);
  k.vazio();
  k.secao('Identificação', segundaColuna: '');
  k.par('Campanha', c['nome']);
  k.par('Identificação', c['identificacao']);
  k.par('Exercício', c['exercicio']);
  k.par('Hash do resultado congelado (SHA-256)', d.hashResultado.isEmpty ? null : d.hashResultado);
  k.vazio();
  k.secao('Origem dos dados', segundaColuna: '');
  k.par('Fonte', 'Resultado congelado e verificado da campanha (inventario_resultados / inventario_resultado_itens), lido pelas RPCs inventario_relatorio_*. O cadastro atual de patrimônios NÃO é usado.');
  k.par('Natureza do arquivo', 'Exportação local não certificada. Gerada pelo aplicativo InvTec neste computador; não passa pelo servidor, não é assinada e não possui aprovação institucional.');
  k.par('Gerada em (UTC)', d.geradoEm.toUtc().toIso8601String());
  k.par('Versão do formato da planilha', versaoFormatoPlanilha, numero: true);
  k.par('Versão do formato de exportação (dados)', versaoFormatoExportacao, numero: true);
  k.vazio();
  k.secao('Conteúdo', segundaColuna: 'Linhas');
  for (final e in linhas.entries) {
    k.par(e.key, e.value, numero: true);
  }
  k.vazio();
  k.secao('Observações', segundaColuna: '');
  k.par('Identificadores', 'Tombamentos, números de série e IDs são gravados como TEXTO: zeros à esquerda são preservados.');
  k.par('Datas e horas', 'Mantidas exatamente como entregues pelo servidor (ISO 8601). Nenhum fuso horário foi aplicado.');
  k.par('Rótulos', 'Resultados, tipos e situações aparecem com rótulos legíveis; cada rótulo corresponde a um único código do resultado congelado. Valores sem rótulo conhecido aparecem como no original.');
  k.par('Campos ausentes', 'Campos que não constam no resultado congelado ficam em branco; nenhum valor foi estimado ou inventado.');
  k.par('Pendências', 'Lista os patrimônios do escopo com resultado "Não encontrado na conferência". Não indica extravio.');
  k.par('Não incluídos', 'Movimentações patrimoniais, histórico de posse e evidências fotográficas constam apenas no JSON e nos CSV de movimentações.');
  for (final a in d.avisos) {
    k.par('Aviso de coleta', a);
  }
  k.par('Caracteres inválidos substituídos', ctx.invalidosSubstituidos == 0 ? null : '${ctx.invalidosSubstituidos} (trocados por U+FFFD por serem proibidos em XML)');
  k.par('Células truncadas', ctx.celulasTruncadas == 0 ? null : '${ctx.celulasTruncadas} (acima de $_limiteCelula caracteres)');
  return k.pronta('Informações');
}

// ============================================================ pacote OOXML
String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

const _estilos = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<fonts count="5">
<font><sz val="11"/><name val="Calibri"/><family val="2"/></font>
<font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/><family val="2"/></font>
<font><b/><sz val="14"/><name val="Calibri"/><family val="2"/></font>
<font><b/><sz val="11"/><name val="Calibri"/><family val="2"/></font>
<font><b/><sz val="11"/><color rgb="FF9C0006"/><name val="Calibri"/><family val="2"/></font>
</fonts>
<fills count="4">
<fill><patternFill patternType="none"/></fill>
<fill><patternFill patternType="gray125"/></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FF1F4E78"/><bgColor indexed="64"/></patternFill></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFFFF2CC"/><bgColor indexed="64"/></patternFill></fill>
</fills>
<borders count="2">
<border><left/><right/><top/><bottom/><diagonal/></border>
<border><left style="thin"><color rgb="FFBFBFBF"/></left><right style="thin"><color rgb="FFBFBFBF"/></right><top style="thin"><color rgb="FFBFBFBF"/></top><bottom style="thin"><color rgb="FFBFBFBF"/></bottom><diagonal/></border>
</borders>
<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
<cellXfs count="11">
<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
<xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="left" vertical="center" wrapText="1"/></xf>
<xf numFmtId="49" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
<xf numFmtId="49" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" quotePrefix="1"/>
<xf numFmtId="1" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
<xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/>
<xf numFmtId="0" fontId="3" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="49" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="0" fontId="4" fillId="3" borderId="0" xfId="0" applyFont="1" applyFill="1" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
<xf numFmtId="49" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1" quotePrefix="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="1" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1"><alignment horizontal="left" vertical="top"/></xf>
</cellXfs>
<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''';

Uint8List _empacotar(DadosRelatorio d, _Contexto ctx, List<_Aba> abas) {
  final arq = Archive();
  void add(String nome, String conteudo) {
    final bytes = utf8.encode(conteudo);
    arq.addFile(ArchiveFile(nome, bytes.length, bytes));
  }

  const cab = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
  final tipos = StringBuffer('$cab<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">')
    ..write('<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>')
    ..write('<Default Extension="xml" ContentType="application/xml"/>')
    ..write('<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>');
  for (var i = 0; i < abas.length; i++) {
    tipos.write('<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>');
  }
  tipos
    ..write('<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>')
    ..write('<Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>')
    ..write('<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>')
    ..write('<Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>')
    ..write('</Types>');
  add('[Content_Types].xml', tipos.toString());

  add(
    '_rels/.rels',
    '$cab<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
    '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
    '<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>'
    '</Relationships>',
  );

  final titulo = _esc('Inventário patrimonial — ${d.campanha['nome'] ?? ''} (exportação local)');
  add(
    'docProps/core.xml',
    '$cab<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
    'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" '
    'xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
    '<dc:title>$titulo</dc:title><dc:creator>InvTec</dc:creator>'
    '<dcterms:created xsi:type="dcterms:W3CDTF">${d.geradoEm.toUtc().toIso8601String().split('.').first}Z</dcterms:created>'
    '</cp:coreProperties>',
  );
  add(
    'docProps/app.xml',
    '$cab<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>InvTec</Application></Properties>',
  );

  final livro = StringBuffer('$cab<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">')
    ..write('<bookViews><workbookView xWindow="0" yWindow="0" windowWidth="28800" windowHeight="15000"/></bookViews><sheets>');
  for (var i = 0; i < abas.length; i++) {
    livro.write('<sheet name="${_esc(abas[i].nome)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>');
  }
  livro.write('</sheets>');
  final nomes = StringBuffer();
  for (var i = 0; i < abas.length; i++) {
    final f = abas[i].filtro;
    if (f == null) continue;
    final partes = f.split(':');
    String abs(String ref) {
      final m = RegExp(r'^([A-Z]+)(\d+)$').firstMatch(ref)!;
      return '\$${m.group(1)}\$${m.group(2)}';
    }
    nomes.write('<definedName name="_xlnm._FilterDatabase" localSheetId="$i" hidden="1">\'${_esc(abas[i].nome)}\'!${abs(partes[0])}:${abs(partes[1])}</definedName>');
  }
  if (nomes.isNotEmpty) livro.write('<definedNames>$nomes</definedNames>');
  livro.write('</workbook>');
  add('xl/workbook.xml', livro.toString());

  final rels = StringBuffer('$cab<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">');
  for (var i = 0; i < abas.length; i++) {
    rels.write('<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${i + 1}.xml"/>');
  }
  rels
    ..write('<Relationship Id="rId${abas.length + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>')
    ..write('<Relationship Id="rId${abas.length + 2}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>')
    ..write('</Relationships>');
  add('xl/_rels/workbook.xml.rels', rels.toString());

  add('xl/styles.xml', _estilos);
  for (var i = 0; i < abas.length; i++) {
    add('xl/worksheets/sheet${i + 1}.xml', abas[i].xml);
  }

  // Deve ser montado POR ÚLTIMO: as abas registram os textos ao serem geradas (já foram) e o resumo/informações
  // contam substituições — por isso as Informações são montadas antes do empacotamento.
  final ss = StringBuffer('$cab<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="${ctx.referencias}" uniqueCount="${ctx.textos.length}">');
  for (final t in ctx.textos) {
    ss.write('<si><t xml:space="preserve">${_esc(t)}</t></si>');
  }
  ss.write('</sst>');
  add('xl/sharedStrings.xml', ss.toString());

  final zip = ZipEncoder().encode(arq);
  return Uint8List.fromList(zip!);
}
