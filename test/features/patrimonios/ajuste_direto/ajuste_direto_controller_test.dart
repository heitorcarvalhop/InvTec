import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/auth/presentation/auth_controller.dart';
import 'package:invtec/features/auth/presentation/current_permissions_controller.dart';
import 'package:invtec/features/localizacoes/data/localizacao_repository_supabase.dart';
import 'package:invtec/features/localizacoes/domain/localizacao.dart';
import 'package:invtec/features/patrimonios/ajuste_direto/presentation/ajuste_direto_controller.dart';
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

Profile _perfil(ProfilePerfil perfil, {String id = 'user-1'}) => Profile(
  id: id,
  nome: 'Usuária de Teste',
  email: 'teste@invtec.com',
  perfil: perfil,
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
  atualizadoEm: DateTime(2026, 1, 1),
  accessStatus: ProfileAccessStatus.active,
  rejectionCount: 0,
);

final _getec = Setor(
  id: 'setor-getec',
  nome: 'Gerência de Tecnologia',
  sigla: 'GETEC',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);
final _gevev = Setor(
  id: 'setor-gevev',
  nome: 'Gerência de Vigilância',
  sigla: 'GEVEV',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);

final _localGetec = Localizacao(
  id: 'loc-getec-1',
  setorId: _getec.id,
  nome: 'Home Office GETEC',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);
final _localGevev = Localizacao(
  id: 'loc-gevev-1',
  setorId: _gevev.id,
  nome: 'Sala 5 GEVEV',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);

PatrimonioDetalhe _patrimonio({
  String id = 'p1',
  String setorAtualId = 'setor-getec',
  String setorNome = 'Gerência de Tecnologia',
  String? setorSigla = 'GETEC',
  String? localizacaoAtualId,
  String? localizacaoNome,
}) {
  return PatrimonioDetalhe(
    patrimonio: Patrimonio(
      id: id,
      numeroPatrimonio: '12345',
      tipoId: 'tipo-1',
      status: PatrimonioStatus.emUso,
      setorAtualId: setorAtualId,
      localizacaoAtualId: localizacaoAtualId,
      dataCadastro: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
    ),
    tipoNome: 'Notebook',
    setorNome: setorNome,
    setorSigla: setorSigla,
    localizacaoNome: localizacaoNome,
  );
}

/// `perfil`/`permissoesExtras` default a um ADMIN com TODAS as permissões
/// (inclusive `patrimonio.ajuste_direto`) — a dupla trava de
/// [AjusteDiretoController.confirmarAjuste] não deve mudar o comportamento
/// de nenhum teste que já passava antes dela. Testes especificamente sobre
/// a dupla trava passam `perfil`/`permissoesExtras` explicitamente.
Future<ProviderContainer> _criarContainer({
  required FakePatrimonioRepository repositorio,
  FakeSetorRepository? setorRepositorio,
  FakeLocalizacaoRepository? localizacaoRepositorio,
  ProfilePerfil perfil = ProfilePerfil.admin,
  Set<String>? permissoesExtras,
}) async {
  final auth = FakeAuthRepository(
    initialUserId: 'user-1',
    profileResolver: (id) => _perfil(perfil, id: id),
  );
  final permissoes = permissoesExtras == null
      ? FakePermissionsRepository.paraPerfil(perfil)
      : FakePermissionsRepository(chaves: permissoesExtras);
  final container = ProviderContainer(
    overrides: [
      patrimonioRepositoryProvider.overrideWithValue(repositorio),
      authRepositoryProvider.overrideWithValue(auth),
      permissionsRepositoryProvider.overrideWithValue(permissoes),
      setorRepositoryProvider.overrideWithValue(
        setorRepositorio ?? FakeSetorRepository(setores: [_getec, _gevev]),
      ),
      localizacaoRepositoryProvider.overrideWithValue(
        localizacaoRepositorio ??
            FakeLocalizacaoRepository(localizacoes: [_localGetec, _localGevev]),
      ),
    ],
  );
  addTearDown(() {
    container.dispose();
    auth.dispose();
  });
  // Espera a resolução INICIAL de perfil/permissões antes de devolver o
  // container — a dupla trava de `confirmarAjuste` é uma checagem SÍNCRONA
  // (nunca um `await` entre o guard de duplo clique e a gravação de
  // `executando: true`), então precisa encontrar os dois providers já
  // resolvidos, exatamente como aconteceria na UI real (o botão só fica
  // visível/habilitado depois que `ref.watch(...)` já resolveu perfil e
  // permissão).
  await container.read(authControllerProvider.future);
  await container.read(currentPermissionsControllerProvider.future);
  return container;
}

