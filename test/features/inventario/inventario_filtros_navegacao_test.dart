import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:invtec/core/theme/app_theme.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/presentation/inventario_detalhe_page.dart';
import 'package:invtec/features/inventario/presentation/inventario_lista_page.dart';
import 'package:invtec/features/inventario/presentation/inventario_providers.dart';
import 'package:invtec/features/setores/data/setor_repository_supabase.dart';
import 'package:invtec/features/setores/domain/setor.dart';

import '../auth/fake_auth_repository.dart';
import '../auth/fake_permissions_repository.dart';
import '../setores/fake_setor_repository.dart';
import 'fake_inventario_repository.dart';

/// Ciclo de vida dos filtros das abas do Inventário em relação à navegação:
/// entrar na conferência e voltar PRESERVA; sair da campanha, trocar de
/// campanha ou encerrar a sessão REINICIA. As rotas seguem a estrutura aninhada
/// de `app_router.dart` (detalhe > conferir > sessão), com páginas simuladas
/// no lugar das telas reais de conferência (nenhuma sessão é aberta).
Profile _perfil() => Profile(
  id: 'fake-user-id', nome: 'Usuário de Teste', perfil: ProfilePerfil.admin, ativo: true,
  criadoEm: DateTime.utc(2026), atualizadoEm: DateTime.utc(2026),
  accessStatus: ProfileAccessStatus.active, rejectionCount: 0,
);

DivergenciaItem _div(String id, {String status = 'PENDENTE'}) => DivergenciaItem(
  id: id, tipo: 'LOCALIZACAO_DIVERGENTE', status: status, leituraId: 'l-$id', detalhes: const {'tombamento_lido': 'T2'},
  criadoEmCursor: '2026-11-20T10:00:01.987654+00:00', leituraAnulada: false,
);

class _Pagina extends StatelessWidget {
  const _Pagina(this.nome, {this.acoes = const {}});
  final String nome;
  final Map<String, VoidCallback> acoes;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text('PAGINA $nome'),
      for (final e in acoes.entries) TextButton(key: Key(e.key), onPressed: e.value, child: Text(e.key)),
    ],
  );
}

late GoRouter _router;
late ProviderContainer _container;

