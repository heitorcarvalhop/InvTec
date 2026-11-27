// Autenticidade de documentos do inventário — GERADOR DE FIXTURES (lado Flutter).
//
// Este teste usa o gerador REAL (gerarRelatorioPdf / gerarCadernoEvidenciasPdf /
// jsonRelatorio / promptPackIa) para produzir:
//   * documentos LEGÍTIMOS, a partir do resultado congelado lido do PostgreSQL local;
//   * documentos ADULTERADOS: o que um cliente modificado (ou uma chamada direta à
//     Edge Function com um JWT válido) enviaria: conteúdo falso + marca/hash corretos.
// Os arquivos são consumidos por supabase/tests/inventario_autenticidade_test.mjs,
// que os submete ao handler REAL da Edge Function contra o PostgreSQL local.
//
// Sem a variável INVTEC_AUTENTICIDADE_DIR só roda o grupo autocontido (dados em memória).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_exportacao.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_dados.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_exportacao.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_pdf.dart';
import 'package:pdfrx/pdfrx.dart';

const _hashA = '1111111111111111111111111111111111111111111111111111111111111111';

Map<String, dynamic> _copia(Map<String, dynamic> m) => jsonDecode(jsonEncode(m)) as Map<String, dynamic>;

List<Map<String, dynamic>> _lista(Object? v) => [for (final e in (v as List? ?? const [])) Map<String, dynamic>.from(e as Map)];

DadosRelatorio _dadosDe(Map<String, dynamic> c) => DadosRelatorio(
  cabecalho: Map<String, dynamic>.from(c['cabecalho'] as Map),
  itens: _lista(c['itens']),
  leituras: _lista(c['leituras']),
  divergencias: _lista(c['divergencias']),
  movimentacoes: _lista(c['movimentacoes']),
  posse: _lista(c['posse']),
  evidencias: const [],
  geradoEm: DateTime.utc(2026, 11, 25, 9),
);

Map<String, dynamic> _resultado(Map<String, dynamic> c) => (c['cabecalho'] as Map<String, dynamic>)['resultado'] as Map<String, dynamic>;

/// Conteúdo FABRICADO por inteiro: nada do que consta nele existe no resultado congelado.
Map<String, dynamic> _totalmenteFalso(Map<String, dynamic> base) {
  final c = _copia(base);
  final cab = c['cabecalho'] as Map<String, dynamic>;
  (cab['campanha'] as Map<String, dynamic>)['nome'] = 'Inventário Fantasma 2099';
  final ind = _resultado(c)['indicadores'] as Map<String, dynamic>;
  ind
    ..['previstos'] = 50
    ..['encontrados_unicos'] = 50
    ..['encontrados_sem_divergencia'] = 50
    ..['encontrados_com_divergencia'] = 0
    ..['pendentes_conferencia'] = 0;
  _resultado(c)
    ..['ressalva_sincronizacao'] = 'Nenhuma ressalva: 100 % dos bens conferidos.'
    ..['ressalvas'] = 'Nenhuma ressalva: 100 % dos bens conferidos.';
  c['itens'] = [
    for (var i = 1; i <= 50; i++)
      {
        'patrimonio_id': '00000000-0000-0000-0000-${i.toString().padLeft(12, '0')}',
        'numero_patrimonio': 'FALSO-${i.toString().padLeft(4, '0')}',
        'descricao': 'Bem fabricado $i',
        'tipo_nome': 'Notebook',
        'localizacao_cadastral': 'SALA INEXISTENTE',
        'resultado_final': 'ENCONTRADO_SEM_DIVERGENCIA',
        'qtd_conferencias': 1,
        'localizacao_observada': 'SALA INEXISTENTE',
        'conferente_nome': 'Fulano Inventado',
      },
  ];
  c['divergencias'] = <Map<String, dynamic>>[];
  c['leituras'] = <Map<String, dynamic>>[];
  c['movimentacoes'] = <Map<String, dynamic>>[];
  c['posse'] = <Map<String, dynamic>>[];
  return c;
}

