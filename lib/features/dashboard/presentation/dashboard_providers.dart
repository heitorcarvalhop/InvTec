import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/diagnostico/desempenho.dart';
import '../../administracao/data/usuario_admin_repository_supabase.dart';
import '../../auth/domain/profile.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../auth/presentation/current_permissions_controller.dart';
import '../../notificacoes/data/app_notification_repository_supabase.dart';
import '../data/dashboard_repository_supabase.dart';
import '../domain/dashboard_distribuicoes.dart';
import '../domain/dashboard_kpis.dart';
import '../domain/movimentacao_resumo.dart';

/// Carrega só as contagens cuja permissão o usuário atual tem — nunca
/// dispara a consulta de uma contagem que ele não pode ver (seção 19 do
/// pedido: "não carregar... não apenas esconder depois de consultar").
/// `autoDispose` para não manter números obsoletos em memória ao sair do
/// Dashboard.
final dashboardKpisProvider = FutureProvider.autoDispose<DashboardKpis>((ref) async {
  final permissoes = ref.watch(currentPermissionsControllerProvider).value;
  bool pode(String chave) => permissoes?.hasPermission(chave) ?? false;

  final repository = ref.watch(dashboardRepositoryProvider);
  final trintaDiasAtras = DateTime.now().subtract(const Duration(days: 30));

  final futures = <String, Future<int>>{};
  if (pode('patrimonio.view')) futures['patrimonios'] = repository.contarPatrimonios();
  if (pode('setor.view')) futures['setores'] = repository.contarSetoresAtivos();
  if (pode('localizacao.view')) futures['localizacoes'] = repository.contarLocalizacoesAtivas();
  if (pode('tipo_patrimonio.view')) futures['tipos'] = repository.contarTiposAtivos();
  if (pode('movimentacao.view')) {
    futures['movimentacoes30d'] = repository.contarMovimentacoesDesde(trintaDiasAtras);
  }

  final chaves = futures.keys.toList();
  final valores = await Future.wait(futures.values);
  final porChave = Map<String, int>.fromIterables(chaves, valores);

  return DashboardKpis(
    totalPatrimonios: porChave['patrimonios'],
    totalSetores: porChave['setores'],
    totalLocalizacoes: porChave['localizacoes'],
    totalTipos: porChave['tipos'],
    movimentacoesUltimos30Dias: porChave['movimentacoes30d'],
  );
});

/// `null` quando o usuário não tem `patrimonio.view` — a seção inteira
/// (setor/tipo/localização) fica oculta, nunca consultada.
final dashboardDistribuicoesProvider = FutureProvider.autoDispose<DashboardDistribuicoes?>((ref) async {
  final pode = ref.watch(currentPermissionsControllerProvider).value?.hasPermission('patrimonio.view') ?? false;
  if (!pode) return null;
  // Outro usuário no mesmo aparelho nunca reaproveita a leitura do anterior.
  ref.watch(authControllerProvider.select((a) => a.value?.profile?.id));

  // Esta era a leitura MAIS CARA do app (todas as linhas de `patrimonios` em ~12 requisições, ~4,8 MB com 11,4 mil
  // bens) e era refeita a cada vez que a pessoa voltava ao Dashboard. Com o RPC `dashboard_distribuicoes` aplicado no
  // servidor vira UMA chamada de poucos KB; sem o RPC o repositório cai para a leitura paginada (ver
  // `DashboardRepositorySupabase.carregarDistribuicoes`). Em ambos os casos o resultado é mantido por
  // [dashboardDistribuicoesValidade]; passado esse prazo, na PRÓXIMA visita o provedor se recarrega sozinho
  // (mostrando o valor anterior enquanto atualiza). Cadastro, importação e movimentação continuam chamando
  // `ref.invalidate`, que recarrega na hora; o botão "Tentar novamente" também.
  final relogio = ref.read(dashboardRelogioProvider);
  final carregadoEm = relogio();
  final link = ref.keepAlive();
  ref.onResume(() {
    if (relogio().difference(carregadoEm) <= dashboardDistribuicoesValidade) {
      Desempenho.contar('dashboard.cache: reaproveitado (sem rede)');
      return;
    }
    Desempenho.contar('dashboard.cache: expirado (recarrega)');
    // `invalidateSelf` não pode ser chamado de dentro do próprio callback de ciclo de vida.
    Future.microtask(() {
      if (ref.mounted) ref.invalidateSelf();
    });
  });

  final repository = ref.watch(dashboardRepositoryProvider);
  try {
    // Tempo TOTAL da carga sem cache (rede + interpretação), com o RPC ou com o fallback paginado.
    return await Desempenho.medir('dashboard.carga sem cache (total)', repository.carregarDistribuicoes);
  } catch (_) {
    link.close(); // falha nunca fica guardada: a próxima visita tenta de novo
    rethrow;
  }
});

/// Por quanto tempo a distribuição por setor/tipo/local é reaproveitada ao voltar ao Dashboard.
const dashboardDistribuicoesValidade = Duration(minutes: 5);

/// Relógio do cache do Dashboard (substituível em testes).
final dashboardRelogioProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// `null` quando o usuário não tem `movimentacao.view` — o painel
/// "Movimentações recentes" fica oculto, nunca consultado.
final dashboardMovimentacoesRecentesProvider = FutureProvider.autoDispose<List<MovimentacaoResumo>?>((ref) async {
  final pode = ref.watch(currentPermissionsControllerProvider).value?.hasPermission('movimentacao.view') ?? false;
  if (!pode) return null;

  final repository = ref.watch(dashboardRepositoryProvider);
  return repository.listarMovimentacoesRecentes();
});

/// Pendências administrativas resumidas (seção "Atenção"). Mesmo critério
/// já usado para o sino de notificações no shell (`profile.perfil ==
/// ProfilePerfil.admin`, nunca uma permissão granular — notificações
/// administrativas ainda não se estendem a outros perfis): `null` para
/// qualquer perfil que não seja ADMIN, e a seção fica oculta.
class DashboardAtencaoAdmin {
  const DashboardAtencaoAdmin({
    required this.solicitacoesPendentes,
    required this.notificacoesNaoLidas,
  });

  final int solicitacoesPendentes;
  final int notificacoesNaoLidas;

  bool get temAlgo => solicitacoesPendentes > 0 || notificacoesNaoLidas > 0;
}

final dashboardAtencaoAdminProvider = FutureProvider.autoDispose<DashboardAtencaoAdmin?>((ref) async {
  final perfil = ref.watch(authControllerProvider).value?.profile?.perfil;
  if (perfil != ProfilePerfil.admin) return null;

  final usuarioAdminRepository = ref.watch(usuarioAdminRepositoryProvider);
  final notificationRepository = ref.watch(appNotificationRepositoryProvider);

  // Disparadas juntas (sem `await` entre as duas chamadas) para rodar em
  // paralelo — nunca uma consulta esperando a outra terminar.
  final pendentesFuture = usuarioAdminRepository.listar(status: ProfileAccessStatus.pending);
  final naoLidasFuture = notificationRepository.contarNaoLidas();

  final pendentes = await pendentesFuture;
  final naoLidas = await naoLidasFuture;

  return DashboardAtencaoAdmin(
    solicitacoesPendentes: pendentes.length,
    notificacoesNaoLidas: naoLidas,
  );
});
