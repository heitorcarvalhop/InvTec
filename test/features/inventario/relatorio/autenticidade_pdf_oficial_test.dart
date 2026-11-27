// Verificação INDEPENDENTE (PDFium via pdfrx) dos PDFs OFICIAIS gerados pela Edge Function local.
//
// Os PDFs são produzidos por `supabase/tests/inventario_autenticidade_test.mjs` (que grava os arquivos e a lista de
// textos esperados/proibidos em INVTEC_AUTENTICIDADE_DIR/oficiais). Aqui um renderizador/extrator DIFERENTE do gerador
// confirma que o texto que uma pessoa VÊ no PDF é o do dossiê e que não há conteúdo de outra campanha ou forjado.
// Sem a variável de ambiente o grupo é ignorado.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

Future<({int paginas, String texto})> _ler(String caminho) async {
  final doc = await PdfDocument.openFile(caminho);
  final t = <String>[];
  for (final p in doc.pages) {
    t.add((await p.loadStructuredText()).fullText);
  }
  final n = doc.pages.length;
  await doc.dispose();
  return (paginas: n, texto: t.join(' ').replaceAll(RegExp(r'\s+'), ' '));
}

void main() {
  final dirEnv = Platform.environment['INVTEC_AUTENTICIDADE_DIR'];
  group('PDF oficial — texto visível (PDFium) = dossiê', skip: dirEnv == null ? 'defina INVTEC_AUTENTICIDADE_DIR (gerado por inventario_autenticidade_test.mjs)' : null, () {
    test('relatórios oficiais abrem no PDFium, têm o texto do dossiê e nenhum conteúdo proibido', () async {
      final base = '$dirEnv/oficiais';
      final esperado = jsonDecode(File('$base/esperado.json').readAsStringSync()) as Map<String, dynamic>;
      for (final e in esperado.entries) {
        final r = await _ler('$base/${e.key}_relatorio.pdf');
        expect(r.paginas, greaterThan(0), reason: 'PDF ${e.key} sem páginas');
        final incluir = (e.value['incluir'] as List).cast<String>();
        final excluir = (e.value['excluir'] as List).cast<String>();
        for (final s in incluir) {
          expect(r.texto, contains(s), reason: 'campanha ${e.key}: o texto visível deveria conter "$s"');
        }
        for (final s in excluir) {
          expect(r.texto, isNot(contains(s)), reason: 'campanha ${e.key}: o texto visível NÃO pode conter "$s"');
        }
        // marca em TODAS as páginas (rodapé), não só nos metadados
        final marca = RegExp('invtec-resultado:[0-9a-f]{64}').allMatches(r.texto).length;
        expect(marca, greaterThanOrEqualTo(r.paginas), reason: 'campanha ${e.key}: a marca do resultado deve aparecer em cada página');
      }
    });

    test('Unicode e várias páginas: PDFium extrai o MESMO texto do banco (acentos, símbolos, <U+XXXX>), sem "?" introduzido', () async {
      final base = '$dirEnv/oficiais';
      final u = jsonDecode(File('$base/U_logico.json').readAsStringSync()) as Map<String, dynamic>;
      final esperado = (u['esperado'] as List).cast<String>(); // linhas lógicas SEM espaços, do texto do banco
      final sondas = (u['sondas'] as List).cast<String>();
      final r = await _ler('$base/U_relatorio.pdf');
      final plano = r.texto.replaceAll(RegExp(r'\s+'), '');
      expect(r.paginas, greaterThanOrEqualTo(4), reason: 'o relatório Unicode deve ter várias páginas');
      for (final s in sondas) {
        expect(plano, contains(s), reason: 'PDFium deveria extrair "$s" exatamente');
      }
      // linhas curtas nunca são quebradas: cada uma deve aparecer inteira no texto extraído
      var verificadas = 0;
      for (final l in esperado) {
        if (l.isEmpty || l.length > 60) continue;
        expect(plano, contains(l), reason: 'linha do banco ausente no PDF: "$l"');
        verificadas++;
      }
      expect(verificadas, greaterThan(40));
      // nenhuma substituição silenciosa: o número de "?" do PDF = o do texto canônico
      int q(String t) => '?'.allMatches(t).length;
      expect(q(plano), q(esperado.join()), reason: '"?" introduzido na extração do PDF');
      expect(plano, contains('<U+4E2D>'));
      expect(plano, contains('<U+1F600>'));
      for (var i = 1; i <= r.paginas; i++) {
        expect(r.texto, contains('página $i/${r.paginas}'), reason: 'cabeçalho da página $i');
      }
    });
  });
}
