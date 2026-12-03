import 'dart:io';
import 'dart:typed_data';

import 'package:excel/excel.dart' show Excel, IntCellValue, TextCellValue;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/core/theme/app_theme.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_providers.dart' show salvarArquivoProvider;
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';
import 'package:invtec/features/inventario/domain/finalizacao.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/domain/tipo_documento.dart';
import 'package:invtec/features/inventario/presentation/finalizacao/finalizacao_providers.dart';
import 'package:invtec/features/inventario/presentation/inventario_detalhe_page.dart';
import 'package:invtec/features/inventario/presentation/inventario_providers.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_servico.dart';
import 'package:invtec/features/setores/data/setor_repository_supabase.dart';
import 'package:invtec/features/setores/domain/setor.dart';
import 'package:pdfrx/pdfrx.dart';

import '../auth/fake_auth_repository.dart';
import '../auth/fake_permissions_repository.dart';
import '../setores/fake_setor_repository.dart';
import 'fake_inventario_repository.dart';

/// Aba Documentos: lista e baixa PDF, JSON, TXT (e o caderno) com nome, extensão e MIME corretos, deixa claro o que é
/// oficial / não certificado / sem aprovação institucional e trata falhas. Nenhuma campanha real é tocada: o
/// repositório e o salvamento são simulados.

class _Salvo {
  _Salvo(this.nome, this.bytes, this.mime);
  final String nome;
  final Uint8List bytes;
  final String mime;
}

VersaoDocumental _v(
  TipoDocumentoInventario tipo,
  int rev, {
  String status = 'REGISTRADO',
  bool integro = true,
  bool oficial = true,
}) => VersaoDocumental(
  documentoId: 'doc-${tipo.codigo}-$rev', revisao: rev, statusDocumento: status, estadoAprovacao: '', versaoAprovadaVigente: false,
  integridadeConfirmada: integro, sha256: '${rev}c' * 32, resultadoHash: 'a' * 64, registradoEm: DateTime.utc(2026, 12, 2),
  natureza: oficial ? VersaoDocumental.naturezaOficial : VersaoDocumental.naturezaNaoCertificado, tipo: tipo.codigo,
);

FakeInventarioRepository _repo(List<VersaoDocumental> versoes, {String status = 'FINALIZADO'}) => FakeInventarioRepository(
  campanhas: [campanhaExemplo(status: status)],
  indicadoresDados: indicadoresExemplo(),
  resultadoFinalDado: ResultadoFinal(tipoFinalizacao: 'NORMAL', finalizadoEm: DateTime.utc(2026, 12, 1), versaoEscopo: 1, hashResultado: 'a' * 64, indicadores: indicadoresExemplo(), evidenciasPosteriores: 0),
)..versoesDocs = versoes;

final _todos = <VersaoDocumental>[
  _v(TipoDocumentoInventario.relatorioGeral, 1),
  _v(TipoDocumentoInventario.exportacaoDados, 1),
  _v(TipoDocumentoInventario.exportacaoDados, 2),
  _v(TipoDocumentoInventario.pacoteAnalise, 1),
  _v(TipoDocumentoInventario.cadernoEvidencias, 1, oficial: false),
];

