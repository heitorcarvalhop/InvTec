import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_exportacao.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:pdfrx/pdfrx.dart';

import 'conferencia_store_test.dart' show sessaoDe;

LeituraLocal _l(String id, String tomb, {String? obs, String? nome, String? ger, String? loc, EstadoLeitura e = EstadoLeitura.confirmada, String? res = 'ENCONTRADO', int seg = 0}) => LeituraLocal(
  id: id, sessaoId: 's1', inventarioId: 'inv-1', userId: 'u', tombamento: tomb, metodo: 'MANUAL',
  lidoEm: DateTime.utc(2026, 11, 20, 13, 0, seg), estado: e, resultado: res, observacao: obs,
  infoNome: nome, infoGerencia: ger, infoLocalizacao: loc,
);

String _normaliza(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

/// Conteúdo dos PDFs/TXT de CONFERÊNCIA (não o relatório institucional):
/// acentuação, nomes, gerências, localizações, tombamentos, especiais e
/// textos longos — extraídos de volta do PDF real pelo PDFium.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final sessao = sessaoDe('s1').copyWith();
  const nomeComplexo = 'Notebook Dell Latitude 5420 — “Ação” çÇ ñ ü ã õ ê Ø 100% & <teste> "aspas" \'x\'';
  final obsLonga = 'Observação detalhada: o equipamento apresenta avaria na dobradiça, necessária manutenção preventiva na coordenação. ' * 6;
  final tokenLongo = 'A' * 150;
  final leituras = [
    _l('l1', '00045872', nome: nomeComplexo, ger: 'Gerência de Tecnologia (GETEC)', loc: 'Sala 3ª Andar — Coordenação', obs: obsLonga, seg: 1),
    _l('l2', 'ÀÉ-000123/ç', nome: 'Impressora Laser', res: 'DIVERGENTE_LOCALIZACAO', seg: 2),
    _l('l3', tokenLongo, obs: 'sem espaços: $tokenLongo', e: EstadoLeitura.reservada, res: null, seg: 3),
    _l('l4', 'AB-12x', obs: 'conservação ruim; troca de bateria — ok', seg: 4),
  ];

  late FontesPdf fontes;
  setUpAll(() async => fontes = await FontesPdf.carregar());

  test('as fontes Unicode (Roboto) carregam e vêm com a licença Apache-2.0 junto', () {
    expect(File('assets/fonts/roboto_license.txt').readAsStringSync(), contains('Apache License'));
    expect(File('assets/fonts/roboto-regular.ttf').lengthSync(), greaterThan(100000));
  });

  test('TXT: UTF-8 com BOM, acentos e símbolos preservados, uma linha por leitura', () {
    final bytes = bytesTxtSessao(sessao, leituras, geradoEm: DateTime.utc(2026, 11, 20, 14));
    expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
    final txt = String.fromCharCodes(Uint8List.fromList(bytes.sublist(3))); // checagem simples abaixo com utf8
    expect(txt.isNotEmpty, isTrue);
    final t = gerarTxtSessao(sessao, leituras, geradoEm: DateTime.utc(2026, 11, 20, 14));
    expect(t, contains('LISTA DE CONFERÊNCIA DE INVENTÁRIO'));
    expect(t, contains(nomeComplexo));
    expect(t, contains('gerência=Gerência de Tecnologia (GETEC)'));
    expect(t, contains('localização cadastrada=Sala 3ª Andar — Coordenação'));
    expect(t, contains('| 00045872 |')); // zeros preservados
    expect(t, contains('| ÀÉ-000123/ç |'));
    expect(t, contains(tokenLongo)); // texto longo inteiro, sem truncar
    expect(t.split('\n').where((l) => l.startsWith('#')).length, 4);
  });

  test('TXT: quebras de linha dentro de textos não quebram o formato de uma linha por leitura', () {
    final t = gerarTxtSessao(sessao, [_l('l1', 'T1', obs: 'linha 1\nlinha 2\r\nlinha 3\tfim')], geradoEm: DateTime.utc(2026));
    expect(t.split('\n').where((l) => l.startsWith('#')).length, 1);
    expect(t, contains('obs=linha 1 linha 2 linha 3 fim'));
  });

  test('PDF REAL: o PDFium extrai acentos, nomes, localizações, tombamentos e textos longos', () async {
    final pdf = await gerarPdfSessao(sessao, leituras, geradoEm: DateTime.utc(2026, 11, 20, 14), fontes: fontes);
    expect(String.fromCharCodes(pdf.sublist(0, 4)), '%PDF');
    final doc = await PdfDocument.openData(pdf);
    final textos = <String>[];
    for (final p in doc.pages) {
      textos.add((await p.loadStructuredText()).fullText);
    }
    final texto = _normaliza(textos.join(' '));
    for (final esperado in [
      'Conferência de inventário', 'Sessão:', 'Usuário:', 'Início:', 'Página 1 de',
      'Gerência', 'Sala 3ª Andar', 'Coordenação', 'Ação', 'çÇ ñ ü ã õ ê', '100% &', '<teste>', '"aspas"',
      '00045872', 'ÀÉ-000123/ç', 'AB-12x', 'Confirmada pelo servidor', 'Reservada',
      'Encontrado em outra localização', 'Evidências posteriores', 'Pendentes de sincronização',
      'dobradiça', 'manutenção preventiva',
    ]) {
      expect(texto, contains(esperado), reason: 'faltou "$esperado" no PDF');
    }
    // texto longo SEM espaços aparece inteiro (apenas quebrado em pedaços)
    expect(texto.replaceAll(' ', ''), contains(tokenLongo));
    await doc.dispose();
  });

  test('PDF grande pagina (muitas páginas), mantém numeração e todas as leituras', () async {
    final muitas = [for (var i = 0; i < 400; i++) _l('x$i', '0000${i.toString().padLeft(4, '0')}', obs: 'conferência número $i', seg: i % 59)];
    final pdf = await gerarPdfSessao(sessao, muitas, geradoEm: DateTime.utc(2026, 11, 20, 14), fontes: fontes);
    final doc = await PdfDocument.openData(pdf);
    expect(doc.pages.length, greaterThan(5));
    final ultima = _normaliza((await doc.pages.last.loadStructuredText()).fullText);
    expect(ultima, contains('Página ${doc.pages.length} de ${doc.pages.length}'));
    final tudo = <String>[];
    for (final p in doc.pages) {
      tudo.add((await p.loadStructuredText()).fullText);
    }
    final junto = tudo.join(' ');
    expect(junto, contains('00000399'));
    expect(junto, contains('00000000'));
    await doc.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('INSPEÇÃO VISUAL: renderiza a 1ª página do PDF em PNG (arquivo para olhar a olho)', () async {
    final pdf = await gerarPdfSessao(sessao, leituras, geradoEm: DateTime.utc(2026, 11, 20, 14), fontes: fontes);
    final doc = await PdfDocument.openData(pdf);
    final pagina = doc.pages.first;
    final img = await pagina.render(fullWidth: 1400, fullHeight: 1400 * pagina.height / pagina.width);
    expect(img, isNotNull);
    expect(img!.width, 1400);
    final saida = Platform.environment['INVTEC_PDF_PNG'];
    if (saida != null) {
      await File(saida).writeAsBytes(await _png(img.pixels, img.width, img.height));
    }
    img.dispose();
    await doc.dispose();
  });
}

/// PNG mínimo (RGBA 8 bits, sem compressão elaborada) para inspeção visual.
Future<List<int>> _png(Uint8List rgba, int w, int h) async {
  final raw = BytesBuilder();
  for (var y = 0; y < h; y++) {
    raw.addByte(0);
    raw.add(rgba.sublist(y * w * 4, (y + 1) * w * 4));
  }
  final z = ZLibCodec().encode(raw.toBytes());
  final out = BytesBuilder();
  void chunk(String tipo, List<int> dados) {
    final len = ByteData(4)..setUint32(0, dados.length);
    out.add(len.buffer.asUint8List());
    final corpo = [...tipo.codeUnits, ...dados];
    out.add(corpo);
    out.add((ByteData(4)..setUint32(0, _crc(corpo))).buffer.asUint8List());
  }

  out.add([137, 80, 78, 71, 13, 10, 26, 10]);
  final ihdr = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, 6);
  chunk('IHDR', ihdr.buffer.asUint8List());
  chunk('IDAT', z);
  chunk('IEND', const []);
  return out.toBytes();
}

int _crc(List<int> d) {
  var c = 0xFFFFFFFF;
  for (final b in d) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
  }
  return c ^ 0xFFFFFFFF;
}
