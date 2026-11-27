// Regressões (Windows, 2026-11-19) com os providers REAIS da conferência (sem sobrescrevê-los):
//
// 1) conferenciaStoreProvider/conferenciaServicoProvider eram `autoDispose`, lidos pela tela só com
//    `ref.read(...future)` (sem ouvinte). O `await` da pasta de dados deixava o provider ser descartado e o
//    `ref.watch` seguinte lançava UnmountedRefException → "Não foi possível ler os dados locais."
// 2) evidenciaServicoProvider tinha o MESMO defeito; a tela da sessão o lê no `_iniciar` →
//    "Não foi possível abrir os dados locais desta sessão."
//
// Os testes de UI sobrescrevem esses providers e por isso nunca exercitaram essa cadeia. Aqui o armazenamento
// é em ARQUIVO real (pasta temporária); só a chave (armazenamento seguro do SO) é em memória.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/config/platform_info.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/auth/presentation/auth_controller.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_cifra.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_providers.dart';
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';

import '../../auth/fake_auth_repository.dart';
import '../fake_inventario_repository.dart';

const _uid = 'user-a';
const _sid = '67068092-5430-4a07-a1c1-017e47956c7e';

FakeAuthRepository _auth(String uid) => FakeAuthRepository(
  initialUserId: uid,
  profileResolver: (_) => Profile(
    id: uid, nome: 'Teste', perfil: ProfilePerfil.admin, ativo: true,
    criadoEm: DateTime.utc(2026), atualizadoEm: DateTime.utc(2026),
    accessStatus: ProfileAccessStatus.active, rejectionCount: 0,
  ),
);

ProviderContainer _container(Directory tmp, FakeAuthRepository auth, ProvedorChaveMemoria chave, {int atrasoMs = 150, bool? android}) {
  return ProviderContainer(overrides: [
    authRepositoryProvider.overrideWithValue(auth),
    inventarioRepositoryProvider.overrideWithValue(FakeInventarioRepository()),
    conferenciaRaizProvider.overrideWith((ref) async {
      await Future<void>.delayed(Duration(milliseconds: atrasoMs)); // como getApplicationSupportDirectory
      return tmp;
    }),
    conferenciaChaveProvider.overrideWithValue(chave),
    if (android != null) isAndroidProvider.overrideWithValue(android),
  ]);
}

SessaoLocal _sessao(String uid, String id) => SessaoLocal(
  id: id, inventarioId: 'inv-1', inventarioNome: 'TESTE', userId: uid, userNome: 'Teste',
  setorObservadoId: 'setor-1', localizacaoId: 'loc-1', localizacaoNome: 'SEMAD', modoPesquisa: 'SOMENTE_GERENCIA',
  modoEnvio: 'RESERVADO', iniciadaEm: DateTime.utc(2026, 11, 19, 12), estado: EstadoSessaoLocal.ativa,
  politicaConservacao: 'OPCIONAL', politicaFotos: 'OPCIONAIS', versaoEscopoConhecida: 1, statusCampanhaConhecido: 'EM_ANDAMENTO',
);

/// Reproduz o `_iniciar` da tela da sessão: só `read`, sem ouvintes; `timeout` evita travar se regredir.
Future<(ConferenciaServico?, EvidenciaServico?, ConferenciaStore?)> _comoATela(ProviderContainer c) async {
  final svc = await c.read(conferenciaServicoProvider.future).timeout(const Duration(seconds: 10));
  final ev = await c.read(evidenciaServicoProvider.future).timeout(const Duration(seconds: 10));
  final st = await c.read(conferenciaStoreProvider.future).timeout(const Duration(seconds: 10));
  return (svc, ev, st);
}

Future<Directory> _tmp() async {
  final d = await Directory.systemTemp.createTemp('invtec_prov_');
  addTearDown(() => d.delete(recursive: true));
  return d;
}