Future<void> _pump(
  WidgetTester tester,
  FakeInventarioRepository repo, {
  List<_Salvo>? salvos,
  Future<bool> Function(String, Uint8List, String)? salvar,
  List<Override> extra = const [],
}) async {
  tester.view.physicalSize = const Size(1400, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(repo.dispose);
  final auth = FakeAuthRepository(
    initialUserId: 'fake-user-id',
    profileResolver: (_) => Profile(
      id: 'fake-user-id', nome: 'Usuário de Teste', perfil: ProfilePerfil.admin, ativo: true, criadoEm: DateTime.utc(2026),
      atualizadoEm: DateTime.utc(2026), accessStatus: ProfileAccessStatus.active, rejectionCount: 0,
    ),
  );
  addTearDown(auth.dispose);
  final router = GoRouter(
    initialLocation: '/inventario/inv-1',
    routes: [GoRoute(path: '/inventario/:id', builder: (_, s) => Scaffold(body: InventarioDetalhePage(id: s.pathParameters['id']!)))],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(auth),
        permissionsRepositoryProvider.overrideWithValue(FakePermissionsRepository.paraPerfil(ProfilePerfil.admin)),
        inventarioRepositoryProvider.overrideWithValue(repo),
        inventarioDebounceProvider.overrideWithValue(const Duration(milliseconds: 100)),
        salvarArquivoProvider.overrideWithValue((nome, bytes, mime) async {
          salvos?.add(_Salvo(nome, bytes, mime));
          return salvar == null ? true : salvar(nome, bytes, mime);
        }),
        setorRepositoryProvider.overrideWithValue(
          FakeSetorRepository(setores: [Setor(id: 'setor-getec', nome: 'Gerência de Tecnologia', sigla: 'GETEC', ativo: true, criadoEm: DateTime(2026))]),
        ),
        ...extra,
      ],
      child: MaterialApp.router(theme: AppTheme.light, routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  final aba = find.descendant(of: find.byType(TabBar), matching: find.text('Documentos'));
  await tester.ensureVisible(aba);
  await tester.tap(aba);
  await tester.pumpAndSettle();
}

Future<void> _tocar(WidgetTester tester, String chave) async {
  await tester.ensureVisible(find.byKey(Key(chave)));
  await tester.tap(find.byKey(Key(chave)));
  await tester.pumpAndSettle();
}

void main() {
  group('Documentos: tipos, nomes, MIME e rótulos', () {
    test('cada tipo tem extensão, MIME e nome corretos; só o relatório geral é aprovável', () {
      const esperado = {
        'RELATORIO_GERAL': ('pdf', 'application/pdf', 'relatorio_inventario_rev3.pdf', true),
        'EXPORTACAO_DADOS': ('json', 'application/json', 'exportacao_dados_inventario_rev3.json', false),
        'PACOTE_ANALISE': ('txt', 'text/plain', 'pacote_analise_inventario_rev3.txt', false),
        'CADERNO_EVIDENCIAS': ('pdf', 'application/pdf', 'caderno_evidencias_inventario_rev3.pdf', false),
      };
      expect(TipoDocumentoInventario.values.map((t) => t.codigo).toSet(), esperado.keys.toSet());
      for (final t in TipoDocumentoInventario.values) {
        final (ext, mime, nome, aprovavel) = esperado[t.codigo]!;
        expect(t.extensao, ext);
        expect(t.mime, mime);
        expect(t.nomeArquivo(3), nome);
        expect(t.aprovavel, aprovavel);
        expect(TipoDocumentoInventario.porCodigo(t.codigo), t);
      }
      expect(TipoDocumentoInventario.porCodigo('OUTRO'), isNull);
    });

    test('só o relatório geral é decidível; JSON/TXT/caderno e tipo desconhecido nunca são (fail-closed)', () {
      for (final t in TipoDocumentoInventario.values) {
        expect(_v(t, 1).decidivel, t == TipoDocumentoInventario.relatorioGeral, reason: t.codigo);
      }
      final desconhecido = VersaoDocumental(
        documentoId: 'd', revisao: 1, statusDocumento: 'REGISTRADO', estadoAprovacao: '', versaoAprovadaVigente: false, integridadeConfirmada: true,
        sha256: 'a' * 64, resultadoHash: 'b' * 64, natureza: VersaoDocumental.naturezaOficial, tipo: 'TIPO_NOVO',
      );
      expect(desconhecido.tipoDocumento, isNull);
      expect(desconhecido.decidivel, isFalse);
    });
  });

  group('Aba Documentos: listagem', () {
    testWidgets('lista PDF, JSON, TXT e caderno com formato, revisão, integridade e natureza; JSON/TXT NÃO aparecem como aprovados', (tester) async {
      await _pump(tester, _repo(_todos));
      // relatório geral (chaves históricas)
      expect(find.byKey(const Key('versao-1')), findsOneWidget);
      expect(find.byKey(const Key('btn-baixar-1')), findsOneWidget);
      // exportações oficiais e anexo
      for (final k in ['versao-json-1', 'versao-json-2', 'versao-txt-1', 'versao-caderno-1']) {
        expect(find.byKey(Key(k)), findsOneWidget, reason: k);
      }
      for (final k in ['btn-baixar-json-1', 'btn-baixar-json-2', 'btn-baixar-txt-1', 'btn-baixar-caderno-1']) {
        expect(find.byKey(Key(k)), findsOneWidget, reason: k);
      }
      expect(find.text('Baixar JSON (confere o hash)'), findsNWidgets(2));
      expect(find.text('Baixar TXT (confere o hash)'), findsOneWidget);
      // seções com título e formato
      expect(find.text('Exportação de dados (JSON)'), findsOneWidget);
      expect(find.text('Pacote de análise (TXT)'), findsOneWidget);
      expect(find.text('Caderno de evidências (PDF)'), findsOneWidget);
      // JSON ×2, TXT ×1, caderno ×1 = 4 documentos explicitamente SEM aprovação institucional
      expect(find.text('Sem aprovação institucional'), findsNWidgets(4));
      expect(find.text('Oficial (gerado no servidor)'), findsNWidgets(4)); // PDF + JSON×2 + TXT
      expect(find.text('NÃO certificado'), findsOneWidget); // só o caderno
      // nenhuma exportação é "aguardando decisão"/aprovável: só o relatório geral tem botões de decisão
      expect(find.widgetWithText(FilledButton, 'Aprovar'), findsOneWidget);
      expect(find.text('Aguardando decisão'), findsOneWidget);
      expect(find.text('Registrado'), findsNWidgets(3));
      expect(find.text('Aprovada'), findsNothing);
      expect(find.byKey(const Key('aviso-aprovacao-so-pdf')), findsOneWidget);
      expect(find.textContaining('Somente o relatório geral (PDF) passa por aprovação institucional'), findsOneWidget);
    });

    testWidgets('sem exportações registradas: mensagem clara em cada seção, sem botões de download', (tester) async {
      await _pump(tester, _repo([]));
      expect(find.byKey(const Key('vazio-EXPORTACAO_DADOS')), findsOneWidget);
      expect(find.byKey(const Key('vazio-PACOTE_ANALISE')), findsOneWidget);
      expect(find.byKey(const Key('vazio-CADERNO_EVIDENCIAS')), findsOneWidget);
      expect(find.textContaining('Nenhuma versão registrada ainda.'), findsNWidgets(2));
      expect(find.textContaining('Nenhum arquivo enviado.'), findsOneWidget);
      expect(find.byKey(const Key('btn-baixar-json-1')), findsNothing);
    });

    testWidgets('integridade NÃO confirmada: JSON não oferece download e informa o bloqueio', (tester) async {
      await _pump(tester, _repo([_v(TipoDocumentoInventario.exportacaoDados, 1, integro: false)]));
      expect(find.byKey(const Key('btn-baixar-json-1')), findsNothing);
      expect(find.text('Download bloqueado: integridade ainda não confirmada.'), findsOneWidget);
      expect(find.text('Integridade NÃO verificada'), findsOneWidget);
    });

    testWidgets('campanha NÃO finalizada: nenhuma seção de exportações oficiais', (tester) async {
      await _pump(tester, _repo(_todos, status: 'EM_ANDAMENTO'));
      expect(find.text('Exportações oficiais e anexos'), findsNothing);
      expect(find.byKey(const Key('btn-baixar-json-1')), findsNothing);
    });

    testWidgets('falha ao consultar UM tipo: aparece com "Tentar novamente" e os demais continuam listados', (tester) async {
      final repo = _repo(_todos)..errosVersoesPorTipo['EXPORTACAO_DADOS'] = const AppException('Sem conexão com o servidor');
      await _pump(tester, repo);
      expect(find.byKey(const Key('btn-baixar-json-1')), findsNothing);
      expect(find.byKey(const Key('btn-baixar-txt-1')), findsOneWidget);
      expect(find.byKey(const Key('btn-baixar-1')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('secao-EXPORTACAO_DADOS')), matching: find.text('Tentar novamente')), findsOneWidget);
      // corrigida a falha, "Tentar novamente" recarrega só aquela seção
      repo.errosVersoesPorTipo.clear();
      await tester.tap(find.descendant(of: find.byKey(const Key('secao-EXPORTACAO_DADOS')), matching: find.text('Tentar novamente')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('btn-baixar-json-1')), findsOneWidget);
    });
  });

  group('Aba Documentos: download', () {
    final conteudos = <String, Uint8List>{
      'doc-RELATORIO_GERAL-1': Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2D]),
      'doc-EXPORTACAO_DADOS-1': Uint8List.fromList('{"tombamento":"00045872","descrição":"Notebook ação"}'.codeUnits),
      'doc-PACOTE_ANALISE-1': Uint8List.fromList('Pacote de análise\nTombamento 00045872\n'.codeUnits),
      'doc-CADERNO_EVIDENCIAS-1': Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31]),
    };

    testWidgets('PDF, JSON, TXT e caderno: nome, extensão e MIME corretos; bytes entregues sem alteração', (tester) async {
      final repo = _repo(_todos)..conteudoPorDocumento.addAll(conteudos);
      final salvos = <_Salvo>[];
      await _pump(tester, repo, salvos: salvos);
      for (final k in ['btn-baixar-1', 'btn-baixar-json-1', 'btn-baixar-txt-1', 'btn-baixar-caderno-1']) {
        await _tocar(tester, k);
      }
      expect(salvos.map((s) => (s.nome, s.mime)).toList(), [
        ('relatorio_inventario_rev1.pdf', 'application/pdf'),
        ('exportacao_dados_inventario_rev1.json', 'application/json'),
        ('pacote_analise_inventario_rev1.txt', 'text/plain'),
        ('caderno_evidencias_inventario_rev1.pdf', 'application/pdf'),
      ]);
      expect(repo.documentosBaixados, ['doc-RELATORIO_GERAL-1', 'doc-EXPORTACAO_DADOS-1', 'doc-PACOTE_ANALISE-1', 'doc-CADERNO_EVIDENCIAS-1']);
      expect(salvos[1].bytes, conteudos['doc-EXPORTACAO_DADOS-1']);
      expect(salvos[2].bytes, conteudos['doc-PACOTE_ANALISE-1']);
      expect(find.text('Arquivo salvo: caderno_evidencias_inventario_rev1.pdf'), findsOneWidget); // confirmação do último
    });

    testWidgets('revisão 2 do JSON usa a revisão no nome do arquivo', (tester) async {
      final repo = _repo(_todos)..conteudoPorDocumento['doc-EXPORTACAO_DADOS-2'] = Uint8List.fromList([123, 125]);
      final salvos = <_Salvo>[];
      await _pump(tester, repo, salvos: salvos);
      await _tocar(tester, 'btn-baixar-json-2');
      expect(salvos.single.nome, 'exportacao_dados_inventario_rev2.json');
    });

    testWidgets('falha ao baixar (hash divergente do servidor) é exibida e NADA é salvo', (tester) async {
      final repo = _repo(_todos)..erroBaixarDocumento = const AppException('O arquivo baixado NÃO confere com o hash registrado (possível corrupção). Não utilize este arquivo.');
      final salvos = <_Salvo>[];
      await _pump(tester, repo, salvos: salvos);
      await _tocar(tester, 'btn-baixar-json-1');
      expect(salvos, isEmpty);
      expect(find.textContaining('Falha ao baixar Exportação de dados (revisão 1): O arquivo baixado NÃO confere com o hash'), findsOneWidget);
      // o botão volta a ficar disponível para nova tentativa
      expect(tester.widget<TextButton>(find.byKey(const Key('btn-baixar-json-1'))).onPressed, isNotNull);
    });

    testWidgets('falha inesperada (não AppException) não derruba a tela e é informada', (tester) async {
      final repo = _repo(_todos)..erroBaixarDocumento = const SocketException('rede caiu');
      final salvos = <_Salvo>[];
      await _pump(tester, repo, salvos: salvos);
      await _tocar(tester, 'btn-baixar-txt-1');
      expect(salvos, isEmpty);
      expect(find.textContaining('Falha ao baixar Pacote de análise (revisão 1)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('arquivo vazio devolvido pelo servidor não é salvo', (tester) async {
      final repo = _repo(_todos)..conteudoPorDocumento['doc-EXPORTACAO_DADOS-1'] = Uint8List(0);
      final salvos = <_Salvo>[];
      await _pump(tester, repo, salvos: salvos);
      await _tocar(tester, 'btn-baixar-json-1');
      expect(salvos, isEmpty);
      expect(find.textContaining('devolveu um arquivo vazio'), findsOneWidget);
    });

    testWidgets('falha do sistema de arquivos ao salvar é informada; cancelamento também', (tester) async {
      final repo = _repo(_todos);
      var modo = 'falha';
      await _pump(tester, repo, salvar: (n, b, m) async {
        if (modo == 'falha') throw const FileSystemException('disco cheio');
        return false;
      });
      await _tocar(tester, 'btn-baixar-json-1');
      expect(find.textContaining('Não foi possível salvar "exportacao_dados_inventario_rev1.json"'), findsOneWidget);
      modo = 'cancelou';
      await _tocar(tester, 'btn-baixar-json-1');
      expect(find.text('Salvamento cancelado ou não concluído.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Aba Documentos: planilha Excel (exportação local)', () {
    Future<FakeInventarioRepository> comDados() async {
      final repo = _repo([]);
      repo.cabecalhoRelatorio = {
        'campanha': {'id': 'inv-1', 'nome': 'Inventário GETEC 2026', 'identificacao': 'INV-1', 'exercicio': 2026},
        'resultado': {'hash_resultado': 'a' * 64, 'indicadores': {'previstos': 3, 'encontrados_unicos': 2, 'encontrados_com_divergencia': 0, 'pendentes_conferencia': 1}},
      };
      repo.paginasRelatorio['itens'] = [
        {'patrimonio_id': 'p1', 'numero_patrimonio': '00045872', 'descricao': 'Notebook', 'resultado_final': 'ENCONTRADO_SEM_DIVERGENCIA', 'qtd_conferencias': 1},
        {'patrimonio_id': 'p2', 'numero_patrimonio': '00000007', 'descricao': '=1+1', 'resultado_final': 'ENCONTRADO_SEM_DIVERGENCIA', 'qtd_conferencias': 2},
        {'patrimonio_id': 'p3', 'numero_patrimonio': '00099999', 'descricao': 'Monitor', 'resultado_final': 'NAO_ENCONTRADO', 'qtd_conferencias': 0},
      ];
      return repo;
    }

    testWidgets('gera a planilha, deixa claro que NÃO é institucional e entrega .xlsx com o MIME correto e dados do resultado congelado', (tester) async {
      final repo = await comDados();
      final salvos = <_Salvo>[];
      final regular = File('assets/fonts/roboto-regular.ttf').readAsBytesSync();
      final negrito = File('assets/fonts/roboto-bold.ttf').readAsBytesSync();
      await _pump(tester, repo, salvos: salvos, extra: [
        relatorioServicoProvider.overrideWith((ref) async => RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: negrito)),
      ]);
      await tester.ensureVisible(find.byKey(const Key('btn-gerar-relatorio')));
      await tester.tap(find.byKey(const Key('btn-gerar-relatorio')));
      for (var i = 0; i < 80 && find.byKey(const Key('btn-salvar-xlsx')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        await tester.pump();
      }
      expect(find.byKey(const Key('btn-salvar-xlsx')), findsOneWidget);
      expect(find.textContaining('EXPORTAÇÃO LOCAL gerada pelo aplicativo'), findsOneWidget);
      expect(find.textContaining('NÃO é documento institucional'), findsWidgets);
      expect(find.text('Planilha Excel (.xlsx) — exportação local'), findsOneWidget);

      await _tocar(tester, 'btn-salvar-xlsx');
      final s = salvos.single;
      expect(s.nome, matches(RegExp(r'^inventario_planilha_.+\.xlsx$')));
      expect(s.mime, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      expect(s.bytes.sublist(0, 2), [0x50, 0x4B]); // assinatura ZIP "PK"

      // leitura independente do arquivo entregue
      final ex = Excel.decodeBytes(s.bytes);
      expect(ex.tables.keys.toList(), ['Resumo', 'Patrimônios', 'Conferências', 'Divergências', 'Pendências', 'Informações']);
      final pat = ex.tables['Patrimônios']!;
      expect(pat.maxRows, 4);
      expect(pat.rows[1][0]?.value, isA<TextCellValue>());
      expect([for (var r = 1; r <= 3; r++) (pat.rows[r][0]!.value as TextCellValue).value.text], ['00045872', '00000007', '00099999']);
      expect((pat.rows[2][12]!.value as IntCellValue).value, 2);
      expect(ex.tables['Pendências']!.maxRows, 2);
      expect(((ex.tables['Pendências']!.rows[1][0]!.value) as TextCellValue).value.text, '00099999');
    });

    testWidgets('o PDF LOCAL (rascunho) declara na própria capa que é RASCUNHO LOCAL não certificado e NÃO traz revisão oficial', (tester) async {
      final repo = await comDados();
      repo.versoesDocs = [_v(TipoDocumentoInventario.relatorioGeral, 4)]; // já existem revisões oficiais: o local não pode herdar "Revisão 5"
      final salvos = <_Salvo>[];
      final regular = File('assets/fonts/roboto-regular.ttf').readAsBytesSync();
      final negrito = File('assets/fonts/roboto-bold.ttf').readAsBytesSync();
      await _pump(tester, repo, salvos: salvos, extra: [
        relatorioServicoProvider.overrideWith((ref) async => RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: negrito)),
      ]);
      await tester.ensureVisible(find.byKey(const Key('btn-gerar-relatorio')));
      await tester.tap(find.byKey(const Key('btn-gerar-relatorio')));
      for (var i = 0; i < 80 && find.byKey(const Key('btn-salvar-pdf')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        await tester.pump();
      }
      await _tocar(tester, 'btn-salvar-pdf');
      final pdf = salvos.single.bytes;
      final texto = await tester.runAsync(() async {
        final arq = File('${Directory.systemTemp.path}/invtec_pdf_local_${pdf.length}.pdf')..writeAsBytesSync(pdf);
        final doc = await PdfDocument.openFile(arq.path);
        final p1 = (await doc.pages.first.loadStructuredText()).fullText.replaceAll(RegExp(r'\s+'), ' ');
        await doc.dispose();
        arq.deleteSync();
        return p1;
      });
      expect(texto, contains('RASCUNHO LOCAL'));
      expect(texto, contains('NÃO certificada'));
      expect(texto, contains('Rascunho local (ainda não registrado)'));
      expect(texto, isNot(contains('Revisão 5')));
      expect(texto, isNot(contains('aguardando aprovação interna')));
    });
  });
}
