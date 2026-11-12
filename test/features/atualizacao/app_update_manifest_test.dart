import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/atualizacao/domain/app_update_manifest.dart';

AppUpdateAbiEntry _entradaAbi({int versionCode = 10, String abi = 'arm64-v8a'}) => AppUpdateAbiEntry(
  abi: abi,
  apkUrl: 'https://proj.supabase.co/storage/v1/object/public/invtec-android-updates/InvTec-1.5.0-$abi.apk',
  versionCode: versionCode,
  sha256: 'a' * 64,
);

Map<String, dynamic> _abiJson({
  String abi = 'arm64-v8a',
  String apkUrl = 'https://proj.supabase.co/.../InvTec-1.5.0-arm64-v8a.apk',
  Object? versionCode = 10,
  Object? sha256 = 'abc123',
  Object? sizeBytes,
}) => {
  'abi': abi,
  'apkUrl': apkUrl,
  'versionCode': versionCode,
  'sha256': sha256,
  'sizeBytes': ?sizeBytes,
};

void main() {
  group('haAtualizacaoDisponivel', () {
    test('versionCode da entrada MAIOR que o instalado -> true', () {
      final resultado = haAtualizacaoDisponivel(
        entradaAbi: _entradaAbi(versionCode: 11),
        buildNumberInstalado: 10,
      );
      expect(resultado, isTrue);
    });

    test('versionCode IGUAL ao instalado -> false (nunca re-oferece a mesma versão)', () {
      final resultado = haAtualizacaoDisponivel(
        entradaAbi: _entradaAbi(versionCode: 10),
        buildNumberInstalado: 10,
      );
      expect(resultado, isFalse);
    });

    test('versionCode da entrada MENOR que o instalado -> false (nunca downgrade)', () {
      final resultado = haAtualizacaoDisponivel(
        entradaAbi: _entradaAbi(versionCode: 9),
        buildNumberInstalado: 10,
      );
      expect(resultado, isFalse);
    });
  });

  group('AppUpdateAbiEntry.fromJson — caminho feliz', () {
    test('parseia todos os campos, incluindo o opcional sizeBytes', () {
      final entrada = AppUpdateAbiEntry.fromJson(_abiJson(sizeBytes: 35651584));

      expect(entrada.abi, 'arm64-v8a');
      expect(entrada.versionCode, 10);
      expect(entrada.sha256, 'abc123');
      expect(entrada.sizeBytes, 35651584);
    });

    test('sizeBytes ausente cai para o default fail-safe (0)', () {
      final entrada = AppUpdateAbiEntry.fromJson(_abiJson());
      expect(entrada.sizeBytes, 0);
    });

    test('sizeBytes com tipo errado nunca lança — cai para 0', () {
      final entrada = AppUpdateAbiEntry.fromJson(_abiJson(sizeBytes: 'não é um número'));
      expect(entrada.sizeBytes, 0);
    });
  });

  group('AppUpdateAbiEntry.fromJson — campos obrigatórios ausentes/inválidos', () {
    test('"abi" ausente lança AppUpdateManifestParseException', () {
      final json = _abiJson()..remove('abi');
      expect(() => AppUpdateAbiEntry.fromJson(json), throwsA(isA<AppUpdateManifestParseException>()));
    });

    test('"apkUrl" vazio lança AppUpdateManifestParseException', () {
      expect(
        () => AppUpdateAbiEntry.fromJson(_abiJson(apkUrl: '')),
        throwsA(isA<AppUpdateManifestParseException>()),
      );
    });

    test('"versionCode" com tipo errado (string) lança AppUpdateManifestParseException', () {
      expect(
        () => AppUpdateAbiEntry.fromJson(_abiJson(versionCode: '10')),
        throwsA(isA<AppUpdateManifestParseException>()),
      );
    });

    test('"sha256" ausente lança AppUpdateManifestParseException', () {
      final json = _abiJson()..remove('sha256');
      expect(() => AppUpdateAbiEntry.fromJson(json), throwsA(isA<AppUpdateManifestParseException>()));
    });
  });

  group('AppUpdateManifest.fromJson — caminho feliz', () {
    test('parseia version + abis (lista com 3 entradas) e os opcionais de topo', () {
      final manifesto = AppUpdateManifest.fromJson({
        'version': '1.5.0',
        'releaseNotes': 'Correções de bugs.',
        'mandatory': true,
        'abis': [
          _abiJson(abi: 'arm64-v8a', versionCode: 10),
          _abiJson(abi: 'armeabi-v7a', versionCode: 10),
          _abiJson(abi: 'x86_64', versionCode: 10),
        ],
      });

      expect(manifesto.version, '1.5.0');
      expect(manifesto.releaseNotes, 'Correções de bugs.');
      expect(manifesto.mandatory, isTrue);
      expect(manifesto.abis, hasLength(3));
      expect(manifesto.abis.map((e) => e.abi), ['arm64-v8a', 'armeabi-v7a', 'x86_64']);
    });

    test('campos opcionais de topo ausentes caem para os defaults fail-safe', () {
      final manifesto = AppUpdateManifest.fromJson({
        'version': '1.5.0',
        'abis': [_abiJson()],
      });

      expect(manifesto.releaseNotes, isNull);
      expect(manifesto.mandatory, isFalse);
    });

    test('campos opcionais de topo com tipo errado nunca lançam — caem para o default', () {
      final manifesto = AppUpdateManifest.fromJson({
        'version': '1.5.0',
        'releaseNotes': 42,
        'mandatory': 'sim',
        'abis': [_abiJson()],
      });

      expect(manifesto.releaseNotes, isNull);
      expect(manifesto.mandatory, isFalse);
    });

    test('cada entrada de "abis" carrega o seu PRÓPRIO versionCode (podem ser diferentes entre si)', () {
      final manifesto = AppUpdateManifest.fromJson({
        'version': '1.5.0',
        'abis': [
          _abiJson(abi: 'arm64-v8a', versionCode: 10),
          _abiJson(abi: 'armeabi-v7a', versionCode: 11),
        ],
      });

      expect(manifesto.abis[0].versionCode, 10);
      expect(manifesto.abis[1].versionCode, 11);
    });
  });

  group('AppUpdateManifest.fromJson — campos obrigatórios ausentes/inválidos', () {
    final base = {
      'version': '1.5.0',
      'abis': [_abiJson()],
    };

    test('"version" ausente lança AppUpdateManifestParseException', () {
      final json = Map<String, dynamic>.from(base)..remove('version');
      expect(() => AppUpdateManifest.fromJson(json), throwsA(isA<AppUpdateManifestParseException>()));
    });

    test('"abis" ausente lança AppUpdateManifestParseException', () {
      final json = Map<String, dynamic>.from(base)..remove('abis');
      expect(() => AppUpdateManifest.fromJson(json), throwsA(isA<AppUpdateManifestParseException>()));
    });

    test('"abis" vazio lança AppUpdateManifestParseException', () {
      final json = Map<String, dynamic>.from(base)..['abis'] = <Map<String, dynamic>>[];
      expect(() => AppUpdateManifest.fromJson(json), throwsA(isA<AppUpdateManifestParseException>()));
    });

    test('entrada de "abis" que não é um objeto JSON lança AppUpdateManifestParseException', () {
      final json = Map<String, dynamic>.from(base)..['abis'] = ['não é um objeto'];
      expect(() => AppUpdateManifest.fromJson(json), throwsA(isA<AppUpdateManifestParseException>()));
    });

    test('entrada de "abis" com campo obrigatório ausente propaga a exceção', () {
      final json = Map<String, dynamic>.from(base)
        ..['abis'] = [_abiJson()..remove('sha256')];
      expect(() => AppUpdateManifest.fromJson(json), throwsA(isA<AppUpdateManifestParseException>()));
    });

    test('JSON totalmente vazio nunca quebra o app — lança uma exceção clara', () {
      expect(() => AppUpdateManifest.fromJson({}), throwsA(isA<AppUpdateManifestParseException>()));
    });
  });
}
