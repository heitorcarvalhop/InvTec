/// Lançada quando o manifesto de atualização (JSON) não tem o formato
/// mínimo esperado — nível superior: campo `version` ausente/inválido ou
/// `abis` ausente/vazio; dentro de cada entrada de `abis`: `abi`/`apkUrl`/
/// `versionCode`/`sha256` ausente ou com tipo errado. Quem chama
/// [AppUpdateManifest.fromJson] SEMPRE trata esta exceção — nunca deixa o
/// app quebrar por um manifesto malformado (ex.: bucket ainda vazio, upload
/// parcial, erro de publicação).
class AppUpdateManifestParseException implements Exception {
  const AppUpdateManifestParseException(this.message);

  final String message;

  @override
  String toString() => 'AppUpdateManifestParseException: $message';
}

/// Uma entrada por ABI Android dentro de [AppUpdateManifest.abis].
///
/// Existe porque o Supabase Storage (plano Free) limita cada arquivo a
/// 50 MB — o APK universal (todas as ABIs num só arquivo) passava bem
/// disso, então a publicação Android passou a usar
/// `flutter build apk --release --split-per-abi` (ver
/// `docs/android-release-validacao-manual.md`): 3 APKs menores, um por
/// ABI (`armeabi-v7a`, `arm64-v8a`, `x86_64`), cada um publicado e
/// descrito separadamente aqui. Contrato fechado — nomes de campo nunca
/// mudam aqui sem combinar com quem publica o manifesto.
class AppUpdateAbiEntry {
  const AppUpdateAbiEntry({
    required this.abi,
    required this.apkUrl,
    required this.versionCode,
    required this.sha256,
    this.sizeBytes = 0,
  });

  /// Ex.: `"arm64-v8a"`, `"armeabi-v7a"`, `"x86_64"` — comparado
  /// literalmente (sem normalização) contra as ABIs suportadas pelo
  /// dispositivo real (`AndroidDeviceInfo.supportedAbis`, pacote
  /// `device_info_plus`, que espelha `Build.SUPPORTED_ABIS`). Ver
  /// `selecionarEntradaAbi`.
  final String abi;

  final String apkUrl;

  /// Única fonte de verdade para comparação de versão desta ABI — sempre o
  /// `versionCode` REAL extraído do APK publicado (`aapt dump badging`),
  /// nunca inferido/copiado de outra entrada. Build sem `splits.abi`/offset
  /// configurado em `android/app/build.gradle.kts` tende a gerar o MESMO
  /// `versionCode` nos 3 splits — mas o schema nunca presume isso: cada
  /// entrada carrega o seu próprio valor, e a comparação de atualização
  /// (ver `haAtualizacaoDisponivel`) sempre usa o valor da entrada
  /// ESCOLHIDA para o dispositivo, nunca um campo único de nível superior.
  final int versionCode;

  /// Hash SHA-256 do APK desta ABI, hex, comparado de forma
  /// case-insensitive contra o hash calculado localmente após o download
  /// (ver `AppUpdateService.baixarApk`) — nunca confiado sem essa
  /// validação.
  final String sha256;

  /// Tamanho esperado do APK desta ABI em bytes — só para exibir progresso
  /// de forma mais amigável antes do `Content-Length` da resposta HTTP
  /// chegar (ou como fallback se ele vier ausente). Ausente/inválido no
  /// JSON nunca quebra o parsing: cai para `0` (fail-safe).
  final int sizeBytes;

  /// Fail-safe: nunca lança por [sizeBytes] ausente/com tipo errado (cai
  /// para `0`). Lança [AppUpdateManifestParseException] se um dos campos
  /// OBRIGATÓRIOS (abi/apkUrl/versionCode/sha256) estiver ausente ou com
  /// tipo incompatível.
  factory AppUpdateAbiEntry.fromJson(Map<String, dynamic> json) {
    final abi = json['abi'];
    if (abi is! String || abi.trim().isEmpty) {
      throw const AppUpdateManifestParseException(
        'Campo "abi" ausente ou inválido numa entrada de "abis" do manifesto de atualização.',
      );
    }

    final apkUrl = json['apkUrl'];
    if (apkUrl is! String || apkUrl.trim().isEmpty) {
      throw const AppUpdateManifestParseException(
        'Campo "apkUrl" ausente ou inválido numa entrada de "abis" do manifesto de atualização.',
      );
    }

    final versionCode = json['versionCode'];
    if (versionCode is! int) {
      throw const AppUpdateManifestParseException(
        'Campo "versionCode" ausente ou inválido numa entrada de "abis" do manifesto de atualização.',
      );
    }

    final sha256 = json['sha256'];
    if (sha256 is! String || sha256.trim().isEmpty) {
      throw const AppUpdateManifestParseException(
        'Campo "sha256" ausente ou inválido numa entrada de "abis" do manifesto de atualização.',
      );
    }

    final sizeBytesJson = json['sizeBytes'];

    return AppUpdateAbiEntry(
      abi: abi.trim(),
      apkUrl: apkUrl.trim(),
      versionCode: versionCode,
      sha256: sha256.trim(),
      sizeBytes: sizeBytesJson is int ? sizeBytesJson : 0,
    );
  }
}

