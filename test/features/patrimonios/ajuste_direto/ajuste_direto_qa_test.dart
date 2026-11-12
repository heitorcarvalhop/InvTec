import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/widgets/empty_state.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/auth/presentation/auth_controller.dart';
import 'package:invtec/features/auth/presentation/current_permissions_controller.dart';
import 'package:invtec/features/localizacoes/data/localizacao_repository_supabase.dart';
import 'package:invtec/features/localizacoes/domain/localizacao.dart';
import 'package:invtec/features/patrimonios/ajuste_direto/presentation/ajuste_direto_controller.dart';
import 'package:invtec/features/patrimonios/ajuste_direto/presentation/ajuste_direto_page.dart';
import 'package:invtec/features/patrimonios/data/patrimonio_repository_supabase.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart';
import 'package:invtec/features/setores/data/setor_repository_supabase.dart';
import 'package:invtec/features/setores/domain/setor.dart';

import '../../auth/fake_auth_repository.dart';
import '../../auth/fake_permissions_repository.dart';
import '../../localizacoes/fake_localizacao_repository.dart';
import '../../setores/fake_setor_repository.dart';
import '../fake_patrimonio_repository.dart';

/// QA - "Ajuste Direto de Patrimonio" (AjusteDiretoController /
/// AjusteDiretoPage / PatrimonioRepository.ajustarPatrimonioAdmin), com
/// FakePatrimonioRepository / FakeSetorRepository /
/// FakeLocalizacaoRepository em memoria -- nenhuma chamada de rede/
/// Supabase real. A autorizacao REAL (RPC ajustar_patrimonio_admin,
/// patrimonio.ajuste_direto, ADMIN-only) e a auditoria automatica no
/// servidor (patrimonio_ajustes_diretos) nao sao executaveis neste
/// ambiente sem um Postgres real (ver migrations
/// 20261104100000_add_ajuste_direto_patrimonio_schema.sql e
/// 20261104100100_add_ajustar_patrimonio_admin_rpc.sql).
final _getec = Setor(id: 'setor-getec', nome: 'GETEC', sigla: 'GETEC', ativo: true, criadoEm: DateTime(2026, 1, 1));
final _gepos = Setor(id: 'setor-gepos', nome: 'GEPOS', sigla: 'GEPOS', ativo: true, criadoEm: DateTime(2026, 1, 1));

final _locGetec1 = Localizacao(
  id: 'loc-getec-1',
  setorId: _getec.id,
  nome: 'Sala 101',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);
final _locGetec2 = Localizacao(
  id: 'loc-getec-2',
  setorId: _getec.id,
  nome: 'Sala 102',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);
final _locGepos1 = Localizacao(
  id: 'loc-gepos-1',
  setorId: _gepos.id,
  nome: 'Almoxarifado',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);

Profile _perfil(ProfilePerfil perfil) => Profile(
  id: 'user-1',
  nome: 'Usuaria de Teste',
  email: 'teste@invtec.com',
  perfil: perfil,
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
  atualizadoEm: DateTime(2026, 1, 1),
  accessStatus: ProfileAccessStatus.active,
  rejectionCount: 0,
);

PatrimonioDetalhe _patrimonio({
  required String id,
  required String numero,
  required Setor setor,
  Localizacao? localizacao,
}) {
  return PatrimonioDetalhe(
    patrimonio: Patrimonio(
      id: id,
      numeroPatrimonio: numero,
      tipoId: 'tipo-1',
      status: PatrimonioStatus.emUso,
      setorAtualId: setor.id,
      localizacaoAtualId: localizacao?.id,
      dataCadastro: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
    ),
    tipoNome: 'Monitor',
    setorNome: setor.nome,
    setorSigla: setor.sigla,
    localizacaoNome: localizacao?.nome,
  );
}

