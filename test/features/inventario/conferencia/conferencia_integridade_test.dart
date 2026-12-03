import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/captura_tombamento.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/domain/conferencia_remoto.dart';

import '../fake_inventario_repository.dart';

/// Integridade das leituras patrimoniais: validação e deduplicação NO SERVIÇO (não só na tela) e
/// portão de envio para a fila deixada pela versão anterior do aplicativo.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory raiz;
  late FakeInventarioRepository repo;
  late ConferenciaStoreArquivo store;
  var agora = DateTime.utc(2026, 11, 30, 10);
  var seq = 0;

  setUp(() {
    raiz = Directory.systemTemp.createTempSync('invtec_int_');
    repo = FakeInventarioRepository(campanhas: [campanhaExemplo()]);
    store = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    agora = DateTime.utc(2026, 11, 30, 10);
    seq = 0;
  });
  tearDown(() {
    repo.dispose();
    if (raiz.existsSync()) raiz.deleteSync(recursive: true);
  });

  ConferenciaServico novo() => ConferenciaServico(
    repositorio: repo,
    store: store,
    userId: 'user-a',
    userNome: 'Usuário A',
    agora: () => agora,
    novoId: () => '00000000-0000-4000-8000-${(++seq).toString().padLeft(12, '0')}',
  );

  Future<SessaoLocal> abrir(ConferenciaServico s, {String envio = 'AUTOMATICO'}) => s.abrirSessao(
    inventario: campanhaExemplo(), modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: envio,
    localizacaoId: 'loc-1', localizacaoNome: 'SALA 1',
  );

  /// Leitura exatamente como a versão ANTERIOR do app a gravava: sem validação, sem os campos novos.
  LeituraLocal legado(SessaoLocal s, String id, String tombamento, int minuto,
      {String metodo = 'CODIGO_BARRAS', EstadoLeitura estado = EstadoLeitura.aguardandoEnvio}) =>
      LeituraLocal(
        id: id, sessaoId: s.id, inventarioId: s.inventarioId, userId: 'user-a', tombamento: tombamento, metodo: metodo,
        lidoEm: DateTime.utc(2026, 11, 30, 9, minuto), estado: estado,
      );

  group('Registro automático (câmera) no SERVIÇO', () {
    test('GF451809 (letras) é recusado e NADA é gravado', () async {
      final svc = novo();
      final s = await abrir(svc);
      await expectLater(
        svc.registrarLeitura(sessaoId: s.id, tombamento: 'GF451809', automatica: true),
        throwsA(isA<TombamentoInvalidoException>().having((e) => e.motivo, 'motivo', MotivoTombamentoInvalido.contemLetras)),
      );
      expect(await svc.leituras(s.id), isEmpty);
      expect(repo.lotesEnviados, isEmpty);
    });

    test('mesmo patrimônio (3607097) duas vezes: a segunda NÃO cria leitura; 03607097 é OUTRO identificador (como no servidor)', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final a = await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true);
      await expectLater(
        svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true),
        throwsA(isA<LeituraDuplicadaException>().having((e) => e.existente.id, 'existente', a.id)),
      );
      await expectLater(svc.registrarLeitura(sessaoId: s.id, tombamento: ' 3607097 ', automatica: true), throwsA(isA<LeituraDuplicadaException>()));
      final zeros = await svc.registrarLeitura(sessaoId: s.id, tombamento: '03607097', automatica: true);
      expect(zeros.tombamento, '03607097', reason: 'zeros preservados; o cadastro/servidor decidem (não são removidos para deduplicar)');
      expect(await svc.leituras(s.id), hasLength(2));
    });

    test('CALLBACKS SIMULTÂNEOS do mesmo código: exatamente uma leitura gravada (gravação atômica)', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final resultados = await Future.wait([
        for (var i = 0; i < 8; i++)
          svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true).then<Object>((l) => l, onError: (Object e) => e),
      ]);
      expect(resultados.whereType<LeituraLocal>(), hasLength(1));
      expect(resultados.whereType<LeituraDuplicadaException>(), hasLength(7));
      expect(await svc.leituras(s.id), hasLength(1));
    });

    test('simultâneos com códigos DIFERENTES: todos gravados, sem perda', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      await Future.wait([for (final c in ['3607097', '451809', '1234567', '7654321']) svc.registrarLeitura(sessaoId: s.id, tombamento: c, automatica: true)]);
      expect((await svc.leituras(s.id)).map((l) => l.tombamento).toSet(), {'3607097', '451809', '1234567', '7654321'});
    });

    test('duplicata contra leitura já NA FILA OFFLINE (envio falhou, aguardando): também é recusada', () async {
      final svc = novo();
      final s = await abrir(svc);
      repo.erroEnvio = const SemConexaoException('sem rede');
      await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true);
      await svc.sincronizar(s.id, forcar: true);
      expect((await svc.leituras(s.id)).single.estado, EstadoLeitura.aguardandoEnvio);
      await expectLater(svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true), throwsA(isA<LeituraDuplicadaException>()));
      expect(await svc.leituras(s.id), hasLength(1));
    });

    test('reconferência EXPLÍCITA cria nova leitura, marcada como tal (histórico), e não é retida no envio', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true);
      final b = await svc.registrarLeitura(
        sessaoId: s.id, tombamento: '3607097', automatica: true, reconferencia: true, observacao: 'Reconferência deliberada pelo usuário.',
      );
      expect(b.reconferencia, isTrue);
      final r = await svc.sincronizar(s.id, apenasIds: {for (final l in await svc.leituras(s.id)) l.id});
      expect(r.retidas, 0);
      expect(r.enviadas, 2);
    });

    test('leitura DESCARTADA não bloqueia nova leitura do bem', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final a = await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true);
      await svc.removerLeitura(s.id, a.id);
      await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true);
      expect(await svc.leituras(s.id), hasLength(1));
    });

    test('digitação manual continua livre (alfanumérico antigo) e guarda a verificação do cadastro', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final l = await svc.registrarLeitura(sessaoId: s.id, tombamento: 'AB-12x', metodo: 'MANUAL', verificacao: 'NAO_LOCALIZADA');
      expect(l.tombamento, 'AB-12x');
      expect(l.verificacao, 'NAO_LOCALIZADA');
      final v = await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true, verificacao: 'PENDENTE_VERIFICACAO');
      expect((await store.leituras(s.id)).firstWhere((x) => x.id == v.id).verificacao, 'PENDENTE_VERIFICACAO');
    });

    test('leitura gravada persiste os campos novos e uma leitura ANTIGA (sem eles) continua legível', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', automatica: true, reconferencia: false, verificacao: 'VERIFICADA');
      await store.salvarLeitura(legado(s, 'legado-1', '451809', 1));
      final lidas = await novo().leituras(s.id);
      expect(lidas.firstWhere((l) => l.id == 'legado-1').verificacao, isNull);
      expect(lidas.firstWhere((l) => l.id == 'legado-1').retidaParaRevisao, isFalse);
      expect(lidas.firstWhere((l) => l.tombamento == '3607097').verificacao, 'VERIFICADA');
    });
  });

  group('Portão de envio: a fila deixada pela versão anterior (seis leituras do APK antigo)', () {
    /// Reproduz o cenário do vídeo: 3607097 duas vezes, GF451809 e três outras leituras válidas.
    Future<(ConferenciaServico, SessaoLocal)> cenarioSeis({String envio = 'AUTOMATICO'}) async {
      final svc = novo();
      final s = await abrir(svc, envio: envio);
      final ids = ['3607097', '3607097', 'GF451809', '451809', '1234567', '7654321'];
      for (var i = 0; i < ids.length; i++) {
        await store.salvarLeitura(legado(s, 'leg-$i', ids[i], i + 1, estado: envio == 'AUTOMATICO' ? EstadoLeitura.aguardandoEnvio : EstadoLeitura.reservada));
      }
      return (svc, s);
    }

    test('envio AUTOMÁTICO: só saem a 1ª 3607097 e as válidas; GF451809 e a repetida ficam retidas', () async {
      final (svc, s) = await cenarioSeis();
      final r = await svc.sincronizar(s.id); // sem seleção, como o temporizador do app
      expect(r.retidas, 2);
      expect(repo.lotesEnviados.expand((x) => x).map((l) => l.tombamento), ['3607097', '451809', '1234567', '7654321']);
      final ls = {for (final l in await svc.leituras(s.id)) l.id: l};
      expect(ls['leg-0']!.estado, EstadoLeitura.confirmada);
      expect(ls['leg-1']!.estado, EstadoLeitura.requerAtencao);
      expect(ls['leg-1']!.retidaMotivo, 'DUPLICADA_NA_SESSAO');
      expect(ls['leg-2']!.estado, EstadoLeitura.requerAtencao);
      expect(ls['leg-2']!.retidaMotivo, 'TOMBAMENTO_INVALIDO');
      expect(ls['leg-2']!.ultimoErro, contains('revisão'));
    });

    test('"Enviar todas" (apenasIds com tudo selecionado) aplica o MESMO portão do scanner', () async {
      final (svc, s) = await cenarioSeis(envio: 'RESERVADO');
      final todas = {for (final l in await svc.leituras(s.id)) l.id};
      final r = await svc.sincronizar(s.id, apenasIds: todas, forcar: true);
      expect(r.retidas, 2);
      expect(repo.lotesEnviados.expand((x) => x).map((l) => l.tombamento), ['3607097', '451809', '1234567', '7654321']);
    });

    test('as retidas NÃO saem em sincronizações seguintes (nem automáticas, nem forçadas) e nada é apagado', () async {
      final (svc, s) = await cenarioSeis();
      await svc.sincronizar(s.id);
      repo.lotesEnviados.clear();
      await svc.sincronizar(s.id, forcar: true);
      await svc.sincronizar(s.id, forcar: true, apenasIds: {'leg-1', 'leg-2'});
      expect(repo.lotesEnviados, isEmpty);
      expect(await svc.leituras(s.id), hasLength(6), reason: 'nada foi apagado automaticamente');
    });

    test('a retenção sobrevive a reiniciar o aplicativo (outra instância do serviço sobre o mesmo disco)', () async {
      final (svc, s) = await cenarioSeis();
      await svc.sincronizar(s.id);
      final depois = novo();
      await depois.recuperar();
      final ls = {for (final l in await depois.leituras(s.id)) l.id: l};
      expect(ls['leg-2']!.retidaParaRevisao, isTrue);
      expect(ls['leg-1']!.retidaParaRevisao, isTrue);
      repo.lotesEnviados.clear();
      await depois.sincronizar(s.id, forcar: true);
      expect(repo.lotesEnviados, isEmpty);
    });

    test('digitação manual antiga (MANUAL) e reconferência deliberada NÃO são retidas', () async {
      final svc = novo();
      final s = await abrir(svc);
      await store.salvarLeitura(legado(s, 'm-1', 'AB-12x', 1, metodo: 'MANUAL'));
      await store.salvarLeitura(legado(s, 'm-2', '451809', 2));
      await store.salvarLeitura(LeituraLocal(
        id: 'm-3', sessaoId: s.id, inventarioId: s.inventarioId, userId: 'user-a', tombamento: '451809', metodo: 'CODIGO_BARRAS',
        lidoEm: DateTime.utc(2026, 11, 30, 9, 3), estado: EstadoLeitura.aguardandoEnvio, reconferencia: true,
      ));
      final r = await svc.sincronizar(s.id);
      expect(r.retidas, 0);
      expect(r.enviadas, 3);
    });

    test('leitura retida duplicada pode ser enviada por DECISÃO humana (auditada); a inválida nunca', () async {
      final (svc, s) = await cenarioSeis();
      await svc.sincronizar(s.id);
      repo.lotesEnviados.clear();

      await expectLater(svc.confirmarEnvioRevisado(s.id, 'leg-2'), throwsA(isA<TombamentoInvalidoException>()));
      final c = await svc.confirmarEnvioRevisado(s.id, 'leg-1');
      expect(c.revisaoConfirmada, isTrue);
      expect(c.observacao, contains('Envio confirmado manualmente'));
      expect(c.estado, EstadoLeitura.aguardandoEnvio);

      final r = await svc.sincronizar(s.id, forcar: true);
      expect(r.enviadas, 1);
      expect(repo.lotesEnviados.expand((x) => x).map((l) => l.id), ['leg-1']);
      expect((await svc.leituras(s.id)).firstWhere((l) => l.id == 'leg-2').estado, EstadoLeitura.requerAtencao, reason: 'inválida continua retida');
    });

    test('editar a observação de uma retida NÃO a libera; remover é permitido', () async {
      final (svc, s) = await cenarioSeis();
      await svc.sincronizar(s.id);
      final e = await svc.editarLeitura('leg-1', sessaoId: s.id, observacao: 'conferi de novo');
      expect(e.estado, EstadoLeitura.requerAtencao);
      expect(e.retidaParaRevisao, isTrue);
      await svc.removerLeitura(s.id, 'leg-2');
      expect((await svc.leituras(s.id)).map((l) => l.id), isNot(contains('leg-2')));
    });

    test('confirmar uma leitura que não está retida é recusado', () async {
      final (svc, s) = await cenarioSeis();
      await expectLater(svc.confirmarEnvioRevisado(s.id, 'leg-3'), throwsA(isA<Object>()));
    });

    test('leitura JÁ TENTADA (pode estar no servidor) nunca é retida pelo portão: a idempotência continua valendo', () async {
      final svc = novo();
      final s = await abrir(svc);
      await store.salvarLeitura(legado(s, 'a', '3607097', 1));
      await store.salvarLeitura(LeituraLocal(
        id: 'b', sessaoId: s.id, inventarioId: s.inventarioId, userId: 'user-a', tombamento: '3607097', metodo: 'CODIGO_BARRAS',
        lidoEm: DateTime.utc(2026, 11, 30, 9, 2), estado: EstadoLeitura.aguardandoEnvio, tentativas: 1,
      ));
      final r = await svc.sincronizar(s.id, forcar: true);
      expect(r.retidas, 0);
      expect(repo.lotesEnviados.expand((x) => x).map((l) => l.id), containsAll(['a', 'b']));
    });
  });
}
