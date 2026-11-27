import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dart:typed_data';

import '../domain/conferencia_models.dart';
import '../domain/evidencia_models.dart';
import 'conferencia_cifra.dart';

/// Persistência LOCAL e DURÁVEL das sessões e leituras de conferência.
abstract class ConferenciaStore {
  Future<List<SessaoLocal>> sessoes();
  Future<SessaoLocal?> sessao(String id);
  Future<void> salvarSessao(SessaoLocal s);
  Future<List<LeituraLocal>> leituras(String sessaoId);

  /// Insere ou substitui (por `id`).
  Future<void> salvarLeitura(LeituraLocal l);

  /// Remove FISICAMENTE do aparelho. Só a camada de serviço decide quando isso
  /// é permitido (nunca para leituras já tentadas/aceitas).
  Future<void> removerLeitura(String sessaoId, String leituraId);

  // ---- Evidências fotográficas (Fase 6C.1): metadados no diário; BYTES cifrados em arquivo próprio.
  Future<List<EvidenciaLocal>> evidencias(String sessaoId);

  /// Grava o arquivo (cifrado) ANTES do metadado; ambos atômicos por arquivo.
  Future<void> salvarEvidencia(EvidenciaLocal e, {Uint8List? bytes});

  /// Lê os bytes decifrados; lança [EvidenciaIlegivelException] se ausente/corrompido.
  Future<Uint8List> lerBytesEvidencia(EvidenciaLocal e);

  /// Remove só os BYTES (limpeza segura após confirmação); o metadado fica.
  Future<void> apagarBytesEvidencia(EvidenciaLocal e);

  /// Remove metadado + bytes (só para evidência NUNCA enviada).
  Future<void> removerEvidencia(EvidenciaLocal e);

  /// Registros ilegíveis encontrados ao carregar (isolados em quarentena, NUNCA
  /// descartados em silêncio). A interface deve avisar quando > 0.
  int get registrosEmQuarentena;
}

/// Armazenamento em ARQUIVOS, um diário (journal) JSON-Lines por sessão, numa
/// pasta PRIVADA por usuário: `<raiz>/inventario_conferencia/<userId>/<sessão>.jsonl`.
///
/// **Proteção (Fase 6B.1):** cada linha é cifrada com AES-256-GCM (chave por
/// usuário no armazenamento seguro do sistema — nunca junto dos dados; o
/// usuário e a sessão entram como dado autenticado). Diários antigos em texto
/// puro são lidos e **migrados** (reescritos cifrados) no primeiro carregamento.
/// Sem [chave] o armazenamento fica em TEXTO PURO — permitido só em testes.
///
/// **Durabilidade:** diário append-only com `flush`; linha truncada/corrompida
/// nunca derruba o resto nem some em silêncio: vai para a QUARENTENA
/// (`<sessão>.quarentena`, cifrada) e o diário é reescrito limpo (temporário +
/// rename). Se existirem dados cifrados mas a chave estiver ausente, lança
/// [ChaveLocalIndisponivelException] SEM gerar chave nova nem mexer nos arquivos.
///
/// **Isolamento:** pasta por usuário; o contexto autenticado impede que um
/// arquivo copiado para outro usuário/sessão seja aceito. Para avisar sobre
/// pendências de OUTROS usuários existe um índice só com CONTAGENS
/// (\`indice.json\`: sem tombamentos, sem conteúdo).
class ConferenciaStoreArquivo implements ConferenciaStore {
  ConferenciaStoreArquivo({required Directory raiz, required String userId, ProvedorChaveLocal? chave})
    : _userId = userId,
      // ignore: prefer_initializing_formals
      _chave = chave,
      _dir = Directory('${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}${chaveUsuario(userId)}');

  final String _userId;
  final ProvedorChaveLocal? _chave;
  final Directory _dir;
  final Map<String, _Diario> _cache = {};
  Future<void> _fila = Future.value();
  CifraDiario? _cifraCache;

  /// Quantas linhas inválidas foram isoladas ao carregar (diagnóstico).
  int linhasInvalidasIgnoradas = 0;

  @override
  int get registrosEmQuarentena => linhasInvalidasIgnoradas;

  /// Nome de pasta seguro (sem separadores/`..`).
  static String chaveUsuario(String userId) => userId.replaceAll(RegExp(r'[^A-Za-z0-9\-_]'), '_');