/// Monta um container isolado (sem widget) para testar o AjusteDiretoController
/// diretamente -- mesmo padrao de retificacao_controller_test.dart.
///
/// `perfil`/`permissoesExtras` default a um ADMIN com TODAS as permissoes
/// (inclusive `patrimonio.ajuste_direto`) -- a dupla trava de
/// `confirmarAjuste` nao deve mudar o comportamento de nenhum teste desta
/// suite que ja passava antes dela.
Future<ProviderContainer> _criarContainer({
  required FakePatrimonioRepository repositorio,
  FakeSetorRepository? setorRepositorio,
  FakeLocalizacaoRepository? localizacaoRepositorio,
  ProfilePerfil perfil = ProfilePerfil.admin,
}) async {
  final auth = FakeAuthRepository(initialUserId: 'user-1', profileResolver: (_) => _perfil(perfil));
  final permissoes = FakePermissionsRepository.paraPerfil(perfil);
  final container = ProviderContainer(
    overrides: [
      patrimonioRepositoryProvider.overrideWithValue(repositorio),
      authRepositoryProvider.overrideWithValue(auth),
      permissionsRepositoryProvider.overrideWithValue(permissoes),
      setorRepositoryProvider.overrideWithValue(setorRepositorio ?? FakeSetorRepository(setores: [_getec, _gepos])),
      localizacaoRepositoryProvider.overrideWithValue(
        localizacaoRepositorio ?? FakeLocalizacaoRepository(localizacoes: [_locGetec1, _locGetec2, _locGepos1]),
      ),
    ],
  );
  addTearDown(() {
    container.dispose();
    auth.dispose();
  });
  await container.read(authControllerProvider.future);
  await container.read(currentPermissionsControllerProvider.future);
  return container;
}

