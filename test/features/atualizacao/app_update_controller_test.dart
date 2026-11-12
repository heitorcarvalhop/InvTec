import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/atualizacao/data/app_update_service.dart';
import 'package:invtec/features/atualizacao/domain/app_update_download_event.dart';
import 'package:invtec/features/atualizacao/domain/app_update_exceptions.dart';
import 'package:invtec/features/atualizacao/domain/app_update_manifest.dart';
import 'package:invtec/features/atualizacao/presentation/app_update_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppUpdateAbiEntry _entradaAbi({int versionCode = 11, String abi = 'arm64-v8a'}) =>
    AppUpdateAbiEntry(abi: abi, apkUrl: 'https://proj.supabase.co/.../InvTec-1.5.0-$abi.apk', versionCode: versionCode, sha256: 'a' * 64);

AppUpdateManifest _manifesto({int versionCode = 11, List<String>? abis}) => AppUpdateManifest(
  version: '1.5.0',
  abis: (abis ?? const ['arm64-v8a']).map((abi) => _entradaAbi(versionCode: versionCode, abi: abi)).toList(),
);

/// Fake de `AppUpdateService` — nunca toca `http.Client`/plugins de
/// plataforma reais (ver restrição da tarefa: nenhum teste chama uma URL
/// real do Supabase, nem `device_info_plus` real). `AppUpdateService` não é
/// uma interface abstrata, então este fake ESTENDE a classe real e
/// sobrescreve todo método que tocaria rede/IO/plataforma — a classe base
/// nunca é de fato exercitada.
class _FakeAppUpdateService extends AppUpdateService {
  _FakeAppUpdateService();

  int chamadasBuscarManifesto = 0;
  int chamadasBaixarApk = 0;
  int chamadasAbrirInstalador = 0;

  AppUpdateManifest? manifestoRetornado;
  Object? erroBuscarManifesto;

  /// ABIs "suportadas pelo dispositivo" simuladas — por padrão, bate com a
  /// ABI usada por [_entradaAbi]/[_manifesto] (`arm64-v8a`), para que os
  /// testes que não mexem com isso continuem funcionando sem mudança.
  List<String> abisSuportadas = const ['arm64-v8a'];

  /// Quando setado, `buscarManifesto`/`baixarApk` esperam este `Completer`
  /// antes de retornar/emitir — usado para simular uma chamada "em voo" e
  /// testar a proteção contra disparo duplicado de forma determinística.
  Completer<void>? travaBuscarManifesto;
  Completer<void>? travaBaixarApk;

  List<AppUpdateDownloadEvent>? eventosDownload;
  Object? erroDownload;

  @override
  Future<AppUpdateManifest> buscarManifesto() async {
    chamadasBuscarManifesto++;
    if (travaBuscarManifesto != null) await travaBuscarManifesto!.future;
    if (erroBuscarManifesto != null) throw erroBuscarManifesto!;
    return manifestoRetornado!;
  }

  @override
  Future<List<String>> obterAbisSuportadas() async => abisSuportadas;

  @override
  Stream<AppUpdateDownloadEvent> baixarApk(AppUpdateAbiEntry entrada, {required String versao, required AppUpdateCancelToken cancelToken}) async* {
    chamadasBaixarApk++;
    if (travaBaixarApk != null) await travaBaixarApk!.future;
    if (erroDownload != null) throw erroDownload!;
    for (final evento in eventosDownload ?? const []) {
      yield evento;
    }
  }

  @override
  Future<void> abrirInstalador(File arquivoApk) async {
    chamadasAbrirInstalador++;
  }
}

({ProviderContainer container, _FakeAppUpdateService service}) _montar({
  Future<int> Function()? obterBuildNumberInstalado,
}) {
  final service = _FakeAppUpdateService();
  final container = ProviderContainer(
    overrides: [
      appUpdateControllerProvider.overrideWith(
        () => AppUpdateController(
          service: service,
          obterBuildNumberInstalado: obterBuildNumberInstalado ?? () async => 10,
        ),
      ),
    ],
  );
  container.listen(appUpdateControllerProvider, (_, _) {});
  addTearDown(container.dispose);
  return (container: container, service: service);
}