Future<void> _pump(WidgetTester tester, {FakeAuthRepository? authFora}) async {
  tester.view.physicalSize = const Size(1400, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final repo = FakeInventarioRepository(
    campanhas: [campanhaExemplo(), campanhaExemplo(id: 'inv-2', nome: 'Outra campanha')],
    indicadoresDados: indicadoresExemplo(),
    divergencias: [_div('d1'), _div('d2', status: 'CONFIRMADA')],
  );
  addTearDown(repo.dispose);
  final auth = authFora ?? FakeAuthRepository(initialUserId: 'fake-user-id', profileResolver: (_) => _perfil());
  addTearDown(auth.dispose);

  _router = GoRouter(
    initialLocation: '/inventario/inv-1',
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const Scaffold(body: Text('PAGINA LOGIN'))),
      // mesmo aninhamento do app: tudo do inventário vive dentro do ShellRoute
      ShellRoute(
        builder: (_, _, child) => child,
        routes: [
      GoRoute(
        path: '/inventario',
        builder: (_, _) => const Scaffold(body: InventarioListaPage()),
        routes: [
          GoRoute(
            path: ':id',
            builder: (_, s) => Scaffold(body: InventarioDetalhePage(id: s.pathParameters['id']!)),
            routes: [
              GoRoute(
                path: 'conferir',
                builder: (context, s) => Scaffold(
                  body: _Pagina('CONFERIR', acoes: {
                    'voltar-pop': () => context.canPop() ? context.pop() : context.go('/inventario/${s.pathParameters['id']}'),
                    'abrir-sessao-go': () => context.go('/inventario/${s.pathParameters['id']}/conferir/s1'),
                  }),
                ),
                routes: [
                  GoRoute(
                    path: ':sessaoId',
                    builder: (context, s) => Scaffold(
                      body: _Pagina('SESSAO', acoes: {
                        'voltar-pop': () => context.canPop() ? context.pop() : context.go('/inventario/${s.pathParameters['id']}/conferir'),
                        'ir-campanha-go': () => context.go('/inventario/${s.pathParameters['id']}'),
                      }),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
        ],
      ),
    ],
  );
  addTearDown(_router.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(auth),
        permissionsRepositoryProvider.overrideWithValue(FakePermissionsRepository.paraPerfil(ProfilePerfil.admin)),
        inventarioRepositoryProvider.overrideWithValue(repo),
        inventarioDebounceProvider.overrideWithValue(const Duration(milliseconds: 100)),
        setorRepositoryProvider.overrideWithValue(
          FakeSetorRepository(setores: [Setor(id: 'setor-getec', nome: 'Gerência de Tecnologia', sigla: 'GETEC', ativo: true, criadoEm: DateTime(2026))]),
        ),
      ],
      child: Builder(
        builder: (context) {
          _container = ProviderScope.containerOf(context);
          return MaterialApp.router(theme: AppTheme.light, routerConfig: _router);
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _aba(WidgetTester tester, String nome) async {
  final alvo = find.descendant(of: find.byType(TabBar), matching: find.text(nome));
  await tester.ensureVisible(alvo);
  await tester.tap(alvo);
  await tester.pumpAndSettle();
}

Future<void> _filtrarDivergenciasPorConfirmada(WidgetTester tester) async {
  await _aba(tester, 'Divergências');
  await tester.tap(find.byKey(const Key('filtro-div-status')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Confirmada').last);
  await tester.pumpAndSettle();
}

Finder _statusConfirmada() => find.descendant(of: find.byKey(const Key('filtro-div-status')), matching: find.text('Confirmada'));
Finder _statusTodos() => find.descendant(of: find.byKey(const Key('filtro-div-status')), matching: find.text('Todos'));

Future<void> _tocar(WidgetTester tester, String chave) async {
  await tester.tap(find.byKey(Key(chave)));
  await tester.pumpAndSettle();
}

void main() {
  group('Filtros do Inventário × navegação', () {
    testWidgets('conferência aberta por PUSH e fechada por pop: filtros preservados', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);

      _router.push('/inventario/inv-1/conferir');
      await tester.pumpAndSettle();
      expect(find.text('PAGINA CONFERIR'), findsOneWidget);
      await _tocar(tester, 'voltar-pop');

      await _aba(tester, 'Divergências');
      expect(_statusConfirmada(), findsOneWidget);
      expect(find.byKey(const Key('div-d1')), findsNothing);
    });

    testWidgets('conferir → abrir sessão (go) → voltar (pop, pop): filtros preservados', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);

      _router.push('/inventario/inv-1/conferir');
      await tester.pumpAndSettle();
      await _tocar(tester, 'abrir-sessao-go');
      expect(find.text('PAGINA SESSAO'), findsOneWidget);
      await _tocar(tester, 'voltar-pop');
      expect(find.text('PAGINA CONFERIR'), findsOneWidget);
      await _tocar(tester, 'voltar-pop');

      await _aba(tester, 'Divergências');
      expect(_statusConfirmada(), findsOneWidget);
    });

    testWidgets('sessão → "ir para a campanha" por go: filtros preservados', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);

      _router.push('/inventario/inv-1/conferir');
      await tester.pumpAndSettle();
      await _tocar(tester, 'abrir-sessao-go');
      await _tocar(tester, 'ir-campanha-go');

      await _aba(tester, 'Divergências');
      expect(_statusConfirmada(), findsOneWidget);
    });

    testWidgets('conferência aberta direto por go a partir da campanha e retorno por go: filtros preservados', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);

      _router.go('/inventario/inv-1/conferir/s1');
      await tester.pumpAndSettle();
      expect(find.text('PAGINA SESSAO'), findsOneWidget);
      _router.go('/inventario/inv-1');
      await tester.pumpAndSettle();

      await _aba(tester, 'Divergências');
      expect(_statusConfirmada(), findsOneWidget);
    });

    testWidgets('sair definitivamente da campanha (lista) reinicia os filtros', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);

      _router.go('/inventario');
      await tester.pumpAndSettle();
      _router.go('/inventario/inv-1');
      await tester.pumpAndSettle();

      await _aba(tester, 'Divergências');
      expect(_statusTodos(), findsOneWidget);
      expect(find.byKey(const Key('div-d1')), findsOneWidget);
    });

    testWidgets('outra campanha não herda filtros, nem voltando à primeira', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);

      _router.go('/inventario/inv-2');
      await tester.pumpAndSettle();
      await _aba(tester, 'Divergências');
      expect(_statusTodos(), findsOneWidget);

      _router.go('/inventario/inv-1');
      await tester.pumpAndSettle();
      await _aba(tester, 'Divergências');
      expect(_statusTodos(), findsOneWidget);
    });

    testWidgets('conferência de OUTRA campanha entre duas visitas não vaza filtros da primeira', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);

      _router.go('/inventario/inv-2/conferir/s9');
      await tester.pumpAndSettle();
      _router.go('/inventario/inv-2');
      await tester.pumpAndSettle();
      await _aba(tester, 'Divergências');
      expect(_statusTodos(), findsOneWidget);
    });

    testWidgets('encerrar a sessão não deixa filtros residuais (providers descartados)', (tester) async {
      await _pump(tester);
      await _filtrarDivergenciasPorConfirmada(tester);
      expect(_container.read(filtroDivergenciasProvider('inv-1')).status, 'CONFIRMADA');

      // logout: o roteador redireciona para /login, fora do módulo
      _router.go('/login');
      await tester.pumpAndSettle();
      expect(find.text('PAGINA LOGIN'), findsOneWidget);
      // o provider foi descartado: reler devolve o estado inicial, sem resíduo
      expect(_container.read(filtroDivergenciasProvider('inv-1')).status, isNull);

      // novo login e reabertura da campanha: sem filtros herdados
      _router.go('/inventario/inv-1');
      await tester.pumpAndSettle();
      await _aba(tester, 'Divergências');
      expect(_statusTodos(), findsOneWidget);
    });
  });
}