void main() {
  group('ajuste de setor/localizacao - cenarios basicos (pontos 1-4)', () {
    test('ADMIN ajusta so a localizacao (mesmo setor, localizacao nova)', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarLocalizacao(_locGetec2.id);
      await controller.confirmarAjuste();

      expect(repo.ajustarPatrimonioAdminCallCount, 1);
      expect(repo.ultimoAjustePatrimonioAdmin!['setorDestinoId'], _getec.id);
      expect(repo.ultimoAjustePatrimonioAdmin!['localizacaoDestinoId'], _locGetec2.id);

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.fase, AjusteDiretoFase.carregado);
      expect(estado.erroExecucao, isNull);
      expect(estado.patrimonio!.patrimonio.setorAtualId, _getec.id);
      expect(estado.patrimonio!.patrimonio.localizacaoAtualId, _locGetec2.id);
    });

    test('ADMIN troca de setor: GETEC -> GEPOS', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_gepos.id);
      expect(container.read(ajusteDiretoControllerProvider).localizacaoSelecionadaId, isNull);

      controller.selecionarLocalizacao(_locGepos1.id);
      await controller.confirmarAjuste();

      expect(repo.ajustarPatrimonioAdminCallCount, 1);
      expect(repo.ultimoAjustePatrimonioAdmin!['setorDestinoId'], _gepos.id);
      expect(repo.ultimoAjustePatrimonioAdmin!['localizacaoDestinoId'], _locGepos1.id);

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.patrimonio!.patrimonio.setorAtualId, _gepos.id);
    });

    test('ADMIN troca de setor: GEPOS -> GETEC', () async {
      final detalhe = _patrimonio(id: 'p2', numero: '2', setor: _gepos, localizacao: _locGepos1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_getec.id);
      controller.selecionarLocalizacao(_locGetec1.id);
      await controller.confirmarAjuste();

      expect(repo.ajustarPatrimonioAdminCallCount, 1);
      expect(repo.ultimoAjustePatrimonioAdmin!['setorDestinoId'], _getec.id);
      expect(repo.ultimoAjustePatrimonioAdmin!['localizacaoDestinoId'], _locGetec1.id);

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.patrimonio!.patrimonio.setorAtualId, _getec.id);
    });

    test('localizacao explicitamente Nao informada (null) e enviada e limpa a localizacao atual', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarLocalizacao(null);
      await controller.confirmarAjuste();

      expect(repo.ajustarPatrimonioAdminCallCount, 1);
      expect(repo.ultimoAjustePatrimonioAdmin!['localizacaoDestinoId'], isNull);

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.patrimonio!.patrimonio.localizacaoAtualId, isNull);
      expect(estado.patrimonio!.localizacaoNome, isNull);
    });
  });

  group('validacao de localizacao x setor (ponto 8)', () {
    test(
      'localizacao de OUTRO setor nunca e aceita silenciosamente - recusada no cliente, sem chamada ao repositorio',
      () async {
        final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
        final repo = FakePatrimonioRepository(itens: [detalhe]);
        final container = await _criarContainer(repositorio: repo);
        final controller = container.read(ajusteDiretoControllerProvider.notifier);

        controller.carregarPreCarregado(detalhe);
        // Simula a lista ter mudado entre a selecao e o envio (ex.: a
        // localizacao escolhida deixou de pertencer ao setor selecionado)
        // -- nunca possivel pela UI normal (trocar de setor ja limpa a
        // localizacao), mas exatamente o cenario que a revalidacao de
        // confirmarAjuste precisa cobrir.
        controller.selecionarLocalizacao(_locGepos1.id);

        await controller.confirmarAjuste();

        expect(repo.ajustarPatrimonioAdminCallCount, 0, reason: 'nunca grava com localizacao de outro setor');
        final estado = container.read(ajusteDiretoControllerProvider);
        expect(estado.erroExecucao, isNotNull);
      },
    );

    test('servidor recusando (ex.: localizacao de outro setor) e tratado como erro, nunca como sucesso', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(
        itens: [detalhe],
        erroAjustarPatrimonioAdmin: Exception('A localizacao de destino informada nao pertence ao setor de destino'),
      );
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarLocalizacao(_locGetec2.id);
      await controller.confirmarAjuste();

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.erroExecucao, isNotNull);
      expect(estado.sucessoRecente, isFalse);
    });
  });

  group('auditoria - o cliente nunca omite os dados necessarios (ponto 9)', () {
    test('patrimonioId, setorDestinoId, localizacaoDestinoId e observacao sao repassados integralmente', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarLocalizacao(_locGetec2.id);
      controller.definirObservacao('Ajuste solicitado pela diretoria.');
      await controller.confirmarAjuste();

      final enviado = repo.ultimoAjustePatrimonioAdmin!;
      expect(enviado['patrimonioId'], 'p1');
      expect(enviado['setorDestinoId'], _getec.id);
      expect(enviado['localizacaoDestinoId'], _locGetec2.id);
      expect(enviado['observacao'], 'Ajuste solicitado pela diretoria.');

      expect(repo.ajustesDiretosRegistrados, hasLength(1));
      final registrado = repo.ajustesDiretosRegistrados.single;
      expect(registrado.patrimonioId, 'p1');
      expect(registrado.setorNovoId, _getec.id);
      expect(registrado.localizacaoNovoId, _locGetec2.id);
      expect(registrado.observacao, 'Ajuste solicitado pela diretoria.');
    });

    test('observacao vazia/so espacos e enviada como null, nunca como string vazia', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarLocalizacao(_locGetec2.id);
      controller.definirObservacao('   ');
      await controller.confirmarAjuste();

      expect(repo.ultimoAjustePatrimonioAdmin!['observacao'], isNull);
    });
  });

  group('duplo clique / chamadas simultaneas (ponto 10)', () {
    test('sem localizacao selecionada: a segunda chamada e ignorada enquanto a primeira esta em voo', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: null);
      final repo = _RepositorioComPausaNoAjuste(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_getec.id);
      controller.selecionarLocalizacao(null);

      final f1 = controller.confirmarAjuste();
      final f2 = controller.confirmarAjuste();
      repo.liberarPrimeiraChamada();
      await Future.wait([f1, f2]);

      expect(repo.ajustarPatrimonioAdminCallCount, 1, reason: 'protecao contra duplo clique: so uma chamada real');
    });

    test('com localizacao selecionada: a segunda chamada e ignorada enquanto a primeira esta em voo', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = _RepositorioComPausaNoAjuste(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarLocalizacao(_locGetec2.id);

      final f1 = controller.confirmarAjuste();
      final f2 = controller.confirmarAjuste();
      repo.liberarPrimeiraChamada();
      await Future.wait([f1, f2]);

      expect(repo.ajustarPatrimonioAdminCallCount, 1, reason: 'protecao contra duplo clique: so uma chamada real');
    });
  });

  group('estado local reflete o patrimonio novo imediatamente (ponto 11)', () {
    test('apos sucesso, o estado do controller ja mostra setor/localizacao novos', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_gepos.id);
      controller.selecionarLocalizacao(_locGepos1.id);
      await controller.confirmarAjuste();

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.sucessoRecente, isTrue);
      expect(estado.patrimonio!.patrimonio.setorAtualId, _gepos.id);
      expect(estado.patrimonio!.patrimonio.localizacaoAtualId, _locGepos1.id);
      expect(estado.patrimonio!.setorNome, _gepos.nome);
    });
  });

  group('sem alteracao real (no-op) - ponto 13', () {
    test('mesmo setor + mesma localizacao: o cliente ainda chama o repositorio, nunca bloqueia nem trata como erro', () async {
      final detalhe = _patrimonio(id: 'p1', numero: '1', setor: _getec, localizacao: _locGetec1);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      controller.carregarPreCarregado(detalhe);
      // Nenhuma nova selecao -- setor/localizacao permanecem os atuais.
      await controller.confirmarAjuste();

      expect(repo.ajustarPatrimonioAdminCallCount, 1, reason: 'o no-op de auditoria e responsabilidade do servidor');
      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.erroExecucao, isNull);
      expect(estado.sucessoRecente, isTrue);
    });
  });

  group('visibilidade por permissao - AjusteDiretoPage (pontos 5, 6, 7, 12)', () {
    Future<void> pumpPagina(
      WidgetTester tester, {
      String? userId = 'user-1',
      ProfilePerfil perfil = ProfilePerfil.admin,
      Set<String>? permissoesExtras,
    }) async {
      final auth = FakeAuthRepository(initialUserId: userId, profileResolver: (_) => _perfil(perfil));
      addTearDown(auth.dispose);
      final permissoes = permissoesExtras == null
          ? FakePermissionsRepository.paraPerfil(perfil)
          : FakePermissionsRepository(chaves: permissoesExtras);
      final repo = FakePatrimonioRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authRepositoryProvider.overrideWithValue(auth),
            permissionsRepositoryProvider.overrideWithValue(permissoes),
            patrimonioRepositoryProvider.overrideWithValue(repo),
            setorRepositoryProvider.overrideWithValue(FakeSetorRepository(setores: [_getec, _gepos])),
            localizacaoRepositoryProvider.overrideWithValue(
              FakeLocalizacaoRepository(localizacoes: [_locGetec1, _locGetec2, _locGepos1]),
            ),
          ],
          child: const MaterialApp(home: AjusteDiretoPage()),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('ADMIN (com patrimonio.ajuste_direto): ve o formulario de busca, nao o bloqueio', (tester) async {
      await pumpPagina(tester, perfil: ProfilePerfil.admin);

      expect(find.byKey(const Key('ajuste-direto-busca')), findsOneWidget);
      expect(find.byType(EmptyState), findsNothing);
    });

    testWidgets('GESTOR (sem patrimonio.ajuste_direto): bloqueado, nunca ve o formulario', (tester) async {
      await pumpPagina(tester, perfil: ProfilePerfil.gestor);

      expect(find.byType(EmptyState), findsOneWidget);
      expect(find.byKey(const Key('ajuste-direto-busca')), findsNothing);
    });

    testWidgets('CONSULTA (sem patrimonio.ajuste_direto): bloqueado, nunca ve o formulario', (tester) async {
      await pumpPagina(tester, perfil: ProfilePerfil.consulta);

      expect(find.byType(EmptyState), findsOneWidget);
      expect(find.byKey(const Key('ajuste-direto-busca')), findsNothing);
    });

    testWidgets(
      'GESTOR com patrimonio.ajuste_direto concedida via override individual: '
      'AINDA bloqueado (dupla trava: so ADMIN, mesmo com a permissao granular concedida)',
      (tester) async {
        await pumpPagina(
          tester,
          perfil: ProfilePerfil.gestor,
          permissoesExtras: {'patrimonio.ajuste_direto'},
        );

        expect(find.byType(EmptyState), findsOneWidget);
        expect(find.byKey(const Key('ajuste-direto-busca')), findsNothing);
      },
    );

    testWidgets('nao-autenticado: bloqueado (fail-closed), nunca ve o formulario', (tester) async {
      await pumpPagina(tester, userId: null);

      expect(find.byType(EmptyState), findsOneWidget);
      expect(find.byKey(const Key('ajuste-direto-busca')), findsNothing);
    });
  });
}

/// A PRIMEIRA chamada a ajustarPatrimonioAdmin so termina quando o teste
/// chama liberarPrimeiraChamada -- usado para provar, deterministicamente,
/// que uma segunda chamada feita enquanto a primeira ainda esta em voo
/// nunca produz uma segunda escrita (protecao contra duplo clique).
class _RepositorioComPausaNoAjuste extends FakePatrimonioRepository {
  _RepositorioComPausaNoAjuste({super.itens});
  final _primeiraChamada = Completer<void>();
  var _jaChamou = false;

  void liberarPrimeiraChamada() {
    if (!_primeiraChamada.isCompleted) _primeiraChamada.complete();
  }

  @override
  Future<Patrimonio> ajustarPatrimonioAdmin({
    required String patrimonioId,
    required String setorDestinoId,
    String? localizacaoDestinoId,
    String? observacao,
  }) async {
    if (!_jaChamou) {
      _jaChamou = true;
      await _primeiraChamada.future;
    }
    return super.ajustarPatrimonioAdmin(
      patrimonioId: patrimonioId,
      setorDestinoId: setorDestinoId,
      localizacaoDestinoId: localizacaoDestinoId,
      observacao: observacao,
    );
  }
}