  Future<T> _serial<T>(Future<T> Function() acao) {
    final c = Completer<T>();
    _fila = _fila.then((_) async {
      try {
        c.complete(await acao());
      } catch (e, s) {
        c.completeError(e, s);
      }
    });
    return c.future;
  }

  File _arquivo(String sessaoId) => File('${_dir.path}${Platform.pathSeparator}${chaveUsuario(sessaoId)}.jsonl');
  File _quarentena(String sessaoId) => File('${_dir.path}${Platform.pathSeparator}${chaveUsuario(sessaoId)}.quarentena');
  File get _indice => File('${_dir.path}${Platform.pathSeparator}indice.json');
  String _contexto(String sessaoId) => '${chaveUsuario(_userId)}|${chaveUsuario(sessaoId)}';

  /// Já existe algum dado cifrado neste usuário?
  Future<bool> _haDadosCifrados() async {
    if (!await _dir.exists()) return false;
    await for (final e in _dir.list()) {
      if (e is File && e.path.endsWith('.jsonl')) {
        final linhas = await e.readAsLines();
        if (linhas.any((l) => l.startsWith(CifraDiario.prefixo))) return true;
      }
    }
    return false;
  }

  Future<CifraDiario?> _cifra() async {
    final provedor = _chave;
    if (provedor == null) return null; // sem proteção (testes)
    final existente = _cifraCache;
    if (existente != null) return existente;
    var k = await provedor.obter(_userId);
    if (k == null) {
      if (await _haDadosCifrados()) throw const ChaveLocalIndisponivelException();
      k = await provedor.criar(_userId);
    }
    return _cifraCache = CifraDiario(k);
  }

  Future<String> _linha(String sessaoId, Map<String, Object?> op) async {
    final texto = jsonEncode(op);
    final c = await _cifra();
    return c == null ? texto : c.cifrar(texto, _contexto(sessaoId));
  }

  Future<_Diario> _carregar(String sessaoId) async {
    final existente = _cache[sessaoId];
    if (existente != null) return existente;
    final d = _Diario();
    final f = _arquivo(sessaoId);
    if (await f.exists()) {
      final cifra = await _cifra();
      var precisaReescrever = false;
      final invalidas = <String>[];
      for (final linha in await f.readAsLines()) {
        if (linha.trim().isEmpty) continue;
        try {
          if (linha.startsWith(CifraDiario.prefixo)) {
            if (cifra == null) throw const FormatException('cifrado sem chave');
            d.aplicar(jsonDecode(await cifra.decifrar(linha, _contexto(sessaoId))) as Map<String, dynamic>);
          } else {
            d.aplicar(jsonDecode(linha) as Map<String, dynamic>);
            if (cifra != null) precisaReescrever = true; // legado em texto puro → migrar
          }
          d.linhas++;
        } catch (_) {
          invalidas.add(linha);
        }
      }
      // NENHUMA linha decifrou: é a chave errada/ausente (ou arquivo de outro
      // usuário), não "linhas corrompidas". Não mexe em nada: reescrever aqui
      // destruiria dados recuperáveis.
      if (invalidas.isNotEmpty && d.linhas == 0 && invalidas.any((l) => l.startsWith(CifraDiario.prefixo))) {
        throw const ChaveLocalIndisponivelException();
      }
      if (invalidas.isNotEmpty) {
        linhasInvalidasIgnoradas += invalidas.length;
        await _isolar(sessaoId, invalidas, cifra); // nunca perdido em silêncio
      }
      // Cauda truncada/corrompida: REESCREVE o diário limpo (sem isso o próximo
      // append colaria na linha quebrada). Também migra o legado e compacta.
      if (invalidas.isNotEmpty || precisaReescrever || (d.linhas > 200 && d.linhas > d.leituras.length * 3)) {
        await _reescrever(sessaoId, d);
      }
    }
    return _cache[sessaoId] = d;
  }

  Future<void> _isolar(String sessaoId, List<String> linhas, CifraDiario? cifra) async {
    await _dir.create(recursive: true);
    final sink = _quarentena(sessaoId).openWrite(mode: FileMode.append);
    for (final l in linhas) {
      sink.writeln(cifra == null ? l : await cifra.cifrar(l, '${_contexto(sessaoId)}|q'));
    }
    await sink.flush();
    await sink.close();
  }

