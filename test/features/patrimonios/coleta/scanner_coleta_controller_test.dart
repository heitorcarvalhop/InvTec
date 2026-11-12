import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart';
import 'package:invtec/features/patrimonios/domain/scanner_leitura_orquestrador.dart';
import 'package:invtec/features/patrimonios/presentation/coleta/scanner_coleta_controller.dart';

import '../../auth/fake_auth_repository.dart';

PatrimonioDetalhe _p(String id, String? numero, {String setor = 'setor-1'}) {
  return PatrimonioDetalhe(
    patrimonio: Patrimonio(
      id: id,
      numeroPatrimonio: numero,
      tipoId: 'tipo-1',
      status: PatrimonioStatus.disponivel,
      setorAtualId: setor,
      dataCadastro: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
    ),
    tipoNome: 'Notebook',
    setorNome: 'GETEC',
  );
}

ProviderContainer _container({DateTime Function()? relogio}) {
  final auth = FakeAuthRepository(
    initialUserId: 'u1',
    profileResolver: (id) => Profile(
      id: id,
      nome: 'Teste',
      email: 't@t.com',
      perfil: ProfilePerfil.consulta,
      ativo: true,
      criadoEm: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
      accessStatus: ProfileAccessStatus.active,
      rejectionCount: 0,
    ),
  );
  final container = ProviderContainer(
    overrides: [
      authRepositoryProvider.overrideWithValue(auth),
      if (relogio != null)
        scannerColetaRelogioProvider.overrideWithValue(relogio),
    ],
  );
  container.listen(scannerColetaControllerProvider, (_, _) {});
  addTearDown(() {
    container.dispose();
    auth.dispose();
  });
  return container;
}

