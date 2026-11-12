import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../data/app_update_notification_local_store.dart';
import '../data/app_update_service.dart';
import '../domain/app_update_abi_selector.dart';
import '../domain/app_update_download_event.dart';
import '../domain/app_update_exceptions.dart';
import '../domain/app_update_manifest.dart';
import '../domain/app_update_notification_local.dart';

/// Fase atual do fluxo de atualização — sempre uma progressão linear
/// (ocioso → verificando → disponivel → baixando → prontoParaInstalar) com
/// volta para `ocioso`/`disponivel` em caso de erro/cancelamento. Nunca há
/// duas fases "em andamento" simultâneas (ver guardas em
/// [AppUpdateController.verificar]/[AppUpdateController.baixarEInstalar]).
enum AppUpdateFase {
  ocioso,
  verificando,

  /// Resultado de uma verificação MANUAL (botão em Configurações) sem
  /// atualização disponível — nunca atingido pela verificação silenciosa de
  /// inicialização (que volta direto para `ocioso`, sem feedback).
  semAtualizacaoDisponivel,

  /// Resultado de uma verificação MANUAL em que o manifesto não tem
  /// NENHUMA entrada de ABI compatível com o dispositivo (ver
  /// `selecionarEntradaAbi`) — nunca baixa/abre instalador nesse caso.
  /// Igual a [semAtualizacaoDisponivel], a verificação silenciosa de
  /// inicialização nunca atinge esta fase: ela volta direto para `ocioso`,
  /// sem nenhum rastro visível.
  dispositivoIncompativel,

  disponivel,
  baixando,
  prontoParaInstalar,
  erro,
}

class AppUpdateControllerState {
  const AppUpdateControllerState({
    this.fase = AppUpdateFase.ocioso,
    this.manifesto,
    this.entradaAbi,
    this.bytesRecebidos = 0,
    this.bytesTotais,
    this.arquivoBaixado,
    this.erro,
  });

  final AppUpdateFase fase;
  final AppUpdateManifest? manifesto;

  /// A entrada de `AppUpdateManifest.abis` já escolhida para o
  /// dispositivo atual (ver `selecionarEntradaAbi`) — fonte de verdade
  /// para `apkUrl`/`sha256`/`sizeBytes`/`versionCode` do download em
  /// [AppUpdateController.baixarEInstalar]. Sempre não-nula quando [fase]
  /// é [AppUpdateFase.disponivel]/[AppUpdateFase.baixando]/
  /// [AppUpdateFase.prontoParaInstalar]; nunca preenchida em
  /// [AppUpdateFase.dispositivoIncompativel] (não há entrada compatível a
  /// escolher).
  final AppUpdateAbiEntry? entradaAbi;

  final int bytesRecebidos;
  final int? bytesTotais;
  final File? arquivoBaixado;
  final Object? erro;

  bool get emAndamento => fase == AppUpdateFase.verificando || fase == AppUpdateFase.baixando;

  /// `null` quando o total é desconhecido — a UI cai para progresso
  /// indeterminado.
  double? get progresso {
    final total = bytesTotais;
    if (total == null || total <= 0) return null;
    return (bytesRecebidos / total).clamp(0, 1);
  }

  AppUpdateControllerState copiarCom({
    AppUpdateFase? fase,
    AppUpdateManifest? manifesto,
    AppUpdateAbiEntry? entradaAbi,
    int? bytesRecebidos,
    int? bytesTotais,
    File? arquivoBaixado,
    Object? erro,
    bool limparErro = false,
  }) {
    return AppUpdateControllerState(
      fase: fase ?? this.fase,
      manifesto: manifesto ?? this.manifesto,
      entradaAbi: entradaAbi ?? this.entradaAbi,
      bytesRecebidos: bytesRecebidos ?? this.bytesRecebidos,
      bytesTotais: bytesTotais ?? this.bytesTotais,
      arquivoBaixado: arquivoBaixado ?? this.arquivoBaixado,
      erro: limparErro ? null : (erro ?? this.erro),
    );
  }
}

final appUpdateServiceProvider = Provider<AppUpdateService>((ref) => AppUpdateService());

final appUpdateControllerProvider = NotifierProvider<AppUpdateController, AppUpdateControllerState>(
  AppUpdateController.new,
);