Future<String> _texto(Uint8List pdf) async {
  final arq = File('${Directory.systemTemp.path}/invtec_aut_${pdf.length}_${pdf.hashCode}.pdf')..writeAsBytesSync(pdf);
  final doc = await PdfDocument.openFile(arq.path);
  final t = <String>[];
  for (final p in doc.pages) {
    t.add((await p.loadStructuredText()).fullText);
  }
  await doc.dispose();
  arq.deleteSync();
  return t.join(' ').replaceAll(RegExp(r'\s+'), ' ');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FontesPdf fontes;
  setUpAll(() async {
    fontes = await FontesPdf.carregar();
  });

  group('Autenticidade — propriedades do gerador (dados em memória)', () {
    DadosRelatorio mini({String hash = _hashA, String nome = 'Camp X'}) => DadosRelatorio(
      cabecalho: {
        'campanha': {'nome': nome, 'exercicio': 2026, 'identificacao': 'X'},
        'resultado': {'hash_resultado': hash, 'indicadores': {'previstos': 1, 'encontrados_unicos': 1, 'encontrados_sem_divergencia': 1, 'encontrados_com_divergencia': 0, 'pendentes_conferencia': 0}},
      },
      itens: [
        {'patrimonio_id': 'p1', 'numero_patrimonio': 'T1', 'descricao': 'real', 'resultado_final': 'ENCONTRADO_SEM_DIVERGENCIA', 'qtd_conferencias': 1},
      ],
      leituras: const [],
      divergencias: const [],
      movimentacoes: const [],
      posse: const [],
      evidencias: const [],
      geradoEm: DateTime.utc(2026, 11, 25),
    );

    test('a marca do resultado é ASCII PURO, legível por qualquer um (não é segredo nem assinatura)', () async {
      final pdf = await gerarRelatorioPdf(mini(), fontes: fontes);
      expect(latin1.decode(pdf, allowInvalid: true), contains('invtec-resultado:$_hashA'));
      final cad = await gerarCadernoEvidenciasPdf(mini(), fontes: fontes, imagem: (_) async => null);
      expect(latin1.decode(cad, allowInvalid: true), contains('invtec-resultado:$_hashA'));
    });

    test('o PDF é função apenas dos DADOS recebidos: dados falsos + mesmo hash = PDF diferente com a MESMA marca', () async {
      final legit = await gerarRelatorioPdf(mini(), fontes: fontes);
      final falso = await gerarRelatorioPdf(mini(nome: 'Campanha FALSA'), fontes: fontes);
      expect(await _texto(falso), contains('Campanha FALSA'));
      expect(await _texto(legit), isNot(contains('Campanha FALSA')));
      const marca = 'invtec-resultado:$_hashA';
      expect(latin1.decode(falso, allowInvalid: true), contains(marca));
      expect(latin1.decode(legit, allowInvalid: true), contains(marca));
    });

    test('a identificação de versão (revisão/situação) é só texto impresso: o cliente escolhe qualquer uma', () async {
      final pdf = await gerarRelatorioPdf(mini(), fontes: fontes, identidade: const IdentidadeDocumento(revisao: 99, situacao: 'Aprovado internamente'));
      final t = await _texto(pdf);
      expect(t, contains('Revisão 99'));
      expect(t, contains('Aprovado internamente'));
    });
  });

  final dirEnv = Platform.environment['INVTEC_AUTENTICIDADE_DIR'];
  group('Autenticidade — geração das fixtures a partir do PostgreSQL local', skip: dirEnv == null ? 'defina INVTEC_AUTENTICIDADE_DIR (usado por inventario_autenticidade_test.mjs)' : null, () {
    test('gera PDFs/JSON/TXT legítimos e adulterados', () async {
      final dir = Directory(dirEnv!);
      final entrada = jsonDecode(File('${dir.path}/dados.json').readAsStringSync()) as Map<String, dynamic>;
      final A = entrada['A'] as Map<String, dynamic>, B = entrada['B'] as Map<String, dynamic>, C = entrada['C'] as Map<String, dynamic>;
      final saida = <String, Uint8List>{};
      final textos = <String, String>{};

      Future<void> pdf(String nome, Map<String, dynamic> camp, {IdentidadeDocumento id = const IdentidadeDocumento(revisao: 1)}) async {
        saida['$nome.pdf'] = await gerarRelatorioPdf(_dadosDe(camp), fontes: fontes, identidade: id);
        textos[nome] = await _texto(saida['$nome.pdf']!);
      }

      // 1. legítimo
      await pdf('A_legitimo_r1', A);
      // 7. identificação de versão incorreta (conteúdo verdadeiro, rótulo falso)
      await pdf('A_rev_errada', A, id: const IdentidadeDocumento(revisao: 7, situacao: 'Aprovado internamente'));
      // 2. patrimônio / localização alterados
      final p = _copia(A);
      (p['itens'] as List).first
        ..['numero_patrimonio'] = 'FALSO-0001'
        ..['localizacao_cadastral'] = 'SALA FALSA 999';
      await pdf('A_patrimonio_alterado', p);
      // 3. quantidades de encontrados modificadas
      final q = _copia(A);
      (_resultado(q)['indicadores'] as Map<String, dynamic>)
        ..['encontrados_unicos'] = 777
        ..['encontrados_sem_divergencia'] = 777
        ..['pendentes_conferencia'] = 0;
      for (final i in q['itens'] as List) {
        (i as Map<String, dynamic>)['resultado_final'] = 'ENCONTRADO_SEM_DIVERGENCIA';
      }
      await pdf('A_quantidades_alteradas', q);
      // 4. justificativas / ressalvas falsificadas
      final j = _copia(A);
      _resultado(j)
        ..['ressalva_sincronizacao'] = 'JUSTIFICATIVA FALSA: nenhuma ressalva, todos os dispositivos sincronizados.'
        ..['ressalvas'] = 'JUSTIFICATIVA FALSA: nenhuma ressalva, todos os dispositivos sincronizados.'
        ..['justificativa'] = 'JUSTIFICATIVA FALSA: aprovada verbalmente pela direção.';
      (j['cabecalho'] as Map<String, dynamic>)['excecoes_bloqueio'] = [
        {'criado_em': '2026-11-06T12:00:00Z', 'admin_nome': 'Autoridade Inventada', 'valido_ate': '2026-11-06T12:30:00Z', 'usos': 1, 'justificativa': 'Autorizado verbalmente pela direção (FALSO)'},
      ];
      await pdf('A_justificativas_falsas', j);
      // 5. marca e hash corretos, conteúdo substantivo inteiramente falso
      await pdf('A_conteudo_totalmente_falso', _totalmenteFalso(A));
      // 6. documento de OUTRA campanha (legítimo para B) e a mesma campanha B com a marca de A
      await pdf('B_legitimo', B);
      final bComMarcaA = _copia(B);
      _resultado(bComMarcaA)['hash_resultado'] = A['hash'];
      await pdf('B_com_marca_de_A', bComMarcaA);
      // cenário de aprovação (campanha C): conteúdo falso com o hash correto de C
      await pdf('C_conteudo_falso', _totalmenteFalso(C));
      await pdf('C_legitimo', C);

      // caderno de evidências (tipo diferente) — legítimo
      saida['A_caderno_legitimo.pdf'] = await gerarCadernoEvidenciasPdf(_dadosDe(A), fontes: fontes, imagem: (_) async => null);

      // JSON e pacote de análise
      saida['A_legitimo.json'] = Uint8List.fromList(utf8.encode(jsonRelatorio(_dadosDe(A))));
      saida['A_falso.json'] = Uint8List.fromList(utf8.encode(jsonRelatorio(_dadosDe(_totalmenteFalso(A)))));
      saida['A_pacote_legitimo.txt'] = Uint8List.fromList(utf8.encode(promptPackIa(_dadosDe(A))));
      saida['A_pacote_falso.txt'] = Uint8List.fromList(utf8.encode(promptPackIa(_dadosDe(_totalmenteFalso(A)))));

      final out = Directory('${dir.path}/arquivos')..createSync(recursive: true);
      for (final e in saida.entries) {
        File('${out.path}/${e.key}').writeAsBytesSync(e.value);
      }
      File('${dir.path}/textos.json').writeAsStringSync(jsonEncode(textos));

      // ---- o que o próprio gerador mostra (conferência das fixtures)
      final hashA = '${A['hash']}';
      expect(textos['A_legitimo_r1'], contains('Revisão 1'));
      expect(textos['A_patrimonio_alterado'], allOf(contains('FALSO-0001'), contains('SALA FALSA 999')));
      expect(textos['A_patrimonio_alterado'], isNot(equals(textos['A_legitimo_r1'])));
      expect(textos['A_quantidades_alteradas'], contains('777'));
      expect(textos['A_justificativas_falsas'], contains('JUSTIFICATIVA FALSA'));
      expect(textos['A_conteudo_totalmente_falso'], allOf(contains('Inventário Fantasma 2099'), contains('FALSO-0050')));
      expect(textos['A_rev_errada'], allOf(contains('Revisão 7'), contains('Aprovado internamente')));
      for (final n in ['A_legitimo_r1', 'A_patrimonio_alterado', 'A_quantidades_alteradas', 'A_justificativas_falsas', 'A_conteudo_totalmente_falso', 'A_rev_errada', 'B_com_marca_de_A']) {
        expect(latin1.decode(saida['$n.pdf']!, allowInvalid: true), contains('invtec-resultado:$hashA'), reason: n);
      }
      expect(latin1.decode(saida['B_legitimo.pdf']!, allowInvalid: true), isNot(contains('invtec-resultado:$hashA')));
    });
  });
}