void main() {
  const origem = ScannerOrigemConsulta.codigoBarras;

  test('novos itens entram selecionados, mais recente primeiro', () {
    final c = _container();
    final coleta = c.read(scannerColetaControllerProvider.notifier);
    coleta.adicionar(_p('a', '1'), origem);
    coleta.adicionar(_p('b', '2'), origem);

    final s = c.read(scannerColetaControllerProvider);
    expect(s.itens.map((i) => i.id), ['b', 'a']);
    expect(s.totalEscaneados, 2);
    expect(s.totalSelecionados, 2);
    expect(s.ultimoAdicionadoId, 'b');
  });

  test('sem duplicata: mesmo id, e tombamento com/sem zeros à esquerda', () {
    final c = _container();
    final coleta = c.read(scannerColetaControllerProvider.notifier);
    expect(
      coleta.adicionar(_p('a', '3637097'), origem, codigoLido: '03637097'),
      ResultadoAdicaoColeta.adicionado,
    );
    expect(
      coleta.adicionar(_p('a', '3637097'), origem),
      ResultadoAdicaoColeta.jaNaLista,
    );
    // Outro registro com o mesmo tombamento normalizado também é barrado.
    expect(
      coleta.adicionar(_p('zzz', '03637097'), origem),
      ResultadoAdicaoColeta.jaNaLista,
    );
    expect(c.read(scannerColetaControllerProvider).totalEscaneados, 1);
    expect(coleta.deveIgnorarLeitura('3637097'), isTrue);
    expect(coleta.deveIgnorarLeitura('0003637097'), isTrue);
    expect(coleta.deveIgnorarLeitura('999'), isFalse);
  });

  test('seleção de 1, 2, 3 e N itens + selecionar/desmarcar todos', () {
    final c = _container();
    final coleta = c.read(scannerColetaControllerProvider.notifier);
    for (var i = 0; i < 5; i++) {
      coleta.adicionar(_p('id$i', '${i + 1}'), origem);
    }
    ScannerColetaState s() => c.read(scannerColetaControllerProvider);

    coleta.desmarcarTodos();
    expect(s().totalSelecionados, 0);

    coleta.alternarSelecao('id0');
    expect(s().totalSelecionados, 1);
    coleta.alternarSelecao('id1');
    expect(s().totalSelecionados, 2);
    coleta.alternarSelecao('id2');
    expect(s().totalSelecionados, 3);
    expect(s().selecionados.map((i) => i.id).toSet(), {'id0', 'id1', 'id2'});

    coleta.alternarSelecao('id1');
    expect(s().totalSelecionados, 2);

    coleta.selecionarTodos();
    expect(s().totalSelecionados, 5);
    expect(s().todosSelecionados, isTrue);
    coleta.desmarcarTodos();
    expect(s().totalSelecionados, 0);
    expect(s().totalEscaneados, 5);
  });

  test(
    'remover item libera o tombamento para nova leitura; limpar esvazia',
    () {
      final c = _container();
      final coleta = c.read(scannerColetaControllerProvider.notifier);
      coleta.adicionar(_p('a', '10'), origem);
      coleta.adicionar(_p('b', '20'), origem);

      coleta.remover('a');
      expect(c.read(scannerColetaControllerProvider).itens.map((i) => i.id), [
        'b',
      ]);
      expect(coleta.deveIgnorarLeitura('10'), isFalse);
      expect(coleta.deveIgnorarLeitura('20'), isTrue);
      expect(
        coleta.adicionar(_p('a', '10'), origem),
        ResultadoAdicaoColeta.adicionado,
      );

      coleta.limpar();
      expect(c.read(scannerColetaControllerProvider).itens, isEmpty);
      expect(coleta.deveIgnorarLeitura('20'), isFalse);
    },
  );

  test('cooldown de leituras sem resultado expira com o relógio', () {
    var agora = DateTime(2026, 1, 1, 12);
    final c = _container(relogio: () => agora);
    final coleta = c.read(scannerColetaControllerProvider.notifier);

    coleta.registrarSemResultado('777');
    expect(coleta.deveIgnorarLeitura('0777'), isTrue);
    agora = agora.add(ScannerColetaController.cooldownNaoEncontrado);
    expect(coleta.deveIgnorarLeitura('777'), isFalse);
  });

  test('rótulos da situação da leitura', () {
    expect(ScannerOrigemConsulta.codigoBarras.rotuloColeta, 'Lido por código');
    expect(ScannerOrigemConsulta.ocr.rotuloColeta, 'Lido por número');
    expect(
      ScannerOrigemConsulta.confirmacaoVisual.rotuloColeta,
      'Confirmado manualmente',
    );
    expect(
      ScannerOrigemConsulta.entradaManual.rotuloColeta,
      'Confirmado manualmente',
    );
  });

  test('atualizarDetalhe preserva seleção e posição', () {
    final c = _container();
    final coleta = c.read(scannerColetaControllerProvider.notifier);
    coleta.adicionar(_p('a', '1'), origem);
    coleta.alternarSelecao('a');
    coleta.atualizarDetalhe(_p('a', '1', setor: 'setor-9'));

    final item = c.read(scannerColetaControllerProvider).itens.single;
    expect(item.selecionado, isFalse);
    expect(item.detalhe.patrimonio.setorAtualId, 'setor-9');
  });

  test('lista grande: 500 itens, duplicatas barradas e operações em massa', () {
    final c = _container();
    final coleta = c.read(scannerColetaControllerProvider.notifier);
    final sw = Stopwatch()..start();
    for (var i = 0; i < 500; i++) {
      coleta.adicionar(_p('id$i', '${1000 + i}'), origem);
    }
    for (var i = 0; i < 500; i++) {
      expect(
        coleta.adicionar(_p('id$i', '0${1000 + i}'), origem),
        ResultadoAdicaoColeta.jaNaLista,
      );
    }
    coleta.desmarcarTodos();
    coleta.selecionarTodos();
    final s = c.read(scannerColetaControllerProvider);
    expect(s.totalEscaneados, 500);
    expect(s.totalSelecionados, 500);
    expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('modo individual é o padrão; troca de modo não mexe na lista', () {
    final c = _container();
    final coleta = c.read(scannerColetaControllerProvider.notifier);
    expect(c.read(scannerColetaControllerProvider).emMassa, isFalse);
    coleta.definirModo(ScannerModoColeta.emMassa);
    coleta.adicionar(_p('a', '1'), origem);
    coleta.definirModo(ScannerModoColeta.individual);
    expect(c.read(scannerColetaControllerProvider).totalEscaneados, 1);
  });
}
