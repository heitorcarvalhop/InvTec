import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_dados.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_exportacao.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_xlsx.dart';

/// Planilha Excel do Inventário: a leitura é INDEPENDENTE do gerador — o arquivo é aberto (1) pelo pacote `excel`
/// (leitor de terceiros, mesmo critério de compatibilidade do Excel) e (2) por um leitor mínimo de OOXML que
/// confere tipos, estilos e fórmulas diretamente no XML.

// ------------------------------------------------------------------ dados simulados (resultado congelado)
const _sem = 'ENCONTRADO_SEM_DIVERGENCIA', _com = 'ENCONTRADO_COM_DIVERGENCIA', _nao = 'NAO_ENCONTRADO';

String _tomb(int i) => (i + 1).toString().padLeft(8, '0'); // 00000001 … zeros à esquerda

DadosRelatorio _dados(
  int n, {
  Map<String, dynamic> Function(int i, Map<String, dynamic> base)? ajustaItem,
  bool indicadoresDiferentes = false,
  Map<String, dynamic>? campanha,
  List<String> avisos = const [],
}) {
  final itens = <Map<String, dynamic>>[];
  final leituras = <Map<String, dynamic>>[];
  final divergencias = <Map<String, dynamic>>[];
  var sem = 0, com = 0, nao = 0;
  for (var i = 0; i < n; i++) {
    final r = i % 10 == 0 ? _nao : (i % 10 == 1 ? _com : _sem);
    switch (r) {
      case _sem:
        sem++;
      case _com:
        com++;
      default:
        nao++;
    }
    final base = <String, dynamic>{
      'patrimonio_id': 'pat-${i.toString().padLeft(6, '0')}',
      'numero_patrimonio': _tomb(i),
      'descricao': 'Notebook $i',
      'tipo_nome': 'Computador',
      'marca': 'Marca ${i % 7}',
      'modelo': 'Modelo ${i % 13}',
      'numero_serie': '000${i % 1000}',
      'status_cadastral': 'EM_USO',
      'gerencia_nome': 'Gerência de Tecnologia',
      'localizacao_cadastral': 'Sala ${i % 40}',
      'posse_atual_nome': 'Servidor ${i % 50}',
      'data_aquisicao': '2020-01-15',
      'resultado_final': r,
      'qtd_conferencias': r == _nao ? 0 : 1,
      'primeira_lido_em': r == _nao ? null : '2026-11-20T10:00:00+00:00',
      'ultima_lido_em': r == _nao ? null : '2026-11-20T10:00:00+00:00',
      'localizacao_observada': r == _nao ? null : 'Sala ${i % 40}',
      'estado_conservacao': r == _nao ? null : 'BOM',
      'observacao_leitura': null,
      'conferente_nome': r == _nao ? null : 'Conferente ${i % 9}',
    };
    itens.add(ajustaItem == null ? base : ajustaItem(i, base));
    if (r != _nao) {
      leituras.add({
        'id': 'leit-$i', 'sessao_id': 'sess-${i % 5}', 'usuario_nome': 'Conferente ${i % 9}', 'tombamento_lido': _tomb(i),
        'metodo': 'SCANNER', 'lido_em': '2026-11-20T10:00:00+00:00', 'recebido_em': '2026-11-20T10:00:01+00:00', 'resultado': r,
        'aceite': 'ACEITA', 'localizacao_observada': 'Sala ${i % 40}', 'estado_conservacao': 'BOM', 'observacao': null, 'anulada': false,
      });
    }
    if (r == _com) {
      divergencias.add({
        'id': 'div-$i', 'tipo': 'LOCALIZACAO_DIVERGENTE', 'status': i % 20 == 1 ? 'CONFIRMADA' : 'PENDENTE', 'numero_patrimonio': _tomb(i),
        'tombamento_lido': _tomb(i), 'leitura_anulada': false, 'decisao': null, 'revisado_por_nome': null, 'revisado_em': null, 'observacao_revisao': null,
      });
    }
  }
  final delta = indicadoresDiferentes ? 1 : 0;
  return DadosRelatorio(
    cabecalho: {
      'campanha': campanha ??
          {
            'id': 'inv-1', 'nome': 'Inventário GETEC 2026', 'identificacao': 'INV-2026-01', 'exercicio': 2026,
            'gerencia_nome': 'Gerência de Tecnologia', 'gerencia_sigla': 'GETEC', 'periodo_inicio': '2026-11-01', 'periodo_fim': '2026-11-30',
          },
      'resultado': {
        'hash_resultado': 'a' * 64, 'versao_escopo': 2, 'tipo_finalizacao': 'NORMAL', 'finalizado_por_nome': 'Gestor', 'finalizado_em': '2026-12-01T09:00:00+00:00',
        'indicadores': {
          'previstos': n + delta, 'encontrados_unicos': sem + com, 'encontrados_sem_divergencia': sem, 'encontrados_com_divergencia': com,
          'pendentes_conferencia': nao, 'leituras_validas': leituras.length, 'divergencias_confirmadas': divergencias.where((d) => d['status'] == 'CONFIRMADA').length,
        },
      },
    },
    itens: itens,
    leituras: leituras,
    divergencias: divergencias,
    movimentacoes: const [],
    posse: const [],
    evidencias: const [],
    geradoEm: DateTime.utc(2026, 12, 2, 12),
    avisos: avisos,
  );
}

