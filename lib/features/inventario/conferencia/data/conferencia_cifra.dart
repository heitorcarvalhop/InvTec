import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// A chave local do usuário não pôde ser obtida, mas existem dados cifrados.
/// NUNCA se gera uma chave nova nesse caso (os dados antigos ficariam
/// irrecuperáveis e seriam sobrescritos): o app avisa e preserva os arquivos.
class ChaveLocalIndisponivelException implements Exception {
  const ChaveLocalIndisponivelException();
  @override
  String toString() =>
      'Os dados da conferência neste aparelho estão protegidos e a chave de acesso não está disponível.';
}

/// Onde a chave AES-256 de CADA usuário fica guardada. Em produção: o
/// armazenamento seguro do sistema (Android Keystore / Windows Credential
/// Locker). A chave NUNCA é gravada junto dos dados.
abstract class ProvedorChaveLocal {
  Future<List<int>?> obter(String userId);
  Future<List<int>> criar(String userId);
}

/// Implementação real (não exercitada em aparelho real nesta fase).
class ProvedorChaveSecureStorage implements ProvedorChaveLocal {
  ProvedorChaveSecureStorage([FlutterSecureStorage? storage])
    : _s = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;

  String _nome(String userId) => 'invtec_conferencia_chave_${userId.replaceAll(RegExp(r'[^A-Za-z0-9\-_]'), '_')}';

  @override
  Future<List<int>?> obter(String userId) async {
    final v = await _s.read(key: _nome(userId));
    if (v == null || v.isEmpty) return null;
    return base64Decode(v);
  }

  @override
  Future<List<int>> criar(String userId) async {
    final r = Random.secure();
    final k = Uint8List.fromList(List<int>.generate(32, (_) => r.nextInt(256)));
    await _s.write(key: _nome(userId), value: base64Encode(k));
    return k;
  }
}

/// Provedor em memória — SOMENTE testes.
class ProvedorChaveMemoria implements ProvedorChaveLocal {
  final Map<String, List<int>> chaves = {};
  @override
  Future<List<int>?> obter(String userId) async => chaves[userId];
  @override
  Future<List<int>> criar(String userId) async {
    final r = Random.secure();
    return chaves[userId] = List<int>.generate(32, (_) => r.nextInt(256));
  }
}

/// AES-256-GCM por LINHA do diário: `E1.` + base64url(nonce‖texto‖tag). O
/// contexto (usuário|sessão) entra como dado autenticado adicional: mover uma
/// linha/arquivo para outro usuário ou sessão faz a autenticação falhar.
class CifraDiario {
  CifraDiario(List<int> chave) : _chave = SecretKey(chave);
  final SecretKey _chave;
  static final _algoritmo = AesGcm.with256bits();
  static const prefixo = 'E1.';

  Future<String> cifrar(String texto, String contexto) async {
    final box = await _algoritmo.encrypt(utf8.encode(texto), secretKey: _chave, aad: utf8.encode(contexto));
    return prefixo + base64Url.encode(box.concatenation());
  }

  /// Cifra BYTES (fotos): nonce(12) ‖ texto cifrado ‖ tag(16).
  Future<Uint8List> cifrarBytes(List<int> dados, String contexto) async {
    final box = await _algoritmo.encrypt(dados, secretKey: _chave, aad: utf8.encode(contexto));
    return Uint8List.fromList(box.concatenation());
  }

  /// Lança se o arquivo foi adulterado/corrompido/é de outro contexto.
  Future<Uint8List> decifrarBytes(List<int> bruto, String contexto) async {
    final box = SecretBox.fromConcatenation(bruto, nonceLength: 12, macLength: 16);
    return Uint8List.fromList(await _algoritmo.decrypt(box, secretKey: _chave, aad: utf8.encode(contexto)));
  }

  /// Lança em linha adulterada/corrompida/de outro contexto.
  Future<String> decifrar(String linha, String contexto) async {
    final bytes = base64Url.decode(linha.substring(prefixo.length));
    final box = SecretBox.fromConcatenation(bytes, nonceLength: 12, macLength: 16);
    return utf8.decode(await _algoritmo.decrypt(box, secretKey: _chave, aad: utf8.encode(contexto)));
  }
}
