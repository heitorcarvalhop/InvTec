import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../atualizacao/data/app_update_notification_local_store.dart';
import '../../atualizacao/domain/app_update_notification_local.dart';
import '../../auth/domain/auth_status.dart';
import '../../auth/domain/profile.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/app_notification_repository_supabase.dart';
import '../domain/app_notification.dart';

final notificacoesControllerProvider =
    AsyncNotifierProvider<NotificacoesController, NotificacoesState>(NotificacoesController.new);

class NotificacoesState {
  const NotificacoesState({required this.recentes, required this.naoLidas});

  const NotificacoesState.vazio() : this(recentes: const [], naoLidas: 0);

  final List<AppNotification> recentes;
  final int naoLidas;
}

/// Combina duas fontes bem diferentes numa única central:
///
/// 1. ADMINISTRATIVA (Supabase, tabela `notifications` + Realtime) — só
///    existe de verdade para ADMIN ativo; para qualquer outro perfil,
///    `recentes`/`naoLidas` nunca incluem nada desta fonte (nem o
///    repositório nem o canal Realtime são tocados — ver `build` abaixo).
/// 2. LOCAL (notificação de "atualização Android disponível",
///    `AppUpdateNotificationLocalStore`/`shared_preferences`) — SEMPRE
///    calculada, para QUALQUER perfil autenticado, sem nenhum gate de
///    ADMIN: nunca uma linha no Supabase (vazaria o aviso Android para
///    usuários Windows), só o armazenamento local do próprio aparelho.
///
/// O antigo "vazio administrativo" (usuário não-ADMIN) virou "só a parte
/// LOCAL, sem a parte administrativa" — nunca mais literalmente vazio só
/// por não ser ADMIN (achado de QA: antes disso, a central inteira era
/// efetivamente ADMIN-only; ver também `AppShell`, que agora mostra o sino
/// para qualquer perfil ativo, não só ADMIN).
///

/// Observa `authControllerProvider` via `ref.read` + `ref.listen` — NUNCA
/// `ref.watch` — mesmo padrão (e mesmo motivo) de
/// `SeiConclusaoLoteController`: `ref.watch` recriaria este `build()` a
/// CADA transição assíncrona do provider de auth (inclusive o próprio
/// carregamento inicial dele, antes de resolver), não só quando o usuário
/// resolvido realmente muda — e, combinado com a assinatura Realtime aberta
/// dentro de `build()`, isso é terreno fértil para o tipo de problema de
/// reentrância documentado no projeto (ver nota sobre o "ReplaySubject
/// gotcha" do gotrue). `ref.listen` só invalida quando a identidade/perfil
/// do usuário resolvido de fato muda — login, logout e troca de usuário
/// recriam este notifier (a subscription Realtime da sessão anterior é
/// sempre cancelada via `ref.onDispose` antes da nova rodar), mas um
/// refresh trivial do MESMO usuário não.
///
/// Infraestrutura administrativa (repositório + canal Realtime) só é
/// inicializada quando o profile atual é ADMIN **E** a conta está
/// `ACTIVE` — chegar a este `build` com qualquer outra combinação devolve
/// estado vazio sem abrir nada. Desde a Etapa 5, [AuthStatus.profile] fica
/// preenchido também em PENDING/REJECTED/BLOCKED (não é mais exclusivo de
/// ACTIVE) — por isso a comparação abaixo precisa incluir `status` além de
/// `perfil`/`id`: um ADMIN que é bloqueado continua com `perfil == admin` e
/// o mesmo `id`, então sem checar `status` este controller nunca invalidaria
/// a si mesmo, deixando a assinatura Realtime de `notifications` da sessão
/// anterior "pendurada" (sem efeito de segurança — a RLS `notifications_select`
/// já exige `has_perfil('ADMIN')`, que por sua vez exige `access_status =
/// 'ACTIVE'` — mas uma inconsistência de lógica real; achado da revisão de
/// QA da Etapa 5).
class NotificacoesController extends AsyncNotifier<NotificacoesState> {
  StreamSubscription<void>? _subscription;
  String? _profileIdConhecido;
  bool _eraAdminAtivoConhecido = false;