/// Espelha exatamente o contrato JSON publicado em
/// `invtec-android-updates/manifest.json` (ver `AppUpdateService
/// .buscarManifesto`). Contrato fechado — nomes de campo nunca mudam aqui
/// sem combinar com quem publica o manifesto.
///
/// ```json
/// {
///   "version": "1.5.0",
///   "releaseNotes": "texto livre, opcional",
///   "mandatory": false,
///   "abis": [
///     {
///       "abi": "arm64-v8a",
///       "apkUrl": "https://.../invtec-android-updates/InvTec-1.5.0-arm64-v8a.apk",
///       "versionCode": 10,
///       "sha256": "<hash hex lowercase>",
///       "sizeBytes": 35651584
///     },
///     {
///       "abi": "armeabi-v7a",
///       "apkUrl": "https://.../invtec-android-updates/InvTec-1.5.0-armeabi-v7a.apk",
///       "versionCode": 10,
///       "sha256": "<hash hex lowercase>",
///       "sizeBytes": 29360128
///     },
///     {
///       "abi": "x86_64",
///       "apkUrl": "https://.../invtec-android-updates/InvTec-1.5.0-x86_64.apk",
///       "versionCode": 10,
///       "sha256": "<hash hex lowercase>",
///       "sizeBytes": 38797312
///     }
///   ]
/// }
/// ```
class AppUpdateManifest {
  const AppUpdateManifest({required this.version, required this.abis, this.releaseNotes, this.mandatory = false});

  /// Versão "amigável" (ex. "1.5.0") — só exibição (diálogo/nome do
  /// arquivo baixado), nunca usada para decidir se há atualização (ver
  /// [AppUpdateAbiEntry.versionCode]/`haAtualizacaoDisponivel`).
  final String version;

  /// Nunca vazia num manifesto válido (ver [fromJson]) — uma entrada por
  /// ABI publicada. A entrada relevante para o dispositivo atual é
  /// escolhida por `selecionarEntradaAbi`, nunca presumida como a
  /// primeira da lista.
  final List<AppUpdateAbiEntry> abis;

  /// Texto livre, opcional — exibido no diálogo de atualização quando
  /// presente.
  final String? releaseNotes;

  /// Reservado para uma futura política de atualização obrigatória — NÃO
  /// implementada nesta rodada (ver `AppUpdateService`, seção de
  /// documentação sobre escopo). Só é lido para exibição no diálogo; nunca
  /// bloqueia o uso do app.
  final bool mandatory;

  /// Fail-safe: nunca lança por um campo OPCIONAL ausente/com tipo errado
  /// (cai para o default). Só lança [AppUpdateManifestParseException] se
  /// `version` estiver ausente/inválido, se `abis` estiver ausente/vazio/
  /// não for uma lista de objetos, ou se qualquer entrada de `abis` faltar
  /// um dos seus próprios campos obrigatórios (ver
  /// [AppUpdateAbiEntry.fromJson]) — quem chama sempre trata.
  factory AppUpdateManifest.fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    if (version is! String || version.trim().isEmpty) {
      throw const AppUpdateManifestParseException(
        'Campo "version" ausente ou inválido no manifesto de atualização.',
      );
    }

    final abisJson = json['abis'];
    if (abisJson is! List || abisJson.isEmpty) {
      throw const AppUpdateManifestParseException(
        'Campo "abis" ausente ou vazio no manifesto de atualização.',
      );
    }

    final abis = <AppUpdateAbiEntry>[];
    for (final entrada in abisJson) {
      if (entrada is! Map<String, dynamic>) {
        throw const AppUpdateManifestParseException(
          'Entrada inválida em "abis" no manifesto de atualização (não é um objeto JSON).',
        );
      }
      abis.add(AppUpdateAbiEntry.fromJson(entrada));
    }

    final releaseNotesJson = json['releaseNotes'];
    final mandatoryJson = json['mandatory'];

    return AppUpdateManifest(
      version: version.trim(),
      abis: abis,
      releaseNotes: releaseNotesJson is String && releaseNotesJson.trim().isNotEmpty
          ? releaseNotesJson.trim()
          : null,
      mandatory: mandatoryJson is bool ? mandatoryJson : false,
    );
  }
}

/// Função pura: só `true` quando [entradaAbi] é estritamente MAIS NOVA que
/// o instalado — nunca oferece downgrade (igual ou menor nunca é
/// "atualização disponível"), mesmo que [AppUpdateManifest.version] (texto)
/// pareça diferente. [AppUpdateAbiEntry.versionCode] da entrada JÁ
/// ESCOLHIDA para o dispositivo (ver `selecionarEntradaAbi`) é a única
/// fonte de verdade — nunca um campo único de nível superior do manifesto.
bool haAtualizacaoDisponivel({required AppUpdateAbiEntry entradaAbi, required int buildNumberInstalado}) {
  return entradaAbi.versionCode > buildNumberInstalado;
}
