import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_exportacao.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_models.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_dados.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_exportacao.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_pdf.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_servico.dart';
import 'package:pdfrx/pdfrx.dart';

import '../fake_inventario_repository.dart';

String _norm(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

/// Leitor CSV independente (BOM opcional, `;`, aspas com "" e quebras de linha dentro de campos, linhas terminadas em CRLF).
List<List<String>> _celulasCsv(String csv) {
  final t = csv.startsWith('\u{FEFF}') ? csv.substring(1) : csv;
  final linhas = <List<String>>[];
  var linha = <String>[];
  final cel = StringBuffer();
  var aspas = false;
  for (var i = 0; i < t.length; i++) {
    final c = t[i];
    if (aspas) {
      if (c == '"') {
        if (i + 1 < t.length && t[i + 1] == '"') {
          cel.write('"');
          i++;
        } else {
          aspas = false;
        }
      } else {
        cel.write(c);
      }
    } else if (c == '"') {
      aspas = true;
    } else if (c == ';') {
      linha.add(cel.toString());
      cel.clear();
    } else if (c == '\r' && i + 1 < t.length && t[i + 1] == '\n') {
      linha.add(cel.toString());
      cel.clear();
      linhas.add(linha);
      linha = <String>[];
      i++;
    } else {
      cel.write(c);
    }
  }
  if (cel.isNotEmpty || linha.isNotEmpty) {
    linha.add(cel.toString());
    linhas.add(linha);
  }
  return linhas;
}

Map<String, dynamic> _cab({int previstos = 4, int sem = 2, int com = 1, int pend = 1, String hash = 'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789'}) => {
  'campanha': {
    'id': 'inv-1', 'nome': 'Inventário GETEC 2026', 'exercicio': 2026, 'identificacao': 'INV-2026-01', 'descricao': 'Inventário anual — ação ç',
    'status': 'FINALIZADO', 'gerencia_nome': 'Gerência de Tecnologia', 'gerencia_sigla': 'GETEC', 'periodo_inicio': '2026-11-01', 'periodo_fim': '2026-12-31',
    'data_referencia': '2026-11-24', 'criterios_status': ['DISPONIVEL', 'EM_USO'], 'politica_fotos': 'OPCIONAIS', 'politica_conservacao': 'OPCIONAL',
    'politica_aprovacao': 'PERMITE_AUTOAPROVACAO', 'criado_em': '2026-11-01T12:00:00Z', 'criado_por_nome': 'Gil Gestor',
  },
  'resultado': {
    'versao_escopo': 1, 'tipo_finalizacao': 'NORMAL', 'finalizado_por_nome': 'Gil Gestor', 'finalizado_em': '2026-11-24T18:00:00Z',
    'hash_resultado': hash, 'ressalva_sincronizacao': 'Dispositivos não verificados.', 'bloqueios_liberados': 1,
    'pendencias_na_finalizacao': {'sessoes_abertas': 0, 'leituras_pendentes_declaradas': 0, 'divergencias_pendentes_revisao': 0, 'evidencias_pendentes': 0},
    'indicadores': {
      'previstos': previstos, 'encontrados_unicos': sem + com, 'encontrados_sem_divergencia': sem, 'encontrados_com_divergencia': com, 'pendentes_conferencia': pend,
      'ocorrencias_fora_do_escopo': 0, 'ocorrencias_outra_gerencia': 1, 'nao_identificados': 1, 'divergencias_pendentes_revisao': 0, 'divergencias_em_analise': 1,
      'divergencias_confirmadas': 1, 'leituras_validas': 6, 'leituras_anuladas': 1, 'evidencias_posteriores': 0, 'sessoes_encerradas': 1, 'sessoes_abertas': 0,
    },
  },
  'equipe': [{'nome': 'Olga Operadora', 'perfil': 'OPERADOR', 'funcao': 'CONFERENTE', 'ativo': true}],
  'sessoes': [{'usuario_nome': 'Olga Operadora', 'iniciada_em': '2026-11-10T12:00:00Z', 'encerrada_em': '2026-11-10T15:00:00Z', 'localizacao': 'SALA 1', 'modo_envio': 'AUTOMATICO', 'modo_pesquisa': 'GERAL', 'leituras_enviadas': 6, 'leituras_validas': 5, 'pendentes_declarados': 0}],
  'versoes_escopo': [{'versao': 1, 'criado_em': '2026-11-01T12:00:00Z', 'criado_por_nome': 'Gil Gestor', 'criterios_status': ['DISPONIVEL'], 'qtd_previstos': previstos, 'qtd_adicionados': 0, 'qtd_retirados': 0, 'justificativa': 'abertura'}],
  'bloqueios': [{'escopo': 'GERENCIA', 'ativo': false, 'justificativa': 'conferência', 'ativado_em': '2026-11-05T12:00:00Z', 'ativado_por_nome': 'Gil Gestor', 'suspenso_em': '2026-11-24T18:00:00Z', 'motivo_suspensao': 'finalização'}],
  'excecoes_bloqueio': [{'criado_em': '2026-11-06T12:00:00Z', 'admin_nome': 'Ana Admin', 'valido_ate': '2026-11-06T12:30:00Z', 'usos': 1, 'justificativa': 'correção urgente'}],
  'eventos': [{'tipo': 'BLOQUEIO_ATIVADO', 'realizado_em': '2026-11-05T12:00:00Z', 'realizado_por_nome': 'Gil Gestor', 'detalhes': {'escopo': 'GERENCIA'}}],
  'datas': {'abertura': '2026-11-01T12:00:00Z', 'primeira_leitura': '2026-11-10T12:05:00Z', 'ultima_leitura_contabilizada': '2026-11-10T14:00:00Z', 'consolidacao_iniciada': '2026-11-24T17:00:00Z', 'finalizacao': '2026-11-24T18:00:00Z'},
  'conservacao': {'RUIM': 1, 'NAO_INFORMADO': 2},
  'leituras_por_resultado': {'ENCONTRADO/CONTABILIZAVEL': 3, 'DIVERGENTE_LOCALIZACAO/CONTABILIZAVEL': 1},
  'evidencias': {'total': 1, 'posteriores': 0, 'por_tipo': {'ETIQUETA': 1}},
  'aprovacoes': <Map<String, dynamic>>[],
};

Map<String, dynamic> _item(int i, String res, {String? tomb}) => {
  'patrimonio_id': '00000000-0000-0000-0000-${i.toString().padLeft(12, '0')}',
  'numero_patrimonio': tomb ?? i.toString().padLeft(8, '0'),
  'descricao': 'Notebook $i — descrição çãõ', 'tipo_nome': 'Notebook', 'marca': 'Dell', 'modelo': 'Latitude', 'numero_serie': 'SN$i',
  'status_cadastral': 'DISPONIVEL', 'gerencia_nome': 'Gerência de Tecnologia', 'localizacao_cadastral': 'SALA 1', 'posse_atual_nome': 'Maria Souza',
  'data_aquisicao': '2024-05-01', 'resultado_final': res, 'qtd_conferencias': res == 'NAO_ENCONTRADO' ? 0 : 1,
  'localizacao_observada': res == 'NAO_ENCONTRADO' ? null : 'SALA 1', 'estado_conservacao': res == 'ENCONTRADO_COM_DIVERGENCIA' ? 'RUIM' : null,
  'observacao_leitura': null, 'conferente_nome': res == 'NAO_ENCONTRADO' ? null : 'Olga Operadora',
};

DadosRelatorio _dados({List<Map<String, dynamic>>? itens, Map<String, dynamic>? cab, List<Map<String, dynamic>>? leituras, List<Map<String, dynamic>>? evid}) {
  final it = itens ?? [_item(45872, 'ENCONTRADO_SEM_DIVERGENCIA', tomb: '00045872'), _item(2, 'ENCONTRADO_SEM_DIVERGENCIA', tomb: 'AB-12x'), _item(3, 'ENCONTRADO_COM_DIVERGENCIA', tomb: 'T3'), _item(4, 'NAO_ENCONTRADO', tomb: 'T4')];
  return DadosRelatorio(
    cabecalho: cab ?? _cab(),
    itens: it,
    leituras: leituras ?? [
      {'id': 'l1', 'sessao_id': 's1', 'usuario_nome': 'Olga Operadora', 'tombamento_lido': '00045872', 'metodo': 'CODIGO_BARRAS', 'lido_em': '2026-11-10T12:05:00Z', 'recebido_em': '2026-11-10T12:05:01Z', 'resultado': 'ENCONTRADO', 'aceite': 'CONTABILIZAVEL', 'anulada': false},
      {'id': 'l2', 'sessao_id': 's1', 'usuario_nome': 'Olga Operadora', 'tombamento_lido': 'ZZZ-9', 'metodo': 'MANUAL', 'lido_em': '2026-11-10T12:06:00Z', 'recebido_em': '2026-11-10T12:06:01Z', 'resultado': 'NAO_IDENTIFICADO', 'aceite': 'CONTABILIZAVEL', 'anulada': true},
    ],
    divergencias: [
      {'id': 'd1', 'tipo': 'LOCALIZACAO_DIVERGENTE', 'status': 'CONFIRMADA', 'numero_patrimonio': 'T3', 'tombamento_lido': 'T3', 'leitura_anulada': false, 'decisao': 'CONFIRMADA', 'revisado_por_nome': 'Gil Gestor', 'observacao_revisao': 'bem em trânsito'},
    ],
    movimentacoes: [
      {'id': 'm1', 'numero_patrimonio': '00045872', 'tipo': 'TRANSFERENCIA', 'data_movimentacao': '2026-10-01T12:00:00Z', 'origem_nome': 'Gerência de Tecnologia', 'destino_nome': 'Almoxarifado', 'numero_documento': 'SEI 12345.000001/2026-11', 'realizado_por_nome': 'Gil Gestor', 'fase': 'ANTERIOR_AO_INVENTARIO', 'excepcional': false},
      {'id': 'm2', 'numero_patrimonio': 'AB-12x', 'tipo': 'TRANSFERENCIA', 'data_movimentacao': '2026-11-06T12:10:00Z', 'numero_documento': 'SEI 99999.000009/2026-11', 'realizado_por_nome': 'Ana Admin', 'fase': 'DURANTE_CAMPANHA', 'excepcional': true},
    ],
    posse: [
      {'id': 'h1', 'numero_patrimonio': 'T3', 'tipo_operacao': 'TRANSFERENCIA', 'posse_anterior_nome': 'João', 'posse_nova_nome': 'Maria Souza', 'realizado_por_nome': 'Olga Operadora', 'realizado_em': '2026-11-12T12:00:00Z', 'durante_campanha': true},
    ],
    evidencias: evid ?? const [],
    geradoEm: DateTime.utc(2026, 11, 25, 9),
  );
}

Future<String> _texto(Uint8List pdf) async {
  // openData trava no pdfrx para PDFs > ~1 MB neste ambiente de teste; abre por arquivo.
  final arq = File('${Directory.systemTemp.path}/invtec_rel_${pdf.length}_${pdf.hashCode}.pdf')..writeAsBytesSync(pdf);
  final doc = await PdfDocument.openFile(arq.path);
  final t = <String>[];
  for (final p in doc.pages) {
    t.add((await p.loadStructuredText()).fullText);
  }
  final n = doc.pages.length;
  await doc.dispose();
  arq.deleteSync();
  return '${_norm(t.join(' '))} ##PAGINAS=$n';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FontesPdf fontes;
  late Uint8List regular, negrito;
  setUpAll(() async {
    fontes = await FontesPdf.carregar();
    regular = File('assets/fonts/roboto-regular.ttf').readAsBytesSync();
    negrito = File('assets/fonts/roboto-bold.ttf').readAsBytesSync();
  });

  group('Relatório PDF — conteúdo (extraído pelo PDFium)', () {
    test('estrutura obrigatória, indicadores sem dupla contagem, tombamentos com zeros e SEI', () async {
      final pdf = await gerarRelatorioPdf(_dados(), fontes: fontes);
      expect(String.fromCharCodes(pdf.sublist(0, 4)), '%PDF');
      final t = await _texto(pdf);
      for (final e in [
        'RELATÓRIO TÉCNICO DE INVENTÁRIO PATRIMONIAL', 'Gerência de Tecnologia (GETEC) / SEMAD-GO', 'Sumário',
        '1. Identificação e metodologia', '2. Resumo executivo', '3. Patrimônios e localizações', '4. Movimentações patrimoniais',
        '5. Conferências e sessões', '6. Divergências e pendências', '7. Conservação e fotografias', '8. Escopo, bloqueios e auditoria', '9. Conclusão',
        'Anexo A', 'Anexo B', 'Anexo C', 'Anexo D', 'Anexo E',
        'Hash (SHA-256) do resultado congelado', 'abcdef0123456789',
        '00045872', 'AB-12x', 'SEI 12345.000001/2026-11', 'EXCEPCIONAL', 'SEI 99999.000009/2026-11', 'Ana Admin',
        'NÃO equivale a assinatura eletrônica', 'Rascunho local (ainda não registrado)',
        'já incluídos acima', '75,00%', // 3 de 4
        '2 sem divergência + 1 com divergência + 1 não encontrados = 4 bens do escopo',
        'bem em trânsito', 'Olga Operadora', 'Dispositivos não verificados',
        'Bens não encontrados na conferência', 'não permite concluir extravio',
      ]) {
        expect(t, contains(e), reason: 'faltou "$e" no relatório');
      }
    });

    test('PDF carrega a marca ASCII do resultado congelado (a Edge Function confere os bytes)', () async {
      final pdf = await gerarRelatorioPdf(_dados(), fontes: fontes);
      final txt = String.fromCharCodes(pdf);
      expect(txt, contains('invtec-resultado:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789'));
      expect(txt.substring(txt.length - 1024), contains('%%EOF'));
      final cad = await gerarCadernoEvidenciasPdf(_dados(), fontes: fontes, imagem: (_) async => null);
      expect(String.fromCharCodes(cad), contains('invtec-resultado:abcdef0123456789'));
    });

    test('sumário traz os números REAIS das páginas das seções (2 passagens)', () async {
      final pdf = await gerarRelatorioPdf(_dados(), fontes: fontes);
      final doc = await PdfDocument.openData(pdf);
      final paginas = <String>[for (final p in doc.pages) (await p.loadStructuredText()).fullText];
      final sumario = _norm(paginas[1]);
      expect(sumario, contains('Sumário'));
      // cada seção deve aparecer, no PDF, na página indicada no sumário
      final m = RegExp(r'2\. Resumo executivo\s+(\d+)').firstMatch(sumario);
      expect(m, isNotNull, reason: 'sumário sem número de página: $sumario');
      final pag = int.parse(m!.group(1)!);
      expect(_norm(paginas[pag - 1]), contains('Patrimônios previstos'));
      expect(_norm(paginas.last), contains('Página ${paginas.length} de ${paginas.length}'));
      await doc.dispose();
    });

    test('nada de "extraviado" como classificação; bem não encontrado jamais é presumido extraviado', () async {
      final t = await _texto(await gerarRelatorioPdf(_dados(), fontes: fontes));
      expect(t.toLowerCase().contains('bens extraviados'), isFalse);
      expect(t, isNot(contains('Extraviado')));
    });

    test('seção sem permissão: o relatório declara a lacuna em vez de omitir', () async {
      final d = _dados();
      final d2 = DadosRelatorio(cabecalho: d.cabecalho, itens: d.itens, leituras: d.leituras, divergencias: d.divergencias, movimentacoes: const [], posse: const [], evidencias: const [], geradoEm: d.geradoEm, avisos: const ['Movimentações patrimoniais NÃO incluídas: sem permissão']);
      final t = await _texto(await gerarRelatorioPdf(d2, fontes: fontes));
      expect(t, contains('Limitações na coleta dos dados deste relatório'));
      expect(t, contains('Movimentações patrimoniais NÃO incluídas'));
    });

    test('revisão e situação documental aparecem na capa e no rodapé', () async {
      final t = await _texto(await gerarRelatorioPdf(_dados(), fontes: fontes, identidade: const IdentidadeDocumento(revisao: 3, situacao: 'Aprovado internamente')));
      expect(t, contains('Revisão 3'));
      expect(t, contains('Aprovado internamente'));
    });

    test('textos longos sem espaços, símbolos e acentos não vazam nem quebram o documento', () async {
      final longo = 'B' * 220;
      final it = [_item(1, 'ENCONTRADO_SEM_DIVERGENCIA', tomb: 'ÀÉ-000123/ç'), {..._item(2, 'ENCONTRADO_SEM_DIVERGENCIA'), 'observacao_leitura': 'sem espaços $longo & <x> "a" 100%', 'descricao': 'Ação “especial” ñ ü'}];
      final t = await _texto(await gerarRelatorioPdf(_dados(itens: it), fontes: fontes));
      expect(t.replaceAll(' ', ''), contains(longo));
      expect(t, contains('ÀÉ-000123/ç'));
      expect(t, contains('Ação “especial” ñ ü'));
    });

    test('DOCUMENTO LONGO sintético (3.000 bens, 4.000 leituras): paginação, numeração e conteúdo no fim', () async {
      final itens = [for (var i = 0; i < 3000; i++) _item(i, i % 10 == 0 ? 'NAO_ENCONTRADO' : 'ENCONTRADO_SEM_DIVERGENCIA')];
      final leituras = [for (var i = 0; i < 4000; i++) {'id': 'l$i', 'sessao_id': 's', 'usuario_nome': 'Olga', 'tombamento_lido': i.toString().padLeft(8, '0'), 'metodo': 'MANUAL', 'lido_em': '2026-11-10T12:00:00Z', 'recebido_em': '2026-11-10T12:00:00Z', 'resultado': 'ENCONTRADO', 'aceite': 'CONTABILIZAVEL', 'anulada': false}];
      final nao = itens.where((i) => i['resultado_final'] == 'NAO_ENCONTRADO').length;
      final cab = _cab(previstos: 3000, sem: 3000 - nao, com: 0, pend: nao);
      final sw = Stopwatch()..start();
      final pdf = await gerarRelatorioPdf(_dados(itens: itens, leituras: leituras, cab: cab), fontes: fontes);
      sw.stop();
      final t = await _texto(pdf);
      final n = int.parse(RegExp(r'##PAGINAS=(\d+)').firstMatch(t)!.group(1)!);
      expect(n, greaterThan(60));
      expect(t, contains('Página $n de $n'));
      expect(t, contains('00002999')); // último bem
      expect(t, contains('00003999')); // última leitura
      // ignore: avoid_print
      print('relatório sintético: $n páginas, ${(pdf.length / 1024).round()} KB, ${sw.elapsed.inSeconds}s (isolado=falso)');
    }, timeout: const Timeout(Duration(minutes: 6)));

    test('INSPEÇÃO VISUAL: renderiza capa, sumário e uma página de tabela em PNG', () async {
      final pdf = await gerarRelatorioPdf(_dados(), fontes: fontes);
      final doc = await PdfDocument.openData(pdf);
      final dir = Directory('${Directory.systemTemp.path}/invtec_relatorio_visual')..createSync(recursive: true);
      for (final i in [0, 1, 3]) {
        final p = doc.pages[i];
        final im = await p.render(fullWidth: 1400, fullHeight: 1400 * p.height / p.width);
        expect(im, isNotNull);
        final raster = img.Image.fromBytes(width: im!.width, height: im.height, bytes: im.pixels.buffer, numChannels: 4, order: img.ChannelOrder.bgra);
        File('${dir.path}/pagina_${i + 1}.png').writeAsBytesSync(img.encodePng(raster));
        // a página não é toda branca: tem conteúdo desenhado
        var escuros = 0;
        for (var k = 0; k < im.pixels.length; k += 4 * 37) {
          if (im.pixels[k] < 120) escuros++;
        }
        expect(escuros, greaterThan(50), reason: 'página ${i + 1} parece vazia');
        im.dispose();
      }
      await doc.dispose();
    });
  });

  group('Caderno de evidências', () {
    Uint8List png() => Uint8List.fromList(img.encodePng(img.Image(width: 40, height: 30)));
    Map<String, dynamic> ev(String id, {bool posterior = false, bool anulada = false, String tomb = 'T1'}) => {
      'id': id, 'leitura_id': 'l-$id', 'tipo': 'ETIQUETA', 'storage_path': 'inv/$id.jpg', 'mime': 'image/jpeg', 'tamanho_bytes': 2048,
      'posterior': posterior, 'leitura_anulada': anulada, 'tombamento_lido': tomb, 'registrada_em': '2026-11-10T12:10:00Z', 'observacao': 'etiqueta legível',
    };

    test('só fotos confirmadas de leituras válidas; posteriores e anuladas excluídas e contadas; indisponíveis declaradas', () async {
      final d = _dados(evid: [ev('a'), ev('b', posterior: true), ev('c', anulada: true), ev('d', tomb: '00045872')]);
      final pdf = await gerarCadernoEvidenciasPdf(d, fontes: fontes, imagem: (p) async => p.contains('/a.') ? png() : null);
      final t = await _texto(pdf);
      expect(t, contains('Fotografias confirmadas incluídas: 2'));
      expect(t, contains('Excluídas (posteriores ao encerramento ou de leitura anulada): 2'));
      expect(t, contains('Imagens indisponíveis: 1'));
      expect(t, contains('Tombamento: 00045872'));
      expect(t, contains('Imagem indisponível'));
      expect(t, contains('etiqueta legível'));
    });

    test('sem evidências: mensagem explícita', () async {
      final t = await _texto(await gerarCadernoEvidenciasPdf(_dados(), fontes: fontes, imagem: (_) async => null));
      expect(t, contains('Nenhuma evidência fotográfica confirmada'));
    });

    test('imagem corrompida não derruba o caderno', () async {
      final d = _dados(evid: [ev('a')]);
      final pdf = await gerarCadernoEvidenciasPdf(d, fontes: fontes, imagem: (_) async => Uint8List.fromList([1, 2, 3, 4]));
      expect(String.fromCharCodes(pdf.sublist(0, 4)), '%PDF');
      expect(await _texto(pdf), contains('Imagem ilegível'));
    });
  });

  group('CSV / JSON / reconciliação', () {
    test('CSV: BOM UTF-8, separador ; e tombamento como TEXTO (zeros à esquerda)', () {
      final csv = csvItens(_dados());
      expect(csv.startsWith('\u{FEFF}tombamento;'), isTrue);
      expect(csv, contains('"=""00045872"""'));
      expect(csv, contains('"=""AB-12x"""'));
      expect(csv.split('\r\n').where((l) => l.isNotEmpty).length, 5); // cabeçalho + 4
    });

    test('CSV: aspas, ponto e vírgula e quebra de linha em campos são escapados', () {
      final it = [{..._item(1, 'ENCONTRADO_SEM_DIVERGENCIA'), 'descricao': 'tela "trincada"; canto\nesquerdo'}];
      final csv = csvItens(_dados(itens: it));
      expect(csv, contains('"tela ""trincada""; canto\nesquerdo"'));
    });

    test('CSV: texto livre iniciado por = + - @ TAB ou CR é neutralizado (sem injeção de fórmula); identificadores seguem como ="…"', () {
      const perigosos = ['=HYPERLINK("http://x.test","clique")', '+1+1', '-2+3', '@SUM(A1)', '\tx', '\rx'];
      for (final p in perigosos) {
        final it = [{..._item(1, 'ENCONTRADO_SEM_DIVERGENCIA'), 'descricao': p, 'observacao_leitura': p, 'posse_atual_nome': p, 'conferente_nome': p}];
        final linhas = _celulasCsv(csvItens(_dados(itens: it)));
        // toda célula de TEXTO LIVRE (colunas 1, 9, 17, 18) começa com apóstrofo e preserva o conteúdo original
        for (final c in [1, 9, 17, 18]) {
          expect(linhas[1][c], "'$p", reason: 'coluna $c com "${p.replaceAll('\n', '\\n')}"');
        }
        expect(linhas[1][0], '="00000001"'); // identificador (gerado pelo app) NÃO é alterado
      }
      // leituras, divergências e movimentações também
      final d = _dados();
      final ll = _celulasCsv(csvLeituras(DadosRelatorio(cabecalho: d.cabecalho, itens: d.itens, leituras: [{...d.leituras.first, 'observacao': '=1+1', 'usuario_nome': '@x'}], divergencias: d.divergencias, movimentacoes: d.movimentacoes, posse: d.posse, evidencias: d.evidencias, geradoEm: d.geradoEm)));
      expect(ll[1], contains("'=1+1"));
      expect(ll[1], contains("'@x"));
      final dd = _celulasCsv(csvDivergencias(DadosRelatorio(cabecalho: d.cabecalho, itens: d.itens, leituras: d.leituras, divergencias: [{...d.divergencias.first, 'observacao_revisao': '-cmd', 'revisado_por_nome': '+x'}], movimentacoes: d.movimentacoes, posse: d.posse, evidencias: d.evidencias, geradoEm: d.geradoEm)));
      expect(dd[1], contains("'-cmd"));
      expect(dd[1], contains("'+x"));
      final mm = _celulasCsv(csvMovimentacoes(DadosRelatorio(cabecalho: d.cabecalho, itens: d.itens, leituras: d.leituras, divergencias: d.divergencias, movimentacoes: [{...d.movimentacoes.first, 'motivo': '=cmd', 'observacao': '@y', 'destino_nome': '+z'}], posse: d.posse, evidencias: d.evidencias, geradoEm: d.geradoEm)));
      expect(mm[1], contains("'=cmd"));
      expect(mm[1], contains("'@y"));
      expect(mm[1], contains("'+z"));
      // nenhuma célula do CSV de itens "normal" fica iniciada por caractere de fórmula, exceto os identificadores ="…" do app
      for (final linha in _celulasCsv(csvItens(_dados())).skip(1)) {
        for (final c in linha) {
          expect(c.isEmpty || !RegExp(r'^[=+\-@\t\r]').hasMatch(c) || c.startsWith('="'), isTrue, reason: c);
        }
      }
    });

    test('CSV de leituras/divergências/movimentações trazem SEI e marcação de exceção', () {
      final d = _dados();
      expect(csvLeituras(d), contains('SIM')); // anulada
      expect(csvDivergencias(d), contains('LOCALIZACAO_DIVERGENTE'));
      final m = csvMovimentacoes(d);
      expect(m, contains('"=""SEI 99999.000009/2026-11"""'));
      expect(m, contains('DURANTE_CAMPANHA'));
      expect(m, contains(';SIM'));
    });

    test('JSON válido, com totais recalculados que RECONCILIAM com os indicadores congelados', () {
      final d = _dados();
      final j = jsonDecode(jsonRelatorio(d)) as Map<String, dynamic>;
      expect(j['formato'], 'invtec.inventario.relatorio');
      expect(j['hash_resultado'], d.hashResultado);
      expect((j['reconciliacao'] as Map)['consistente'], isTrue);
      final t = j['totais_recalculados_dos_itens'] as Map;
      expect(t['previstos'], 4);
      expect(t['encontrados_unicos'], 3);
      expect(t['encontrados_com_divergencia'], 1);
      expect(t['nao_encontrados'], 1);
      expect((j['itens'] as List).length, 4);
      expect(((j['itens'] as List).first as Map)['numero_patrimonio'], '00045872'); // string, não número
    });

    test('inconsistência entre itens e indicadores congelados é DETECTADA e relatada', () {
      final d = _dados(cab: _cab(previstos: 5, sem: 2, com: 1, pend: 2));
      final r = reconciliar(d);
      expect(r, isNotEmpty);
      expect(r.any((x) => x.startsWith('previstos')), isTrue);
      final j = jsonDecode(jsonRelatorio(d)) as Map;
      expect((j['reconciliacao'] as Map)['consistente'], isFalse);
    });

    test('prompt pack: versionado, proíbe inventar dados/extravio, não transmite nada e cita o hash', () {
      final p = promptPackIa(_dados());
      expect(p, contains('versão do prompt $versaoPromptPack'));
      expect(p, contains('NÃO invente'));
      expect(p, contains('NÃO conclua que um bem está "extraviado"'));
      expect(p, contains('NÃO envia nada a serviços externos'));
      expect(p, contains('abcdef0123456789'));
      expect(p, contains('NÃO some encontrados com divergência'));
    });

    test('sha256Hex é determinístico e muda com 1 byte', () {
      expect(sha256Hex([1, 2, 3]), sha256Hex([1, 2, 3]));
      expect(sha256Hex([1, 2, 3]), isNot(sha256Hex([1, 2, 4])));
      expect(sha256Hex(const []).length, 64);
    });
  });

  group('Serviço de geração (repositório falso + isolate)', () {
    Map<String, dynamic> it(int i) => _item(i, 'ENCONTRADO_SEM_DIVERGENCIA');

    test('carrega TODAS as páginas por cursor (1.230 bens, páginas de 500) sem perder nem repetir', () async {
      final repo = FakeInventarioRepository()
        ..cabecalhoRelatorio = _cab(previstos: 1230, sem: 1230, com: 0, pend: 0)
        ..paginasRelatorio['itens'] = [for (var i = 0; i < 1230; i++) it(i)];
      final d = await CarregadorRelatorio(repo).carregar('inv-1');
      expect(d.itens.length, 1230);
      expect(d.itens.map((e) => e['patrimonio_id']).toSet().length, 1230);
      final cursores = repo.chamadasRelatorio.where((c) => c.$1 == 'itens').map((c) => c.$2).toList();
      expect(cursores.length, 3);
      expect(cursores.first, isNull);
      expect(cursores[1]!['numero_patrimonio'], '00000499');
    });

    test('negado em movimentações/posse vira AVISO (o relatório sai, declarando a lacuna)', () async {
      final repo = _RepoSemMov()..cabecalhoRelatorio = _cab();
      final d = await CarregadorRelatorio(repo).carregar('inv-1');
      expect(d.avisos.length, 2);
      expect(d.avisos.first, contains('Movimentações patrimoniais NÃO incluídas'));
      expect(d.avisos.last, contains('Histórico de posse NÃO incluído'));
    });

    test('gera o pacote completo no isolate, com progresso, hash e reconciliação; regeneração = mesmo conteúdo', () async {
      final repo = FakeInventarioRepository()
        ..cabecalhoRelatorio = _cab(previstos: 2, sem: 2, com: 0, pend: 0)
        ..paginasRelatorio['itens'] = [it(1), it(2)]
        ..evidenciasRemotas = [
          EvidenciaRemota(id: 'e1', leituraId: 'l1', tipo: 'ETIQUETA', storagePath: 'inv/e1.jpg', mime: 'image/jpeg', tamanhoBytes: 10, posterior: false, leituraAnulada: false, tombamentoLido: '00000001'),
        ];
      repo.storage['inv/e1.jpg'] = Uint8List.fromList(img.encodePng(img.Image(width: 20, height: 20)));
      final etapas = <String>[];
      final svc = RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: negrito);
      final p1 = await svc.gerar('inv-1', progresso: (e, f) => etapas.add(e));
      expect(etapas, contains('Concluído'));
      expect(etapas.any((e) => e.startsWith('Baixando evidências')), isTrue);
      expect(p1.reconciliacao, isEmpty);
      expect(p1.sha256Relatorio, sha256Hex(p1.relatorioPdf));
      expect(String.fromCharCodes(p1.relatorioPdf.sublist(0, 4)), '%PDF');
      expect(String.fromCharCodes(p1.cadernoPdf.sublist(0, 4)), '%PDF');
      expect(await _texto(p1.cadernoPdf), contains('Fotografias confirmadas incluídas: 1'));
      final p2 = await svc.gerar('inv-1');
      Map<String, dynamic> semData(String s) => (jsonDecode(s) as Map<String, dynamic>)..remove('gerado_em');
      expect(semData(p2.json), semData(p1.json), reason: 'a regeneração parte do mesmo resultado congelado');
      expect(p2.csvItens, p1.csvItens);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('falha ao carregar é reportada com a etapa, sem relatório parcial', () async {
      final repo = FakeInventarioRepository()..erroLeituras = const AppException('sem rede');
      final svc = RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: negrito);
      await expectLater(svc.gerar('inv-1'), throwsA(isA<FalhaGeracaoRelatorio>().having((e) => e.etapa, 'etapa', 'carregar dados')));
    });
  });
}

class _RepoSemMov extends FakeInventarioRepository {
  @override
  Future<List<Map<String, dynamic>>> relatorioPagina(String inventarioId, String tipo, {Map<String, dynamic>? cursor, int limite = 500}) async {
    if (tipo == 'movimentacoes' || tipo == 'posse') throw const AppException('Sem permissão para ver movimentações');
    return super.relatorioPagina(inventarioId, tipo, cursor: cursor, limite: limite);
  }
}
