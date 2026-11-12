import '../../notificacoes/domain/app_notification.dart';
import 'app_update_manifest.dart';

/// Prefixo dos ids/eventIds gerados por [idNotificacaoAtualizacaoLocal] —
/// usado também por [ehIdNotificacaoAtualizacaoLocal] para decidir, sem
/// depender de nenhum estado extra, se um id pertence à notificação LOCAL
/// de atualização (nunca ao Supabase) ou a uma notificação administrativa.
const String _prefixoId = 'local-update-';

/// Id/eventId DETERMINÍSTICO a partir do `versionCode` oferecido — nunca
/// aleatório, para que checar a mesma versão disponível mais de uma vez
/// (ex.: a cada abertura do app, antes de o usuário atualizar) nunca crie
/// uma segunda notificação para a mesma versão (ver
/// `AppUpdateNotificationLocalStore.salvarOuAtualizar`).
String idNotificacaoAtualizacaoLocal(int versionCode) => '$_prefixoId$versionCode';

/// `true` só para ids gerados por [idNotificacaoAtualizacaoLocal] — ponto
/// único usado por `NotificacoesController` para decidir se
/// `marcarComoLida`/afins devem ir para o `AppUpdateNotificationLocalStore`
/// (shared_preferences) em vez do `AppNotificationRepository` (Supabase),
/// sem precisar carregar a notificação local de novo só para comparar.
bool ehIdNotificacaoAtualizacaoLocal(String id) => id.startsWith(_prefixoId);

/// Extrai o `versionCode` de volta de um id gerado por
/// [idNotificacaoAtualizacaoLocal] — usado por
/// `AppUpdateNotificationLocalStore.resolverSeVersaoAlcancada` para comparar
/// contra o `versionCode` instalado sem guardar um segundo campo redundante
/// (o id JÁ é a única fonte de verdade da versão a que esta notificação se
/// refere). `null` para qualquer id que não siga o formato esperado
/// (fail-safe: nunca lança).
int? versionCodeDaNotificacaoLocal(String id) {
  if (!ehIdNotificacaoAtualizacaoLocal(id)) return null;
  return int.tryParse(id.substring(_prefixoId.length));
}

/// Monta a [AppNotification] LOCAL de "atualização disponível" a partir do
/// manifesto/entrada de ABI JÁ escolhidos pelo `AppUpdateController` (nunca
/// recalcula essa decisão aqui — mesma ABI/versionCode que mandam abrir o
/// diálogo de atualização, ver `AppUpdateController.verificar`).
///
/// `alvoUsuarioId` fica vazio de propósito: diferente das notificações
/// administrativas (`acessoSolicitado`/`acessoReenviado`), esta não aponta
/// para nenhum usuário-alvo — o toque nela (ver `NotificationPanel`) abre o
/// fluxo de atualização, não uma tela de usuário.
AppNotification criarNotificacaoAtualizacaoLocal({
  required AppUpdateManifest manifesto,
  required AppUpdateAbiEntry entradaAbi,
  DateTime? agora,
}) {
  final id = idNotificacaoAtualizacaoLocal(entradaAbi.versionCode);
  final notas = manifesto.releaseNotes;
  final corpo = notas == null || notas.isEmpty
      ? 'Versão ${manifesto.version} disponível para instalação.'
      : 'Versão ${manifesto.version} disponível para instalação. $notas';

  return AppNotification(
    id: id,
    eventId: id,
    tipo: TipoNotificacao.atualizacaoDisponivel,
    titulo: 'Atualização disponível',
    corpo: corpo,
    alvoUsuarioId: '',
    criadaEm: agora ?? DateTime.now(),
  );
}
