import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:http/http.dart' as http;
import 'package:open_file/open_file.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/config/env_config.dart';
import '../domain/app_update_download_event.dart';
import '../domain/app_update_exceptions.dart';
import '../domain/app_update_manifest.dart';

/// URL pública (sem Supabase Auth — mesmo bucket público do `.appinstaller`
/// do Windows, ver `docs/windows-release.md`) do manifesto de atualização
/// do app Android. Bucket NOVO (`invtec-android-updates`), nunca o bucket
/// `invtec-updates` usado pelo mecanismo Windows.
String appUpdateManifestUrl() =>
    '${EnvConfig.supabaseUrl}/storage/v1/object/public/invtec-android-updates/manifest.json';

/// Orquestra o lado Flutter do mecanismo próprio de atualização do app
/// Android (sem Play Store) — espelha o espírito do `.appinstaller` do
/// Windows (manifesto estático num bucket público), mas em HTTP simples:
/// nenhuma chamada passa por `supabase_flutter`/Auth, só `GET`s comuns
/// (cliente HTTP escolhido: pacote `http`, oficial, mínimo necessário para
/// obter `Content-Length`/stream de bytes com progresso sem reimplementar
/// isso em cima de `dart:io HttpClient`).
///
/// Todas as dependências externas (cliente HTTP, diretório temporário,
/// abertura do instalador) são injetáveis via construtor — testes nunca
/// tocam rede real nem plugins de plataforma.
///
/// Fora de escopo nesta rodada (documentado aqui, não implementado):
/// `AppUpdateManifest.mandatory` é só exibido no diálogo; não há nenhum
/// bloqueio de uso do app por atualização obrigatória. Um próximo passo
/// futuro, se necessário, teria que decidir esse comportamento
/// explicitamente.
class AppUpdateService {
  AppUpdateService({
    http.Client? httpClient,
    Future<Directory> Function()? obterDiretorioTemporario,
    Future<OpenResult> Function(String path)? abrirArquivo,
    Future<List<String>> Function()? obterAbisSuportadas,
    this.timeoutManifesto = const Duration(seconds: 10),
    this.timeoutConexaoDownload = const Duration(seconds: 15),
  }) : _httpClient = httpClient ?? http.Client(),
       _obterDiretorioTemporario = obterDiretorioTemporario ?? getTemporaryDirectory,
       _abrirArquivo = abrirArquivo ?? ((path) => OpenFile.open(path)),
       _obterAbisSuportadasFn = obterAbisSuportadas ?? _abisSuportadasPadrao;

  final http.Client _httpClient;
  final Future<Directory> Function() _obterDiretorioTemporario;
  final Future<OpenResult> Function(String path) _abrirArquivo;
  final Future<List<String>> Function() _obterAbisSuportadasFn;
  final Duration timeoutManifesto;
  final Duration timeoutConexaoDownload;

  /// Lê `Build.SUPPORTED_ABIS` do dispositivo real via
  /// `AndroidDeviceInfo.supportedAbis` (pacote `device_info_plus`) — já na
  /// ordem de preferência do Android (a ABI primária primeiro). Usado só
  /// em produção; testes sempre injetam [obterAbisSuportadas] para nunca
  /// tocar um plugin de plataforma real.
  static Future<List<String>> _abisSuportadasPadrao() async {
    final info = await DeviceInfoPlugin().androidInfo;
    return info.supportedAbis;
  }

  /// Ver [_abisSuportadasPadrao] — ponto único de acesso às ABIs
  /// suportadas pelo dispositivo, para `AppUpdateController` escolher a
  /// entrada certa de `AppUpdateManifest.abis` (ver `selecionarEntradaAbi`)
  /// sem nunca chamar `device_info_plus` diretamente.
  Future<List<String>> obterAbisSuportadas() => _obterAbisSuportadasFn();

