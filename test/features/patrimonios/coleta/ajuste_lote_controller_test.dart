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
import 'package:invtec/features/patrimonios/ajuste_direto/domain/ajuste_lote_patrimonio.dart';
import 'package:invtec/features/patrimonios/data/patrimonio_repository_supabase.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart';
import 'package:invtec/features/patrimonios/domain/scanner_leitura_orquestrador.dart';
import 'package:invtec/features/patrimonios/presentation/coleta/ajuste_lote_controller.dart';
import 'package:invtec/features/patrimonios/presentation/coleta/scanner_coleta_controller.dart';
import 'package:invtec/features/setores/data/setor_repository_supabase.dart';
import 'package:invtec/features/setores/domain/setor.dart';

import '../../auth/fake_auth_repository.dart';
import '../../auth/fake_permissions_repository.dart';
import '../../localizacoes/fake_localizacao_repository.dart';
import '../../setores/fake_setor_repository.dart';
import '../fake_patrimonio_repository.dart';

Setor _setor(String id, String sigla) => Setor(
  id: id,
  nome: 'Gerência $sigla',
  sigla: sigla,
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);

final _getec = _setor('setor-1', 'GETEC');
final _gevev = _setor('setor-2', 'GEVEV');
final _locGevev = Localizacao(
  id: 'loc-gevev',
  setorId: 'setor-2',
  nome: 'Sala 5',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);
final _locGetec = Localizacao(
  id: 'loc-getec',
  setorId: 'setor-1',
  nome: 'Home Office',
  ativo: true,
  criadoEm: DateTime(2026, 1, 1),
);

PatrimonioDetalhe _p(String id, {String setor = 'setor-1', String? loc}) {
  return PatrimonioDetalhe(
    patrimonio: Patrimonio(
      id: id,
      numeroPatrimonio: id.replaceAll('p', ''),
      tipoId: 'tipo-1',
      status: PatrimonioStatus.disponivel,
      setorAtualId: setor,
      localizacaoAtualId: loc,
      dataCadastro: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
    ),
    tipoNome: 'Notebook',
    setorNome: setor == 'setor-1' ? 'Gerência GETEC' : 'Gerência GEVEV',
    setorSigla: setor == 'setor-1' ? 'GETEC' : 'GEVEV',
    localizacaoNome: loc == null ? null : 'Local antigo',
  );
}

class _Ambiente {
  _Ambiente(this.container, this.repo);
  final ProviderContainer container;
  final FakePatrimonioRepository repo;

  ScannerColetaController get coleta =>
      container.read(scannerColetaControllerProvider.notifier);
  AjusteLoteController get lote =>
      container.read(ajusteLoteControllerProvider.notifier);
  AjusteLoteState get estado => container.read(ajusteLoteControllerProvider);
  List<ColetaItem> get selecionados =>
      container.read(scannerColetaControllerProvider).selecionados;
}

Future<_Ambiente> _ambiente(
  List<PatrimonioDetalhe> itens, {
  ProfilePerfil perfil = ProfilePerfil.admin,
  Set<String>? permissoes,
}) async {
  final auth = FakeAuthRepository(
    initialUserId: 'u1',
    profileResolver: (id) => Profile(
      id: id,
      nome: 'Teste',
      email: 't@t.com',
      perfil: perfil,
      ativo: true,
      criadoEm: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
      accessStatus: ProfileAccessStatus.active,
      rejectionCount: 0,
    ),
  );
  final repo = FakePatrimonioRepository(itens: itens);
  final container = ProviderContainer(
    overrides: [
      authRepositoryProvider.overrideWithValue(auth),
      permissionsRepositoryProvider.overrideWithValue(
        permissoes == null
            ? FakePermissionsRepository.paraPerfil(perfil)
            : FakePermissionsRepository(chaves: permissoes),
      ),
      patrimonioRepositoryProvider.overrideWithValue(repo),
      setorRepositoryProvider.overrideWithValue(
        FakeSetorRepository(setores: [_getec, _gevev]),
      ),
      localizacaoRepositoryProvider.overrideWithValue(
        FakeLocalizacaoRepository(localizacoes: [_locGevev, _locGetec]),
      ),
    ],
  );
  container.listen(scannerColetaControllerProvider, (_, _) {});
  container.listen(ajusteLoteControllerProvider, (_, _) {});
  addTearDown(() {
    container.dispose();
    auth.dispose();
  });
  await container.read(authControllerProvider.future);
  await container.read(currentPermissionsControllerProvider.future);
  final a = _Ambiente(container, repo);
  for (final i in itens) {
    a.coleta.adicionar(i, ScannerOrigemConsulta.codigoBarras);
  }
  return a;
}

