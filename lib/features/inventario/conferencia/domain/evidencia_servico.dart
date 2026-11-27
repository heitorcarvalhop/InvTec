import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:image/image.dart' as img;

import '../../../../core/errors/app_exception.dart';
import '../../../../core/utils/uuid_v4.dart';
import '../../domain/conferencia_remoto.dart';
import '../../domain/inventario_repository.dart';
import '../data/conferencia_cifra.dart';
import '../data/conferencia_store.dart';
import 'conferencia_models.dart';
import 'evidencia_models.dart';

class ImagemProcessada {
  const ImagemProcessada({required this.bytes, required this.mime});
  final Uint8List bytes;
  final String mime;
}

/// Valida o FORMATO real (bytes mágicos, nunca a extensão) e reduz o tamanho.
abstract class ProcessadorImagem {
  Future<ImagemProcessada> processar(Uint8List original);
}

String? _detectarMime(Uint8List b) {
  if (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
  if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
  if (b.length > 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) return 'image/webp';
  return null;
}

/// Reduz para no máximo [maxLado] px e recodifica em JPEG (qualidade [qualidade]),
/// aplicando a orientação EXIF. Roda em OUTRO isolate (não congela a interface).
class ProcessadorImagemReal implements ProcessadorImagem {
  const ProcessadorImagemReal({this.maxLado = 1600, this.qualidade = 80, this.maxOriginalBytes = 25 * 1024 * 1024});
  final int maxLado;
  final int qualidade;
  final int maxOriginalBytes;

  @override
  Future<ImagemProcessada> processar(Uint8List original) async {
    if (original.length > maxOriginalBytes) throw const AppException('Imagem grande demais (máx. 25 MB).');
    if (_detectarMime(original) == null) throw const AppException('Formato de imagem não suportado (use JPEG, PNG ou WebP).');
    final lado = maxLado, q = qualidade;
    final out = await Isolate.run(() {
      final decodificada = img.decodeImage(original);
      if (decodificada == null) return null;
      var im = img.bakeOrientation(decodificada);
      if (im.width > lado || im.height > lado) {
        im = im.width >= im.height ? img.copyResize(im, width: lado) : img.copyResize(im, height: lado);
      }
      return Uint8List.fromList(img.encodeJpg(im, quality: q));
    });
    if (out == null) throw const AppException('Não foi possível ler a imagem (arquivo corrompido).');
    if (out.length > maxBytesEvidencia) throw const AppException('Imagem ainda grande demais após a compressão.');
    return ImagemProcessada(bytes: out, mime: 'image/jpeg');
  }
}

class ResultadoSincEvidencias {
  const ResultadoSincEvidencias({
    this.confirmadas = 0,
    this.requerAtencao = 0,
    this.falhaRede = false,
    this.campanhaSuspensa = false,
    this.semPermissao = false,
    this.jaEmAndamento = false,
    this.mensagem,
  });
  final int confirmadas;
  final int requerAtencao;
  final bool falhaRede;
  final bool campanhaSuspensa;
  final bool semPermissao;
  final bool jaEmAndamento;
  final String? mensagem;
}

/// Exigência calculada NO APARELHO só para orientar o usuário; a verdade é
/// do servidor (`inventario_listar_exigencias_evidencia`).
enum PoliticaFoto { opcional, condicional, obrigatoria }

PoliticaFoto politicaDe(String p) => switch (p) {
  'OBRIGATORIAS_TODOS' => PoliticaFoto.obrigatoria,
  'OBRIGATORIAS_SITUACAO_PROBLEMATICA' => PoliticaFoto.condicional,
  _ => PoliticaFoto.opcional,
};

/// A leitura exige foto SEGUNDO a política? (`resultado` só existe depois da
/// aceitação do servidor; antes disso só dá para afirmar para "todos".)
bool leituraExigeFoto(String politicaFotos, LeituraLocal l) {
  switch (politicaDe(politicaFotos)) {
    case PoliticaFoto.opcional:
      return false;
    case PoliticaFoto.obrigatoria:
      return true;
    case PoliticaFoto.condicional:
      return l.resultado == 'DIVERGENTE_LOCALIZACAO' ||
          l.conflito ||
          l.estadoConservacao == 'RUIM' ||
          l.estadoConservacao == 'POSSIVELMENTE_INSERVIVEL';
  }
}

/// Captura, armazenamento cifrado e envio das fotos (independente do envio das
/// leituras). Nada é apagado em silêncio: a limpeza só ocorre após confirmação.
class EvidenciaServico {
  EvidenciaServico({
    required InventarioRepository repositorio,
    required ConferenciaStore store,
    required this.userId,
    ProcessadorImagem? processador,
    DateTime Function()? agora,
    String Function()? novoId,
    this.backoffBase = const Duration(seconds: 10),
    this.backoffMaximo = const Duration(minutes: 10),
    this.retencaoConfirmadas = const Duration(days: 7),
  }) : _repo = repositorio,
       // ignore: prefer_initializing_formals
       _store = store,
       _proc = processador ?? const ProcessadorImagemReal(),
       _agora = agora ?? DateTime.now,
       _novoId = novoId ?? gerarUuidV4;

  final InventarioRepository _repo;
  final ConferenciaStore _store;
  final String userId;
  final ProcessadorImagem _proc;
  final DateTime Function() _agora;
  final String Function() _novoId;
  final Duration backoffBase;
  final Duration backoffMaximo;

  /// Retenção local das fotos JÁ confirmadas (depois, limpeza segura).
  final Duration retencaoConfirmadas;

  final Set<String> _sincronizando = {};
  final _mudancas = StreamController<void>.broadcast();
  Stream<void> get mudancas => _mudancas.stream;
  void _notificar() {
    if (!_mudancas.isClosed) _mudancas.add(null);
  }

  void dispose() => _mudancas.close();

  Future<List<EvidenciaLocal>> evidencias(String sessaoId) => _store.evidencias(sessaoId);

  Future<SessaoLocal> _sessao(String id) async {
    final s = await _store.sessao(id);
    if (s == null) throw const AppException('Sessão não encontrada neste aparelho.');
    if (s.userId != userId) throw const AppException('Esta sessão pertence a outro usuário.');
    return s;
  }

  /// Adiciona uma foto a uma leitura: valida, comprime, cifra e persiste
  /// (nunca grava na galeria pública; os [original] são só memória).
  Future<EvidenciaLocal> adicionar({
    required String sessaoId,
    required String leituraId,
    required String tipo,
    required Uint8List original,
    String? observacao,
  }) async {
    final s = await _sessao(sessaoId);
    if (!tiposEvidencia.containsKey(tipo)) throw const AppException('Tipo de evidência inválido.');
    final leituras = await _store.leituras(sessaoId);
    final l = leituras.where((x) => x.id == leituraId).firstOrNull;
    if (l == null) throw const AppException('Leitura não encontrada.');
    if (l.estado == EstadoLeitura.descartada) throw const AppException('Leitura descartada.');
    final atuais = (await _store.evidencias(sessaoId)).where((e) => e.leituraId == leituraId).length;
    if (atuais >= maxEvidenciasPorLeitura) {
      throw const AppException('Limite de 5 fotografias por leitura atingido.');
    }
    final p = await _proc.processar(original);
    if (p.bytes.length > maxBytesEvidencia || !mimesEvidencia.contains(p.mime)) {
      throw const AppException('Imagem fora dos limites permitidos.');
    }
    final e = EvidenciaLocal(
      id: _novoId(),
      leituraId: leituraId,
      sessaoId: sessaoId,
      inventarioId: s.inventarioId,
      userId: userId,
      tipo: tipo,
      mime: p.mime,
      tamanhoBytes: p.bytes.length,
      sha256: crypto.sha256.convert(p.bytes).toString(),
      observacao: (observacao ?? '').trim().isEmpty ? null : observacao!.trim(),
      criadaEm: _agora().toUtc(),
    );
    await _store.salvarEvidencia(e, bytes: p.bytes);
    _notificar();
    return e;
  }

  /// Só uma foto NUNCA enviada pode ser removida pelo usuário.
  Future<void> remover(String sessaoId, String evidenciaId) async {
    await _sessao(sessaoId);
    final e = (await _store.evidencias(sessaoId)).where((x) => x.id == evidenciaId).firstOrNull;
    if (e == null) return;
    if (e.estado == EstadoEvidencia.confirmada || e.estado == EstadoEvidencia.arquivoEnviado || e.tentativas > 0) {
      throw const AppException('Esta foto já foi enviada (ou pode ter sido) e não pode ser removida aqui.');
    }
    await _store.removerEvidencia(e);
    _notificar();
  }

  Future<int> recuperar() async {
    var n = 0;
    for (final s in await _store.sessoes()) {
      for (final e in await _store.evidencias(s.id)) {
        if (e.estado == EstadoEvidencia.enviando) {
          await _store.salvarEvidencia(e.copyWith(estado: EstadoEvidencia.pendente));
          n++;
        }
      }
    }
    if (n > 0) _notificar();
    return n;
  }

  Duration _backoff(int tentativas) {
    final d = backoffBase * (1 << tentativas.clamp(0, 10));
    return d > backoffMaximo ? backoffMaximo : d;
  }

  /// Envia as fotos pendentes (upload + registro). Só fotos de leituras JÁ
  /// aceitas pelo servidor (o servidor exige a leitura). Cada foto é
  /// independente; retomável e idempotente (mesmo UUID/caminho).
  Future<ResultadoSincEvidencias> sincronizar(String sessaoId, {bool forcar = false}) async {
    if (!_sincronizando.add(sessaoId)) return const ResultadoSincEvidencias(jaEmAndamento: true);
    try {
      return await _sincronizar(sessaoId, forcar);
    } finally {
      _sincronizando.remove(sessaoId);
      _notificar();
    }
  }

  Future<ResultadoSincEvidencias> _sincronizar(String sessaoId, bool forcar) async {
    await _sessao(sessaoId);
    final leituras = {for (final l in await _store.leituras(sessaoId)) l.id: l};
    final agora = _agora();
    var ok = 0, atencao = 0;
    for (final e0 in await _store.evidencias(sessaoId)) {
      if (e0.estado == EstadoEvidencia.confirmada || e0.estado == EstadoEvidencia.requerAtencao) continue;
      final l = leituras[e0.leituraId];
      if (l == null || !(l.estado.noServidor)) continue; // a leitura ainda não existe no servidor
      if (!forcar && e0.proximaTentativaEm != null && e0.proximaTentativaEm!.isAfter(agora)) continue;

      var e = e0.copyWith(estado: EstadoEvidencia.enviando, tentativas: e0.tentativas + 1, limparErro: true, limparProxima: true);
      await _store.salvarEvidencia(e); // persistido ANTES
      _notificar();

      Uint8List bytes;
      try {
        bytes = await _store.lerBytesEvidencia(e);
        if (crypto.sha256.convert(bytes).toString() != e.sha256 || bytes.length != e.tamanhoBytes) {
          throw EvidenciaIlegivelException(e.id); // integridade local violada
        }
      } on EvidenciaIlegivelException {
        await _store.salvarEvidencia(e.copyWith(
          estado: EstadoEvidencia.requerAtencao,
          ultimoErro: 'Arquivo da foto ilegível ou alterado neste aparelho (não foi enviado nem apagado).',
        ));
        atencao++;
        continue;
      } on ChaveLocalIndisponivelException {
        await _store.salvarEvidencia(e.copyWith(estado: EstadoEvidencia.pendente, ultimoErro: 'Chave de proteção local indisponível.'));
        return const ResultadoSincEvidencias(semPermissao: true, mensagem: 'Chave de proteção local indisponível.');
      }

      var subiu = e0.estado == EstadoEvidencia.arquivoEnviado;
      try {
        if (!subiu) {
          await _repo.enviarArquivoEvidencia(caminho: e.caminho, bytes: bytes, mime: e.mime);
          subiu = true;
          e = e.copyWith(estado: EstadoEvidencia.arquivoEnviado);
          await _store.salvarEvidencia(e);
        }
        final r = await _repo.registrarEvidencia(
          id: e.id,
          leituraId: e.leituraId,
          tipo: e.tipo,
          mime: e.mime,
          tamanhoBytes: e.tamanhoBytes,
          sha256: e.sha256,
          observacao: e.observacao,
        );
        await _store.salvarEvidencia(e.copyWith(estado: EstadoEvidencia.confirmada, posterior: r.posterior, limparErro: true));
        ok++;
      } on InventarioSuspensoException catch (ex) {
        await _store.salvarEvidencia(e.copyWith(
          estado: subiu ? EstadoEvidencia.arquivoEnviado : EstadoEvidencia.pendente,
          tentativas: e0.tentativas, ultimoErro: 'Campanha suspensa: envio adiado.', proximaTentativaEm: agora.add(const Duration(minutes: 5)),
        ));
        return ResultadoSincEvidencias(confirmadas: ok, requerAtencao: atencao, campanhaSuspensa: true, mensagem: ex.message);
      } on AcessoInsuficienteException catch (ex) {
        await _store.salvarEvidencia(e.copyWith(estado: subiu ? EstadoEvidencia.arquivoEnviado : EstadoEvidencia.pendente, tentativas: e0.tentativas, ultimoErro: ex.message));
        return ResultadoSincEvidencias(confirmadas: ok, requerAtencao: atencao, semPermissao: true, mensagem: ex.message);
      } on SemConexaoException catch (ex) {
        await _store.salvarEvidencia(e.copyWith(
          estado: subiu ? EstadoEvidencia.arquivoEnviado : EstadoEvidencia.pendente,
          ultimoErro: ex.message, proximaTentativaEm: agora.add(_backoff(e.tentativas)),
        ));
        return ResultadoSincEvidencias(confirmadas: ok, requerAtencao: atencao, falhaRede: true, mensagem: ex.message);
      } on AppException catch (ex) {
        // recusa de regra do servidor (limite, formato, leitura anulada...): exige ação, não é apagada
        await _store.salvarEvidencia(e.copyWith(estado: EstadoEvidencia.requerAtencao, ultimoErro: ex.message));
        atencao++;
      }
    }
    return ResultadoSincEvidencias(confirmadas: ok, requerAtencao: atencao);
  }

  /// Limpeza SEGURA dos bytes locais de fotos já confirmadas: só depois de
  /// [retencaoConfirmadas], e nunca enquanto a sessão tiver leitura/foto
  /// pendente. O metadado fica (auditoria local).
  Future<int> limparConfirmadas(String sessaoId) async {
    final s = await _sessao(sessaoId);
    if (s.estado == EstadoSessaoLocal.ativa) return 0;
    final leituras = await _store.leituras(sessaoId);
    if (leituras.any((l) => l.estado.pendente)) return 0;
    final evs = await _store.evidencias(sessaoId);
    if (evs.any((e) => e.estado.naoConfirmada)) return 0;
    var n = 0;
    final limite = _agora().toUtc().subtract(retencaoConfirmadas);
    for (final e in evs) {
      if (e.bytesRetidos && e.estado == EstadoEvidencia.confirmada && e.criadaEm.isBefore(limite)) {
        await _store.apagarBytesEvidencia(e);
        n++;
      }
    }
    if (n > 0) _notificar();
    return n;
  }

  /// Justificativa de ausência de foto (política autoriza; revisão administrativa
  /// no servidor). Exige que a leitura já exista no servidor.
  Future<void> justificarAusencia(String leituraId, String justificativa) async {
    if (justificativa.trim().length < 10) throw const AppException('Justificativa obrigatória (mínimo 10 caracteres).');
    await _repo.justificarAusenciaEvidencia(leituraId: leituraId, justificativa: justificativa.trim());
  }
}