  @override
  Future<NotificacoesState> build() async {
    ref.onDispose(() => _subscription?.cancel());

    final authStatus = ref.read(authControllerProvider).value;
    final profile = authStatus?.profile;
    final ehAdminAtivo =
        authStatus?.status == AuthAccountStatus.active && profile?.perfil == ProfilePerfil.admin;
    _profileIdConhecido = profile?.id;
    _eraAdminAtivoConhecido = ehAdminAtivo;

    ref.listen(authControllerProvider, (previous, next) {
      if (!next.hasValue) return; // carregando/erro sem valor — nada a comparar ainda
      final novoStatus = next.value;
      final novoProfile = novoStatus?.profile;
      final novoId = novoProfile?.id;
      final novoEhAdminAtivo =
          novoStatus?.status == AuthAccountStatus.active && novoProfile?.perfil == ProfilePerfil.admin;
      if (novoId == _profileIdConhecido && novoEhAdminAtivo == _eraAdminAtivoConhecido) return;
      _profileIdConhecido = novoId;
      _eraAdminAtivoConhecido = novoEhAdminAtivo;
      ref.invalidateSelf();
    });

    // Parte LOCAL: SEMPRE calculada, para QUALQUER perfil autenticado — a
    // única parte desta central que não exige ADMIN (ver documentação da
    // classe). `ref.watch` aqui não é um problema do tipo "ReplaySubject"
    // (ver nota no topo do arquivo): o provider do store é um `Provider`
    // comum, nunca recriado por eventos externos, então observá-lo nunca
    // causa reentrância.
    final notificacaoLocal = await ref.watch(appUpdateNotificationLocalStoreProvider).listar();
    final locais = notificacaoLocal == null ? const <AppNotification>[] : [notificacaoLocal];

    if (!ehAdminAtivo || profile == null) {
      // "Vazio administrativo": nunca mais literalmente vazio só por não
      // ser ADMIN — a parte LOCAL (se houver notificação de atualização
      // ativa) continua presente. A parte ADMINISTRATIVA (repositório
      // Supabase + Realtime) permanece 100% restrita a ADMIN ativo, sem
      // mudança: nem o repositório nem o canal Realtime são tocados aqui.
      return _combinar(administrativas: const [], locais: locais);
    }

    final repository = ref.watch(appNotificationRepositoryProvider);

    // Fallback explícito (seção 23 do pedido): o Realtime só dispara um
    // refresh — o carregamento inicial (e qualquer reabertura do painel)
    // sempre busca o estado atual do servidor, nunca depende de um evento
    // já ter chegado.
    _subscription = repository.observarMudancas(destinatarioId: profile.id).listen((_) {
      ref.invalidateSelf();
    });

    final recentesFuture = repository.listarRecentes();
    final naoLidasFuture = repository.contarNaoLidas();
    final administrativas = await recentesFuture;
    final naoLidasAdministrativas = await naoLidasFuture;

    return _combinar(
      administrativas: administrativas,
      locais: locais,
      naoLidasAdministrativas: naoLidasAdministrativas,
    );
  }

  /// Mesma lógica de merge+ordenação (mais recente primeiro) de
  /// `mesclarHistoricoPatrimonio` (`lib/features/movimentacoes/domain/
  /// evento_historico_patrimonio.dart`, feature "Ajuste Direto" — só
  /// referência de padrão, não reaproveitada em código, para não acoplar
  /// duas features sem relação). `naoLidas` soma a contagem EXATA do
  /// servidor (`contarNaoLidas`, que pode ir além do que `listarRecentes`
  /// trouxe) com as não lidas da parte local (0 ou 1, nunca mais que uma
  /// notificação local ativa por vez — ver `AppUpdateNotificationLocalStore`).
  NotificacoesState _combinar({
    required List<AppNotification> administrativas,
    required List<AppNotification> locais,
    int naoLidasAdministrativas = 0,
  }) {
    final todas = [...administrativas, ...locais]..sort((a, b) => b.criadaEm.compareTo(a.criadaEm));
    final naoLidasLocais = locais.where((n) => !n.lida).length;
    return NotificacoesState(recentes: todas, naoLidas: naoLidasAdministrativas + naoLidasLocais);
  }

  /// A notificação LOCAL de atualização tem seu PRÓPRIO caminho de "marcar
  /// como lida" (`AppUpdateNotificationLocalStore`/shared_preferences) —
  /// nunca chama o repositório Supabase para um [id] que não existe lá
  /// (ver [ehIdNotificacaoAtualizacaoLocal]). As notificações
  /// administrativas continuam exatamente como antes.
  Future<void> marcarComoLida(String id) async {
    if (ehIdNotificacaoAtualizacaoLocal(id)) {
      await ref.read(appUpdateNotificationLocalStoreProvider).marcarComoLida(id);
    } else {
      await ref.read(appNotificationRepositoryProvider).marcarComoLida(id);
    }
    ref.invalidateSelf();
    await future;
  }

  /// Marca como lidas tanto as administrativas (só quando ADMIN ativo —
  /// nunca chama o repositório Supabase fora disso, preservando o
  /// comportamento exato de antes para quem não é ADMIN) quanto a
  /// notificação local de atualização, se houver uma ativa.
  Future<void> marcarTodasComoLidas() async {
    if (_eraAdminAtivoConhecido) {
      await ref.read(appNotificationRepositoryProvider).marcarTodasComoLidas();
    }
    final localStore = ref.read(appUpdateNotificationLocalStoreProvider);
    final local = await localStore.listar();
    if (local != null) {
      await localStore.marcarComoLida(local.id);
    }
    ref.invalidateSelf();
    await future;
  }

  /// Revalida a partir do servidor — usado ao abrir o painel, para nunca
  /// depender só de um evento Realtime já ter chegado.
  Future<void> recarregar() async {
    ref.invalidateSelf();
    await future;
  }
}