// ------------------------------------------------------------------ leitor independente (OOXML bruto)
class _Cel {
  _Cel(this.texto, this.numero, this.estilo, this.compartilhada);
  final String? texto;
  final num? numero;
  final int estilo;
  final bool compartilhada;
}

class _Planilha {
  _Planilha(this.celulas, this.xml);
  final Map<String, _Cel> celulas; // "A1" → célula
  final String xml;
  int get linhas => celulas.keys.map((k) => int.parse(k.replaceAll(RegExp('[A-Z]'), ''))).fold(0, (a, b) => a > b ? a : b);
  String? t(String ref) => celulas[ref]?.texto;
}

String _desescapar(String s) => s.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&');

class _Livro {
  _Livro(this.arquivos, this.abas, this.textos);
  final Map<String, String> arquivos;
  final Map<String, _Planilha> abas;
  final List<String> textos;
}

_Livro _lerBruto(Uint8List bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  final arq = <String, String>{for (final f in zip.files.where((f) => f.isFile)) f.name: utf8.decode(f.content as List<int>)};
  final textos = [
    for (final m in RegExp(r'<si><t xml:space="preserve">(.*?)</t></si>', dotAll: true).allMatches(arq['xl/sharedStrings.xml']!)) _desescapar(m.group(1)!),
  ];
  final abas = <String, _Planilha>{};
  for (final m in RegExp(r'<sheet name="([^"]+)" sheetId="(\d+)"').allMatches(arq['xl/workbook.xml']!)) {
    final xml = arq['xl/worksheets/sheet${m.group(2)}.xml']!;
    final cel = <String, _Cel>{};
    for (final c in RegExp(r'<c r="([A-Z]+\d+)" s="(\d+)"(?: t="(\w+)")?(?:/>|><v>(.*?)</v></c>)', dotAll: true).allMatches(xml)) {
      final v = c.group(4);
      final tipo = c.group(3);
      cel[c.group(1)!] = tipo == 's'
          ? _Cel(textos[int.parse(v!)], null, int.parse(c.group(2)!), true)
          : _Cel(null, v == null ? null : num.parse(v), int.parse(c.group(2)!), false);
    }
    abas[_desescapar(m.group(1)!)] = _Planilha(cel, xml);
  }
  return _Livro(arq, abas, textos);
}

String _txt(CellValue? v) => v == null ? '' : (v is TextCellValue ? v.value.text ?? '' : v.toString());

