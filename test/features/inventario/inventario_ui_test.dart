import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/core/routing/nav_location.dart';
import 'package:invtec/core/shell/navigation_items.dart';
import 'package:invtec/core/theme/app_theme.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/inventario/data/inventario_error_mapper.dart' show mensagemSemConexaoInventario;
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';
import 'package:invtec/features/inventario/domain/finalizacao.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/presentation/finalizacao/finalizacao_providers.dart';
import 'package:invtec/features/inventario/relatorio/domain/relatorio_servico.dart';
import 'package:invtec/features/inventario/presentation/inventario_criar_page.dart';
import 'package:invtec/features/inventario/presentation/inventario_detalhe_page.dart';
import 'package:invtec/features/inventario/presentation/inventario_lista_page.dart';
import 'package:invtec/features/inventario/presentation/inventario_providers.dart';
import 'package:invtec/features/inventario/presentation/widgets/inventario_comuns.dart';
import 'package:invtec/features/localizacoes/data/localizacao_repository_supabase.dart';
import 'package:invtec/features/localizacoes/domain/localizacao.dart';
import 'package:invtec/features/localizacoes/domain/localizacao_repository.dart';
import 'package:invtec/features/setores/data/setor_repository_supabase.dart';
import 'package:invtec/features/setores/domain/setor.dart';

import '../auth/fake_auth_repository.dart';
import '../auth/fake_permissions_repository.dart';
import '../setores/fake_setor_repository.dart';
import 'fake_inventario_repository.dart';

Profile _perfil(ProfilePerfil p) => Profile(
  id: 'fake-user-id', nome: 'Usuário de Teste', perfil: p, ativo: true,
  criadoEm: DateTime.utc(2026), atualizadoEm: DateTime.utc(2026),
  accessStatus: ProfileAccessStatus.active, rejectionCount: 0,
);

/// Duas localizações de MESMO nome em unidades diferentes (como no cadastro real).
class _FakeLocalizacoesUnidades implements LocalizacaoRepository {
  @override
  Future<List<Localizacao>> listarTodas({bool somenteAtivas = true}) async => [
    Localizacao(id: 'loc-getec', setorId: 'setor-getec', nome: 'SEMAD - UNIVERSITÁRIO', ativo: true, criadoEm: DateTime(2026)),
    Localizacao(id: 'loc-gelog', setorId: 'setor-gelog', nome: 'SEMAD - UNIVERSITÁRIO', ativo: true, criadoEm: DateTime(2026)),
  ];
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

/// Cadastro de localizações indisponível: as telas devem seguir mostrando só o nome.
class _LocalizacoesQueFalham implements LocalizacaoRepository {
  @override
  Future<List<Localizacao>> listarTodas({bool somenteAtivas = true}) async => throw const AppException('sem conexão');
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

const _tamanhoDesktop = Size(1400, 2600);
const _tamanhoCelular = Size(390, 844);

Future<FakeInventarioRepository> _pump(
  WidgetTester tester, {
  ProfilePerfil perfil = ProfilePerfil.admin,
  Set<String>? permissoes,
  FakeInventarioRepository? repo,
  String location = '/inventario/inv-1',
  Size tamanho = _tamanhoDesktop,
  bool settle = true,
  List<Override> overridesExtra = const [],
}) async {
  tester.view.physicalSize = tamanho;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final fake = repo ?? (FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo()));
  addTearDown(fake.dispose);
  final auth = FakeAuthRepository(initialUserId: 'fake-user-id', profileResolver: (_) => _perfil(perfil));
  addTearDown(auth.dispose);

  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: '/inventario',
        builder: (_, _) => const Scaffold(body: InventarioListaPage()),
        routes: [
          GoRoute(path: 'novo', builder: (_, _) => const Scaffold(body: InventarioCriarPage())),
          GoRoute(path: ':id', builder: (_, s) => Scaffold(body: InventarioDetalhePage(id: s.pathParameters['id']!))),
        ],
      ),
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(auth),
        permissionsRepositoryProvider.overrideWithValue(
          permissoes == null ? FakePermissionsRepository.paraPerfil(perfil) : FakePermissionsRepository(chaves: permissoes),
        ),
        inventarioRepositoryProvider.overrideWithValue(fake),
        inventarioDebounceProvider.overrideWithValue(const Duration(milliseconds: 100)),
        ...overridesExtra,
        setorRepositoryProvider.overrideWithValue(
          FakeSetorRepository(setores: [
            Setor(id: 'setor-getec', nome: 'Gerência de Tecnologia', sigla: 'GETEC', ativo: true, criadoEm: DateTime(2026)),
            Setor(id: 'setor-outro', nome: 'Outra Gerência', sigla: 'OUTRA', ativo: true, criadoEm: DateTime(2026)),
            Setor(id: 'setor-gelog', nome: 'Apoio Administrativo e Logística', sigla: 'GELOG', ativo: true, criadoEm: DateTime(2026)),
          ]),
        ),
      ],
      child: MaterialApp.router(theme: AppTheme.light, routerConfig: router),
    ),
  );
  if (settle) await tester.pumpAndSettle();
  return fake;
}

/// Marca a caixa de ciência do diálogo de finalização (confirmação explícita).
Future<void> _confirmarCiencia(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('chk-confirmo-ciente')));
  await tester.pump();
}