/// Orquestra verificar → (se houver atualização) expor para a UI mostrar o
/// diálogo → baixar com progresso → validar hash → abrir instalador.
///
/// A atualização é SEMPRE uma ação opcional nesta implementação — mesmo que
/// `AppUpdateManifest.mandatory == true` (campo só exibido, nunca usado para
/// bloquear o uso do InvTec; ver nota de escopo em `AppUpdateService`).
/// Nenhum método trava o app: toda falha vira [AppUpdateFase.erro] com
/// [AppUpdateControllerState.erro] preenchido, nunca uma exceção não
/// tratada subindo para a UI.
class AppUpdateController extends Notifier<AppUpdateControllerState> {
  AppUpdateController({
    AppUpdateService? service,
    Future<int> Function()? obterBuildNumberInstalado,
    AppUpdateNotificationLocalStore? notificationStore,
  }) : _serviceOverride = service,
       _obterBuildNumberInstalado = obterBuildNumberInstalado ?? _buildNumberInstaladoPadrao,
       _notificationStoreOverride = notificationStore;

  final AppUpdateService? _serviceOverride;
  final Future<int> Function() _obterBuildNumberInstalado;
  final AppUpdateNotificationLocalStore? _notificationStoreOverride;

  AppUpdateService get _service => _serviceOverride ?? ref.read(appUpdateServiceProvider);

  AppUpdateNotificationLocalStore get _notificationStore =>
      _notificationStoreOverride ?? ref.read(appUpdateNotificationLocalStoreProvider);

  /// Token do download em andamento — `null` quando não há nenhum. Único
  /// jeito de [cancelarDownload] interromper a tentativa ATUAL sem afetar
  /// uma tentativa futura.
  AppUpdateCancelToken? _cancelToken;

  static Future<int> _buildNumberInstaladoPadrao() async {
    final info = await PackageInfo.fromPlatform();
    return int.tryParse(info.buildNumber) ?? 0;
  }

  @override
  AppUpdateControllerState build() => const AppUpdateControllerState();

  /// Verifica se há atualização disponível.
  ///
  /// [silencioso] distingue a checagem automática de inicialização (nunca
  /// mostra erro nem "já está atualizado"/"dispositivo incompatível" —
  /// qualquer resultado que não seja "há atualização" volta para
  /// [AppUpdateFase.ocioso] sem rastro) da checagem manual via
  /// Configurações (sempre dá algum feedback: diálogo, "já está na versão
  /// mais recente", "não disponível para este dispositivo" ou erro).
  ///
  /// Protegido contra disparo duplicado: uma verificação ou download já em
  /// andamento bloqueia uma nova chamada (nunca duas verificações/downloads
  /// simultâneos).
  Future<void> verificar({bool silencioso = false}) async {
    if (state.emAndamento) return;

    // A troca de fase para `verificando` continua sendo a PRIMEIRA coisa
    // feita aqui, de forma SÍNCRONA (antes de qualquer `await`) — é o que
    // faz a proteção contra disparo duplicado acima funcionar: uma segunda
    // chamada a `verificar()` enquanto esta primeira ainda está em voo
    // precisa ver `state.emAndamento == true` IMEDIATAMENTE, nunca só
    // depois de um primeiro `await` resolver.
    state = state.copiarCom(fase: AppUpdateFase.verificando, limparErro: true);

    // Versão instalada é obtida UMA vez aqui — ANTES de qualquer chamada
    // de rede — e reaproveitada tanto para resolver/descartar a
    // notificação LOCAL de atualização (se a versão que ela anuncia já foi
    // alcançada) quanto, mais abaixo, para a decisão real de "há
    // atualização" quando o manifesto chega: nunca duas fontes de verdade
    // sobre a versão instalada. Isso acontece em TODA chamada a
    // `verificar` (silenciosa de inicialização OU manual), mesmo que a
    // checagem de rede que segue falhe — resolver uma notificação local
    // obsoleta nunca depende de rede. Melhor esforço: uma falha puramente
    // local (ex. shared_preferences indisponível) nunca impede a checagem
    // real de atualização abaixo.
    int? buildInstalado;
    try {
      buildInstalado = await _obterBuildNumberInstalado();
      await _notificationStore.resolverSeVersaoAlcancada(buildNumberInstalado: buildInstalado);
    } catch (_) {
      // Ignorado de propósito — ver comentário acima.
    }

    try {
      final manifesto = await _service.buscarManifesto();
      final abisSuportadas = await _service.obterAbisSuportadas();
      final entradaAbi = selecionarEntradaAbi(
        abisSuportadasPeloDispositivo: abisSuportadas,
        entradas: manifesto.abis,
      );

      // Nenhuma ABI do manifesto bate com nenhuma ABI suportada pelo
      // aparelho: NUNCA baixa/abre instalador de uma ABI incompatível (e,
      // pela mesma razão, nunca cria notificação local para ela).
      if (entradaAbi == null) {
        state = silencioso
            ? const AppUpdateControllerState()
            : const AppUpdateControllerState(fase: AppUpdateFase.dispositivoIncompativel);
        return;
      }

      buildInstalado ??= await _obterBuildNumberInstalado();

      if (haAtualizacaoDisponivel(entradaAbi: entradaAbi, buildNumberInstalado: buildInstalado)) {
        // MESMA decisão que manda mostrar o diálogo de atualização (fase
        // `disponivel`) também cria/atualiza a notificação local na
        // central (ver `NotificacoesController`) — nunca uma segunda
        // fonte de verdade sobre "há atualização disponível e
        // compatível". Melhor esforço: uma falha ao persistir localmente
        // nunca transforma uma checagem bem-sucedida em erro, nem impede
        // o diálogo de aparecer.
        try {
          await _notificationStore.salvarOuAtualizar(
            criarNotificacaoAtualizacaoLocal(manifesto: manifesto, entradaAbi: entradaAbi),
          );
        } catch (_) {
          // Ignorado de propósito — ver comentário acima.
        }

        state = AppUpdateControllerState(
          fase: AppUpdateFase.disponivel,
          manifesto: manifesto,
          entradaAbi: entradaAbi,
        );
      } else if (silencioso) {
        state = const AppUpdateControllerState();
      } else {
        state = const AppUpdateControllerState(fase: AppUpdateFase.semAtualizacaoDisponivel);
      }
    } catch (e) {
      // Verificação silenciosa de inicialização NUNCA mostra erro — volta
      // para o uso normal do app como se nada tivesse acontecido.
      state = silencioso ? const AppUpdateControllerState() : AppUpdateControllerState(fase: AppUpdateFase.erro, erro: e);
    }
  }