void main() {
  group('carregarPreCarregado', () {
    test(
      'pré-preenche setor/localização com os valores ATUAIS do patrimônio',
      () async {
        final container = await _criarContainer(repositorio: FakePatrimonioRepository());
        final controller = container.read(ajusteDiretoControllerProvider.notifier);

        final detalhe = _patrimonio(
          localizacaoAtualId: _localGetec.id,
          localizacaoNome: _localGetec.nome,
        );
        controller.carregarPreCarregado(detalhe);

        final estado = container.read(ajusteDiretoControllerProvider);
        expect(estado.fase, AjusteDiretoFase.carregado);
        expect(estado.patrimonio, detalhe);
        expect(estado.setorSelecionadoId, _getec.id);
        expect(estado.localizacaoSelecionadaId, _localGetec.id);
      },
    );
  });

  group('selecionarSetor', () {
    test('trocar o setor limpa a localização selecionada automaticamente', () async {
      final container = await _criarContainer(repositorio: FakePatrimonioRepository());
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(
        _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome),
      );

      controller.selecionarSetor(_gevev.id);

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.setorSelecionadoId, _gevev.id);
      expect(estado.localizacaoSelecionadaId, isNull);
    });
  });

  group('confirmarAjuste', () {
    test(
      'fluxo feliz: troca setor E localização, chama a RPC com os parâmetros '
      'certos e atualiza a tela com os dados NOVOS imediatamente',
      () async {
        final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
        final repo = FakePatrimonioRepository(itens: [detalhe]);
        final container = await _criarContainer(repositorio: repo);
        final controller = container.read(ajusteDiretoControllerProvider.notifier);
        controller.carregarPreCarregado(detalhe);

        controller.selecionarSetor(_gevev.id);
        controller.selecionarLocalizacao(_localGevev.id);
        controller.definirObservacao('Correção de cadastro.');

        await controller.confirmarAjuste();

        expect(repo.ajustarPatrimonioAdminCallCount, 1);
        expect(repo.ultimoAjustePatrimonioAdmin, {
          'patrimonioId': 'p1',
          'setorDestinoId': _gevev.id,
          'localizacaoDestinoId': _localGevev.id,
          'observacao': 'Correção de cadastro.',
        });

        final estado = container.read(ajusteDiretoControllerProvider);
        expect(estado.sucessoRecente, isTrue);
        expect(estado.erroExecucao, isNull);
        expect(estado.executando, isFalse);
        expect(estado.patrimonio!.patrimonio.setorAtualId, _gevev.id);
        expect(estado.patrimonio!.patrimonio.localizacaoAtualId, _localGevev.id);
        expect(estado.patrimonio!.setorNome, _gevev.nome);
        expect(estado.patrimonio!.localizacaoNome, _localGevev.nome);
      },
    );

    test('troca só de localização (mesmo setor)', () async {
      final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final outraLocalGetec = Localizacao(
        id: 'loc-getec-2',
        setorId: _getec.id,
        nome: 'Datacenter GETEC',
        ativo: true,
        criadoEm: DateTime(2026, 1, 1),
      );
      final container = await _criarContainer(
        repositorio: repo,
        localizacaoRepositorio: FakeLocalizacaoRepository(
          localizacoes: [_localGetec, outraLocalGetec, _localGevev],
        ),
      );
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(detalhe);

      controller.selecionarLocalizacao(outraLocalGetec.id);
      await controller.confirmarAjuste();

      expect(repo.ultimoAjustePatrimonioAdmin, {
        'patrimonioId': 'p1',
        'setorDestinoId': _getec.id,
        'localizacaoDestinoId': outraLocalGetec.id,
        'observacao': null,
      });

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.patrimonio!.patrimonio.setorAtualId, _getec.id);
      expect(estado.patrimonio!.patrimonio.localizacaoAtualId, outraLocalGetec.id);
    });

    test('localização NULL (opção "Não informada") limpa a localização atual', () async {
      final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(detalhe);

      controller.selecionarLocalizacao(null);
      await controller.confirmarAjuste();

      expect(repo.ultimoAjustePatrimonioAdmin?['localizacaoDestinoId'], isNull);
      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.patrimonio!.patrimonio.localizacaoAtualId, isNull);
      expect(estado.patrimonio!.localizacaoNome, isNull);
    });

    test(
      'defesa em profundidade: localização selecionada que não pertence mais '
      'ao setor escolhido nunca é enviada à RPC',
      () async {
        final detalhe = _patrimonio();
        final repo = FakePatrimonioRepository(itens: [detalhe]);
        final container = await _criarContainer(repositorio: repo);
        final controller = container.read(ajusteDiretoControllerProvider.notifier);
        controller.carregarPreCarregado(detalhe);

        // Nunca alcançável pela UI normal (o dropdown só lista localizações
        // do setor escolhido) — simula diretamente via controller, como uma
        // segunda camada de defesa deveria cobrir.
        controller.selecionarLocalizacao(_localGevev.id);

        await controller.confirmarAjuste();

        expect(repo.ajustarPatrimonioAdminCallCount, 0);
        final estado = container.read(ajusteDiretoControllerProvider);
        expect(estado.erroExecucao, isNotNull);
      },
    );

    test('proteção contra duplo clique: a segunda chamada concorrente não dispara uma segunda RPC', () async {
      final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(detalhe);
      // Troca setor E mantém uma localização selecionada (do setor novo)
      // — garante que a trava vale mesmo quando `confirmarAjuste` ainda
      // tem uma validação assíncrona pendente antes de chamar a RPC.
      controller.selecionarSetor(_gevev.id);
      controller.selecionarLocalizacao(_localGevev.id);

      final primeira = controller.confirmarAjuste();
      final segunda = controller.confirmarAjuste();
      await Future.wait([primeira, segunda]);

      expect(repo.ajustarPatrimonioAdminCallCount, 1);
    });

    test('mensagem de erro clara quando o repositório falha, nunca silenciosa', () async {
      final detalhe = _patrimonio();
      final repo = FakePatrimonioRepository(
        itens: [detalhe],
        erroAjustarPatrimonioAdmin: const AppException('Você não possui permissão para realizar esta operação.'),
      );
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_gevev.id);

      await controller.confirmarAjuste();

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.erroExecucao, 'Você não possui permissão para realizar esta operação.');
      expect(estado.executando, isFalse);
      expect(estado.sucessoRecente, isFalse);
    });

    test('erro genérico (não AppException) nunca é exposto cru ao usuário', () async {
      final detalhe = _patrimonio();
      final repo = FakePatrimonioRepository(
        itens: [detalhe],
        erroAjustarPatrimonioAdmin: Exception('erro técnico qualquer'),
      );
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_gevev.id);

      await controller.confirmarAjuste();

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.erroExecucao, 'Não foi possível ajustar o patrimônio. Tente novamente.');
    });
  });

  group('buscarPorTombamento (reaproveita resolverCodigoEscaneado)', () {
    test('tombamento atual único: carrega direto para o formulário', () async {
      final detalhe = _patrimonio();
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      await controller.buscarPorTombamento('12345');

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.fase, AjusteDiretoFase.carregado);
      expect(estado.patrimonio!.patrimonio.id, 'p1');
    });

    test('não encontrado: mensagem de erro, nunca quebra', () async {
      final repo = FakePatrimonioRepository();
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      await controller.buscarPorTombamento('99999');

      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.fase, AjusteDiretoFase.buscando);
      expect(estado.erroBusca, isNotNull);
    });

    test('ambíguo: lista candidatos, nunca escolhe um sozinho', () async {
      final repo = FakePatrimonioRepository(
        itens: [
          _patrimonio(id: 'p1'),
          _patrimonio(id: 'p2'),
        ],
      );
      final container = await _criarContainer(repositorio: repo);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);

      await controller.buscarPorTombamento('12345');

      var estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.fase, AjusteDiretoFase.buscando);
      expect(estado.candidatosAmbiguos, hasLength(2));

      controller.selecionarCandidato(estado.candidatosAmbiguos.first);
      estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.fase, AjusteDiretoFase.carregado);
    });
  });

  group('confirmarAjuste — dupla trava de permissão (perfil ADMIN E patrimonio.ajuste_direto)', () {
    test('ADMIN com a permissão: executa normalmente (regressão zero)', () async {
      final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(repositorio: repo, perfil: ProfilePerfil.admin);
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_gevev.id);

      await controller.confirmarAjuste();

      expect(repo.ajustarPatrimonioAdminCallCount, 1);
      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.sucessoRecente, isTrue);
      expect(estado.erroExecucao, isNull);
    });

    test('ADMIN SEM a permissão patrimonio.ajuste_direto: confirmarAjuste não executa nada', () async {
      final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
      final repo = FakePatrimonioRepository(itens: [detalhe]);
      final container = await _criarContainer(
        repositorio: repo,
        perfil: ProfilePerfil.admin,
        permissoesExtras: {'patrimonio.view'}, // sem patrimonio.ajuste_direto
      );
      final controller = container.read(ajusteDiretoControllerProvider.notifier);
      controller.carregarPreCarregado(detalhe);
      controller.selecionarSetor(_gevev.id);

      await controller.confirmarAjuste();

      expect(repo.ajustarPatrimonioAdminCallCount, 0);
      final estado = container.read(ajusteDiretoControllerProvider);
      expect(estado.sucessoRecente, isFalse);
    });

    test(
      'GESTOR com patrimonio.ajuste_direto concedida via override individual: AINDA bloqueado '
      '(prova que a dupla trava fecha o vetor de escalação — ADMIN é sempre exigido além da permissão)',
      () async {
        final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
        final repo = FakePatrimonioRepository(itens: [detalhe]);
        final container = await _criarContainer(
          repositorio: repo,
          perfil: ProfilePerfil.gestor,
          // Simula exatamente o efeito de um `definir_permissao_usuario`
          // real concedendo a permissão a um GESTOR — nunca suficiente
          // sozinha para este fluxo ADMIN-only.
          permissoesExtras: {'patrimonio.ajuste_direto'},
        );
        final controller = container.read(ajusteDiretoControllerProvider.notifier);
        controller.carregarPreCarregado(detalhe);
        controller.selecionarSetor(_gevev.id);

        await controller.confirmarAjuste();

        expect(repo.ajustarPatrimonioAdminCallCount, 0);
        final estado = container.read(ajusteDiretoControllerProvider);
        expect(estado.sucessoRecente, isFalse);
      },
    );

    test(
      'CONSULTA com patrimonio.ajuste_direto concedida via override individual: AINDA bloqueado',
      () async {
        final detalhe = _patrimonio(localizacaoAtualId: _localGetec.id, localizacaoNome: _localGetec.nome);
        final repo = FakePatrimonioRepository(itens: [detalhe]);
        final container = await _criarContainer(
          repositorio: repo,
          perfil: ProfilePerfil.consulta,
          permissoesExtras: {'patrimonio.ajuste_direto'},
        );
        final controller = container.read(ajusteDiretoControllerProvider.notifier);
        controller.carregarPreCarregado(detalhe);
        controller.selecionarSetor(_gevev.id);

        await controller.confirmarAjuste();

        expect(repo.ajustarPatrimonioAdminCallCount, 0);
        final estado = container.read(ajusteDiretoControllerProvider);
        expect(estado.sucessoRecente, isFalse);
      },
    );
  });
}
