/// Exceções específicas do fluxo de atualização do app — sempre com
/// mensagem clara o bastante para exibir direto na UI (diálogo/snackbar),
/// nunca uma `Exception` genérica sem contexto. Nenhuma delas deve travar o
/// app: quem chama (`AppUpdateController`) sempre captura e volta para um
/// estado de uso normal — a atualização é sempre uma ação OPCIONAL.
library;

/// Falha ao buscar ou interpretar o manifesto (`manifest.json`) — rede
/// indisponível, timeout, HTTP de erro, ou JSON que não pôde ser decodificado
/// (um `AppUpdateManifestParseException` de campo obrigatório ausente é
/// relançado como este tipo pelo serviço, com a causa original preservada).
class AppUpdateManifestFetchException implements Exception {
  const AppUpdateManifestFetchException(this.message, [this.causa]);

  final String message;
  final Object? causa;

  @override
  String toString() => 'AppUpdateManifestFetchException: $message';
}

/// Qualquer falha durante o download do APK que não seja cancelamento nem
/// hash inválido (sem internet, timeout, conexão interrompida no meio, sem
/// espaço em disco, erro de IO ao gravar o arquivo temporário).
class AppUpdateDownloadException implements Exception {
  const AppUpdateDownloadException(this.message, [this.causa]);

  final String message;
  final Object? causa;

  @override
  String toString() => 'AppUpdateDownloadException: $message';
}

/// O download terminou, mas o SHA-256 calculado localmente não bateu com
/// [AppUpdateManifest.sha256] — o arquivo baixado já foi apagado pelo
/// serviço antes de lançar esta exceção. NUNCA abre o instalador neste caso.
class AppUpdateHashInvalidoException implements Exception {
  const AppUpdateHashInvalidoException({required this.esperado, required this.calculado});

  final String esperado;
  final String calculado;

  @override
  String toString() =>
      'AppUpdateHashInvalidoException: hash do arquivo baixado não corresponde ao manifesto '
      '(esperado: $esperado, calculado: $calculado).';
}

/// Download interrompido deliberadamente pelo usuário (botão "Cancelar") —
/// nunca tratado como falha real: o arquivo parcial já foi apagado pelo
/// serviço antes de lançar esta exceção.
class AppUpdateDownloadCanceladoException implements Exception {
  const AppUpdateDownloadCanceladoException();

  @override
  String toString() => 'AppUpdateDownloadCanceladoException: download cancelado pelo usuário.';
}

/// Falha ao abrir o instalador do Android (nenhum app capaz de tratar o
/// MIME `application/vnd.android.package-archive`, permissão negada pelo
/// sistema, arquivo não encontrado etc.) — lançada só DEPOIS do hash já ter
/// sido validado.
class AppUpdateAbrirInstaladorException implements Exception {
  const AppUpdateAbrirInstaladorException(this.message, [this.causa]);

  final String message;
  final Object? causa;

  @override
  String toString() => 'AppUpdateAbrirInstaladorException: $message';
}