void main() {
  // `AppUpdateController.verificar` agora também resolve/cria a
  // notificação local de atualização (`AppUpdateNotificationLocalStore`,
  // `shared_preferences`) — mock em memória, nunca o canal de plataforma
  // real (mesma convenção de `sidebar_collapse_test.dart`/
  // `theme_mode_controller_test.dart`), para nunca depender de um
  // `Binding`/plugin de verdade aqui.
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('verificar — checagem silenciosa (inicialização)', () {
    test('há atualização -> fase disponivel com o manifesto e a entrada de ABI escolhida', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto(versionCode: 11);

      await m.container.read(appUpdateControllerProvider.notifier).verificar(silencioso: true);

      final estado = m.container.read(appUpdateControllerProvider);
      expect(estado.fase, AppUpdateFase.disponivel);
      expect(estado.manifesto?.version, '1.5.0');
      expect(estado.entradaAbi?.versionCode, 11);
      expect(estado.entradaAbi?.abi, 'arm64-v8a');
    });

    test('sem atualização (mesmo versionCode) -> volta para ocioso, sem nenhum rastro visível', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto(versionCode: 10);

      await m.container.read(appUpdateControllerProvider.notifier).verificar(silencioso: true);

      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.ocioso);
    });

    test('erro de rede -> NUNCA fica em fase erro (nunca aparece na inicialização normal)', () async {
      final m = _montar();
      m.service.erroBuscarManifesto = const AppUpdateManifestFetchException('sem conexão');

      await m.container.read(appUpdateControllerProvider.notifier).verificar(silencioso: true);

      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.ocioso);
    });

    test('nenhuma ABI do manifesto bate com o dispositivo -> volta para ocioso, nunca para dispositivoIncompativel', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto(versionCode: 11, abis: const ['x86_64']);
      m.service.abisSuportadas = const ['arm64-v8a', 'armeabi-v7a'];

      await m.container.read(appUpdateControllerProvider.notifier).verificar(silencioso: true);

      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.ocioso);
    });
  });

  group('verificar — checagem manual (Configurações)', () {
    test('sem atualização -> fase semAtualizacaoDisponivel (dá feedback explícito)', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto(versionCode: 10);

      await m.container.read(appUpdateControllerProvider.notifier).verificar();

      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.semAtualizacaoDisponivel);
    });

    test('erro de rede -> fase erro com o erro original preservado', () async {
      final m = _montar();
      final erro = const AppUpdateManifestFetchException('sem conexão');
      m.service.erroBuscarManifesto = erro;

      await m.container.read(appUpdateControllerProvider.notifier).verificar();

      final estado = m.container.read(appUpdateControllerProvider);
      expect(estado.fase, AppUpdateFase.erro);
      expect(estado.erro, same(erro));
    });

    test('nunca downgrade: versionCode da entrada menor que o instalado nunca oferece atualização', () async {
      final m = _montar(obterBuildNumberInstalado: () async => 20);
      m.service.manifestoRetornado = _manifesto(versionCode: 15);

      await m.container.read(appUpdateControllerProvider.notifier).verificar();

      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.semAtualizacaoDisponivel);
    });

    test('nenhuma ABI do manifesto bate com o dispositivo -> fase dispositivoIncompativel, nunca baixa nada', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto(versionCode: 11, abis: const ['x86_64']);
      m.service.abisSuportadas = const ['arm64-v8a', 'armeabi-v7a'];

      await m.container.read(appUpdateControllerProvider.notifier).verificar();

      final estado = m.container.read(appUpdateControllerProvider);
      expect(estado.fase, AppUpdateFase.dispositivoIncompativel);
      expect(estado.entradaAbi, isNull);

      // Garantia extra: tentar baixar/instalar nesse estado é um no-op —
      // nunca baixa uma ABI incompatível.
      await m.container.read(appUpdateControllerProvider.notifier).baixarEInstalar();
      expect(m.service.chamadasBaixarApk, 0);
    });

    test('dispositivo tem a ABI primária ausente no manifesto mas uma secundária compatível -> escolhe essa', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto(versionCode: 11, abis: const ['armeabi-v7a', 'x86_64']);
      m.service.abisSuportadas = const ['arm64-v8a', 'armeabi-v7a', 'armeabi'];

      await m.container.read(appUpdateControllerProvider.notifier).verificar();

      final estado = m.container.read(appUpdateControllerProvider);
      expect(estado.fase, AppUpdateFase.disponivel);
      expect(estado.entradaAbi?.abi, 'armeabi-v7a');
    });
  });

  group('proteção contra disparo duplicado', () {
    test('verificar() chamado duas vezes em sequência, com a primeira ainda em voo, só consulta o serviço uma vez', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto();
      final trava = Completer<void>();
      m.service.travaBuscarManifesto = trava;

      final controller = m.container.read(appUpdateControllerProvider.notifier);
      final primeira = controller.verificar();
      final segunda = controller.verificar(); // deve ser ignorada: já há uma em andamento

      trava.complete();
      await primeira;
      await segunda;

      expect(m.service.chamadasBuscarManifesto, 1);
    });

    test('baixarEInstalar() chamado duas vezes em sequência só inicia um download', () async {
      final m = _montar();
      final manifesto = _manifesto();
      m.service.manifestoRetornado = manifesto;
      await m.container.read(appUpdateControllerProvider.notifier).verificar();
      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.disponivel);

      final trava = Completer<void>();
      m.service.travaBaixarApk = trava;
      m.service.eventosDownload = [];

      final controller = m.container.read(appUpdateControllerProvider.notifier);
      final primeira = controller.baixarEInstalar();
      final segunda = controller.baixarEInstalar(); // ignorada: download já em andamento

      trava.complete();
      await primeira;
      await segunda;

      expect(m.service.chamadasBaixarApk, 1);
    });
  });

  group('baixarEInstalar — fluxo completo', () {
    test('progresso -> conclusão -> abre o instalador -> volta para ocioso', () async {
      final m = _montar();
      final manifesto = _manifesto();
      m.service.manifestoRetornado = manifesto;
      await m.container.read(appUpdateControllerProvider.notifier).verificar();

      final arquivoFake = File('/tmp/invtec/InvTec-1.5.0-arm64-v8a.apk');
      m.service.eventosDownload = [
        const AppUpdateDownloadProgress(bytesRecebidos: 50, bytesTotais: 100),
        const AppUpdateDownloadProgress(bytesRecebidos: 100, bytesTotais: 100),
        AppUpdateDownloadConcluido(arquivoFake),
      ];

      await m.container.read(appUpdateControllerProvider.notifier).baixarEInstalar();

      expect(m.service.chamadasAbrirInstalador, 1);
      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.ocioso);
    });

    test('hash inválido -> fase erro, mantém o manifesto/entrada de ABI para permitir nova tentativa', () async {
      final m = _montar();
      final manifesto = _manifesto();
      m.service.manifestoRetornado = manifesto;
      await m.container.read(appUpdateControllerProvider.notifier).verificar();
      final entradaEscolhida = m.container.read(appUpdateControllerProvider).entradaAbi;

      m.service.erroDownload = const AppUpdateHashInvalidoException(esperado: 'aaa', calculado: 'bbb');

      await m.container.read(appUpdateControllerProvider.notifier).baixarEInstalar();

      final estado = m.container.read(appUpdateControllerProvider);
      expect(estado.fase, AppUpdateFase.erro);
      expect(estado.erro, isA<AppUpdateHashInvalidoException>());
      expect(estado.manifesto?.version, manifesto.version);
      expect(estado.entradaAbi, same(entradaEscolhida));
    });

    test('cancelamento -> volta para disponivel (nunca fica em erro, nunca trava)', () async {
      // O token de cancelamento real (checado chunk a chunk durante o
      // download) é coberto em `app_update_service_test.dart`; aqui o fake
      // simula diretamente o resultado — o `AppUpdateDownloadCanceladoException`
      // chegando ao controller — para testar só a reação dele a esse erro
      // específico (nunca tratado como falha real).
      final m = _montar();
      final manifesto = _manifesto();
      m.service.manifestoRetornado = manifesto;
      await m.container.read(appUpdateControllerProvider.notifier).verificar();

      m.service.erroDownload = const AppUpdateDownloadCanceladoException();

      final controller = m.container.read(appUpdateControllerProvider.notifier);
      final download = controller.baixarEInstalar();
      controller.cancelarDownload();
      await download;

      final estado = m.container.read(appUpdateControllerProvider);
      expect(estado.fase, AppUpdateFase.disponivel);
      expect(estado.manifesto?.version, manifesto.version);
      expect(estado.entradaAbi, isNotNull);
    });
  });

  group('dispensar', () {
    test('descarta o estado (volta para ocioso) fora de um download', () async {
      final m = _montar();
      m.service.manifestoRetornado = _manifesto();
      await m.container.read(appUpdateControllerProvider.notifier).verificar();
      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.disponivel);

      m.container.read(appUpdateControllerProvider.notifier).dispensar();

      expect(m.container.read(appUpdateControllerProvider).fase, AppUpdateFase.ocioso);
    });
  });
}
