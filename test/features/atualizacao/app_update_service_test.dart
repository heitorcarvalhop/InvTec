import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:invtec/features/atualizacao/data/app_update_service.dart';
import 'package:invtec/features/atualizacao/domain/app_update_download_event.dart';
import 'package:invtec/features/atualizacao/domain/app_update_exceptions.dart';
import 'package:invtec/features/atualizacao/domain/app_update_manifest.dart';
import 'package:open_file/open_file.dart';

/// `AppUpdateService` com todas as dependências externas injetadas — NUNCA
/// toca rede real (`http.Client` é sempre um `MockClient.streaming`) nem
/// plugins de plataforma (`abrirArquivo` é sempre um fake em memória). Um
/// diretório temporário REAL por teste (apagado no `tearDown`) é usado só
/// para exercitar a gravação/leitura de arquivo de ponta a ponta.
void main() {
  late Directory diretorioTemp;

  setUp(() async {
    diretorioTemp = await Directory.systemTemp.createTemp('invtec_update_test_');
  });

  tearDown(() async {
    if (await diretorioTemp.exists()) {
      await diretorioTemp.delete(recursive: true);
    }
  });

  AppUpdateService montarServico({
    required Future<http.StreamedResponse> Function(http.BaseRequest) handler,
    Future<OpenResult> Function(String path)? abrirArquivo,
    Future<List<String>> Function()? obterAbisSuportadas,
  }) {
    return AppUpdateService(
      httpClient: MockClient.streaming((request, _) => handler(request)),
      obterDiretorioTemporario: () async => diretorioTemp,
      abrirArquivo: abrirArquivo ?? (path) async => OpenResult(type: ResultType.done, message: 'done'),
      obterAbisSuportadas: obterAbisSuportadas,
      timeoutManifesto: const Duration(seconds: 2),
      timeoutConexaoDownload: const Duration(seconds: 2),
    );
  }

  http.StreamedResponse respostaJson(Map<String, dynamic> json, {int status = 200}) {
    final bytes = utf8.encode(jsonEncode(json));
    return http.StreamedResponse(Stream.value(bytes), status, contentLength: bytes.length);
  }

  group('buscarManifesto', () {
    test('manifesto válido é interpretado corretamente', () async {
      final servico = montarServico(
        handler: (_) async => respostaJson({
          'version': '1.5.0',
          'abis': [
            {
              'abi': 'arm64-v8a',
              'apkUrl': 'https://proj.supabase.co/.../InvTec-1.5.0-arm64-v8a.apk',
              'versionCode': 10,
              'sha256': 'abc123',
              'sizeBytes': 1000,
            },
          ],
        }),
      );

      final manifesto = await servico.buscarManifesto();

      expect(manifesto.version, '1.5.0');
      expect(manifesto.abis.single.versionCode, 10);
      expect(manifesto.abis.single.sizeBytes, 1000);
    });

    test('HTTP de erro (ex. 404, bucket/arquivo ainda não publicado) lança AppUpdateManifestFetchException', () async {
      final servico = montarServico(handler: (_) async => http.StreamedResponse(Stream.value(<int>[]), 404));

      expect(servico.buscarManifesto(), throwsA(isA<AppUpdateManifestFetchException>()));
    });

    test('falha de rede (SocketException) lança AppUpdateManifestFetchException com causa preservada', () async {
      final servico = montarServico(
        handler: (_) async => throw const SocketException('sem conexão'),
      );

      await expectLater(servico.buscarManifesto(), throwsA(isA<AppUpdateManifestFetchException>()));
    });

    test('corpo que não é JSON válido lança AppUpdateManifestFetchException (nunca quebra o app)', () async {
      final servico = montarServico(
        handler: (_) async => http.StreamedResponse(
          Stream.value(utf8.encode('isto não é json')),
          200,
        ),
      );

      await expectLater(servico.buscarManifesto(), throwsA(isA<AppUpdateManifestFetchException>()));
    });

    test('manifesto com campo obrigatório ausente lança AppUpdateManifestFetchException (nunca o parse puro)', () async {
      final servico = montarServico(handler: (_) async => respostaJson({'version': '1.5.0'}));

      await expectLater(servico.buscarManifesto(), throwsA(isA<AppUpdateManifestFetchException>()));
    });
  });

  group('baixarApk', () {
    AppUpdateAbiEntry entradaPara(List<int> bytesApk) {
      final hash = sha256.convert(bytesApk).toString();
      return AppUpdateAbiEntry(
        abi: 'arm64-v8a',
        apkUrl: 'https://proj.supabase.co/.../InvTec-1.5.0-arm64-v8a.apk',
        versionCode: 11,
        sha256: hash,
        sizeBytes: bytesApk.length,
      );
    }

    test('hash correto: baixa, valida e emite a conclusão com o arquivo íntegro', () async {
      final bytesApk = List<int>.generate(5000, (i) => i % 256);
      final entrada = entradaPara(bytesApk);

      final servico = montarServico(
        handler: (_) async =>
            http.StreamedResponse(Stream.fromIterable([bytesApk.sublist(0, 2000), bytesApk.sublist(2000)]), 200,
                contentLength: bytesApk.length),
      );

      final eventos = await servico
          .baixarApk(entrada, versao: '1.5.0', cancelToken: AppUpdateCancelToken())
          .toList();

      expect(eventos.whereType<AppUpdateDownloadProgress>(), isNotEmpty);
      final conclusao = eventos.whereType<AppUpdateDownloadConcluido>().single;
      expect(await conclusao.arquivo.exists(), isTrue);
      expect(await conclusao.arquivo.readAsBytes(), bytesApk);
      expect(conclusao.arquivo.path, contains('arm64-v8a'));
    });

    test('hash incorreto: nunca emite conclusão, apaga o arquivo e lança AppUpdateHashInvalidoException', () async {
      final bytesApk = List<int>.generate(1000, (i) => i % 256);
      // Entrada com um SHA-256 que não corresponde aos bytes servidos.
      final entrada = AppUpdateAbiEntry(
        abi: 'arm64-v8a',
        apkUrl: 'https://proj.supabase.co/.../InvTec-1.5.0-arm64-v8a.apk',
        versionCode: 11,
        sha256: 'f' * 64,
        sizeBytes: bytesApk.length,
      );

      final servico = montarServico(
        handler: (_) async => http.StreamedResponse(Stream.value(bytesApk), 200, contentLength: bytesApk.length),
      );

      await expectLater(
        servico.baixarApk(entrada, versao: '1.5.0', cancelToken: AppUpdateCancelToken()).toList(),
        throwsA(isA<AppUpdateHashInvalidoException>()),
      );

      // Nenhum arquivo .apk/.apk.part deixado para trás no diretório.
      final restantes = await diretorioTemp.list().toList();
      expect(restantes, isEmpty);
    });

    test('download interrompido no meio (conexão cai) lança AppUpdateDownloadException e limpa o parcial', () async {
      final bytesApk = List<int>.generate(1000, (i) => i % 256);
      final entrada = entradaPara(bytesApk);

      final controller = StreamController<List<int>>();
      final servico = montarServico(
        handler: (_) async {
          scheduleMicrotask(() {
            controller.add(bytesApk.sublist(0, 500));
            controller.addError(const SocketException('conexão perdida'));
          });
          return http.StreamedResponse(controller.stream, 200, contentLength: bytesApk.length);
        },
      );

      await expectLater(
        servico.baixarApk(entrada, versao: '1.5.0', cancelToken: AppUpdateCancelToken()).toList(),
        throwsA(isA<AppUpdateDownloadException>()),
      );

      final restantes = await diretorioTemp.list().toList();
      expect(restantes, isEmpty);
    });

    test('cancelamento pelo usuário no meio do download: lança AppUpdateDownloadCanceladoException e limpa o parcial', () async {
      final bytesApk = List<int>.generate(1000, (i) => i % 256);
      final entrada = entradaPara(bytesApk);
      final cancelToken = AppUpdateCancelToken();

      final controller = StreamController<List<int>>();
      final servico = montarServico(
        handler: (_) async {
          controller.add(bytesApk.sublist(0, 500));
          // Cancela DEPOIS do primeiro pedaço já ter sido recebido/processado
          // pelo serviço, mas antes do segundo.
          scheduleMicrotask(() {
            cancelToken.cancelar();
            controller.add(bytesApk.sublist(500));
            controller.close();
          });
          return http.StreamedResponse(controller.stream, 200, contentLength: bytesApk.length);
        },
      );

      await expectLater(
        servico.baixarApk(entrada, versao: '1.5.0', cancelToken: cancelToken).toList(),
        throwsA(isA<AppUpdateDownloadCanceladoException>()),
      );

      final restantes = await diretorioTemp.list().toList();
      expect(restantes, isEmpty);
    });

    test('HTTP de erro ao baixar o APK lança AppUpdateDownloadException', () async {
      final entrada = entradaPara([1, 2, 3]);
      final servico = montarServico(handler: (_) async => http.StreamedResponse(Stream.value(<int>[]), 500));

      await expectLater(
        servico.baixarApk(entrada, versao: '1.5.0', cancelToken: AppUpdateCancelToken()).toList(),
        throwsA(isA<AppUpdateDownloadException>()),
      );
    });
  });

  group('obterAbisSuportadas', () {
    test('delega para a função injetada (nunca chama device_info_plus real em teste)', () async {
      final servico = montarServico(
        handler: (_) async => respostaJson({}),
        obterAbisSuportadas: () async => ['arm64-v8a', 'armeabi-v7a'],
      );

      expect(await servico.obterAbisSuportadas(), ['arm64-v8a', 'armeabi-v7a']);
    });
  });

  group('abrirInstalador', () {
    test('delega para a função injetada só depois de chamado (nunca antes do hash validado por quem chama)', () async {
      final caminhosAbertos = <String>[];
      final servico = montarServico(
        handler: (_) async => respostaJson({}),
        abrirArquivo: (path) async {
          caminhosAbertos.add(path);
          return OpenResult(type: ResultType.done, message: 'done');
        },
      );

      final arquivo = File('${diretorioTemp.path}/InvTec-1.5.0.apk');
      await arquivo.writeAsBytes([1, 2, 3]);

      await servico.abrirInstalador(arquivo);

      expect(caminhosAbertos, [arquivo.path]);
    });

    test('resultado diferente de "done" (ex. nenhum app para abrir) lança AppUpdateAbrirInstaladorException', () async {
      final servico = montarServico(
        handler: (_) async => respostaJson({}),
        abrirArquivo: (path) async => OpenResult(type: ResultType.noAppToOpen, message: 'sem app'),
      );

      final arquivo = File('${diretorioTemp.path}/InvTec-1.5.0.apk');
      await arquivo.writeAsBytes([1, 2, 3]);

      await expectLater(servico.abrirInstalador(arquivo), throwsA(isA<AppUpdateAbrirInstaladorException>()));
    });
  });
}