void main() {
  test('serviço real lido só com read, com a pasta de dados lenta, não lança e é uma única instância', () async {
    final tmp = await _tmp();
    final auth = _auth(_uid);
    addTearDown(auth.dispose);
    final c = _container(tmp, auth, ProvedorChaveMemoria(), atrasoMs: 300);
    addTearDown(c.dispose);
    await c.read(authControllerProvider.future);

    final a = await c.read(conferenciaServicoProvider.future);
    expect(a, isNotNull);
    expect(await a!.sessoes(), isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final b = await c.read(conferenciaServicoProvider.future);
    expect(identical(a, b), isTrue, reason: 'uma única instância sobre os mesmos arquivos');
  });

  group('tela da sessão (providers reais)', () {
    test('primeira abertura, sem diário anterior: serviço, fotos e store lidos só com read', () async {
      final tmp = await _tmp();
      final auth = _auth(_uid);
      addTearDown(auth.dispose);
      final c = _container(tmp, auth, ProvedorChaveMemoria());
      addTearDown(c.dispose);
      await c.read(authControllerProvider.future);

      final (svc, ev, st) = await _comoATela(c);
      expect(svc, isNotNull);
      expect(ev, isNotNull);
      expect(st, isNotNull);
      expect(await svc!.sessao(_sid), isNull, reason: 'sessão inexistente localmente: null, nunca exceção');
      expect(await svc.leituras(_sid), isEmpty);
    });

    test('criar sessão e navegar imediatamente: a tela enxerga a sessão e usa a MESMA instância', () async {
      final tmp = await _tmp();
      final auth = _auth(_uid);
      addTearDown(auth.dispose);
      final c = _container(tmp, auth, ProvedorChaveMemoria());
      addTearDown(c.dispose);
      await c.read(authControllerProvider.future);

      final inicio = await c.read(conferenciaServicoProvider.future); // tela de início
      await (await c.read(conferenciaStoreProvider.future))!.salvarSessao(_sessao(_uid, _sid)); // abrirSessao persiste
      final (svc, ev, st) = await _comoATela(c); // navegação imediata
      expect(identical(svc, inicio), isTrue, reason: 'uma única instância por usuário');
      expect(ev, isNotNull);
      expect(st, isNotNull);
      final s = await svc!.sessao(_sid);
      expect(s, isNotNull);
      expect(s!.modoEnvio, 'RESERVADO');
    });

    test('reinicialização do app: sessão persistida (cifrada) é recuperada com a mesma chave', () async {
      final tmp = await _tmp();
      final chave = ProvedorChaveMemoria(); // o armazenamento seguro sobrevive à reinicialização
      final auth = _auth(_uid);
      addTearDown(auth.dispose);

      final c1 = _container(tmp, auth, chave);
      await c1.read(authControllerProvider.future);
      await (await c1.read(conferenciaStoreProvider.future))!.salvarSessao(_sessao(_uid, _sid));
      c1.dispose(); // app fechado

      final c2 = _container(tmp, auth, chave); // app reaberto
      addTearDown(c2.dispose);
      await c2.read(authControllerProvider.future);
      final (svc, ev, _) = await _comoATela(c2);
      expect(ev, isNotNull);
      final s = await svc!.sessao(_sid);
      expect(s, isNotNull, reason: 'sessão recuperada após reinicialização');
      expect(s!.id, _sid);
      final arquivo = File('${tmp.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}$_uid${Platform.pathSeparator}$_sid.jsonl');
      expect(arquivo.readAsLinesSync().every((l) => l.startsWith('E1.')), isTrue, reason: 'diário cifrado, sem texto puro');
    });

    test('ciclo de vida: ouvintes entrando e saindo não derrubam os serviços; outro usuário não enxerga os dados', () async {
      final tmp = await _tmp();
      final chave = ProvedorChaveMemoria();
      final auth = _auth(_uid);
      addTearDown(auth.dispose);
      final c = _container(tmp, auth, chave);
      addTearDown(c.dispose);
      await c.read(authControllerProvider.future);

      final sub = c.listen(conferenciaServicoProvider, (_, _) {});
      final svc1 = await c.read(conferenciaServicoProvider.future);
      sub.close();
      await Future<void>.delayed(const Duration(milliseconds: 100)); // sem ouvintes: continua vivo
      final svc2 = await c.read(conferenciaServicoProvider.future);
      expect(identical(svc1, svc2), isTrue);
      await (await c.read(conferenciaStoreProvider.future))!.salvarSessao(_sessao(_uid, _sid));

      final auth2 = _auth('user-b'); // outro usuário, mesma pasta de dados
      addTearDown(auth2.dispose);
      final c2 = _container(tmp, auth2, chave);
      addTearDown(c2.dispose);
      await c2.read(authControllerProvider.future);
      final (svcB, _, _) = await _comoATela(c2);
      expect(await svcB!.sessao(_sid), isNull);
      expect(await svcB.sessoes(), isEmpty);
    });

    test('remoção individual persiste no diário cifrado após reiniciar; as outras leituras sobrevivem', () async {
      final tmp = await _tmp();
      final chave = ProvedorChaveMemoria();
      final auth = _auth(_uid);
      addTearDown(auth.dispose);

      final c1 = _container(tmp, auth, chave);
      await c1.read(authControllerProvider.future);
      final svc1 = (await c1.read(conferenciaServicoProvider.future))!;
      await (await c1.read(conferenciaStoreProvider.future))!.salvarSessao(_sessao(_uid, _sid));
      final a = await svc1.registrarLeitura(sessaoId: _sid, tombamento: '0001');
      final b = await svc1.registrarLeitura(sessaoId: _sid, tombamento: '0002');
      final d = await svc1.registrarLeitura(sessaoId: _sid, tombamento: '0003');
      await svc1.removerLeitura(_sid, b.id); // remove só a do meio
      expect((await svc1.leituras(_sid)).map((l) => l.tombamento), ['0001', '0003']);
      c1.dispose(); // app fechado

      final c2 = _container(tmp, auth, chave); // app reaberto
      addTearDown(c2.dispose);
      await c2.read(authControllerProvider.future);
      final svc2 = (await c2.read(conferenciaServicoProvider.future))!;
      final depois = await svc2.leituras(_sid);
      expect(depois.map((l) => l.id), [a.id, d.id], reason: 'a remoção persistiu; as demais ficaram');
      expect(depois.every((l) => l.estado == EstadoLeitura.reservada), isTrue);
      final arquivo = File('${tmp.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}$_uid${Platform.pathSeparator}$_sid.jsonl');
      expect(arquivo.readAsLinesSync().every((l) => l.startsWith('E1.')), isTrue, reason: 'continua cifrado, sem texto puro');
    });

    test('Windows sem câmera: carregar os dados locais da sessão não depende de câmera', () async {
      final tmp = await _tmp();
      final auth = _auth(_uid);
      addTearDown(auth.dispose);
      final c = _container(tmp, auth, ProvedorChaveMemoria(), android: false);
      addTearDown(c.dispose);
      await c.read(authControllerProvider.future);
      expect(c.read(isAndroidProvider), isFalse);
      final (svc, ev, _) = await _comoATela(c);
      expect(svc, isNotNull);
      expect(ev, isNotNull);
    });
  });
}