  Future<void> _reescrever(String sessaoId, _Diario d) async {
    await _dir.create(recursive: true);
    final tmp = File('${_arquivo(sessaoId).path}.tmp');
    final sink = tmp.openWrite();
    if (d.sessao != null) sink.writeln(await _linha(sessaoId, {'op': 'sessao', 'v': d.sessao!.toJson()}));
    for (final l in d.leituras.values) {
      sink.writeln(await _linha(sessaoId, {'op': 'leitura', 'v': l.toJson()}));
    }
    for (final e in d.evidencias.values) {
      sink.writeln(await _linha(sessaoId, {'op': 'evidencia', 'v': e.toJson()}));
    }
    await sink.flush();
    await sink.close();
    await tmp.rename(_arquivo(sessaoId).path);
    d.linhas = d.leituras.length + d.evidencias.length + (d.sessao == null ? 0 : 1);
  }

  Future<void> _anexar(String sessaoId, Map<String, Object?> op) async {
    await _dir.create(recursive: true);
    await _arquivo(sessaoId).writeAsString('${await _linha(sessaoId, op)}\n', mode: FileMode.append, flush: true);
  }

  /// Índice SOMENTE de contagens (não cifrado; sem conteúdo): permite avisar
  /// outro usuário do aparelho sem decifrar nada que não seja dele.
  Future<void> _atualizarIndice() async {
    final mapa = <String, int>{};
    for (final e in _cache.entries) {
      mapa[e.key] = e.value.leituras.values.where((l) => l.estado.pendente).length +
          e.value.evidencias.values.where((x) => x.estado.naoConfirmada).length;
    }
    Map<String, dynamic> atual = {};
    if (await _indice.exists()) {
      try {
        atual = jsonDecode(await _indice.readAsString()) as Map<String, dynamic>;
      } catch (_) {}
    }
    atual.addAll(mapa);
    final tmp = File('${_indice.path}.tmp');
    await tmp.writeAsString(jsonEncode(atual), flush: true);
    await tmp.rename(_indice.path);
  }

  @override
  Future<List<SessaoLocal>> sessoes() => _serial(() async {
    if (!await _dir.exists()) return <SessaoLocal>[];
    final out = <SessaoLocal>[];
    await for (final e in _dir.list()) {
      if (e is! File || !e.path.endsWith('.jsonl')) continue;
      final nome = e.uri.pathSegments.last;
      final id = nome.substring(0, nome.length - '.jsonl'.length);
      final s = (await _carregar(id)).sessao;
      if (s != null) out.add(s);
    }
    out.sort((a, b) => b.iniciadaEm.compareTo(a.iniciadaEm));
    return out;
  });

  @override
  Future<SessaoLocal?> sessao(String id) => _serial(() async => (await _carregar(id)).sessao);

  @override
  Future<void> salvarSessao(SessaoLocal s) => _serial(() async {
    final d = await _carregar(s.id);
    await _anexar(s.id, {'op': 'sessao', 'v': s.toJson()});
    d.sessao = s;
    d.linhas++;
  });

  @override
  Future<List<LeituraLocal>> leituras(String sessaoId) => _serial(() async {
    final d = await _carregar(sessaoId);
    final l = d.leituras.values.toList()..sort((a, b) => a.lidoEm.compareTo(b.lidoEm));
    return l;
  });

  @override
  Future<void> salvarLeitura(LeituraLocal l) => _serial(() async {
    final d = await _carregar(l.sessaoId);
    await _anexar(l.sessaoId, {'op': 'leitura', 'v': l.toJson()});
    d.leituras[l.id] = l;
    d.linhas++;
    await _atualizarIndice();
  });

  @override
  Future<void> removerLeitura(String sessaoId, String leituraId) => _serial(() async {
    final d = await _carregar(sessaoId);
    await _anexar(sessaoId, {'op': 'rm', 'id': leituraId});
    d.leituras.remove(leituraId);
    d.linhas++;
    await _atualizarIndice();
  });

  File _arquivoEvidencia(String id) =>
      File('${_dir.path}${Platform.pathSeparator}evidencias${Platform.pathSeparator}${chaveUsuario(id)}.enc');
  String _ctxEvidencia(EvidenciaLocal e) => '${_contexto(e.sessaoId)}|ev|${chaveUsuario(e.id)}';