  /// Busca e interpreta o manifesto. Nunca lança a exceção genérica do
  /// `http`/`dart:io`/`FormatException` sem contexto — tudo é envolvido em
  /// [AppUpdateManifestFetchException] com mensagem clara.
  Future<AppUpdateManifest> buscarManifesto() async {
    final uri = Uri.parse(appUpdateManifestUrl());
    http.Response resposta;
    try {
      resposta = await _httpClient.get(uri).timeout(timeoutManifesto);
    } on TimeoutException {
      throw const AppUpdateManifestFetchException(
        'Tempo esgotado ao consultar o servidor de atualizações. Verifique sua conexão e tente novamente.',
      );
    } on SocketException catch (e) {
      throw AppUpdateManifestFetchException(
        'Sem conexão com a internet para consultar atualizações.',
        e,
      );
    } on http.ClientException catch (e) {
      throw AppUpdateManifestFetchException(
        'Falha de rede ao consultar atualizações.',
        e,
      );
    }

    if (resposta.statusCode != 200) {
      throw AppUpdateManifestFetchException(
        'Servidor de atualizações respondeu com erro (HTTP ${resposta.statusCode}).',
      );
    }

    Map<String, dynamic> json;
    try {
      final decodificado = jsonDecode(utf8.decode(resposta.bodyBytes));
      if (decodificado is! Map<String, dynamic>) {
        throw const FormatException('Corpo do manifesto não é um objeto JSON.');
      }
      json = decodificado;
    } on FormatException catch (e) {
      throw AppUpdateManifestFetchException(
        'Manifesto de atualização retornou um conteúdo inválido (não é um JSON válido).',
        e,
      );
    }

    try {
      return AppUpdateManifest.fromJson(json);
    } on AppUpdateManifestParseException catch (e) {
      throw AppUpdateManifestFetchException(e.message, e);
    }
  }

  /// Baixa [entrada.apkUrl] (a entrada de ABI já ESCOLHIDA para o
  /// dispositivo — ver `selecionarEntradaAbi`; esta função nunca escolhe
  /// nem valida a ABI, só baixa a URL que recebe) para um arquivo
  /// TEMPORÁRIO, emitindo progresso conforme os bytes chegam. Ao terminar,
  /// calcula o SHA-256 do arquivo baixado (em streaming, sem carregar tudo
  /// em memória) e compara com [entrada.sha256] (case-insensitive) ANTES
  /// de emitir a conclusão — se não bater, apaga o arquivo e lança
  /// [AppUpdateHashInvalidoException]; nunca emite [AppUpdateDownloadConcluido]
  /// nesse caso.
  ///
  /// [versao] (`AppUpdateManifest.version`) é usada só para nomear o
  /// arquivo final — nunca para decidir nada sobre o download.
  ///
  /// [cancelToken] permite interromper o download em qualquer momento sem
  /// deixar arquivo parcial para trás nem lançar como se fosse uma falha
  /// real (ver [AppUpdateDownloadCanceladoException]).
  Stream<AppUpdateDownloadEvent> baixarApk(
    AppUpdateAbiEntry entrada, {
    required String versao,
    required AppUpdateCancelToken cancelToken,
  }) async* {
    final diretorio = await _obterDiretorioTemporario();
    final arquivoParcial = File(
      '${diretorio.path}/invtec_update_${entrada.versionCode}_${entrada.abi}.apk.part',
    );

    http.StreamedResponse resposta;
    try {
      final requisicao = http.Request('GET', Uri.parse(entrada.apkUrl));
      resposta = await _httpClient.send(requisicao).timeout(timeoutConexaoDownload);
    } on TimeoutException {
      throw const AppUpdateDownloadException(
        'Tempo esgotado ao conectar com o servidor de atualizações. Verifique sua conexão e tente novamente.',
      );
    } on SocketException catch (e) {
      throw AppUpdateDownloadException('Sem conexão com a internet para baixar a atualização.', e);
    } on http.ClientException catch (e) {
      throw AppUpdateDownloadException('Falha de rede ao iniciar o download da atualização.', e);
    }

    if (resposta.statusCode != 200) {
      throw AppUpdateDownloadException(
        'Servidor de atualizações respondeu com erro ao baixar o APK (HTTP ${resposta.statusCode}).',
      );
    }

    final totalEsperado = resposta.contentLength ?? (entrada.sizeBytes > 0 ? entrada.sizeBytes : null);

    RandomAccessFile? arquivoAberto;
    final digestAcumulador = _DigestAccumulatorSink();
    final hashSink = sha256.startChunkedConversion(digestAcumulador);
    var bytesRecebidos = 0;

    try {
      if (await arquivoParcial.exists()) {
        await arquivoParcial.delete();
      }
      arquivoAberto = await arquivoParcial.open(mode: FileMode.write);

      await for (final pedaco in resposta.stream) {
        if (cancelToken.cancelado) {
          throw const AppUpdateDownloadCanceladoException();
        }
        await arquivoAberto.writeFrom(pedaco);
        hashSink.add(pedaco);
        bytesRecebidos += pedaco.length;
        yield AppUpdateDownloadProgress(bytesRecebidos: bytesRecebidos, bytesTotais: totalEsperado);
      }

      if (cancelToken.cancelado) {
        throw const AppUpdateDownloadCanceladoException();
      }
    } on AppUpdateDownloadCanceladoException {
      await _fecharEApagar(arquivoAberto, arquivoParcial);
      rethrow;
    } on FileSystemException catch (e) {
      await _fecharEApagar(arquivoAberto, arquivoParcial);
      throw AppUpdateDownloadException(
        'Não foi possível salvar o arquivo de atualização (verifique o espaço livre em disco).',
        e,
      );
    } catch (e) {
      await _fecharEApagar(arquivoAberto, arquivoParcial);
      throw AppUpdateDownloadException(
        'O download da atualização foi interrompido antes de terminar. Tente novamente.',
        e,
      );
    } finally {
      hashSink.close();
    }

    await arquivoAberto.close();

    final hashCalculado = digestAcumulador.digest.toString();
    if (hashCalculado.toLowerCase() != entrada.sha256.trim().toLowerCase()) {
      await _apagarSeExistir(arquivoParcial);
      throw AppUpdateHashInvalidoException(esperado: entrada.sha256, calculado: hashCalculado);
    }

    final caminhoFinal = '${diretorio.path}/InvTec-$versao-${entrada.abi}.apk';
    final arquivoFinal = await arquivoParcial.rename(caminhoFinal);

    yield AppUpdateDownloadConcluido(arquivoFinal);
  }