void main() {
  group('Planilha Excel do Inventário (exportação local do resultado congelado)', () {
    test('estrutura: seis abas na ordem pedida, abre no leitor de terceiros e traz o aviso de exportação local', () {
      final bytes = gerarPlanilhaXlsx(_dados(5));
      final livro = _lerBruto(bytes);
      expect(livro.abas.keys.toList(), ['Resumo', 'Patrimônios', 'Conferências', 'Divergências', 'Pendências', 'Informações']);

      final ex = Excel.decodeBytes(bytes);
      expect(ex.tables.keys.toList(), ['Resumo', 'Patrimônios', 'Conferências', 'Divergências', 'Pendências', 'Informações']);
      for (final nome in ['Resumo', 'Informações']) {
        final texto = ex.tables[nome]!.rows.expand((r) => r).map((c) => _txt(c?.value)).join('\n');
        expect(texto, contains('EXPORTAÇÃO LOCAL'), reason: nome);
        expect(texto, contains('NÃO é documento institucional'), reason: nome);
        expect(texto, contains('NÃO é assinada'), reason: nome);
      }
      final info = ex.tables['Informações']!.rows.expand((r) => r).map((c) => _txt(c?.value)).join('\n');
      expect(info, contains('Resultado congelado'));
      expect(info, contains('O cadastro atual de patrimônios NÃO é usado'));
      expect(info, contains('a' * 64));
      expect(info, contains('2026-12-02T12:00:00.000Z'));
    });

    test('Patrimônios: cabeçalhos claros, tombamento como TEXTO com zeros à esquerda, números como número', () {
      final d = _dados(12);
      final bytes = gerarPlanilhaXlsx(d);
      final aba = _lerBruto(bytes).abas['Patrimônios']!;
      expect(aba.t('A1'), 'Tombamento');
      expect(aba.t('B1'), 'Descrição');
      expect(aba.t('H1'), 'Gerência');
      expect(aba.t('I1'), 'Localização cadastral');
      expect(aba.t('L1'), 'Resultado da conferência');
      expect(aba.linhas, 13);
      for (var i = 0; i < 12; i++) {
        final c = aba.celulas['A${i + 2}']!;
        expect(c.texto, _tomb(i));
        expect(c.compartilhada, isTrue, reason: 'tombamento é string, nunca número');
        expect(c.estilo, 2, reason: 'formato de texto (@)');
        expect(aba.celulas['F${i + 2}']!.compartilhada, isTrue); // número de série '000…' também é texto
      }
      // qtd_conferencias é número de verdade
      expect(aba.celulas['M2']!.numero, 0); // i=0 não encontrado
      expect(aba.celulas['M3']!.numero, 1);
      expect(aba.celulas['M3']!.compartilhada, isFalse);

      // leitor de terceiros: mesmo conteúdo
      final ex = Excel.decodeBytes(bytes).tables['Patrimônios']!;
      expect(_txt(ex.rows[1][0]?.value), '00000001');
      expect(ex.rows[1][0]?.value, isA<TextCellValue>());
      expect(_txt(ex.rows[2][0]?.value), '00000002');
      expect(ex.rows[2][12]?.value, isA<IntCellValue>());
      expect(ex.maxRows, 13);
    });

    test('situação e totais iguais ao resultado congelado (Resumo, Patrimônios e Pendências)', () {
      final d = _dados(100);
      final livro = _lerBruto(gerarPlanilhaXlsx(d));
      final ind = d.indicadores;

      // Resumo: indicadores congelados e totais recalculados dos itens, linha a linha
      final resumo = livro.abas['Resumo']!;
      final pares = <String, num?>{};
      for (var r = 1; r <= resumo.linhas; r++) {
        final rot = resumo.t('A$r');
        if (rot != null) pares[rot] = resumo.celulas['B$r']?.numero;
      }
      expect(pares['Previstos (bens do escopo)'], ind['previstos']);
      expect(pares['Encontrados (únicos)'], ind['encontrados_unicos']);
      expect(pares['Encontrados sem divergência'], ind['encontrados_sem_divergencia']);
      expect(pares['Encontrados com divergência'], ind['encontrados_com_divergencia']);
      expect(pares['Pendentes (não encontrados na conferência)'], ind['pendentes_conferencia']);
      expect(pares['Leituras válidas'], ind['leituras_validas']);
      expect(pares['Divergências confirmadas'], ind['divergencias_confirmadas']);
      final t = totaisDosItens(d);
      expect(pares['Previstos (itens do escopo)'], t['previstos']);
      expect(pares['Não encontrados na conferência'], t['nao_encontrados']);
      expect(livro.textos.any((s) => s.startsWith('Consistente')), isTrue);

      // Patrimônios: contagem por situação == indicadores congelados
      final pat = livro.abas['Patrimônios']!;
      final porSituacao = <String, int>{};
      for (var r = 2; r <= pat.linhas; r++) {
        porSituacao.update(pat.t('L$r')!, (v) => v + 1, ifAbsent: () => 1);
      }
      expect(pat.linhas - 1, ind['previstos']);
      expect(porSituacao['Encontrado, sem divergência'], ind['encontrados_sem_divergencia']);
      expect(porSituacao['Encontrado, com divergência'], ind['encontrados_com_divergencia']);
      expect(porSituacao['Não encontrado na conferência'], ind['pendentes_conferencia']);

      // Pendências: exatamente os não encontrados, na mesma ordem
      final pend = livro.abas['Pendências']!;
      expect(pend.linhas - 1, ind['pendentes_conferencia']);
      final esperados = d.itens.where((i) => i['resultado_final'] == _nao).map((i) => i['numero_patrimonio']).toList();
      expect([for (var r = 2; r <= pend.linhas; r++) pend.t('A$r')], esperados);
      for (var r = 2; r <= pend.linhas; r++) {
        expect(pend.t('K$r'), 'Não encontrado na conferência');
      }

      // Conferências e Divergências: uma linha por registro
      expect(livro.abas['Conferências']!.linhas - 1, d.leituras.length);
      expect(livro.abas['Divergências']!.linhas - 1, d.divergencias.length);
      expect(livro.abas['Divergências']!.t('A2'), 'Localização divergente');
    });

    test('inconsistência entre itens e indicadores congelados NÃO é escondida', () {
      final livro = _lerBruto(gerarPlanilhaXlsx(_dados(30, indicadoresDiferentes: true)));
      expect(livro.textos.any((s) => s.startsWith('INCONSISTENTE') && s.contains('previstos')), isTrue);
      expect(livro.textos.any((s) => s.startsWith('Consistente')), isFalse);
    });

    test('valores seguros: nada é fórmula; textos iniciados em = + - @ recebem quotePrefix; leitor de terceiros os lê como texto', () {
      const perigosos = ['=1+1', '+SUM(A1:A9)', '-2+3', '@SOMA(1)', '=HYPERLINK("http://x","clique")', '\t=cmd'];
      final d = _dados(perigosos.length, ajustaItem: (i, b) => {...b, 'descricao': perigosos[i], 'observacao_leitura': perigosos[i], 'marca': perigosos[i]});
      final bytes = gerarPlanilhaXlsx(d);
      final livro = _lerBruto(bytes);
      for (final e in livro.arquivos.entries.where((e) => e.key.startsWith('xl/worksheets/'))) {
        expect(e.value, isNot(contains('<f>')), reason: e.key);
        expect(e.value, isNot(contains('<f ')), reason: e.key);
        expect(e.value, isNot(contains('t="str"')), reason: e.key);
      }
      final pat = livro.abas['Patrimônios']!;
      for (var i = 0; i < perigosos.length; i++) {
        final c = pat.celulas['B${i + 2}']!;
        expect(c.texto, perigosos[i]);
        expect(c.compartilhada, isTrue);
        expect(c.estilo, 3, reason: 'texto + quotePrefix');
      }
      expect(livro.arquivos['xl/styles.xml'], contains('quotePrefix="1"'));
      final ex = Excel.decodeBytes(bytes).tables['Patrimônios']!;
      for (var i = 0; i < perigosos.length; i++) {
        expect(ex.rows[i + 1][1]?.value, isA<TextCellValue>());
        expect(_txt(ex.rows[i + 1][1]?.value), perigosos[i]);
      }
    });

    test('acentuação e caracteres especiais preservados; XML inválido substituído e CONTADO; texto longo truncado e CONTADO', () {
      const especial = 'Ação — ç ñ ü Ø 日本語 😀 & <b> "aspas" \'apóstrofo\'';
      final longo = 'x' * 40000;
      final d = _dados(4, ajustaItem: (i, b) => switch (i) {
        0 => {...b, 'descricao': especial},
        1 => {...b, 'descricao': 'a\u0001b\u0008c\u000Bd￾e'},
        2 => {...b, 'descricao': longo},
        _ => {...b, 'descricao': '  espaços  \r\nlinha2\r\n', 'observacao_leitura': 'linha1\nlinha2'},
      });
      final bytes = gerarPlanilhaXlsx(d);
      final pat = _lerBruto(bytes).abas['Patrimônios']!;
      expect(pat.t('B2'), especial);
      expect(pat.t('B3'), 'a�b�c�d�e');
      expect(pat.t('B4')!.length, 32767);
      expect(pat.t('B5'), '  espaços  \nlinha2\n'); // espaços preservados; CRLF normalizado
      final ex = Excel.decodeBytes(bytes);
      expect(_txt(ex.tables['Patrimônios']!.rows[1][1]?.value), especial);
      final info = ex.tables['Informações']!.rows.expand((r) => r).map((c) => _txt(c?.value)).join('\n');
      expect(info, contains('Caracteres inválidos substituídos'));
      expect(info, contains('4 (trocados por U+FFFD'));
      expect(info, contains('Células truncadas'));
    });

    test('campo ausente fica em branco e nada é inventado (sem linha de Justificativa, sem célula de série)', () {
      final d = _dados(3, ajustaItem: (i, b) => {...b, 'numero_serie': null, 'marca': ''});
      final livro = _lerBruto(gerarPlanilhaXlsx(d));
      final pat = livro.abas['Patrimônios']!;
      expect(pat.celulas.containsKey('F2'), isFalse);
      expect(pat.celulas.containsKey('D2'), isFalse);
      final resumo = livro.abas['Resumo']!;
      final rotulos = [for (var r = 1; r <= resumo.linhas; r++) resumo.t('A$r')];
      expect(rotulos, isNot(contains('Justificativa')));
      expect(rotulos, isNot(contains('Ressalvas')));
      expect(rotulos, isNot(contains('Criada por')));
      expect(rotulos, contains('Campanha'));
      expect(livro.abas['Resumo']!.t('B${rotulos.indexOf('Gerência') + 1}'), 'Gerência de Tecnologia (GETEC)');
    });

    test('cabeçalho fixo, filtro em todas as colunas, larguras e nome oculto do filtro (compatibilidade com o Excel)', () {
      final livro = _lerBruto(gerarPlanilhaXlsx(_dados(20)));
      for (final nome in ['Patrimônios', 'Conferências', 'Divergências', 'Pendências']) {
        final xml = livro.abas[nome]!.xml;
        expect(xml, contains('<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>'), reason: nome);
        expect(xml, contains('<autoFilter ref="A1:'), reason: nome);
        expect(xml, contains('customWidth="1"'), reason: nome);
        // ordem dos elementos exigida pelo esquema: sheetData → autoFilter → pageMargins
        expect(xml.indexOf('</sheetData>'), lessThan(xml.indexOf('<autoFilter')));
        expect(xml.indexOf('<autoFilter'), lessThan(xml.indexOf('<pageMargins')));
      }
      final wb = livro.arquivos['xl/workbook.xml']!;
      expect(wb, contains('_xlnm._FilterDatabase'));
      expect(wb, contains("'Patrimônios'!\$A\$1:\$T\$21"));
      expect(livro.arquivos['[Content_Types].xml'], contains('sharedStrings'));
      // XML bem formado: toda parte é lida pelo leitor de terceiros sem erro (decodeBytes já exigiu isso)
      for (final e in livro.arquivos.entries) {
        expect(e.value.startsWith('<?xml'), isTrue, reason: e.key);
      }
    });

    test('campanha vazia (0 patrimônios) gera planilha válida só com cabeçalhos', () {
      final bytes = gerarPlanilhaXlsx(_dados(0));
      final ex = Excel.decodeBytes(bytes);
      expect(ex.tables['Patrimônios']!.maxRows, 1);
      expect(_txt(ex.tables['Patrimônios']!.rows[0][0]?.value), 'Tombamento');
      expect(ex.tables['Pendências']!.maxRows, 1);
    });

    test('avisos de coleta (seções não carregadas) constam na aba Informações', () {
      final livro = _lerBruto(gerarPlanilhaXlsx(_dados(2, avisos: ['Movimentações patrimoniais NÃO incluídas: sem permissão'])));
      expect(livro.textos, contains('Movimentações patrimoniais NÃO incluídas: sem permissão'));
    });

    test('~11.450 patrimônios: gera, abre em leitor independente, totais e identificadores sem perda', () {
      const n = 11450;
      final d = _dados(n);
      final cron = Stopwatch()..start();
      final bytes = gerarPlanilhaXlsx(d);
      final geracao = cron.elapsedMilliseconds;
      // ignore: avoid_print
      print('XLSX $n patrimônios: ${bytes.length ~/ 1024} KB em $geracao ms');
      expect(geracao, lessThan(20000));
      expect(bytes.length, lessThan(15 * 1024 * 1024));

      // (1) leitor bruto: todas as linhas, todos os tombamentos como texto íntegro e únicos
      final livro = _lerBruto(bytes);
      final pat = livro.abas['Patrimônios']!;
      expect(pat.linhas, n + 1);
      final vistos = <String>{};
      for (var r = 2; r <= n + 1; r++) {
        final c = pat.celulas['A$r']!;
        expect(c.compartilhada, isTrue);
        expect(c.texto, _tomb(r - 2));
        vistos.add(c.texto!);
      }
      expect(vistos.length, n);
      final ind = d.indicadores;
      final nao = [for (var r = 2; r <= n + 1; r++) pat.t('L$r')].where((s) => s == 'Não encontrado na conferência').length;
      expect(nao, ind['pendentes_conferencia']);
      expect(livro.abas['Pendências']!.linhas - 1, ind['pendentes_conferencia']);
      expect(livro.abas['Conferências']!.linhas - 1, ind['leituras_validas']);
      expect(livro.abas['Divergências']!.linhas - 1, d.divergencias.length);
      expect(pat.xml, contains('<autoFilter ref="A1:T${n + 1}"/>'));

      // (2) leitor de terceiros (o mesmo critério de "abre no Excel")
      final ex = Excel.decodeBytes(bytes);
      final tp = ex.tables['Patrimônios']!;
      expect(tp.maxRows, n + 1);
      expect(_txt(tp.rows[1][0]?.value), '00000001');
      expect(_txt(tp.rows[n][0]?.value), _tomb(n - 1));
      expect(tp.rows[n][0]?.value, isA<TextCellValue>());
      expect(ex.tables['Pendências']!.maxRows - 1, ind['pendentes_conferencia']);
    }, timeout: const Timeout(Duration(minutes: 4)));
  });
}
