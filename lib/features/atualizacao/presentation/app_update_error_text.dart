import '../domain/app_update_exceptions.dart';

/// Converte qualquer erro do fluxo de atualização numa mensagem curta e
/// clara para exibir na UI (diálogo/snackbar) — nunca o `toString()` crú de
/// uma exceção genérica de rede/IO.
String descreverErroAtualizacao(Object? erro) {
  switch (erro) {
    case AppUpdateManifestFetchException e:
      return e.message;
    case AppUpdateDownloadException e:
      return e.message;
    case AppUpdateHashInvalidoException _:
      return 'O arquivo baixado não pôde ser validado e foi descartado por segurança. '
          'Tente baixar a atualização novamente.';
    case AppUpdateAbrirInstaladorException e:
      return e.message;
    case null:
      return 'Não foi possível concluir a atualização.';
    default:
      return 'Não foi possível concluir a atualização. Tente novamente mais tarde.';
  }
}
