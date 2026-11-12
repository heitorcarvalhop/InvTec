import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/atualizacao/domain/app_update_abi_selector.dart';
import 'package:invtec/features/atualizacao/domain/app_update_manifest.dart';

AppUpdateAbiEntry _entrada(String abi) =>
    AppUpdateAbiEntry(abi: abi, apkUrl: 'https://.../InvTec-$abi.apk', versionCode: 10, sha256: 'a' * 64);

void main() {
  group('selecionarEntradaAbi', () {
    test('escolhe a entrada que bate com a ABI PRIMÁRIA do dispositivo quando ela existe no manifesto', () {
      final entradas = [_entrada('armeabi-v7a'), _entrada('arm64-v8a'), _entrada('x86_64')];

      final selecionada = selecionarEntradaAbi(
        abisSuportadasPeloDispositivo: ['arm64-v8a', 'armeabi-v7a'],
        entradas: entradas,
      );

      expect(selecionada?.abi, 'arm64-v8a');
    });

    test('ABI primária ausente no manifesto -> cai para a próxima ABI suportada na ordem do dispositivo', () {
      final entradas = [_entrada('armeabi-v7a'), _entrada('x86_64')];

      final selecionada = selecionarEntradaAbi(
        // Dispositivo arm64 "puro" (sem build arm64 publicado) tipicamente
        // também suporta armeabi-v7a/armeabi via compatibilidade 32-bit.
        abisSuportadasPeloDispositivo: ['arm64-v8a', 'armeabi-v7a', 'armeabi'],
        entradas: entradas,
      );

      expect(selecionada?.abi, 'armeabi-v7a');
    });

    test('nenhuma ABI do dispositivo bate com nenhuma do manifesto -> null (nunca escolhe uma incompatível)', () {
      final entradas = [_entrada('arm64-v8a'), _entrada('armeabi-v7a'), _entrada('x86_64')];

      final selecionada = selecionarEntradaAbi(
        abisSuportadasPeloDispositivo: ['mips', 'mips64'],
        entradas: entradas,
      );

      expect(selecionada, isNull);
    });

    test('lista de ABIs do dispositivo vazia -> null', () {
      final entradas = [_entrada('arm64-v8a')];

      final selecionada = selecionarEntradaAbi(abisSuportadasPeloDispositivo: [], entradas: entradas);

      expect(selecionada, isNull);
    });

    test('lista de entradas do manifesto vazia -> null', () {
      final selecionada = selecionarEntradaAbi(
        abisSuportadasPeloDispositivo: ['arm64-v8a'],
        entradas: const [],
      );

      expect(selecionada, isNull);
    });

    test('ordem de preferência é a do DISPOSITIVO, nunca a do manifesto', () {
      // Manifesto lista x86_64 primeiro, mas o dispositivo prefere arm64.
      final entradas = [_entrada('x86_64'), _entrada('arm64-v8a')];

      final selecionada = selecionarEntradaAbi(
        abisSuportadasPeloDispositivo: ['arm64-v8a', 'x86_64'],
        entradas: entradas,
      );

      expect(selecionada?.abi, 'arm64-v8a');
    });
  });
}