  @override
  Future<List<EvidenciaLocal>> evidencias(String sessaoId) => _serial(() async {
    final d = await _carregar(sessaoId);
    final l = d.evidencias.values.toList()..sort((a, b) => a.criadaEm.compareTo(b.criadaEm));
    return l;
  });

  @override
  Future<void> salvarEvidencia(EvidenciaLocal e, {Uint8List? bytes}) => _serial(() async {
    final d = await _carregar(e.sessaoId);
    if (bytes != null) {
      final f = _arquivoEvidencia(e.id);
      await f.parent.create(recursive: true);
      final cifra = await _cifra();
      final conteudo = cifra == null ? bytes : await cifra.cifrarBytes(bytes, _ctxEvidencia(e));
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsBytes(conteudo, flush: true);
      await tmp.rename(f.path); // arquivo íntegro ANTES do metadado
    }
    await _anexar(e.sessaoId, {'op': 'evidencia', 'v': e.toJson()});
    d.evidencias[e.id] = e;
    d.linhas++;
    await _atualizarIndice();
  });

  @override
  Future<Uint8List> lerBytesEvidencia(EvidenciaLocal e) => _serial(() async {
    final f = _arquivoEvidencia(e.id);
    try {
      if (!await f.exists()) throw EvidenciaIlegivelException(e.id);
      final bruto = await f.readAsBytes();
      final cifra = await _cifra();
      return cifra == null ? bruto : await cifra.decifrarBytes(bruto, _ctxEvidencia(e));
    } on ChaveLocalIndisponivelException {
      rethrow;
    } catch (_) {
      throw EvidenciaIlegivelException(e.id);
    }
  });

  @override
  Future<void> apagarBytesEvidencia(EvidenciaLocal e) => _serial(() async {
    final f = _arquivoEvidencia(e.id);
    if (await f.exists()) await f.delete();
    final d = await _carregar(e.sessaoId);
    final novo = e.copyWith(bytesRetidos: false);
    await _anexar(e.sessaoId, {'op': 'evidencia', 'v': novo.toJson()});
    d.evidencias[e.id] = novo;
    d.linhas++;
  });

  @override
  Future<void> removerEvidencia(EvidenciaLocal e) => _serial(() async {
    final d = await _carregar(e.sessaoId);
    await _anexar(e.sessaoId, {'op': 'rm_evidencia', 'id': e.id});
    d.evidencias.remove(e.id);
    d.linhas++;
    final f = _arquivoEvidencia(e.id);
    if (await f.exists()) await f.delete();
    await _atualizarIndice();
  });

  /// Pendências por USUÁRIO neste aparelho, lidas só do índice de contagens
  /// (sem decifrar nem ler leituras de ninguém).
  static Future<Map<String, int>> pendenciasPorUsuario(Directory raiz) async {
    final base = Directory('${raiz.path}${Platform.pathSeparator}inventario_conferencia');
    final out = <String, int>{};
    if (!await base.exists()) return out;
    await for (final u in base.list()) {
      if (u is! Directory) continue;
      final id = u.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final idx = File('${u.path}${Platform.pathSeparator}indice.json');
      if (!await idx.exists()) continue;
      try {
        final m = jsonDecode(await idx.readAsString()) as Map<String, dynamic>;
        final n = m.values.fold<int>(0, (a, v) => a + ((v as num?)?.toInt() ?? 0));
        if (n > 0) out[id] = n;
      } catch (_) {}
    }
    return out;
  }
}

class _Diario {
  SessaoLocal? sessao;
  final Map<String, LeituraLocal> leituras = {};
  final Map<String, EvidenciaLocal> evidencias = {};
  int linhas = 0;

  void aplicar(Map<String, dynamic> op) {
    switch (op['op']) {
      case 'sessao':
        sessao = SessaoLocal.fromJson(Map<String, dynamic>.from(op['v'] as Map));
      case 'leitura':
        final l = LeituraLocal.fromJson(Map<String, dynamic>.from(op['v'] as Map));
        leituras[l.id] = l;
      case 'rm':
        leituras.remove(op['id']);
      case 'evidencia':
        final e = EvidenciaLocal.fromJson(Map<String, dynamic>.from(op['v'] as Map));
        evidencias[e.id] = e;
      case 'rm_evidencia':
        evidencias.remove(op['id']);
      default:
        throw const FormatException('operação desconhecida');
    }
  }
}