Future<void> _aba(WidgetTester tester, String nome) async {
  final alvo = find.descendant(of: find.byType(TabBar), matching: find.text(nome));
  await tester.ensureVisible(alvo);
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

LeituraItem _leitura(int n, {String resultado = 'ENCONTRADO', String aceite = 'CONTABILIZAVEL', bool anulada = false}) => LeituraItem(
  id: 'leit-$n', sessaoId: 's', userId: 'u', tombamentoLido: 'TOMB${n.toString().padLeft(3, '0')}',
  resultado: resultado, aceite: aceite, metodo: 'CODIGO_BARRAS', lidoEm: DateTime.utc(2026, 11, 20, 10),
  recebidoEmCursor: '2026-11-20T10:00:00.${(100000 + n).toString()}+00:00',
  versaoEscopoRecebimento: 1, anulada: anulada,
);

DivergenciaItem _div(String id, {String status = 'PENDENTE', String tipo = 'LOCALIZACAO_DIVERGENTE'}) => DivergenciaItem(
  id: id, tipo: tipo, status: status, leituraId: 'l-$id', detalhes: const {'tombamento_lido': 'T2'},
  criadoEmCursor: '2026-11-20T10:00:01.987654+00:00', leituraAnulada: false,
);

void main() {
  group('Lista de campanhas (Visão geral)', () {
    testWidgets('mostra campanha, estado e progresso; ADMIN vê "Nova campanha"', (tester) async {
      await _pump(tester, location: '/inventario');
      expect(find.text('Inventário GETEC 2026'), findsOneWidget);
      expect(find.text('Em andamento'), findsOneWidget);
      expect(find.textContaining('4 de 7 encontrados'), findsOneWidget);
      expect(find.byKey(const Key('btn-nova-campanha')), findsOneWidget);
      // honestidade: o que ainda NÃO existe (aprovação definitiva) é dito; o que existe não é negado
      expect(find.textContaining('já estão disponíveis'), findsOneWidget);
      expect(find.textContaining('aprovação institucional'), findsOneWidget);
    });

    testWidgets('CONSULTA lê mas não vê o botão de criar; OPERADOR idem', (tester) async {
      await _pump(tester, perfil: ProfilePerfil.consulta, location: '/inventario');
      expect(find.text('Inventário GETEC 2026'), findsOneWidget);
      expect(find.byKey(const Key('btn-nova-campanha')), findsNothing);
    });

    testWidgets('sem inventario.view: acesso recusado (fail closed)', (tester) async {
      await _pump(tester, permissoes: {'patrimonio.view'}, location: '/inventario');
      expect(find.textContaining('não possui permissão para visualizar'), findsOneWidget);
      expect(find.text('Inventário GETEC 2026'), findsNothing);
    });

    testWidgets('lista vazia e erro de rede com "tentar novamente"', (tester) async {
      final vazio = FakeInventarioRepository();
      await _pump(tester, repo: vazio, location: '/inventario');
      expect(find.textContaining('Nenhuma campanha de inventário ainda'), findsOneWidget);

      final erro = FakeInventarioRepository()..erroLeituras = const AppException('Não foi possível conectar.');
      await _pump(tester, repo: erro, location: '/inventario');
      expect(find.text('Não foi possível conectar.'), findsOneWidget);
      erro.erroLeituras = null;
      erro.campanhas = [campanhaExemplo()];
      await tester.tap(find.text('Tentar novamente'));
      await tester.pumpAndSettle();
      expect(find.text('Inventário GETEC 2026'), findsOneWidget);
    });

    testWidgets('tocar na campanha abre os detalhes', (tester) async {
      await _pump(tester, location: '/inventario');
      await tester.tap(find.byKey(const Key('campanha-inv-1')));
      await tester.pumpAndSettle();
      expect(find.text('Resumo'), findsWidgets);
      expect(find.byKey(const Key('btn-atualizar')), findsOneWidget);
    });
  });

  group('Detalhe — resumo e indicadores reais', () {
    testWidgets('diferencia encontrados, divergentes, pendentes, em análise e evidências posteriores', (tester) async {
      await _pump(tester);
      expect(find.byKey(const Key('texto-progresso')), findsOneWidget);
      expect(find.textContaining('57,14% conferido'), findsOneWidget);
      for (final r in ['Previstos', 'Encontrados (únicos)', 'Sem divergência', 'Com divergência', 'Pendentes de conferência',
        'Divergências pendentes', 'Em análise (encaminhadas)', 'Divergências confirmadas', 'Evidências posteriores']) {
        expect(find.text(r), findsOneWidget, reason: r);
      }
    });

    testWidgets('em andamento: fechamento mostra a prontidão real e NÃO oferece finalizar nem aprovar', (tester) async {
      await _pump(tester);
      expect(find.textContaining('A finalização normal exige a consolidação'), findsOneWidget);
      for (final t in ['Finalizar inventário', 'Aprovar', 'Gerar relatório', 'Baixar']) {
        expect(find.widgetWithText(FilledButton, t), findsNothing, reason: t);
      }
      expect(find.textContaining('O servidor conhece apenas o que foi enviado'), findsOneWidget);
    });

    testWidgets('campanha finalizada mostra o resultado CONGELADO', (tester) async {
      final repo = FakeInventarioRepository(
        campanhas: [campanhaExemplo(status: 'FINALIZADO')],
        indicadoresDados: indicadoresExemplo(),
        resultadoFinalDado: ResultadoFinal(
          tipoFinalizacao: 'EXCEPCIONAL', finalizadoEm: DateTime.utc(2026, 12, 1), versaoEscopo: 2,
          hashResultado: 'a' * 64, ressalvas: 'Resultado limitado a leituras enviadas',
          indicadores: indicadoresExemplo(), evidenciasPosteriores: 2,
        ),
      );
      await _pump(tester, repo: repo);
      expect(find.text('Excepcional'), findsOneWidget);
      expect(find.textContaining('Resultado limitado a leituras enviadas'), findsOneWidget);
      expect(find.text('Finalizado'), findsWidgets);
    });

    testWidgets('botões de estado refletem perfil: ADMIN vê cancelar; GESTOR não; CONSULTA/OPERADOR nenhum', (tester) async {
      await _pump(tester);
      expect(find.byKey(const Key('btn-suspender')), findsOneWidget);
      expect(find.byKey(const Key('btn-cancelar')), findsOneWidget);
      await _pump(tester, perfil: ProfilePerfil.gestor);
      expect(find.byKey(const Key('btn-suspender')), findsOneWidget);
      expect(find.byKey(const Key('btn-cancelar')), findsNothing);
      await _pump(tester, perfil: ProfilePerfil.operador);
      expect(find.byKey(const Key('btn-suspender')), findsNothing);
      await _pump(tester, perfil: ProfilePerfil.consulta);
      expect(find.byKey(const Key('btn-suspender')), findsNothing);
      expect(find.textContaining('Somente ADMIN/GESTOR autorizados alteram o estado'), findsOneWidget);
    });

    testWidgets('campanha suspensa oferece "Retomar" e não "Suspender"', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo(status: 'SUSPENSO')], indicadoresDados: indicadoresExemplo());
      await _pump(tester, repo: repo, perfil: ProfilePerfil.gestor);
      expect(find.byKey(const Key('btn-retomar')), findsOneWidget);
      expect(find.byKey(const Key('btn-suspender')), findsNothing);
    });

    testWidgets('suspender exige confirmação com consequências e justificativa ≥ 10', (tester) async {
      final repo = await _pump(tester);
      await tester.tap(find.byKey(const Key('btn-suspender')));
      await tester.pumpAndSettle();
      expect(find.textContaining('NÃO suspende o bloqueio de movimentações'), findsOneWidget);
      final confirmar = find.widgetWithText(FilledButton, 'Suspender');
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'curta');
      await tester.pump();
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'pausa para o almoço da equipe');
      await tester.pump();
      await tester.tap(confirmar);
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'status', 'acao': 'SUSPENDER', 'justificativa': 'pausa para o almoço da equipe'});
      expect(find.text('Campanha suspensa.'), findsOneWidget);
    });

    testWidgets('cancelar mostra consequências irreversíveis; recusa do banco é exibida como veio', (tester) async {
      final repo = await _pump(tester);
      repo.erroProximaEscrita = const AppException('Somente ADMIN pode cancelar o inventário');
      await tester.tap(find.byKey(const Key('btn-cancelar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('IRREVERSÍVEL'), findsOneWidget);
      expect(find.textContaining('bloqueios de movimentação desta campanha são liberados'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'cancelamento por erro de escopo');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Cancelar'));
      await tester.pumpAndSettle();
      expect(find.text('Somente ADMIN pode cancelar o inventário'), findsOneWidget);
    });
  });

  group('Abas de acompanhamento', () {
    testWidgets('acompanhamento: duas visões históricas rotuladas e progresso por localização', (tester) async {
      final repo = FakeInventarioRepository(
        campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
        progresso: const [ProgressoLocalizacao(localizacaoId: 'l1', nome: 'SALA 1', previstos: 5, encontrados: 3, comDivergencia: 1, pendentes: 2)],
        versoes: const [
          VersaoEscopoEvolucao(versao: 1, vigente: false, criteriosStatus: ['DISPONIVEL'], adicionados: 7, retirados: 0, previstos: 7, encontradosEpoca: 1, percentualEpoca: 50, encontradosReprocessado: 0, percentualReprocessado: 0),
          VersaoEscopoEvolucao(versao: 2, vigente: true, justificativa: 'incluir baixados', criteriosStatus: ['DISPONIVEL', 'BAIXADO'], adicionados: 1, retirados: 0, previstos: 8, encontradosEpoca: 0, percentualEpoca: 0, encontradosReprocessado: 0, percentualReprocessado: 0),
        ],
        pontos: [PontoEvolucaoConferencia(periodo: DateTime.utc(2026, 11, 20), leiturasValidasEpoca: 2, acumuladoEpoca: 2, leiturasValidasReprocessado: 1, novosReprocessado: 1, acumuladoReprocessado: 1)],
        sessoes: [SessaoResumo(sessaoId: 's1', userId: 'u1', funcionario: 'Maria Operadora', status: 'ABERTA', modoEnvio: 'RESERVADO', modoPesquisa: 'SOMENTE_GERENCIA', iniciadaEm: DateTime.utc(2026, 11, 20, 9), leiturasEnviadas: 6, leiturasValidas: 5, patrimoniosDistintos: 4, ocorrencias: 1)],
      );
      await _pump(tester, repo: repo);
      await _aba(tester, 'Acompanhamento');
      expect(find.textContaining('SALA 1 — 3/5 encontrados'), findsOneWidget);
      expect(find.textContaining('Da época: 1 encontrados (50,00%)'), findsOneWidget);
      expect(find.textContaining('Reprocessado: 0 encontrados (0,00%)'), findsNWidgets(2));
      expect(find.textContaining('Época:'), findsWidgets);
      expect(find.text('Maria Operadora'), findsOneWidget);
      expect(find.textContaining('Envio reservado'), findsOneWidget);
      expect(find.text('Acumulado\n(época)'), findsOneWidget);
    });

    testWidgets('acompanhamento: evolução no dia LOCAL da leitura e localizações homônimas com a unidade', (tester) async {
      final repo = FakeInventarioRepository(
        campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
        progresso: const [
          ProgressoLocalizacao(localizacaoId: 'loc-getec', nome: 'SEMAD - UNIVERSITÁRIO', previstos: 1, encontrados: 1, comDivergencia: 1, pendentes: 0),
          ProgressoLocalizacao(localizacaoId: 'loc-gelog', nome: 'SEMAD - UNIVERSITÁRIO', previstos: 2, encontrados: 0, comDivergencia: 0, pendentes: 2),
        ],
        // A leitura é de 19/11 10:34 LOCAL; o servidor devolve o limite da hora em UTC.
        pontos: [PontoEvolucaoConferencia(periodo: DateTime(2026, 11, 19, 10).toUtc(), leiturasValidasEpoca: 1, acumuladoEpoca: 1, leiturasValidasReprocessado: 1, novosReprocessado: 1, acumuladoReprocessado: 1)],
      );
      await _pump(tester, repo: repo, overridesExtra: [
        localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoesUnidades()),
      ]);
      await _aba(tester, 'Acompanhamento');
      expect(find.text('19/11/2026'), findsOneWidget);
      expect(find.text('18/11/2026'), findsNothing);
      expect(find.textContaining('SEMAD - UNIVERSITÁRIO · GETEC — 1/1 encontrados'), findsOneWidget);
      expect(find.textContaining('SEMAD - UNIVERSITÁRIO · GELOG — 0/2 encontrados'), findsOneWidget);
    });

    testWidgets('pendentes: o filtro de localização mostra a unidade das homônimas', (tester) async {
      final repo = FakeInventarioRepository(
        campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
        progresso: const [
          ProgressoLocalizacao(localizacaoId: 'loc-getec', nome: 'SEMAD - UNIVERSITÁRIO', previstos: 1, encontrados: 0, comDivergencia: 0, pendentes: 1),
          ProgressoLocalizacao(localizacaoId: 'loc-gelog', nome: 'SEMAD - UNIVERSITÁRIO', previstos: 2, encontrados: 0, comDivergencia: 0, pendentes: 2),
        ],
      );
      await _pump(tester, repo: repo, overridesExtra: [
        localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoesUnidades()),
      ]);
      await _aba(tester, 'Pendentes');
      await tester.tap(find.byKey(const Key('filtro-pend-loc')));
      await tester.pumpAndSettle();
      expect(find.text('SEMAD - UNIVERSITÁRIO · GETEC'), findsWidgets);
      expect(find.text('SEMAD - UNIVERSITÁRIO · GELOG'), findsWidgets);
    });

    group('pendentes: localizações homônimas nas linhas', () {
      const progresso = [
        ProgressoLocalizacao(localizacaoId: 'loc-getec', nome: 'SEMAD - UNIVERSITÁRIO', previstos: 30, encontrados: 0, comDivergencia: 0, pendentes: 30),
        ProgressoLocalizacao(localizacaoId: 'loc-gelog', nome: 'SEMAD - UNIVERSITÁRIO', previstos: 30, encontrados: 0, comDivergencia: 0, pendentes: 30),
      ];
      PendenteItem pend(int n, {String? loc = 'loc-getec', String status = 'EM_USO', String nomeLoc = 'SEMAD - UNIVERSITÁRIO'}) => PendenteItem(
        patrimonioId: 'p${n.toString().padLeft(3, '0')}', numeroPatrimonio: n.toString().padLeft(8, '0'), descricao: 'Bem $n', status: status,
        localizacaoId: loc, localizacaoNome: nomeLoc,
      );
      final linhas = find.textContaining('Bem ', skipOffstage: false); // descrição em linha própria (o tombamento fica íntegro acima)

      testWidgets('mesmo nome em gerências diferentes: cada linha mostra NOME · GERÊNCIA (pelo ID da localização)', (tester) async {
        final repo = FakeInventarioRepository(
          campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), progresso: progresso,
          pendentes: [pend(1), pend(2, loc: 'loc-gelog')],
        );
        await _pump(tester, repo: repo, overridesExtra: [localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoesUnidades())]);
        await _aba(tester, 'Pendentes');
        expect(find.text('SEMAD - UNIVERSITÁRIO · GETEC · Em uso'), findsOneWidget);
        expect(find.text('SEMAD - UNIVERSITÁRIO · GELOG · Em uso'), findsOneWidget);
      });

      testWidgets('sem vínculo conhecido a gerência NÃO é inventada: só o nome', (tester) async {
        final repo = FakeInventarioRepository(
          campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), progresso: progresso,
          pendentes: [pend(1, loc: null, nomeLoc: 'SALA SEM ID'), pend(2, loc: 'loc-que-nao-existe', nomeLoc: 'SALA DESCONHECIDA')],
        );
        await _pump(tester, repo: repo, overridesExtra: [localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoesUnidades())]);
        await _aba(tester, 'Pendentes');
        expect(find.text('SALA SEM ID · Em uso'), findsOneWidget);
        expect(find.text('SALA DESCONHECIDA · Em uso'), findsOneWidget);
        expect(find.textContaining('null'), findsNothing);
      });

      testWidgets('falha ao carregar as gerências: a tela continua mostrando o nome, sem erro', (tester) async {
        final repo = FakeInventarioRepository(
          campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), progresso: progresso, pendentes: [pend(1)],
        );
        await _pump(tester, repo: repo, overridesExtra: [localizacaoRepositoryProvider.overrideWithValue(_LocalizacoesQueFalham())]);
        await _aba(tester, 'Pendentes');
        expect(find.text('SEMAD - UNIVERSITÁRIO · Em uso'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('filtros e paginação continuam funcionando com o rótulo (60 pendentes, 2 gerências)', (tester) async {
        final repo = FakeInventarioRepository(
          campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), progresso: progresso,
          pendentes: [for (var n = 1; n <= 60; n++) pend(n, loc: n.isOdd ? 'loc-getec' : 'loc-gelog', status: n % 3 == 0 ? 'DISPONIVEL' : 'EM_USO')],
        );
        await _pump(tester, repo: repo, tamanho: const Size(1400, 7000), overridesExtra: [localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoesUnidades())]);
        await _aba(tester, 'Pendentes');

        // paginação: 50 na primeira página, "Carregar mais" traz o restante
        expect(linhas, findsNWidgets(50));
        await tester.tap(find.text('Carregar mais'));
        await tester.pumpAndSettle();
        expect(linhas, findsNWidgets(60));
        expect(find.text('Carregar mais'), findsNothing);
        expect(find.textContaining('UNIVERSITÁRIO · GETEC · ', skipOffstage: false), findsNWidgets(30));
        expect(find.textContaining('UNIVERSITÁRIO · GELOG · ', skipOffstage: false), findsNWidgets(30));

        // filtro por localização (rótulo com a gerência no seletor) → só a gerência escolhida
        await tester.tap(find.byKey(const Key('filtro-pend-loc')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('SEMAD - UNIVERSITÁRIO · GELOG').last);
        await tester.pumpAndSettle();
        expect(linhas, findsNWidgets(30));
        expect(find.textContaining('UNIVERSITÁRIO · GETEC · ', skipOffstage: false), findsNothing);
        expect(find.textContaining('UNIVERSITÁRIO · GELOG · ', skipOffstage: false), findsNWidgets(30));

        // filtro por situação combinado
        await tester.tap(find.byKey(const Key('filtro-pend-status')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Disponível').last);
        await tester.pumpAndSettle();
        expect(linhas, findsNWidgets(10)); // pares múltiplos de 3: 6,12,…,60
        expect(find.textContaining('· GELOG · Disponível', skipOffstage: false), findsNWidgets(10));
      });
    });

    testWidgets('resumo: o aviso não diz mais que fotografias/relatórios estão indisponíveis', (tester) async {
      await _pump(tester);
      expect(find.textContaining('ainda não estão disponíveis'), findsNothing);
      // O alerta sobre a aprovação fica SEMPRE visível (no resumo do aviso)…
      expect(find.textContaining('aprovação institucional definitiva'), findsOneWidget);
      // …e a explicação sobre fotos/relatório, nos detalhes expansíveis.
      expect(find.textContaining('aba "Documentos"'), findsNothing);
      await tester.tap(find.byKey(const Key('aviso-alternar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('aba "Documentos"'), findsOneWidget);
    });

    testWidgets('divergências: GESTOR revisa; registro vai ao banco; CONSULTA não vê "Revisar"', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
          divergencias: [_div('d1'), _div('d2', status: 'ENCAMINHADA', tipo: 'NAO_IDENTIFICADO')]);
      await _pump(tester, repo: repo, perfil: ProfilePerfil.gestor);
      await _aba(tester, 'Divergências');
      expect(find.text('Pendente de revisão'), findsOneWidget);
      expect(find.text('Em análise (encaminhada)'), findsOneWidget);
      await tester.tap(find.byKey(const Key('revisar-d1')));
      await tester.pumpAndSettle();
      expect(find.textContaining('NÃO altera o cadastro'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Registrar revisão')).onPressed, isNull);
      await tester.tap(find.text('Encaminhar para análise'));
      await tester.enterText(find.byKey(const Key('obs-revisao')), 'conferir com a gerência');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Registrar revisão'));
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'revisarDiv', 'id': 'd1', 'decisao': 'ENCAMINHADA', 'obs': 'conferir com a gerência'});

      await _pump(tester, repo: repo, perfil: ProfilePerfil.consulta);
      await _aba(tester, 'Divergências');
      expect(find.byKey(const Key('revisar-d1')), findsNothing);
    });

    testWidgets('divergências de campanha finalizada não podem ser revisadas (congelada)', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo(status: 'FINALIZADO')], indicadoresDados: indicadoresExemplo(), divergencias: [_div('d1')]);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Divergências');
      expect(find.byKey(const Key('revisar-d1')), findsNothing);
    });

    testWidgets('divergências: filtro por situação chama o repositório com o filtro', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
          divergencias: [_div('d1'), _div('d2', status: 'CONFIRMADA')]);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Divergências');
      await tester.tap(find.byKey(const Key('filtro-div-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirmada').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('div-d2')), findsOneWidget);
      expect(find.byKey(const Key('div-d1')), findsNothing);
    });

    testWidgets('leituras: paginação POR CURSOR com o texto exato do servidor; evidência posterior sinalizada', (tester) async {
      final todas = [for (var n = 1; n <= 55; n++) _leitura(n, aceite: n == 3 ? 'EVIDENCIA_POSTERIOR' : 'CONTABILIZAVEL')];
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), leituras: todas);
      await _pump(tester, repo: repo, tamanho: const Size(1400, 7000));
      await _aba(tester, 'Leituras');
      expect(repo.chamadasLeituras.single['cursorEm'], isNull);
      expect(find.text('Evidência posterior'), findsWidgets);
      final botao = find.text('Carregar mais');
            await tester.tap(botao);
      await tester.pumpAndSettle();
      expect(repo.chamadasLeituras.length, 2);
      expect(repo.chamadasLeituras[1]['cursorEm'], todas[49].recebidoEmCursor); // string idêntica, microssegundos incluídos
      expect(repo.chamadasLeituras[1]['cursorId'], 'leit-50');
      expect(find.text('Carregar mais'), findsNothing); // fim da lista
    });

    testWidgets('leituras: filtros por resultado, anuladas e prefixo (zeros preservados)', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
          leituras: [_leitura(1), _leitura(2, resultado: 'OUTRA_GERENCIA'), _leitura(3, anulada: true)]);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Leituras');
      expect(find.text('TOMB001'), findsOneWidget);
      expect(find.text('TOMB003'), findsNothing); // anulada fora por padrão
      await tester.tap(find.byKey(const Key('filtro-leit-anuladas')));
      await tester.pumpAndSettle();
      expect(find.text('TOMB003'), findsOneWidget);
      expect(find.textContaining('ANULADA'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('filtro-leit-busca')), '00045');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(repo.chamadasLeituras.last['prefixo'], '00045');
      await tester.tap(find.byKey(const Key('filtro-leit-resultado')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Outra gerência').last);
      await tester.pumpAndSettle();
      expect(repo.chamadasLeituras.last['resultado'], 'OUTRA_GERENCIA');
    });

    testWidgets('pendentes listam os bens ainda sem conferência aceita', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
          pendentes: const [PendenteItem(patrimonioId: 'p1', numeroPatrimonio: '00045872', descricao: 'Notebook Dell', status: 'EM_USO', localizacaoNome: 'SALA 1')]);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Pendentes');
      expect(find.text('00045872'), findsOneWidget); // tombamento íntegro, em linha própria
      expect(find.text('Notebook Dell'), findsOneWidget);
      expect(find.textContaining('SALA 1'), findsWidgets);
    });
  });

  group('Administração', () {
    final candidatos = const [
      CandidatoEquipe(userId: 'u-op', nome: 'Pedro Operador', perfil: 'OPERADOR'),
      CandidatoEquipe(userId: 'u-ge', nome: 'Maria Gestora', perfil: 'GESTOR'),
    ];

    testWidgets('equipe: ADMIN adiciona integrante; REVISOR indisponível para OPERADOR; GESTOR/CONSULTA conforme perfil', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), candidatos: candidatos,
          equipe: const [EquipeMembro(id: 'e1', userId: 'u-op', nome: 'Pedro Operador', perfil: 'OPERADOR', funcao: 'CONFERENTE', ativo: true)]);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Equipe');
      expect(find.text('Pedro Operador'), findsOneWidget);
      await tester.tap(find.byKey(const Key('btn-add-integrante')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('dd-candidato')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pedro Operador (OPERADOR)').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('dd-funcao')));
      await tester.pumpAndSettle();
      // Revisor/aprovador não são selecionáveis para um OPERADOR (regra do banco refletida)
      final revisor = tester.widget<DropdownMenuItem<String>>(find.widgetWithText(DropdownMenuItem<String>, 'Revisor').last);
      expect(revisor.enabled, isFalse);
      await tester.tap(find.text('Coordenador').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Adicionar').last);
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'equipe', 'userId': 'u-op', 'funcao': 'COORDENADOR', 'ativo': true});
    });

    testWidgets('equipe: remover pede confirmação; CONSULTA não vê ações', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), candidatos: candidatos,
          equipe: const [EquipeMembro(id: 'e1', userId: 'u-op', nome: 'Pedro Operador', perfil: 'OPERADOR', funcao: 'CONFERENTE', ativo: true)]);
      await _pump(tester, repo: repo, perfil: ProfilePerfil.gestor);
      await _aba(tester, 'Equipe');
      await tester.tap(find.byTooltip('Remover'));
      await tester.pumpAndSettle();
      expect(find.textContaining('O histórico é preservado'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Remover'));
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'equipe', 'userId': 'u-op', 'funcao': 'CONFERENTE', 'ativo': false});

      await _pump(tester, repo: repo, perfil: ProfilePerfil.consulta);
      await _aba(tester, 'Equipe');
      expect(find.byKey(const Key('btn-add-integrante')), findsNothing);
      expect(find.byTooltip('Remover'), findsNothing);
    });

    testWidgets('revisão de escopo: só ADMIN; prévia de impacto + justificativa antes de confirmar', (tester) async {
      final repo = await _pump(tester);
      await _aba(tester, 'Escopo');
      await tester.tap(find.byKey(const Key('btn-revisar-escopo')));
      await tester.pumpAndSettle();
      final confirmar = find.byKey(const Key('btn-confirmar-revisao'));
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull); // sem prévia
      await tester.tap(find.byKey(const Key('crit-BAIXADO')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('btn-previa-revisao')));
      await tester.pumpAndSettle();
      expect(find.textContaining('+2 bem(ns) entram, −1 saem'), findsOneWidget);
      expect(find.textContaining('Previstos após a revisão: 8'), findsOneWidget);
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull); // falta justificativa
      await tester.enterText(find.byKey(const Key('just-revisao')), 'incluir baixados para conferência');
      await tester.pump();
      await tester.tap(confirmar);
      await tester.pumpAndSettle();
      expect(repo.escritas.single['op'], 'revisarEscopo');
      expect(repo.escritas.single['criterios'], containsAll(['DISPONIVEL', 'EM_USO', 'BAIXADO']));
      expect(repo.escritas.single['justificativa'], 'incluir baixados para conferência');

      await _pump(tester, perfil: ProfilePerfil.gestor);
      await _aba(tester, 'Escopo');
      expect(find.byKey(const Key('btn-revisar-escopo')), findsNothing);
      expect(find.textContaining('Somente ADMIN pode revisar'), findsOneWidget);
    });

    testWidgets('bloqueios: GESTOR só o da gerência; ADMIN também o global; ativar e suspender exigem confirmação', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
          bloqueios: [BloqueioInventario(id: 'b1', escopo: 'GERENCIA', ativo: true, justificativa: 'conferência', ativadoEm: DateTime.utc(2026, 11, 20))]);
      await _pump(tester, repo: repo, perfil: ProfilePerfil.gestor);
      await _aba(tester, 'Bloqueios');
      expect(find.byKey(const Key('btn-bloq-gerencia')), findsOneWidget);
      expect(find.byKey(const Key('btn-bloq-global')), findsNothing);

      await _pump(tester, repo: repo);
      await _aba(tester, 'Bloqueios');
      expect(find.byKey(const Key('btn-bloq-global')), findsOneWidget);
      await tester.tap(find.byKey(const Key('btn-bloq-global')));
      await tester.pumpAndSettle();
      expect(find.textContaining('TODA movimentação patrimonial de TODAS as gerências'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Ativar'));
      await tester.pumpAndSettle();
      expect(repo.escritas.last['op'], 'ativarBloqueio');
      expect(repo.escritas.last['escopo'], 'GLOBAL');

      await tester.tap(find.byKey(const Key('suspender-bloq-b1')));
      await tester.pumpAndSettle();
      expect(find.textContaining('diferente de suspender a campanha'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Suspender')).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'fim da janela de conferência');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Suspender'));
      await tester.pumpAndSettle();
      expect(repo.escritas.last, {'op': 'suspenderBloqueio', 'id': 'b1', 'motivo': 'fim da janela de conferência'});
    });

    testWidgets('campanha cancelada/finalizada: sem ações de equipe, bloqueio ou revisão', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo(status: 'CANCELADO')], indicadoresDados: indicadoresExemplo());
      await _pump(tester, repo: repo);
      await _aba(tester, 'Equipe');
      expect(find.byKey(const Key('btn-add-integrante')), findsNothing);
      await _aba(tester, 'Bloqueios');
      expect(find.byKey(const Key('btn-bloq-gerencia')), findsNothing);
      await _aba(tester, 'Escopo');
      expect(find.byKey(const Key('btn-revisar-escopo')), findsNothing);
    });

    testWidgets('documentos antes da finalização: nada de geração, e "Versões registradas" é consultável', (tester) async {
      await _pump(tester);
      await _aba(tester, 'Documentos');
      expect(find.textContaining('GERADO PELO SERVIDOR'), findsOneWidget);
      expect(find.textContaining('Versões registradas do relatório'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Aprovar'), findsNothing);
    });
  });

  group('Consolidação e finalização técnica (Fase 6C.3)', () {
    FakeInventarioRepository emConsolidacao({bool pronto = false}) => FakeInventarioRepository(
      campanhas: [campanhaExemplo(status: 'EM_CONSOLIDACAO')],
      indicadoresDados: indicadoresExemplo(),
      prontidaoDada: ProntidaoFinalizacao(
        status: 'EM_CONSOLIDACAO',
        podeFinalizarNormal: pronto,
        motivosBloqueio: pronto ? const [] : const ['SESSOES_ABERTAS', 'DIVERGENCIAS_PENDENTES_REVISAO'],
        sessoesAbertas: pronto ? 0 : 2,
        leiturasPendentesDeclaradas: pronto ? 0 : 5,
        divergenciasPendentesRevisao: pronto ? 0 : 3,
        divergenciasEmAnalise: 1,
        avisoSincronizacao: 'O servidor conhece apenas o que foi enviado.',
      ),
    );

    testWidgets('em andamento: mostra a prontidão e permite SOLICITAR a consolidação (com confirmação)', (tester) async {
      final repo = await _pump(tester);
      expect(find.text('Sessões abertas: '), findsOneWidget);
      expect(find.textContaining('A finalização normal exige a consolidação'), findsOneWidget);
      expect(find.byKey(const Key('btn-finalizar')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('btn-consolidar')));
      await tester.tap(find.byKey(const Key('btn-consolidar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('A campanha passa a "Em consolidação"'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Iniciar'));
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'iniciarConsolidacao', 'obs': null});
      expect(find.text('Consolidação iniciada.'), findsOneWidget);
    });

    testWidgets('consolidação com pendências: mostra sessões abertas, pendentes declarados, divergências não revisadas e BLOQUEIA a finalização normal', (tester) async {
      await _pump(tester, repo: emConsolidacao());
      expect(find.text('Finalização normal bloqueada'), findsOneWidget);
      expect(find.textContaining('• '), findsNWidgets(2));
      final b = tester.widget<FilledButton>(find.byKey(const Key('btn-finalizar')));
      expect(b.onPressed, isNull);
      expect(find.textContaining('O servidor conhece apenas o que foi enviado'), findsOneWidget);
    });

    testWidgets('pronto: finaliza normalmente após confirmação das consequências IRREVERSÍVEIS', (tester) async {
      final repo = await _pump(tester, repo: emConsolidacao(pronto: true));
      expect(find.text('Requisitos técnicos atendidos'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('btn-finalizar')));
      await tester.tap(find.byKey(const Key('btn-finalizar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('IRREVERSÍVEL: o resultado do inventário é CONGELADO'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'dispositivo da sala 4 não sincronizado');
      await tester.pump();
      await _confirmarCiencia(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Finalizar'));
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'finalizar', 'excepcional': false, 'justificativa': null, 'ressalvas': 'dispositivo da sala 4 não sincronizado'});
      expect(find.text('Inventário finalizado.'), findsOneWidget);
    });

    testWidgets('ADMIN: finalização EXCEPCIONAL exige justificativa ≥ 20 (limite do banco) e registra excepcional=true', (tester) async {
      final repo = await _pump(tester, repo: emConsolidacao());
      await tester.ensureVisible(find.byKey(const Key('btn-finalizar-excepcional')));
      await tester.tap(find.byKey(const Key('btn-finalizar-excepcional')));
      await tester.pumpAndSettle();
      expect(find.textContaining('EXCEÇÃO (somente ADMIN)'), findsOneWidget);
      expect(find.text('Mínimo de 20 caracteres.'), findsOneWidget);
      final confirmar = find.widgetWithText(FilledButton, 'Finalizar');
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'curta');
      await tester.pump();
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull);
      // 19 caracteres: o banco recusaria (22023); a tela não deve nem habilitar o botão, mesmo com ciência marcada.
      await tester.enterText(find.byType(TextField), 'a' * 19);
      await tester.pump();
      await _confirmarCiencia(tester);
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull, reason: '19 caracteres < mínimo do banco (20)');
      await tester.enterText(find.byType(TextField), 'a' * 20);
      await tester.pump();
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNotNull, reason: '20 caracteres = mínimo do banco');
      await tester.tap(find.byKey(const Key('chk-confirmo-ciente')));   // desmarca para o restante do cenário
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'prazo legal vencendo; sessões abertas serão tratadas');
      await tester.pump();
      expect(tester.widget<FilledButton>(confirmar).onPressed, isNull, reason: 'sem a caixa de ciência marcada');
      await _confirmarCiencia(tester);
      await tester.tap(confirmar);
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'finalizar', 'excepcional': true, 'justificativa': 'prazo legal vencendo; sessões abertas serão tratadas', 'ressalvas': null});
      expect(find.text('Inventário finalizado de forma excepcional.'), findsOneWidget);
    });

    testWidgets('GESTOR NÃO vê a finalização excepcional nem a reversão (somente ADMIN)', (tester) async {
      await _pump(tester, repo: emConsolidacao(), perfil: ProfilePerfil.gestor);
      expect(find.byKey(const Key('btn-finalizar')), findsOneWidget);
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.byKey(const Key('btn-reverter-consolidacao')), findsNothing);
    });

    testWidgets('ADMIN reverte a consolidação com justificativa', (tester) async {
      final repo = await _pump(tester, repo: emConsolidacao());
      await tester.ensureVisible(find.byKey(const Key('btn-reverter-consolidacao')));
      await tester.tap(find.byKey(const Key('btn-reverter-consolidacao')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'faltou conferir a sala 2');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Reverter'));
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'reverterConsolidacao', 'justificativa': 'faltou conferir a sala 2'});
    });

    testWidgets('recusa do banco na finalização é exibida como veio e a tela continua utilizável', (tester) async {
      final repo = await _pump(tester, repo: emConsolidacao(pronto: true));
      repo.erroProximaEscrita = const AppException('Existem sessões abertas');
      await tester.ensureVisible(find.byKey(const Key('btn-finalizar')));
      await tester.tap(find.byKey(const Key('btn-finalizar')));
      await tester.pumpAndSettle();
      await _confirmarCiencia(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Finalizar'));
      await tester.pumpAndSettle();
      expect(find.text('Existem sessões abertas'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-finalizar'))).onPressed, isNotNull);
    });

    testWidgets('CONSULTA e OPERADOR não veem nenhuma ação de consolidação/finalização', (tester) async {
      for (final p in [ProfilePerfil.consulta, ProfilePerfil.operador]) {
        await _pump(tester, repo: emConsolidacao(pronto: true), perfil: p);
        expect(find.byKey(const Key('btn-finalizar')), findsNothing);
        expect(find.textContaining('Somente ADMIN/GESTOR autorizados consolidam'), findsOneWidget);
      }
    });
  });

  group('Regressão por estado: mensagens de suspensão e aviso de finalização', () {
    InventarioIndicadores indicadores({required int previstos, required int encontrados}) => InventarioIndicadores(
      status: 'EM_CONSOLIDACAO', versaoEscopo: 1, previstos: previstos, encontradosUnicos: encontrados,
      encontradosSemDivergencia: encontrados, encontradosComDivergencia: 0, pendentesConferencia: previstos - encontrados,
      percentualConferido: previstos == 0 ? null : encontrados * 100 / previstos,
      divergenciasPendentesRevisao: 0, divergenciasEmAnalise: 0, divergenciasConfirmadas: 0,
      ocorrenciasOutraGerencia: 0, ocorrenciasForaDoEscopo: 0, naoIdentificados: 0,
      evidenciasPosteriores: 0, leiturasValidas: encontrados, leiturasAnuladas: 0, sessoesAbertas: 0, sessoesEncerradas: 1,
    );

    FakeInventarioRepository campanha(String status, {int previstos = 4, int encontrados = 1, ProntidaoFinalizacao? prontidao}) => FakeInventarioRepository(
      campanhas: [campanhaExemplo(status: status)],
      indicadoresDados: indicadores(previstos: previstos, encontrados: encontrados),
      prontidaoDada: prontidao ?? const ProntidaoFinalizacao(
        status: 'EM_CONSOLIDACAO', podeFinalizarNormal: true, motivosBloqueio: [],
        sessoesAbertas: 0, leiturasPendentesDeclaradas: 0, divergenciasPendentesRevisao: 0, divergenciasEmAnalise: 0,
        avisoSincronizacao: 'O servidor conhece apenas o que foi enviado.',
      ),
    );

    ProntidaoFinalizacao prontidaoCom({int sessoes = 0, int pendentes = 0, int divergencias = 0, int emAnalise = 0, List<String> extras = const []}) => ProntidaoFinalizacao(
      status: 'EM_CONSOLIDACAO',
      podeFinalizarNormal: sessoes + pendentes + divergencias == 0 && extras.isEmpty,
      motivosBloqueio: [if (sessoes > 0) 'SESSOES_ABERTAS', if (pendentes > 0) 'ENVIOS_PENDENTES_DECLARADOS', if (divergencias > 0) 'DIVERGENCIAS_PENDENTES_REVISAO', ...extras],
      sessoesAbertas: sessoes, leiturasPendentesDeclaradas: pendentes, divergenciasPendentesRevisao: divergencias, divergenciasEmAnalise: emAnalise,
      avisoSincronizacao: 'O servidor conhece apenas o que foi enviado.',
    );

    Finder botaoConferir(String rotulo) => find.descendant(of: find.byKey(const Key('btn-conferir')), matching: find.text(rotulo));

    testWidgets('EM_ANDAMENTO: conferência e suspensão disponíveis; sem retomada nem texto de suspensão', (tester) async {
      await _pump(tester, repo: campanha('EM_ANDAMENTO'));
      expect(find.textContaining('Abra uma sessão para conferir bens'), findsOneWidget);
      expect(botaoConferir('Conferir / retomar sessão'), findsOneWidget);
      expect(find.byKey(const Key('btn-suspender')), findsOneWidget);
      expect(find.byKey(const Key('btn-retomar')), findsNothing);
      expect(find.textContaining('Campanha suspensa: não é possível abrir novas sessões'), findsNothing);
    });

    testWidgets('SUSPENSO: explica sessões, leituras locais, envio bloqueado e retomada; botão não sugere nova sessão', (tester) async {
      await _pump(tester, repo: campanha('SUSPENSO'));
      expect(find.textContaining('não é possível abrir novas sessões'), findsOneWidget);
      expect(find.textContaining('leituras já registradas neste aparelho são preservadas'), findsOneWidget);
      expect(find.textContaining('envio ao servidor fica bloqueado até a retomada da campanha'), findsOneWidget);
      expect(find.textContaining('a sincronização é restabelecida'), findsOneWidget);
      // O texto antigo, que sugeria envio por sessões existentes, não pode voltar.
      expect(find.textContaining('ainda podem enviar leituras'), findsNothing);
      expect(botaoConferir('Consultar leituras locais'), findsOneWidget);
      expect(botaoConferir('Conferir / retomar sessão'), findsNothing);
      // A consulta dos dados locais continua acessível (botão habilitado).
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-conferir'))).onPressed, isNotNull);
      expect(find.byKey(const Key('btn-retomar')), findsOneWidget);
      expect(find.byKey(const Key('btn-suspender')), findsNothing);
      expect(find.byKey(const Key('btn-consolidar')), findsNothing);
    });

    testWidgets('EM_CONSOLIDACAO: mantém o texto de envio por sessões abertas; sem suspender/retomar', (tester) async {
      await _pump(tester, repo: campanha('EM_CONSOLIDACAO'));
      expect(find.textContaining('A campanha não está em andamento: novas sessões não são abertas'), findsOneWidget);
      expect(find.textContaining('ainda podem enviar leituras'), findsOneWidget);
      expect(botaoConferir('Conferir / retomar sessão'), findsOneWidget);
      expect(find.byKey(const Key('btn-suspender')), findsNothing);
      expect(find.byKey(const Key('btn-retomar')), findsNothing);
      expect(find.byKey(const Key('btn-finalizar')), findsOneWidget);
    });

    testWidgets('diálogos de suspender e retomar explicam leituras locais e sincronização (cancelando, sem escrita)', (tester) async {
      var repo = await _pump(tester, repo: campanha('EM_ANDAMENTO'));
      await tester.tap(find.byKey(const Key('btn-suspender')));
      await tester.pumpAndSettle();
      expect(find.textContaining('novas sessões não podem ser abertas'), findsOneWidget);
      expect(find.textContaining('envio de leituras ao servidor é recusado'), findsOneWidget);
      expect(find.textContaining('leituras locais são preservadas nos aparelhos'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await tester.pumpAndSettle();
      expect(repo.escritas, isEmpty);

      repo = await _pump(tester, repo: campanha('SUSPENSO'));
      await tester.tap(find.byKey(const Key('btn-retomar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('os aparelhos podem sincronizar'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await tester.pumpAndSettle();
      expect(repo.escritas, isEmpty);
    });

    testWidgets('consolidação com bens não conferidos: separa requisitos técnicos de cobertura e avisa as consequências', (tester) async {
      await _pump(tester, repo: campanha('EM_CONSOLIDACAO'));
      expect(find.text('Requisitos técnicos atendidos'), findsOneWidget);
      expect(find.text('Pronto para finalização normal'), findsNothing);
      expect(find.text('Cobertura da conferência'), findsOneWidget);
      expect(find.text('Não conferidos: '), findsOneWidget);
      final aviso = tester.widget<AvisoBox>(find.byKey(const Key('aviso-nao-conferidos'))).texto;
      expect(aviso, contains('3 bens de 4 previstos permanecem sem conferência'));
      expect(aviso, contains('NAO_ENCONTRADO'));
      expect(aviso, contains('resultado congelado'));
      expect(aviso, contains('não significa automaticamente extravio'));
      expect(aviso, contains('irreversível'));
      expect(find.text('Todos os bens previstos foram conferidos'), findsNothing);
    });

    testWidgets('diálogo de finalização COM pendentes: exige ciência explícita e cancelar não escreve nada', (tester) async {
      final repo = await _pump(tester, repo: campanha('EM_CONSOLIDACAO'));
      await tester.ensureVisible(find.byKey(const Key('btn-finalizar')));
      await tester.tap(find.byKey(const Key('btn-finalizar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('IRREVERSÍVEL: o resultado do inventário é CONGELADO'), findsOneWidget);
      expect(find.textContaining('3 bens de 4 previstos permanecem sem conferência'), findsWidgets);
      expect(find.textContaining('NAO_ENCONTRADO'), findsWidgets);
      expect(find.textContaining('não significa automaticamente extravio'), findsWidgets);
      expect(find.textContaining('Entendo que 3 bens não conferidos serão registrados como NAO_ENCONTRADO'), findsOneWidget);
      final finalizar = find.widgetWithText(FilledButton, 'Finalizar');
      expect(tester.widget<FilledButton>(finalizar).onPressed, isNull, reason: 'ressalvas são opcionais, mas a ciência é obrigatória');
      await _confirmarCiencia(tester);
      expect(tester.widget<FilledButton>(finalizar).onPressed, isNotNull);
      await tester.tap(find.byKey(const Key('chk-confirmo-ciente')));
      await tester.pump();
      expect(tester.widget<FilledButton>(finalizar).onPressed, isNull, reason: 'desmarcar bloqueia de novo');
      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await tester.pumpAndSettle();
      expect(repo.escritas, isEmpty, reason: 'nenhuma finalização real foi executada');
    });

    testWidgets('diálogo de finalização SEM pendentes: sem alerta de não encontrados, mas ainda exige ciência da irreversibilidade', (tester) async {
      final repo = await _pump(tester, repo: campanha('EM_CONSOLIDACAO', previstos: 4, encontrados: 4));
      expect(find.text('Todos os bens previstos foram conferidos'), findsOneWidget);
      expect(find.byKey(const Key('aviso-nao-conferidos')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('btn-finalizar')));
      await tester.tap(find.byKey(const Key('btn-finalizar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('todos os 4 bens previstos foram conferidos'), findsOneWidget);
      expect(find.textContaining('permanecem sem conferência'), findsNothing);
      expect(find.textContaining('Entendo que a finalização é irreversível e congela o resultado desta campanha.'), findsOneWidget);
      final finalizar = find.widgetWithText(FilledButton, 'Finalizar');
      expect(tester.widget<FilledButton>(finalizar).onPressed, isNull);
      await _confirmarCiencia(tester);
      expect(tester.widget<FilledButton>(finalizar).onPressed, isNotNull);
      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await tester.pumpAndSettle();
      expect(repo.escritas, isEmpty, reason: 'nenhuma finalização real foi executada');
    });

    // A finalização excepcional espelha a regra do servidor: só existe quando há PENDÊNCIAS TÉCNICAS
    // (sessão aberta, envio pendente declarado, divergência pendente de revisão). Bens não conferidos NÃO contam.
    for (final c in <(String, ProntidaoFinalizacao)>[
      ('sessão aberta', prontidaoCom(sessoes: 1)),
      ('envio pendente declarado', prontidaoCom(pendentes: 2)),
      ('divergência pendente de revisão', prontidaoCom(divergencias: 1)),
      ('as três pendências', prontidaoCom(sessoes: 1, pendentes: 2, divergencias: 3)),
    ]) {
      testWidgets('ADMIN vê a finalização excepcional COM pendência técnica: ${c.$1}', (tester) async {
        await _pump(tester, repo: campanha('EM_CONSOLIDACAO', prontidao: c.$2));
        expect(find.byKey(const Key('btn-finalizar-excepcional')), findsOneWidget);
        expect(find.byKey(const Key('info-sem-excecao')), findsNothing);
        expect(tester.widget<OutlinedButton>(find.byKey(const Key('btn-finalizar-excepcional'))).onPressed, isNotNull);
      });
    }

    testWidgets('ADMIN SEM pendências técnicas: botão excepcional ausente, motivo explicado, normal liberada', (tester) async {
      // 4 previstos / 1 encontrado: bens não conferidos NÃO são pendência técnica
      final repo = await _pump(tester, repo: campanha('EM_CONSOLIDACAO', prontidao: prontidaoCom()));
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.byKey(const Key('info-sem-excecao')), findsOneWidget);
      expect(find.textContaining('não há pendências técnicas'), findsOneWidget);
      expect(find.textContaining('use "Finalizar inventário"'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-finalizar'))).onPressed, isNotNull);
      expect(find.byKey(const Key('btn-reverter-consolidacao')), findsOneWidget, reason: 'a reversão (ADMIN) segue disponível');
      expect(repo.escritas, isEmpty);
    });

    testWidgets('divergência EM ANÁLISE (encaminhada) não é pendência: sem excepcional', (tester) async {
      await _pump(tester, repo: campanha('EM_CONSOLIDACAO', prontidao: prontidaoCom(emAnalise: 3)));
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.byKey(const Key('info-sem-excecao')), findsOneWidget);
    });

    testWidgets('fotos exigidas e não verificáveis: nem a exceção contorna, e a tela diz isso', (tester) async {
      await _pump(tester, repo: campanha('EM_CONSOLIDACAO', prontidao: prontidaoCom(sessoes: 1, extras: ['EVIDENCIA_FOTOGRAFICA_INDISPONIVEL'])));
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.textContaining('nem a exceção contorna'), findsOneWidget);
    });

    testWidgets('GESTOR não vê o botão excepcional nem o aviso (a exceção é só de ADMIN)', (tester) async {
      await _pump(tester, repo: campanha('EM_CONSOLIDACAO', prontidao: prontidaoCom()), perfil: ProfilePerfil.gestor);
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.byKey(const Key('info-sem-excecao')), findsNothing);
      await _pump(tester, repo: campanha('EM_CONSOLIDACAO', prontidao: prontidaoCom(sessoes: 1)), perfil: ProfilePerfil.gestor);
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.byKey(const Key('info-sem-excecao')), findsNothing);
    });

    testWidgets('em andamento e campanha congelada: sem botão excepcional nem aviso', (tester) async {
      await _pump(tester, repo: campanha('EM_ANDAMENTO', prontidao: prontidaoCom(sessoes: 1)));
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.byKey(const Key('info-sem-excecao')), findsNothing);
      await _pump(tester, repo: campanha('FINALIZADO'));
      expect(find.byKey(const Key('btn-finalizar-excepcional')), findsNothing);
      expect(find.byKey(const Key('info-sem-excecao')), findsNothing);
    });

    testWidgets('finalização excepcional com pendentes também exige a ciência explícita', (tester) async {
      final repo = await _pump(tester, repo: campanha('EM_CONSOLIDACAO', prontidao: prontidaoCom(sessoes: 1)));
      await tester.ensureVisible(find.byKey(const Key('btn-finalizar-excepcional')));
      await tester.tap(find.byKey(const Key('btn-finalizar-excepcional')));
      await tester.pumpAndSettle();
      expect(find.textContaining('3 bens de 4 previstos permanecem sem conferência'), findsWidgets);
      await tester.enterText(find.byType(TextField), 'justificativa longa o bastante');
      await tester.pump();
      final finalizar = find.widgetWithText(FilledButton, 'Finalizar');
      expect(tester.widget<FilledButton>(finalizar).onPressed, isNull);
      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await tester.pumpAndSettle();
      expect(repo.escritas, isEmpty);
    });
  });

  group('Documentos, verificação e aprovação interna (Fase 6C.3)', () {
    VersaoDocumental v(int rev, {String status = 'REGISTRADO', bool integro = true, bool vigente = false, String? obs, String estado = ''}) => VersaoDocumental(
      documentoId: 'doc-$rev', revisao: rev, statusDocumento: status, estadoAprovacao: estado, versaoAprovadaVigente: vigente,
      integridadeConfirmada: integro, sha256: '${rev}b' * 32, resultadoHash: 'a' * 64, registradoEm: DateTime.utc(2026, 12, 2), observacaoDecisao: obs,
      natureza: VersaoDocumental.naturezaOficial,
    );
    FakeInventarioRepository fin(List<VersaoDocumental> versoes, {String status = 'FINALIZADO', SituacaoDocumental? situacao}) => FakeInventarioRepository(
      campanhas: [campanhaExemplo(status: status)],
      indicadoresDados: indicadoresExemplo(),
      situacaoDoc: situacao,
      resultadoFinalDado: ResultadoFinal(tipoFinalizacao: 'NORMAL', finalizadoEm: DateTime.utc(2026, 12, 1), versaoEscopo: 1, hashResultado: 'a' * 64, indicadores: indicadoresExemplo(), evidenciasPosteriores: 0),
    )..versoesDocs = versoes;

    testWidgets('antes de finalizar: sem geração nem aprovação; explica que depende do resultado congelado', (tester) async {
      await _pump(tester);
      await _aba(tester, 'Documentos');
      expect(find.textContaining('GERADO PELO SERVIDOR'), findsOneWidget);
      expect(find.textContaining('só pode ser gerado depois da finalização'), findsOneWidget);
      expect(find.byKey(const Key('btn-gerar-relatorio')), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Aprovar'), findsNothing);
    });

    testWidgets('finalizado sem relatório registrado: aprovação BLOQUEADA', (tester) async {
      await _pump(tester, repo: fin([]));
      await _aba(tester, 'Documentos');
      expect(find.textContaining('Nenhum relatório registrado ainda. A aprovação está bloqueada'), findsOneWidget);
      expect(find.byKey(const Key('btn-gerar-relatorio')), findsOneWidget);
    });

    testWidgets('relatório registrado SEM integridade confirmada: sem aprovar, sem baixar', (tester) async {
      await _pump(tester, repo: fin([v(1, integro: false)]));
      await _aba(tester, 'Documentos');
      expect(find.text('Integridade NÃO verificada'), findsOneWidget);
      expect(find.byKey(const Key('btn-aprovar-1')), findsNothing);
      expect(find.byKey(const Key('btn-baixar-1')), findsNothing);
      expect(find.textContaining('Aprovação e download bloqueados'), findsOneWidget);
    });

    testWidgets('relatório verificado: ADMIN aprova (consequências sem confundir com assinatura) e a decisão vai ao servidor', (tester) async {
      final repo = await _pump(tester, repo: fin([v(1)]));
      await _aba(tester, 'Documentos');
      expect(find.text('Integridade verificada'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('btn-aprovar-1')));
      await tester.tap(find.byKey(const Key('btn-aprovar-1')));
      await tester.pumpAndSettle();
      expect(find.textContaining('NÃO equivale a assinatura eletrônica nem a homologação externa'), findsWidgets);
      expect(find.textContaining('exige aprovador diferente de quem finalizou'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Aprovar').last);
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'aprovar', 'documentoId': 'doc-1', 'obs': null});
      expect(find.text('Relatório aprovado internamente.'), findsOneWidget);
    });

    testWidgets('política de aprovador independente: recusa do servidor chega ao usuário', (tester) async {
      final repo = await _pump(tester, repo: fin([v(1)]));
      repo.erroProximaEscrita = const AppException('A política exige que outro usuário aprove');
      await _aba(tester, 'Documentos');
      await tester.ensureVisible(find.byKey(const Key('btn-aprovar-1')));
      await tester.tap(find.byKey(const Key('btn-aprovar-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Aprovar').last);
      await tester.pumpAndSettle();
      expect(find.text('A política exige que outro usuário aprove'), findsOneWidget);
    });

    testWidgets('devolver exige motivo ≥ 10 caracteres', (tester) async {
      final repo = await _pump(tester, repo: fin([v(1)]));
      await _aba(tester, 'Documentos');
      await tester.ensureVisible(find.byKey(const Key('btn-devolver-1')));
      await tester.tap(find.byKey(const Key('btn-devolver-1')));
      await tester.pumpAndSettle();
      final conf = find.widgetWithText(FilledButton, 'Devolver').last;
      expect(tester.widget<FilledButton>(conf).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'faltou detalhar a sala 2 e as divergências');
      await tester.pump();
      await tester.tap(conf);
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'devolver', 'documentoId': 'doc-1', 'obs': 'faltou detalhar a sala 2 e as divergências'});
    });

    testWidgets('versão aprovada vigente × revisão PENDENTE são distinguidas; só a mais recente é decidível', (tester) async {
      await _pump(
        tester,
        repo: fin(
          [v(1, status: 'APROVADO', vigente: true, estado: 'APROVADO'), v(2)],
          status: 'APROVADO',
          situacao: const SituacaoDocumental(totalVersoes: 2, revisaoVigente: 1, haRevisaoPendente: true, revisaoPendente: 2),
        ),
      );
      await _aba(tester, 'Documentos');
      expect(find.text('Versão aprovada vigente'), findsOneWidget);
      expect(find.text('Aguardando decisão'), findsOneWidget);
      expect(find.textContaining('NÃO substitui a versão aprovada vigente'), findsOneWidget);
      expect(find.byKey(const Key('btn-aprovar-1')), findsNothing);
      expect(find.byKey(const Key('btn-aprovar-2')), findsOneWidget);
      expect(find.text('Revisão 2'), findsWidgets);
    });

    testWidgets('campanha devolvida + nova revisão verificada: oferece SUBMETER a revisão', (tester) async {
      final repo = await _pump(tester, repo: fin([v(1, status: 'DEVOLVIDO', obs: 'faltou detalhar'), v(2)], status: 'DEVOLVIDO'));
      await _aba(tester, 'Documentos');
      expect(find.text('Devolvida'), findsOneWidget);
      expect(find.textContaining('Decisão: faltou detalhar'), findsOneWidget);
      expect(find.byKey(const Key('btn-aprovar-2')), findsNothing); // só após submeter
      await tester.ensureVisible(find.byKey(const Key('btn-submeter-revisao')));
      await tester.tap(find.byKey(const Key('btn-submeter-revisao')));
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'submeterRevisao'});
    });

    testWidgets('campanha devolvida SEM nova revisão: nada a submeter', (tester) async {
      await _pump(tester, repo: fin([v(1, status: 'DEVOLVIDO')], status: 'DEVOLVIDO'));
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('btn-submeter-revisao')), findsNothing);
    });

    testWidgets('GESTOR sem a permissão inventario.aprovar (override) não vê aprovar/devolver', (tester) async {
      await _pump(
        tester,
        repo: fin([v(1)]),
        perfil: ProfilePerfil.gestor,
        permissoes: {'inventario.view', 'inventario.manage', 'inventario.conferir'},
      );
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('btn-aprovar-1')), findsNothing);
      expect(find.byKey(const Key('btn-devolver-1')), findsNothing);
    });

    testWidgets('CONSULTA baixa documento verificado mas não decide nem registra', (tester) async {
      await _pump(tester, repo: fin([v(1)]), perfil: ProfilePerfil.consulta);
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('btn-baixar-1')), findsOneWidget);
      expect(find.byKey(const Key('btn-aprovar-1')), findsNothing);
      expect(find.byKey(const Key('btn-devolver-1')), findsNothing);
    });

    testWidgets('geração REAL no isolate (dados congelados do repositório falso) e registro com hash do servidor', (tester) async {
      final repo = fin([]);
      repo.cabecalhoRelatorio = {
        'campanha': {'id': 'inv-1', 'nome': 'Inventário GETEC 2026', 'exercicio': 2026},
        'resultado': {'hash_resultado': 'a' * 64, 'indicadores': {'previstos': 1, 'encontrados_unicos': 1, 'encontrados_com_divergencia': 0, 'pendentes_conferencia': 0}},
      };
      repo.paginasRelatorio['itens'] = [
        {'patrimonio_id': 'p1', 'numero_patrimonio': '00045872', 'descricao': 'Notebook', 'resultado_final': 'ENCONTRADO_SEM_DIVERGENCIA', 'qtd_conferencias': 1},
      ];
      repo.registroDado = DocumentoRegistrado(documentoId: 'doc-1', revisao: 1, sha256: 'f' * 64, confirmado: true, repetida: false, natureza: VersaoDocumental.naturezaOficial);
      final regular = File('assets/fonts/roboto-regular.ttf').readAsBytesSync();
      final negrito = File('assets/fonts/roboto-bold.ttf').readAsBytesSync();
      await _pump(tester, repo: repo, overridesExtra: [
        relatorioServicoProvider.overrideWith((ref) async => RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: negrito)),
      ]);
      await _aba(tester, 'Documentos');
      await tester.ensureVisible(find.byKey(const Key('btn-gerar-relatorio')));
      await tester.tap(find.byKey(const Key('btn-gerar-relatorio')));
      for (var i = 0; i < 80 && find.byKey(const Key('btn-registrar-caderno')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        await tester.pump();
      }
      expect(find.byKey(const Key('btn-registrar-relatorio')), findsOneWidget);
      expect(find.text('Totais dos itens batem com o resultado congelado'), findsOneWidget);
      expect(find.textContaining('SHA-256 local do relatório'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('btn-registrar-relatorio')));
      await tester.tap(find.byKey(const Key('btn-registrar-relatorio')));
      await tester.pumpAndSettle();
      // o relatório OFICIAL é gerado pelo servidor: o app só pede; nenhum byte, hash ou "atestação" é enviado
      expect(repo.escritas.single['op'], 'registrarDocumentoOficial');
      expect(repo.escritas.single['tipo'], 'RELATORIO_GERAL');
      expect(repo.escritas.single.containsKey('bytes'), isFalse);
      expect(find.textContaining('SHA-256 calculado pelo servidor'), findsOneWidget);
      expect(find.text('Integridade confirmada'), findsOneWidget);
      expect(find.text('Documento oficial (gerado no servidor)'), findsOneWidget);
      // o caderno do app é só um upload NÃO CERTIFICADO, com bytes, e não substitui o oficial
      await tester.ensureVisible(find.byKey(const Key('btn-registrar-caderno')));
      await tester.tap(find.byKey(const Key('btn-registrar-caderno')));
      await tester.pumpAndSettle();
      expect(repo.escritas.last['op'], 'registrarDocumento');
      expect(repo.escritas.last['tipo'], 'CADERNO_EVIDENCIAS');
      expect(repo.escritas.last['bytes'], greaterThan(1000));
    });

    testWidgets('inconsistência entre itens e resultado congelado BLOQUEIA o registro', (tester) async {
      final repo = fin([]);
      repo.cabecalhoRelatorio = {
        'campanha': {'id': 'inv-1', 'nome': 'X', 'exercicio': 2026},
        'resultado': {'hash_resultado': 'a' * 64, 'indicadores': {'previstos': 5, 'encontrados_unicos': 1, 'encontrados_com_divergencia': 0, 'pendentes_conferencia': 4}},
      };
      repo.paginasRelatorio['itens'] = [
        {'patrimonio_id': 'p1', 'numero_patrimonio': 'T1', 'resultado_final': 'ENCONTRADO_SEM_DIVERGENCIA'},
      ];
      final regular = File('assets/fonts/roboto-regular.ttf').readAsBytesSync();
      final negrito = File('assets/fonts/roboto-bold.ttf').readAsBytesSync();
      await _pump(tester, repo: repo, overridesExtra: [
        relatorioServicoProvider.overrideWith((ref) async => RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: negrito)),
      ]);
      await _aba(tester, 'Documentos');
      await tester.ensureVisible(find.byKey(const Key('btn-gerar-relatorio')));
      await tester.tap(find.byKey(const Key('btn-gerar-relatorio')));
      for (var i = 0; i < 80 && find.byKey(const Key('btn-registrar-caderno')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        await tester.pump();
      }
      expect(find.textContaining('INCONSISTÊNCIA entre os itens e o resultado congelado'), findsOneWidget);
      // o rascunho local inconsistente não pode ser enviado como caderno; o documento oficial NÃO depende do rascunho local
      expect(tester.widget<OutlinedButton>(find.byKey(const Key('btn-registrar-caderno'))).onPressed, isNull);
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-registrar-relatorio'))).onPressed, isNotNull);
    });

    for (final caso in <(String, VerificacaoIntegridade?, Object?)>[
      ('COMPROMETIDO', const VerificacaoIntegridade(integro: false, falhas: ['HASH_DIVERGENTE'], hashGravado: 'aa', hashRecalculado: 'bb', itens: 1), null),
      ('INDISPONÍVEL', null, AppException('Sem conexão')),
    ]) {
      testWidgets('resultado com integridade ${caso.$1}: o relatório ainda é GERADO, mas o REGISTRO definitivo fica bloqueado', (tester) async {
        final repo = fin([]);
        repo.integridadeDada = caso.$2;
        repo.erroIntegridade = caso.$3;
        repo.cabecalhoRelatorio = {
          'campanha': {'id': 'inv-1', 'nome': 'Inventário GETEC 2026', 'exercicio': 2026},
          'resultado': {'hash_resultado': 'a' * 64, 'indicadores': {'previstos': 1, 'encontrados_unicos': 1, 'encontrados_com_divergencia': 0, 'pendentes_conferencia': 0}},
        };
        repo.paginasRelatorio['itens'] = [
          {'patrimonio_id': 'p1', 'numero_patrimonio': '00045872', 'descricao': 'Notebook', 'resultado_final': 'ENCONTRADO_SEM_DIVERGENCIA', 'qtd_conferencias': 1},
        ];
        final regular = File('assets/fonts/roboto-regular.ttf').readAsBytesSync();
        final negrito = File('assets/fonts/roboto-bold.ttf').readAsBytesSync();
        await _pump(tester, repo: repo, overridesExtra: [
          relatorioServicoProvider.overrideWith((ref) async => RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: negrito)),
        ]);
        await _aba(tester, 'Documentos');
        await tester.ensureVisible(find.byKey(const Key('btn-gerar-relatorio')));
        await tester.tap(find.byKey(const Key('btn-gerar-relatorio')));
        for (var i = 0; i < 80 && find.byKey(const Key('btn-registrar-caderno')).evaluate().isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
          await tester.pump();
        }
        expect(find.byKey(const Key('btn-registrar-relatorio')), findsOneWidget);
        expect(find.textContaining('SHA-256 local do relatório'), findsOneWidget); // a geração segue como hoje
        expect(tester.widget<FilledButton>(find.byKey(const Key('btn-registrar-relatorio'))).onPressed, isNull);
        expect(repo.escritas, isEmpty);
      });
    }

    testWidgets('falha ao carregar os dados é exibida; nenhum relatório parcial é oferecido', (tester) async {
      final repo = fin([]);
      final regular = File('assets/fonts/roboto-regular.ttf').readAsBytesSync();
      await _pump(tester, repo: repo, overridesExtra: [
        relatorioServicoProvider.overrideWith((ref) async => RelatorioServico(repo, bytesFonteRegular: regular, bytesFonteNegrito: regular)),
      ]);
      await _aba(tester, 'Documentos');
      repo.erroLeituras = const AppException('Sem conexão');
      await tester.ensureVisible(find.byKey(const Key('btn-gerar-relatorio')));
      await tester.tap(find.byKey(const Key('btn-gerar-relatorio')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
      expect(find.textContaining('Falha ao gerar o relatório na etapa "carregar dados"'), findsOneWidget);
      expect(find.byKey(const Key('btn-registrar-caderno')), findsNothing);
    });
  });

  group('Integridade do resultado congelado (verificação somente leitura)', () {
    VersaoDocumental v1({String status = 'REGISTRADO'}) => VersaoDocumental(
      documentoId: 'doc-1', revisao: 1, statusDocumento: status, estadoAprovacao: '', versaoAprovadaVigente: false,
      integridadeConfirmada: true, sha256: '1b' * 32, resultadoHash: 'a' * 64, registradoEm: DateTime.utc(2026, 12, 2),
      natureza: VersaoDocumental.naturezaOficial,
    );
    FakeInventarioRepository fin({String status = 'FINALIZADO'}) => FakeInventarioRepository(
      campanhas: [campanhaExemplo(status: status)],
      indicadoresDados: indicadoresExemplo(),
      resultadoFinalDado: ResultadoFinal(tipoFinalizacao: 'NORMAL', finalizadoEm: DateTime.utc(2026, 12, 1), versaoEscopo: 1, hashResultado: 'a' * 64, indicadores: indicadoresExemplo(), evidenciasPosteriores: 0),
    )..versoesDocs = [v1()];
    VerificacaoIntegridade comprometida(List<String> falhas) => VerificacaoIntegridade(
      integro: false, falhas: falhas, hashGravado: 'a' * 64, hashRecalculado: 'b' * 64, itens: 4,
    );
    Finder aprovar() => find.byKey(const Key('btn-aprovar-1'));

    testWidgets('ÍNTEGRO: indicador verde e aprovar/devolver habilitados', (tester) async {
      final repo = await _pump(tester, repo: fin());
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('integridade-integro')), findsOneWidget);
      expect(find.text('Integridade do resultado verificada'), findsOneWidget);
      expect(find.byKey(const Key('integridade-comprometida')), findsNothing);
      expect(find.byKey(const Key('integridade-indisponivel')), findsNothing);
      expect(aprovar(), findsOneWidget);
      expect(find.byKey(const Key('btn-devolver-1')), findsOneWidget);
      expect(repo.verificacoesIntegridade, greaterThan(0));
    });

    testWidgets('COMPROMETIDO: aviso vermelho com o motivo; aprovar e devolver NÃO aparecem; nada é gravado', (tester) async {
      final repo = fin()..integridadeDada = comprometida(['HASH_DIVERGENTE', 'ITENS_NAO_RECONCILIAM']);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('integridade-comprometida')), findsOneWidget);
      expect(find.textContaining('INTEGRIDADE DO RESULTADO COMPROMETIDA'), findsOneWidget);
      expect(find.textContaining('o hash recalculado a partir dos itens gravados não confere'), findsOneWidget);
      expect(find.textContaining('os itens gravados não batem com os indicadores congelados'), findsOneWidget);
      expect(find.byKey(const Key('integridade-integro')), findsNothing);
      expect(aprovar(), findsNothing);
      expect(find.byKey(const Key('btn-devolver-1')), findsNothing);
      expect(find.byKey(const Key('bloqueio-integridade-1')), findsOneWidget);
      expect(repo.escritas, isEmpty);
    });

    testWidgets('COMPROMETIDO com código desconhecido: o código é exibido, nunca ignorado', (tester) async {
      await _pump(tester, repo: fin()..integridadeDada = comprometida(['FALHA_NOVA_DO_SERVIDOR']));
      await _aba(tester, 'Documentos');
      expect(find.textContaining('FALHA_NOVA_DO_SERVIDOR'), findsOneWidget);
      expect(aprovar(), findsNothing);
    });

    testWidgets('COMPROMETIDO: o card de resultado na aba de consolidação também alerta', (tester) async {
      await _pump(tester, repo: fin()..integridadeDada = comprometida(['HASH_DIVERGENTE']));
      await tester.ensureVisible(find.byKey(const Key('integridade-comprometida')));
      expect(find.byKey(const Key('integridade-comprometida')), findsOneWidget);
    });

    testWidgets('VERIFICAÇÃO INDISPONÍVEL (erro de rede): NÃO aparece como íntegro; aprovar/devolver bloqueados; permite tentar de novo', (tester) async {
      final repo = fin()..erroIntegridade = const AppException(mensagemSemConexaoInventario);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('integridade-indisponivel')), findsOneWidget);
      expect(find.textContaining('NÃO significa que ele esteja íntegro'), findsOneWidget);
      expect(find.byKey(const Key('integridade-integro')), findsNothing);
      expect(find.text('Integridade do resultado verificada'), findsNothing);
      expect(aprovar(), findsNothing);
      expect(find.byKey(const Key('btn-devolver-1')), findsNothing);
      final antes = repo.verificacoesIntegridade;
      repo.erroIntegridade = null; // a rede voltou
      await tester.ensureVisible(find.byKey(const Key('btn-reverificar-integridade')).first);
      await tester.tap(find.byKey(const Key('btn-reverificar-integridade')).first);
      await tester.pumpAndSettle();
      expect(repo.verificacoesIntegridade, greaterThan(antes));
      expect(find.byKey(const Key('integridade-integro')), findsOneWidget);
      expect(aprovar(), findsOneWidget);
    });

    testWidgets('permissão negada / função ausente na verificação: também é "indisponível", nunca íntegro', (tester) async {
      final repo = fin()..erroIntegridade = const AcessoInsuficienteException('Você não possui permissão para esta operação.');
      await _pump(tester, repo: repo);
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('integridade-indisponivel')), findsOneWidget);
      expect(aprovar(), findsNothing);
    });

    testWidgets('VERIFICANDO (resposta ainda não chegou): sem aprovar/devolver até confirmar', (tester) async {
      final repo = fin()..integridadePendente = Completer<VerificacaoIntegridade?>();
      await _pump(tester, repo: repo, settle: false);
      for (var i = 0; i < 6; i++) { await tester.pump(const Duration(milliseconds: 200)); }
      final alvo = find.descendant(of: find.byType(TabBar), matching: find.text('Documentos'));
      await tester.ensureVisible(alvo);
      await tester.tap(alvo);
      for (var i = 0; i < 6; i++) { await tester.pump(const Duration(milliseconds: 200)); }
      expect(find.byKey(const Key('integridade-verificando')), findsWidgets);
      expect(find.byKey(const Key('integridade-integro')), findsNothing);
      expect(aprovar(), findsNothing);
      repo.integridadePendente!.complete(null);
    });

    testWidgets('a resposta do servidor vira ÍNTEGRO somente se estado, flag, falhas e hash conferem (resposta malformada não é íntegro)', (tester) async {
      Map<String, dynamic> base() => {'estado': 'INTEGRO', 'integro': true, 'falhas': <String>[], 'hash_confere': true, 'hash_gravado': 'a' * 64, 'hash_recalculado': 'a' * 64, 'itens': 4};
      expect(VerificacaoIntegridade.fromJson(base()).integro, isTrue);
      expect(VerificacaoIntegridade.fromJson({...base(), 'estado': 'COMPROMETIDO'}).integro, isFalse);
      expect(VerificacaoIntegridade.fromJson({...base(), 'integro': false}).integro, isFalse);
      expect(VerificacaoIntegridade.fromJson({...base(), 'falhas': ['HASH_DIVERGENTE']}).integro, isFalse);
      expect(VerificacaoIntegridade.fromJson({...base(), 'hash_confere': false}).integro, isFalse);
      expect(() => VerificacaoIntegridade.fromJson({'integro': true}), throwsFormatException);
      expect(() => VerificacaoIntegridade.fromJson({...base()}..remove('falhas')), throwsFormatException);
      expect(() => VerificacaoIntegridade.fromJson({...base(), 'integro': 'true'}), throwsFormatException);
    });

    testWidgets('resultado comprometido: a GERAÇÃO de relatórios continua disponível (só registro e decisão exigem integridade)', (tester) async {
      final repo = fin()..integridadeDada = comprometida(['HASH_DIVERGENTE']);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('btn-gerar-relatorio')), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-gerar-relatorio'))).onPressed, isNotNull);
    });

    testWidgets('campanha sem resultado congelado: nenhum indicador de integridade', (tester) async {
      await _pump(tester);
      expect(find.byKey(const Key('integridade-integro')), findsNothing);
      expect(find.byKey(const Key('integridade-comprometida')), findsNothing);
      expect(find.byKey(const Key('integridade-indisponivel')), findsNothing);
    });

    testWidgets('campanha devolvida com nova revisão: "submeter" também exige integridade confirmada', (tester) async {
      final ok = fin(status: 'DEVOLVIDO')..versoesDocs = [
        VersaoDocumental(documentoId: 'doc-1', revisao: 1, statusDocumento: 'DEVOLVIDO', estadoAprovacao: '', versaoAprovadaVigente: false, integridadeConfirmada: true, sha256: '1b' * 32, resultadoHash: 'a' * 64, natureza: VersaoDocumental.naturezaOficial),
        VersaoDocumental(documentoId: 'doc-2', revisao: 2, statusDocumento: 'REGISTRADO', estadoAprovacao: '', versaoAprovadaVigente: false, integridadeConfirmada: true, sha256: '2b' * 32, resultadoHash: 'a' * 64, natureza: VersaoDocumental.naturezaOficial),
      ];
      await _pump(tester, repo: ok);
      await _aba(tester, 'Documentos');
      expect(find.byKey(const Key('btn-submeter-revisao')), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-submeter-revisao'))).onPressed, isNotNull);

      final ruim = fin(status: 'DEVOLVIDO')
        ..versoesDocs = ok.versoesDocs
        ..integridadeDada = comprometida(['HASH_DIVERGENTE']);
      await _pump(tester, repo: ruim);
      await _aba(tester, 'Documentos');
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-submeter-revisao'))).onPressed, isNull);
    });
  });

  group('Exceções administrativas ao bloqueio (Fase 6C.3)', () {
    testWidgets('ADMIN registra exceção com justificativa ≥ 10 e validade; lista mostra usos e vigência', (tester) async {
      final repo = FakeInventarioRepository(
        campanhas: [campanhaExemplo()],
        indicadoresDados: indicadoresExemplo(),
        bloqueios: [],
      )..excecoes = [
          ExcecaoBloqueio(id: 'e1', justificativa: 'correção urgente da chefia', criadoEm: DateTime.utc(2026, 11, 20), validoAte: DateTime.now().add(const Duration(minutes: 20)), usos: 3),
          ExcecaoBloqueio(id: 'e2', justificativa: 'ajuste antigo de cadastro', criadoEm: DateTime.utc(2026, 11, 10), validoAte: DateTime.utc(2026, 11, 10, 1), usos: 0),
        ];
      await _pump(tester, repo: repo);
      await _aba(tester, 'Bloqueios');
      expect(find.text('Exceções administrativas ao bloqueio'), findsOneWidget);
      expect(find.textContaining('3 operação(ões) realizada(s)'), findsOneWidget);
      expect(find.text('Vigente'), findsOneWidget);
      expect(find.text('Expirada'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('btn-registrar-excecao')));
      await tester.tap(find.byKey(const Key('btn-registrar-excecao')));
      await tester.pumpAndSettle();
      final conf = find.byKey(const Key('confirmar-excecao'));
      expect(tester.widget<FilledButton>(conf).onPressed, isNull);
      await tester.enterText(find.byKey(const Key('campo-justificativa-excecao')), 'curta');
      await tester.pump();
      expect(tester.widget<FilledButton>(conf).onPressed, isNull);
      await tester.enterText(find.byKey(const Key('campo-justificativa-excecao')), 'regularização urgente de transferência');
      await tester.pump();
      await tester.tap(conf);
      await tester.pumpAndSettle();
      expect(repo.escritas.single, {'op': 'excecaoBloqueio', 'justificativa': 'regularização urgente de transferência', 'minutos': 30});
    });

    testWidgets('GESTOR audita a lista mas NÃO registra exceção (somente ADMIN)', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo())
        ..excecoes = [ExcecaoBloqueio(id: 'e1', justificativa: 'correção urgente da chefia', criadoEm: DateTime.utc(2026, 11, 20), validoAte: DateTime.utc(2026, 11, 20, 1), usos: 1)];
      await _pump(tester, repo: repo, perfil: ProfilePerfil.gestor);
      await _aba(tester, 'Bloqueios');
      expect(find.text('correção urgente da chefia'), findsOneWidget);
      expect(find.byKey(const Key('btn-registrar-excecao')), findsNothing);
    });

    testWidgets('recusa do banco ao registrar exceção é exibida', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo());
      await _pump(tester, repo: repo);
      await _aba(tester, 'Bloqueios');
      repo.erroProximaEscrita = const AppException('Somente ADMIN pode registrar exceção ao bloqueio');
      await tester.ensureVisible(find.byKey(const Key('btn-registrar-excecao')));
      await tester.tap(find.byKey(const Key('btn-registrar-excecao')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('campo-justificativa-excecao')), 'justificativa suficientemente longa');
      await tester.pump();
      await tester.tap(find.byKey(const Key('confirmar-excecao')));
      await tester.pumpAndSettle();
      expect(find.text('Somente ADMIN pode registrar exceção ao bloqueio'), findsOneWidget);
    });
  });

  group('Tempo real, recarga e reconexão', () {
    testWidgets('rajada de eventos vira UMA única recarga (debounce)', (tester) async {
      final repo = await _pump(tester);
      final antes = repo.indicadoresCalls;
      for (var i = 0; i < 6; i++) {
        repo.emitirMudanca();
        await tester.pump(const Duration(milliseconds: 10));
      }
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(repo.indicadoresCalls - antes, 1);
      expect(repo.observarCalls, 1); // um único canal por campanha
    });

    testWidgets('evento recarrega as listagens paginadas da aba ativa', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(), leituras: [_leitura(1)]);
      await _pump(tester, repo: repo);
      await _aba(tester, 'Leituras');
      final antes = repo.chamadasLeituras.length;
      repo.emitirMudanca();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(repo.chamadasLeituras.length, antes + 1);
    });

    testWidgets('atualização manual refaz as consultas (e reconecta o canal)', (tester) async {
      final repo = await _pump(tester);
      final antes = repo.indicadoresCalls;
      await tester.tap(find.byKey(const Key('btn-atualizar')));
      await tester.pumpAndSettle();
      expect(repo.indicadoresCalls, greaterThan(antes));
      expect(repo.observarCalls, 2); // novo canal = reconexão
    });

    testWidgets('queda de rede: erro com "tentar novamente"; ao voltar, dados reaparecem', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo());
      repo.erroLeituras = const AppException('Não foi possível conectar. Verifique sua conexão e tente novamente.');
      await _pump(tester, repo: repo);
      expect(find.textContaining('Não foi possível conectar'), findsWidgets);
      repo.erroLeituras = null;
      await tester.tap(find.text('Tentar novamente').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('57,14% conferido'), findsOneWidget);
    });
  });

  group('Criação da campanha GETEC', () {
    Future<void> preencher(WidgetTester tester) async {
      await tester.enterText(find.byKey(const Key('campo-nome')), 'Inventário GETEC 2026');
      await tester.enterText(find.byKey(const Key('campo-identificacao')), 'INV-2026-01');
      for (final k in ['campo-inicio', 'campo-fim']) {
        await tester.ensureVisible(find.byKey(Key(k)));
        await tester.tap(find.byKey(Key(k)));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
      }
    }

    testWidgets('GETEC identificada pelo setores.id real; só gerências habilitadas aparecem', (tester) async {
      await _pump(tester, location: '/inventario/novo');
      expect(find.text('GETEC'), findsWidgets);
      expect(find.text('OUTRA'), findsNothing); // outras gerências ainda não habilitadas
      expect(find.textContaining('somente a GETEC pode abrir campanhas'), findsOneWidget);
    });

    testWidgets('políticas de fotos: disponíveis, com aviso de que o SERVIDOR valida o Storage', (tester) async {
      await _pump(tester, location: '/inventario/novo');
      expect(find.textContaining('dependem do Storage privado de evidências'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('foto-OBRIGATORIAS_TODOS')));
      expect(tester.widget<RadioListTile<String>>(find.byKey(const Key('foto-OBRIGATORIAS_TODOS'))).enabled, isNot(false));
      expect(find.text('Exige o Storage de evidências no servidor'), findsNWidgets(2));
    });

    testWidgets('mostra o quantitativo ANTES de confirmar e envia os dados corretos', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo(),
          setPrevia: const PreviaEscopo(totalGerencia: 12, totalNoEscopo: 9, totalForaDoEscopo: 3, porStatus: {'DISPONIVEL': 9, 'BAIXADO': 3}));
      await _pump(tester, repo: repo, location: '/inventario/novo');
      await preencher(tester);
      await tester.ensureVisible(find.byKey(const Key('btn-previa')));
      await tester.tap(find.byKey(const Key('btn-previa')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Bens abrangidos: 9 de 12'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('btn-criar')));
      await tester.tap(find.byKey(const Key('btn-criar')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('confirma-previstos')), findsOneWidget);
      expect(find.text('9 bens previstos'), findsOneWidget);
      expect(repo.ultimaAbertura, isNull); // nada foi criado antes de confirmar
      await tester.tap(find.byKey(const Key('btn-confirmar-criacao')));
      await tester.pumpAndSettle();
      final a = repo.ultimaAbertura!;
      expect(a.setorId, 'setor-getec');
      expect(a.nome, 'Inventário GETEC 2026');
      expect(a.politicaFotos, 'OPCIONAIS');
      expect(a.politicaAprovacao, 'EXIGE_OUTRO_APROVADOR');
      expect(a.criteriosStatus, containsAll(['DISPONIVEL', 'EM_USO']));
      expect(a.bloqueio, 'NENHUM');
    });

    testWidgets('sem prévia calculada, o botão criar calcula e mostra o quantitativo antes de confirmar', (tester) async {
      await _pump(tester, location: '/inventario/novo');
      await preencher(tester);
      await tester.ensureVisible(find.byKey(const Key('btn-criar')));
      await tester.tap(find.byKey(const Key('btn-criar')));
      await tester.pumpAndSettle();
      expect(find.text('7 bens previstos'), findsOneWidget);
    });

    testWidgets('validação do servidor aparece como veio e nada é navegado', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo());
      repo.erroProximaEscrita = const AppException('Já existe inventário ativo conflitante para esta gerência no período informado');
      await _pump(tester, repo: repo, location: '/inventario/novo');
      await preencher(tester);
      await tester.ensureVisible(find.byKey(const Key('btn-criar')));
      await tester.tap(find.byKey(const Key('btn-criar')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('btn-confirmar-criacao')));
      await tester.pumpAndSettle();
      expect(find.textContaining('inventário ativo conflitante'), findsOneWidget);
      expect(find.byKey(const Key('btn-criar')), findsOneWidget); // permaneceu no formulário
    });

    testWidgets('bloqueio global só é oferecido a quem tem a permissão especial', (tester) async {
      await _pump(tester, location: '/inventario/novo');
      await tester.ensureVisible(find.byKey(const Key('campo-bloqueio')));
      await tester.tap(find.byKey(const Key('campo-bloqueio')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Bloqueio global'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await _pump(tester, perfil: ProfilePerfil.gestor, location: '/inventario/novo');
      await tester.ensureVisible(find.byKey(const Key('campo-bloqueio')));
      await tester.tap(find.byKey(const Key('campo-bloqueio')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Bloqueio global (todas'), findsNothing);
      expect(find.textContaining('exige permissão especial'), findsOneWidget);
    });

    testWidgets('OPERADOR/CONSULTA não abrem campanha (tela recusa)', (tester) async {
      await _pump(tester, perfil: ProfilePerfil.operador, location: '/inventario/novo');
      expect(find.textContaining('Somente ADMIN/GESTOR autorizados podem abrir campanhas'), findsOneWidget);
      expect(find.byKey(const Key('btn-criar')), findsNothing);
    });
  });

  group('Layouts Android × Windows (tela estreita e larga)', () {
    for (final (nome, tamanho) in [('celular (Android)', _tamanhoCelular), ('desktop (Windows)', _tamanhoDesktop), ('janela estreita do Windows', const Size(520, 700))]) {
      testWidgets('lista, detalhe e criação sem overflow — $nome', (tester) async {
        for (final loc in ['/inventario', '/inventario/inv-1', '/inventario/novo']) {
          await _pump(tester, location: loc, tamanho: tamanho);
          expect(tester.takeException(), isNull, reason: '$loc em $nome');
        }
        await _pump(tester, tamanho: tamanho);
        for (final aba in ['Acompanhamento', 'Divergências', 'Pendentes', 'Leituras', 'Equipe', 'Escopo', 'Bloqueios', 'Histórico', 'Documentos', 'Resumo']) {
          await _aba(tester, aba);
          expect(tester.takeException(), isNull, reason: '$aba em $nome');
        }
      });
    }
  });

  group('Detalhe da campanha — celular: cabeçalho colapsável, abas fixas e responsividade', () {
    FakeInventarioRepository repoComDados() => FakeInventarioRepository(
      campanhas: [campanhaExemplo(nome: 'Inventário Anual de Bens Permanentes da Gerência de Tecnologia da Informação 2026')],
      indicadoresDados: indicadoresExemplo(),
      leituras: [_leitura(1), _leitura(2, anulada: true)],
      divergencias: [_div('d1'), _div('d2', status: 'CONFIRMADA')],
      pendentes: const [
        PendenteItem(patrimonioId: 'p1', numeroPatrimonio: '00045872', descricao: 'Notebook Dell', status: 'EM_USO', localizacaoNome: 'SEMAD - UNIVERSITÁRIO'),
        PendenteItem(patrimonioId: 'p2', numeroPatrimonio: '00099999', descricao: 'Monitor', status: 'DISPONIVEL', localizacaoNome: 'SALA 2'),
      ],
    );

    for (final (w, escala) in [(320.0, 1.5), (360.0, 1.3), (412.0, 1.0), (480.0, 1.3)]) {
      testWidgets('todas as abas sem overflow — ${w.toInt()} dp, fonte ${escala}x', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = escala;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _pump(tester, repo: repoComDados(), tamanho: Size(w, 800));
        expect(tester.takeException(), isNull, reason: 'abertura');
        for (final aba in ['Resumo', 'Acompanhamento', 'Divergências', 'Pendentes', 'Leituras', 'Equipe', 'Escopo', 'Bloqueios', 'Histórico', 'Documentos']) {
          await _aba(tester, aba);
          expect(tester.takeException(), isNull, reason: '$aba em ${w.toInt()} dp/${escala}x');
        }
      });
    }

    testWidgets('abas ficam fixas no topo ao rolar o conteúdo e têm alvo de toque ≥ 48 dp', (tester) async {
      await _pump(tester, repo: repoComDados(), tamanho: _tamanhoCelular);
      final abas = find.byType(TabBar);
      expect(tester.getSize(abas).height, greaterThanOrEqualTo(48));
      final topoInicial = tester.getRect(abas).top;
      // Título completo da campanha visível (sem reticências) no cabeçalho expandido.
      expect(find.textContaining('Inventário Anual de Bens Permanentes'), findsOneWidget);
      await tester.drag(find.byKey(const Key('campanha-rolagem')), const Offset(0, -700));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // O cabeçalho rolou para fora; as abas permanecem acessíveis, coladas no topo.
      expect(tester.getRect(abas).top, lessThan(topoInicial));
      expect(tester.getRect(abas).top, lessThanOrEqualTo(8));
      await _aba(tester, 'Pendentes');
      expect(find.text('00045872'), findsWidgets, reason: 'trocar de aba com o cabeçalho recolhido continua funcionando');
    });

    testWidgets('Pendentes: tombamento íntegro (zeros) em uma linha e tela estreita', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _pump(tester, repo: repoComDados(), tamanho: const Size(320, 800));
      await _aba(tester, 'Pendentes');
      final t = find.text('00045872');
      expect(t, findsWidgets);
      final r = tester.getRect(t.first);
      expect(r.left, greaterThanOrEqualTo(0));
      expect(r.right, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
    });
  });

  group('Persistência dos filtros das abas (por campanha e por aba)', () {
    FakeInventarioRepository repoComDados() => FakeInventarioRepository(
      campanhas: [campanhaExemplo(), campanhaExemplo(id: 'inv-2', nome: 'Outra campanha')],
      indicadoresDados: indicadoresExemplo(),
      leituras: [_leitura(1), _leitura(2, anulada: true)],
      divergencias: [_div('d1'), _div('d2', status: 'CONFIRMADA')],
      pendentes: const [
        PendenteItem(patrimonioId: 'p1', numeroPatrimonio: '00045872', descricao: 'Notebook', status: 'EM_USO', localizacaoNome: 'SALA 1'),
        PendenteItem(patrimonioId: 'p2', numeroPatrimonio: '00099999', descricao: 'Monitor', status: 'DISPONIVEL', localizacaoNome: 'SALA 2'),
      ],
    );

    String textoDaBusca(WidgetTester tester, String chave) => tester
        .widget<TextField>(find.descendant(of: find.byKey(Key(chave)), matching: find.byType(TextField)))
        .controller!
        .text;

    Finder valorDoFiltro(String chave, String texto) =>
        find.descendant(of: find.byKey(Key(chave)), matching: find.text(texto));

    Future<void> filtrarDivergenciasPorConfirmada(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('filtro-div-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirmada').last);
      await tester.pumpAndSettle();
    }

    testWidgets('Leituras: chip e busca aplicados sobrevivem a trocar de aba e voltar', (tester) async {
      final repo = repoComDados();
      await _pump(tester, repo: repo);
      await _aba(tester, 'Leituras');
      await tester.tap(find.byKey(const Key('filtro-leit-anuladas')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('filtro-leit-busca')), '00045');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      await _aba(tester, 'Pendentes');
      await _aba(tester, 'Leituras');

      expect(tester.widget<FilterChip>(find.byKey(const Key('filtro-leit-anuladas'))).selected, isTrue);
      expect(textoDaBusca(tester, 'filtro-leit-busca'), '00045');
      // a consulta refeita ao voltar usa o filtro restaurado (não a lista sem filtro)
      expect(repo.chamadasLeituras.last['prefixo'], '00045');
      expect(repo.chamadasLeituras.last['anuladas'], isTrue);
    });

    testWidgets('Pendentes: filtro de situação aplicado sobrevive e a lista volta já filtrada', (tester) async {
      await _pump(tester, repo: repoComDados());
      await _aba(tester, 'Pendentes');
      await tester.tap(find.byKey(const Key('filtro-pend-status')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Em uso').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('00099999'), findsNothing);

      await _aba(tester, 'Leituras');
      await _aba(tester, 'Pendentes');

      expect(valorDoFiltro('filtro-pend-status', 'Em uso'), findsOneWidget);
      expect(find.textContaining('00045872'), findsOneWidget);
      expect(find.textContaining('00099999'), findsNothing);
    });

    testWidgets('Divergências: filtro de situação aplicado sobrevive a trocar de aba e voltar', (tester) async {
      await _pump(tester, repo: repoComDados());
      await _aba(tester, 'Divergências');
      await filtrarDivergenciasPorConfirmada(tester);

      await _aba(tester, 'Pendentes');
      await _aba(tester, 'Divergências');

      expect(valorDoFiltro('filtro-div-status', 'Confirmada'), findsOneWidget);
      expect(find.byKey(const Key('div-d2')), findsOneWidget);
      expect(find.byKey(const Key('div-d1')), findsNothing);
    });

    testWidgets('abas são independentes: filtro de Leituras não vaza para Divergências nem Pendentes', (tester) async {
      await _pump(tester, repo: repoComDados());
      await _aba(tester, 'Leituras');
      await tester.tap(find.byKey(const Key('filtro-leit-anuladas')));
      await tester.pumpAndSettle();

      await _aba(tester, 'Divergências');
      expect(valorDoFiltro('filtro-div-status', 'Todos'), findsOneWidget);
      expect(find.byKey(const Key('div-d1')), findsOneWidget);
      expect(find.byKey(const Key('div-d2')), findsOneWidget);

      await _aba(tester, 'Pendentes');
      expect(textoDaBusca(tester, 'filtro-pend-busca'), isEmpty);
      expect(find.textContaining('00099999'), findsOneWidget);
    });

    testWidgets('a busca continua exigindo confirmação, mas o ícone de buscar também a aplica (sem Enter)', (tester) async {
      final repo = repoComDados();
      await _pump(tester, repo: repo);
      await _aba(tester, 'Leituras');
      final antes = repo.chamadasLeituras.length;

      await tester.enterText(find.byKey(const Key('filtro-leit-busca')), '000');
      await tester.pumpAndSettle();
      expect(repo.chamadasLeituras.length, antes, reason: 'digitar não consulta o servidor a cada tecla');

      await tester.tap(find.descendant(of: find.byKey(const Key('filtro-leit-busca')), matching: find.byKey(const Key('busca-aplicar'))));
      await tester.pumpAndSettle();
      expect(repo.chamadasLeituras.last['prefixo'], '000');
    });

    testWidgets('campanha diferente começa sem filtros e sair da campanha reinicia os filtros', (tester) async {
      final repo = repoComDados();
      await _pump(tester, repo: repo);
      await _aba(tester, 'Divergências');
      await filtrarDivergenciasPorConfirmada(tester);

      final router = GoRouter.of(tester.element(find.byType(TabBar)));
      router.go('/inventario/inv-2');
      await tester.pumpAndSettle();
      await _aba(tester, 'Divergências');
      expect(valorDoFiltro('filtro-div-status', 'Todos'), findsOneWidget, reason: 'filtro de inv-1 não pode valer para inv-2');
      expect(find.byKey(const Key('div-d1')), findsOneWidget);

      router.go('/inventario/inv-1');
      await tester.pumpAndSettle();
      await _aba(tester, 'Divergências');
      expect(valorDoFiltro('filtro-div-status', 'Todos'), findsOneWidget, reason: 'sair da campanha reinicia os filtros');
      expect(find.byKey(const Key('div-d1')), findsOneWidget);
    });
  });

  group('Navegação', () {
    test('rotas do inventário: título, pai e item de menu', () {
      expect(NavLocation.tituloDe('/inventario'), 'Inventário');
      expect(NavLocation.tituloDe('/inventario/novo'), 'Nova campanha');
      expect(NavLocation.tituloDe('/inventario/abc'), 'Campanha de inventário');
      expect(NavLocation.paiDe('/inventario/abc'), '/inventario');
      expect(NavLocation.paiDe('/inventario/novo'), '/inventario');
      expect(NavLocation.ehNivelSuperior('/inventario'), isTrue);
      // não interfere no Inventário rápido existente
      expect(NavLocation.tituloDe('/patrimonios/inventario-rapido'), 'Inventário rápido');
      expect(NavLocation.paiDe('/patrimonios/inventario-rapido'), '/patrimonios');
    });

    test('item "Inventário" no menu para todos os perfis (a permissão é checada na tela)', () {
      for (final p in ProfilePerfil.values) {
        expect(navigationItemsFor(p).any((i) => i.route == '/inventario'), isTrue, reason: '$p');
      }
      final item = navigationItems.firstWhere((i) => i.route == '/inventario');
      expect(item.ativoPara('/inventario/abc'), isTrue);
      expect(item.ativoPara('/patrimonios/inventario-rapido'), isFalse);
    });
  });
}