void main() {
  group('ADMIN com a dupla trava', () {
    test('altera SÓ os selecionados e atualiza a lista sem apagá-la', () async {
      final a = await _ambiente([_p('p1'), _p('p2'), _p('p3')]);
      a.coleta.alternarSelecao('p3'); // p3 fica de fora

      a.lote
        ..definirAlterarSetor(true)
        ..selecionarSetor('setor-2');
      await a.lote.aplicar(a.selecionados);

      expect(a.repo.ajustarLoteCallCount, 1);
      expect(a.repo.lotesEnviados.single.toSet(), {'p1', 'p2'});
      expect(a.estado.resultado!.alterados, 2);
      expect(a.estado.erro, isNull);

      final itens = a.container.read(scannerColetaControllerProvider).itens;
      expect(itens, hasLength(3));
      ColetaItem item(String id) => itens.firstWhere((i) => i.id == id);
      expect(item('p1').detalhe.patrimonio.setorAtualId, 'setor-2');
      expect(item('p1').detalhe.setorNome, 'Gerência GEVEV');
      expect(item('p2').detalhe.patrimonio.setorAtualId, 'setor-2');
      expect(item('p3').detalhe.patrimonio.setorAtualId, 'setor-1');
      expect(item('p3').selecionado, isFalse);
    });

    test(
      'só gerência / só localização / ambas enviam as flags corretas',
      () async {
        var a = await _ambiente([_p('p1')]);
        a.lote
          ..definirAlterarSetor(true)
          ..selecionarSetor('setor-2');
        await a.lote.aplicar(a.selecionados);
        expect(a.repo.ultimoAjusteLote!['alterarSetor'], isTrue);
        expect(a.repo.ultimoAjusteLote!['alterarLocalizacao'], isFalse);

        a = await _ambiente([_p('p1')]);
        a.lote
          ..definirAlterarLocalizacao(true)
          ..selecionarLocalizacao('loc-getec');
        await a.lote.aplicar(a.selecionados);
        expect(a.repo.ultimoAjusteLote!['alterarSetor'], isFalse);
        expect(a.repo.ultimoAjusteLote!['setorDestinoId'], isNull);
        expect(a.repo.ultimoAjusteLote!['localizacaoDestinoId'], 'loc-getec');

        a = await _ambiente([_p('p1', loc: 'loc-getec')]);
        a.lote
          ..definirAlterarSetor(true)
          ..selecionarSetor('setor-2')
          ..definirAlterarLocalizacao(true)
          ..selecionarLocalizacao('loc-gevev');
        await a.lote.aplicar(a.selecionados);
        expect(a.repo.ultimoAjusteLote!['alterarSetor'], isTrue);
        expect(a.repo.ultimoAjusteLote!['alterarLocalizacao'], isTrue);
        final item = a.container
            .read(scannerColetaControllerProvider)
            .itens
            .single;
        expect(item.detalhe.localizacaoNome, 'Sala 5');
      },
    );

    test(
      '"Não informada" (NULL) é diferente de "não alterar localização"',
      () async {
        final a = await _ambiente([_p('p1', loc: 'loc-getec')]);
        a.lote.definirAlterarLocalizacao(true); // localizacaoId = null
        await a.lote.aplicar(a.selecionados);

        expect(a.repo.ultimoAjusteLote!['alterarLocalizacao'], isTrue);
        expect(a.repo.ultimoAjusteLote!['localizacaoDestinoId'], isNull);
        final item = a.container
            .read(scannerColetaControllerProvider)
            .itens
            .single;
        expect(item.detalhe.patrimonio.localizacaoAtualId, isNull);
        expect(item.detalhe.localizacaoNome, isNull);
      },
    );

    test(
      'localização de outra gerência é barrada no cliente (nada enviado)',
      () async {
        final a = await _ambiente([_p('p1')]);
        a.lote
          ..definirAlterarSetor(true)
          ..selecionarSetor('setor-2')
          ..definirAlterarLocalizacao(true)
          ..selecionarLocalizacao('loc-getec'); // pertence ao setor-1
        await a.lote.aplicar(a.selecionados);

        expect(a.repo.ajustarLoteCallCount, 0);
        expect(a.estado.erro, contains('não pertence'));
      },
    );

    test(
      'só localização com selecionados em gerências diferentes: recusa',
      () async {
        final a = await _ambiente([_p('p1'), _p('p2', setor: 'setor-2')]);
        a.lote
          ..definirAlterarLocalizacao(true)
          ..selecionarLocalizacao('loc-getec');
        await a.lote.aplicar(a.selecionados);

        expect(a.repo.ajustarLoteCallCount, 0);
        expect(a.estado.erro, contains('gerências diferentes'));
      },
    );

    test(
      'nada para alterar / sem setor escolhido / sem selecionados: recusa',
      () async {
        final a = await _ambiente([_p('p1')]);
        await a.lote.aplicar(a.selecionados);
        expect(a.estado.erro, contains('Escolha o que alterar'));

        a.lote.definirAlterarSetor(true);
        await a.lote.aplicar(a.selecionados);
        expect(a.estado.erro, contains('Selecione a nova gerência'));

        await a.lote.aplicar(const []);
        expect(a.estado.erro, contains('Nenhum patrimônio selecionado'));
        expect(a.repo.ajustarLoteCallCount, 0);
      },
    );

    test(
      'falha do servidor: explica, não altera a lista e permite tentar de novo',
      () async {
        final a = await _ambiente([_p('p1')]);
        a.repo.erroAjustarLote = const AppException(
          'Setor de destino inexistente ou inativo',
        );
        a.lote
          ..definirAlterarSetor(true)
          ..selecionarSetor('setor-2');
        await a.lote.aplicar(a.selecionados);

        expect(a.estado.erro, 'Setor de destino inexistente ou inativo');
        expect(a.estado.executando, isFalse);
        expect(a.estado.concluido, isFalse);
        expect(
          a.container
              .read(scannerColetaControllerProvider)
              .itens
              .single
              .detalhe
              .patrimonio
              .setorAtualId,
          'setor-1',
        );

        a.repo.erroAjustarLote = null;
        await a.lote.aplicar(a.selecionados);
        expect(a.estado.concluido, isTrue);
        expect(a.estado.erro, isNull);
      },
    );

    test(
      'item já igual ao destino é contado como ignorado e não muda',
      () async {
        final a = await _ambiente([_p('p1'), _p('p2', setor: 'setor-2')]);
        a.lote
          ..definirAlterarSetor(true)
          ..selecionarSetor('setor-2');
        await a.lote.aplicar(a.selecionados);

        expect(a.estado.resultado!.total, 2);
        expect(a.estado.resultado!.alterados, 1);
        expect(a.estado.resultado!.ignoradosJaIguais, 1);
        expect(a.estado.resultado!.ids, ['p1']);
      },
    );
  });

  group('dupla trava: quem não é ADMIN ativo com a permissão não executa', () {
    final casos = <(String, ProfilePerfil, Set<String>?)>[
      ('GESTOR', ProfilePerfil.gestor, null),
      ('OPERADOR', ProfilePerfil.operador, null),
      ('CONSULTA', ProfilePerfil.consulta, null),
      (
        'GESTOR com override de patrimonio.ajuste_direto',
        ProfilePerfil.gestor,
        {'patrimonio.view', 'patrimonio.ajuste_direto'},
      ),
      (
        'CONSULTA com override de patrimonio.ajuste_direto',
        ProfilePerfil.consulta,
        {'patrimonio.view', 'patrimonio.ajuste_direto'},
      ),
      (
        'ADMIN sem a permissão granular',
        ProfilePerfil.admin,
        {'patrimonio.view'},
      ),
    ];
    for (final (nome, perfil, permissoes) in casos) {
      test('$nome: o repositório nunca é chamado', () async {
        final a = await _ambiente(
          [_p('p1')],
          perfil: perfil,
          permissoes: permissoes,
        );
        a.lote
          ..definirAlterarSetor(true)
          ..selecionarSetor('setor-2');
        await a.lote.aplicar(a.selecionados);

        expect(a.repo.ajustarLoteCallCount, 0);
        expect(a.estado.erro, contains('permissão'));
        expect(a.estado.concluido, isFalse);
        expect(
          a.container
              .read(scannerColetaControllerProvider)
              .itens
              .single
              .detalhe
              .patrimonio
              .setorAtualId,
          'setor-1',
        );
      });
    }
  });

  group('contrato Dart da RPC', () {
    test('ItemAjusteLote serializa id e versão esperada em UTC', () {
      final json = ItemAjusteLote(
        patrimonioId: 'x',
        atualizadoEmEsperado: DateTime.utc(2026, 1, 2, 3, 4, 5, 6, 7),
      ).toJson();
      expect(json['id'], 'x');
      expect(json['atualizado_em'], '2026-01-02T03:04:05.006007Z');
      expect(const ItemAjusteLote(patrimonioId: 'y').toJson(), {'id': 'y'});
    });

    test('ResultadoAjusteLote.fromJson lê o retorno da RPC', () {
      final r = ResultadoAjusteLote.fromJson({
        'total': 3,
        'alterados': 2,
        'ignorados_ja_iguais': 1,
        'ids': ['a', 'b'],
        'itens': [
          {
            'id': 'a',
            'atualizado_em': '2026-02-01T10:00:00.123456+00:00',
            'setor_atual_id': 's',
            'localizacao_atual_id': null,
          },
        ],
      });
      expect(r.total, 3);
      expect(r.alterados, 2);
      expect(r.ignoradosJaIguais, 1);
      expect(r.ids, ['a', 'b']);
      expect(r.itens.single.localizacaoAtualId, isNull);
      expect(
        r.itens.single.atualizadoEm!.microsecondsSinceEpoch % 1000000,
        123456,
      );
    });
  });
}
