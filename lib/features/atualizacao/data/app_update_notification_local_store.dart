import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../notificacoes/domain/app_notification.dart';
import '../domain/app_update_notification_local.dart';

/// Chave usada no armazenamento local do dispositivo (nunca no Supabase) —
/// mesma convenção de prefixo de `SidebarController`/`ThemeModeController`.
const String _prefsKey = 'invtec.app_update_notification';

/// Persistência 100% LOCAL (shared_preferences) da notificação de
/// "atualização disponível" — NUNCA grava nem lê nada no Supabase (ver
/// `TipoNotificacao.atualizacaoDisponivel`: uma linha ali vazaria o aviso
/// Android para usuários Windows, que compartilham a mesma tabela
/// `notifications`).
///
/// Decisão de design: só existe UMA notificação de atualização ativa por
/// vez — um único slot no `shared_preferences` (`_prefsKey`), nunca uma
/// lista. Quando uma versão NOVA aparece (um `versionCode` diferente do
/// que já estava salvo), ela sempre SUBSTITUI a anterior (resolvida ou
/// não) — nunca acumula duas notificações de update diferentes
/// simultaneamente; isso seria ruído (o usuário só precisa saber da versão
/// mais recente disponível, nunca de uma cadeia histórica de versões que
/// já foram superadas por outra oferta mais nova).
class AppUpdateNotificationLocalStore {
  AppUpdateNotificationLocalStore({Future<SharedPreferences> Function()? obterPrefs})
    : _obterPrefs = obterPrefs ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _obterPrefs;

  /// A notificação local atual, se houver (resolvida ou não) — `null`
  /// quando nunca houve nenhuma ou a última foi removida/resolvida. Nunca
  /// lança por um valor corrompido no `shared_preferences` (fail-safe: cai
  /// para `null`, como se não houvesse nenhuma).
  Future<AppNotification?> listar() async {
    final prefs = await _obterPrefs();
    return _ler(prefs);
  }

  /// Grava [notificacao] como a notificação de atualização ativa — SE
  /// ainda não existir uma entrada NÃO RESOLVIDA para o MESMO
  /// `versionCode`/id: nesse caso (mesma versão já notificada e ainda não
  /// resolvida), é um no-op de propósito, para nunca "resetar"
  /// `criadaEm`/`lidaEm` a cada verificação silenciosa repetida (ex. a cada
  /// abertura do app enquanto o usuário não atualiza). Qualquer outro caso
  /// (nenhuma notificação salva ainda, uma salva para uma versão
  /// DIFERENTE, ou uma já resolvida) grava [notificacao] por cima,
  /// substituindo a anterior.
  Future<void> salvarOuAtualizar(AppNotification notificacao) async {
    final prefs = await _obterPrefs();
    final atual = _ler(prefs);
    if (atual != null && atual.id == notificacao.id && !atual.resolvida) {
      return;
    }
    await prefs.setString(_prefsKey, jsonEncode(_paraJson(notificacao)));
  }

  /// Idempotente: sem efeito se [id] não for o da notificação atual, ou se
  /// ela já estiver lida.
  Future<void> marcarComoLida(String id) async {
    final prefs = await _obterPrefs();
    final atual = _ler(prefs);
    if (atual == null || atual.id != id || atual.lida) return;
    await prefs.setString(_prefsKey, jsonEncode(_paraJson(_comLidaEm(atual, DateTime.now()))));
  }

  /// Idempotente: sem efeito se [id] não for o da notificação atual, ou se
  /// ela já estiver resolvida.
  Future<void> marcarComoResolvida(String id) async {
    final prefs = await _obterPrefs();
    final atual = _ler(prefs);
    if (atual == null || atual.id != id || atual.resolvida) return;
    await prefs.setString(_prefsKey, jsonEncode(_paraJson(_comResolvidaEm(atual, DateTime.now()))));
  }

  /// Remove a notificação atual — sem efeito se [id] não for o dela (nunca
  /// remove a notificação de uma versão diferente da pedida).
  Future<void> remover(String id) async {
    final prefs = await _obterPrefs();
    final atual = _ler(prefs);
    if (atual == null || atual.id != id) return;
    await prefs.remove(_prefsKey);
  }

  /// Chamado no MESMO momento em que `AppUpdateController.verificar` já
  /// obtém a versão instalada (nunca uma segunda fonte de verdade sobre
  /// isso): se a notificação local ativa referir-se a um `versionCode` já
  /// alcançado (`<=` o instalado), ela deixa de fazer sentido — a
  /// atualização que ela anunciava já foi aplicada — e é removida
  /// automaticamente. Sem efeito se não houver notificação ativa, se ela
  /// já estiver resolvida, ou se o id não seguir o formato esperado (ver
  /// [versionCodeDaNotificacaoLocal] — fail-safe, nunca lança).
  Future<void> resolverSeVersaoAlcancada({required int buildNumberInstalado}) async {
    final prefs = await _obterPrefs();
    final atual = _ler(prefs);
    if (atual == null || atual.resolvida) return;
    final versionCode = versionCodeDaNotificacaoLocal(atual.id);
    if (versionCode != null && versionCode <= buildNumberInstalado) {
      await prefs.remove(_prefsKey);
    }
  }

  AppNotification? _ler(SharedPreferences prefs) {
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return null;
      return AppNotification.fromJson(json);
    } catch (_) {
      // Valor corrompido/formato antigo incompatível: trata como ausente,
      // nunca quebra o app por isso.
      return null;
    }
  }

  Map<String, dynamic> _paraJson(AppNotification notificacao) => {
    'id': notificacao.id,
    'event_id': notificacao.eventId,
    'tipo': notificacao.tipo,
    'titulo': notificacao.titulo,
    'corpo': notificacao.corpo,
    'alvo_usuario_id': notificacao.alvoUsuarioId,
    'lida_em': notificacao.lidaEm?.toIso8601String(),
    'resolvida_em': notificacao.resolvidaEm?.toIso8601String(),
    'criado_em': notificacao.criadaEm.toIso8601String(),
  };

  AppNotification _comLidaEm(AppNotification notificacao, DateTime quando) => AppNotification(
    id: notificacao.id,
    eventId: notificacao.eventId,
    tipo: notificacao.tipo,
    titulo: notificacao.titulo,
    corpo: notificacao.corpo,
    alvoUsuarioId: notificacao.alvoUsuarioId,
    lidaEm: quando,
    resolvidaEm: notificacao.resolvidaEm,
    criadaEm: notificacao.criadaEm,
  );

  AppNotification _comResolvidaEm(AppNotification notificacao, DateTime quando) => AppNotification(
    id: notificacao.id,
    eventId: notificacao.eventId,
    tipo: notificacao.tipo,
    titulo: notificacao.titulo,
    corpo: notificacao.corpo,
    alvoUsuarioId: notificacao.alvoUsuarioId,
    lidaEm: notificacao.lidaEm,
    resolvidaEm: quando,
    criadaEm: notificacao.criadaEm,
  );
}

final appUpdateNotificationLocalStoreProvider = Provider<AppUpdateNotificationLocalStore>(
  (ref) => AppUpdateNotificationLocalStore(),
);