  Future<void> _fecharEApagar(RandomAccessFile? arquivoAberto, File arquivo) async {
    try {
      await arquivoAberto?.close();
    } catch (_) {
      // Já pode estar fechado — nunca propaga um erro de limpeza por cima
      // do erro real que motivou a limpeza.
    }
    await _apagarSeExistir(arquivo);
  }

  Future<void> _apagarSeExistir(File arquivo) async {
    try {
      if (await arquivo.exists()) {
        await arquivo.delete();
      }
    } catch (_) {
      // Melhor esforço: a falha ao limpar um arquivo temporário nunca deve
      // mascarar o erro real (hash inválido/cancelamento/IO) já lançado.
    }
  }

  /// Abre o instalador nativo do Android para [arquivoApk] — só deve ser
  /// chamado DEPOIS do SHA-256 já validado por [baixarApk] (nunca abre um
  /// arquivo arbitrário sem essa garantia já ter sido checada por quem
  /// chama). `ACTION_VIEW` com o MIME do APK, via FileProvider (pacote
  /// `open_file`) — a instalação em si sempre depende da confirmação do
  /// próprio Android/usuário; esta chamada nunca instala silenciosamente.
  Future<void> abrirInstalador(File arquivoApk) async {
    final resultado = await _abrirArquivo(arquivoApk.path);
    if (resultado.type != ResultType.done) {
      throw AppUpdateAbrirInstaladorException(
        'Não foi possível abrir o instalador da atualização (${resultado.message}).',
      );
    }
  }
}

/// `Sink<Digest>` mínimo para uso com `sha256.startChunkedConversion` — não
/// usa `AccumulatorSink` (classe do pacote `convert`, hoje só uma
/// dependência TRANSITIVA, não declarada diretamente em `pubspec.yaml`)
/// para não depender implicitamente de um pacote que não está nas
/// dependências diretas do projeto.
class _DigestAccumulatorSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest => _digest!;

  @override
  void add(Digest data) => _digest = data;

  @override
  void close() {}
}