  /// Baixa o APK do [AppUpdateControllerState.manifesto] atual, valida o
  /// hash e, só então, abre o instalador. Qualquer falha (rede, hash,
  /// cancelamento, erro ao abrir o instalador) vira [AppUpdateFase.erro] —
  /// exceto cancelamento explícito, que volta para [AppUpdateFase.disponivel]
  /// (permite tentar novamente sem perder o manifesto já obtido).
  Future<void> baixarEInstalar() async {
    final manifesto = state.manifesto;
    final entradaAbi = state.entradaAbi;
    // A entrada de ABI já deveria sempre estar presente quando há um
    // manifesto em [AppUpdateFase.disponivel] (ver [verificar]) — fail-safe
    // mesmo assim: sem ela, nunca há URL/hash seguros para baixar.
    if (manifesto == null || entradaAbi == null) return;
    if (state.emAndamento) return;

    final cancelToken = AppUpdateCancelToken();
    _cancelToken = cancelToken;

    state = AppUpdateControllerState(
      fase: AppUpdateFase.baixando,
      manifesto: manifesto,
      entradaAbi: entradaAbi,
      bytesTotais: entradaAbi.sizeBytes > 0 ? entradaAbi.sizeBytes : null,
    );

    try {
      File? arquivoBaixado;
      await for (final evento in _service.baixarApk(entradaAbi, versao: manifesto.version, cancelToken: cancelToken)) {
        switch (evento) {
          case AppUpdateDownloadProgress(bytesRecebidos: final recebidos, bytesTotais: final totais):
            state = state.copiarCom(bytesRecebidos: recebidos, bytesTotais: totais ?? state.bytesTotais);
          case AppUpdateDownloadConcluido(arquivo: final arquivo):
            arquivoBaixado = arquivo;
        }
      }

      if (arquivoBaixado == null) {
        // Stream terminou sem conclusão nem erro — não deveria acontecer,
        // mas nunca presumido como sucesso silencioso.
        throw StateError('Download terminou sem confirmar a conclusão.');
      }

      state = state.copiarCom(fase: AppUpdateFase.prontoParaInstalar, arquivoBaixado: arquivoBaixado);

      await _service.abrirInstalador(arquivoBaixado);

      // O instalador nativo assumiu a tela — volta ao estado ocioso para
      // que qualquer diálogo da UI se feche sozinho.
      state = const AppUpdateControllerState();
    } on AppUpdateDownloadCanceladoException {
      state = AppUpdateControllerState(fase: AppUpdateFase.disponivel, manifesto: manifesto, entradaAbi: entradaAbi);
    } catch (e) {
      state = AppUpdateControllerState(
        fase: AppUpdateFase.erro,
        manifesto: manifesto,
        entradaAbi: entradaAbi,
        erro: e,
      );
    } finally {
      _cancelToken = null;
    }
  }

  /// Cancela o download em andamento — sem efeito se não houver nenhum.
  /// Nunca cancela uma verificação de manifesto (rápida demais para
  /// justificar cancelamento).
  void cancelarDownload() {
    _cancelToken?.cancelar();
  }

  /// Descarta qualquer estado não-ocioso sem baixar nada (ex.: usuário
  /// fechou o diálogo em "Agora não"). Sem efeito durante um download em
  /// andamento — use [cancelarDownload] primeiro.
  void dispensar() {
    if (state.fase == AppUpdateFase.baixando) return;
    state = const AppUpdateControllerState();
  }
}
