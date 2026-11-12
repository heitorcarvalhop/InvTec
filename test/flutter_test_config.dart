import 'dart:async';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Config GLOBAL do `flutter test` (reconhecida automaticamente pelo
/// runner para TODO arquivo de teste sob `test/`, sem precisar de nenhum
/// import nos arquivos individuais — ver
/// https://api.flutter.dev/flutter/flutter_test/testExecutable.html).
///
/// Único propósito: `SharedPreferences.setMockInitialValues({})` por
/// padrão ANTES de cada arquivo de teste rodar. Sem isso, qualquer
/// `SharedPreferences.getInstance()` que não passe por
/// `setMockInitialValues` antes NUNCA RESOLVE neste ambiente (confirmado:
/// não lança `MissingPluginException` nem nada parecido — o `Future`
/// trava para sempre, porque o canal de método real não tem nenhum
/// handler nem resposta simulada aqui). Isso não é um problema teórico:
/// qualquer widget que esteja em estado "carregando" por causa de um
/// `Future` assim nunca resolve, e um `CircularProgressIndicator`
/// (animação indeterminada, sempre reagendando frames) nessa tela faz
/// `pumpAndSettle` nunca se estabilizar — timeout, não uma falha de
/// asserção, o que dificultava bastante diagnosticar a causa raiz.
///
/// Esse default global existia implicitamente só para quem usa
/// `SidebarController`/`ThemeModeController` (arquivos que já chamavam
/// `SharedPreferences.setMockInitialValues` no próprio `setUp`, convenção
/// pré-existente — ver `sidebar_collapse_test.dart`/
/// `theme_mode_controller_test.dart`/
/// `configuracoes_verificar_atualizacoes_test.dart`). A central de
/// notificações (`NotificacoesController`) passou a depender do mesmo
/// mecanismo para a notificação LOCAL de atualização Android
/// (`AppUpdateNotificationLocalStore`) — e, como o sino de notificações
/// agora é visível para QUALQUER perfil (não só ADMIN, ver `AppShell`),
/// qualquer teste que monte uma tela autenticada (ou o `AppUpdateListener`
/// da raiz do app, que também passou a tocar `shared_preferences` na
/// checagem silenciosa de inicialização) passa a depender disto, mesmo
/// arquivos de teste sem nenhuma relação direta com a feature de
/// atualização/notificações.
///
/// Um arquivo de teste que precise de valores iniciais específicos
/// continua livre para chamar `SharedPreferences.setMockInitialValues`
/// de novo no seu próprio `setUp` (roda depois deste, por teste — a
/// última chamada antes de cada teste é a que vale, sem conflito).
///
/// `PackageInfo.setMockInitialValues` é o MESMO gotcha, confirmado nesta
/// rodada de QA: `AppUpdateController.verificar` chama
/// `PackageInfo.fromPlatform()` (pacote `package_info_plus`) ANTES de
/// qualquer chamada de rede, para saber a versão instalada — e, sem
/// nenhum valor mockado, esse `Future` TAMBÉM nunca resolve neste
/// ambiente (nenhum handler real para o canal de método), em vez de
/// lançar algo como `MissingPluginException`. Isso deixava
/// `AppUpdateController` preso para sempre em `AppUpdateFase.verificando`
/// em QUALQUER teste que monte o app inteiro (`InvTecApp`, cujo builder
/// liga `AppUpdateListener(verificarAoIniciar: true)` na raiz) — invisível
/// enquanto nenhuma tela em exibição observa esse estado, mas
/// `ConfiguracoesPage`/`_SobreCard` observa, e desenha um
/// `CircularProgressIndicator` indeterminado nesse caso: a mesma categoria
/// de `pumpAndSettle timed out` (nunca uma falha de asserção) descrita
/// acima para `SharedPreferences`, só que disparada por `Configurações`
/// em vez de qualquer tela autenticada. Os valores abaixo são só
/// placeholders plausíveis — nenhum teste hoje depende do CONTEÚDO deles,
/// só de `PackageInfo.fromPlatform()` resolver rápido.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // ignore: avoid_print
  print('>>> flutter_test_config.dart testExecutable rodou <<<');
  SharedPreferences.setMockInitialValues({});
  PackageInfo.setMockInitialValues(
    appName: 'InvTec',
    packageName: 'br.com.invtec',
    version: '0.0.0',
    buildNumber: '0',
    buildSignature: '',
  );
  await testMain();
}
