import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/auth/presentation/auth_controller.dart';
import 'package:invtec/features/auth/presentation/current_permissions_controller.dart';
import 'package:invtec/features/dashboard/data/dashboard_repository_supabase.dart';
import 'package:invtec/features/dashboard/domain/dashboard_distribuicoes.dart';
import 'package:invtec/features/dashboard/presentation/dashboard_providers.dart';
import 'package:invtec/features/patrimonios/data/patrimonio_repository_supabase.dart';
import 'package:invtec/features/patrimonios/presentation/patrimonios_controller.dart';

import '../auth/fake_auth_repository.dart';
import '../auth/fake_permissions_repository.dart';
import '../patrimonios/fake_patrimonio_repository.dart';
import 'fake_dashboard_repository.dart';

/// Conta quantas vezes a leitura CARA (todas as linhas de patrimônios) é pedida ao servidor.
class _RepoContador extends FakeDashboardRepository {
  int distribuicoesLidas = 0;
  bool falhar = false;

  @override
  Future<DashboardDistribuicoes> carregarDistribuicoes() async {
    distribuicoesLidas++;
    if (falhar) throw Exception('rede');
    return super.carregarDistribuicoes();
  }
}

void main() {
  late _RepoContador repo;
  late DateTime agora;
  late ProviderContainer c;
  late FakeAuthRepository auth;

  Future<void> iniciar() async {
    auth = FakeAuthRepository(
      initialUserId: 'u1',
      profileResolver: (_) => Profile(
        id: 'u1', nome: 'Admin', perfil: ProfilePerfil.admin, ativo: true,
        criadoEm: DateTime(2026), atualizadoEm: DateTime(2026),
        accessStatus: ProfileAccessStatus.active, rejectionCount: 0,
      ),
    );
    addTearDown(auth.dispose);
    c = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(auth),
      permissionsRepositoryProvider.overrideWithValue(FakePermissionsRepository.paraPerfil(ProfilePerfil.admin)),
      dashboardRepositoryProvider.overrideWithValue(repo),
      patrimonioRepositoryProvider.overrideWithValue(FakePatrimonioRepository()),
      dashboardRelogioProvider.overrideWithValue(() => agora),
    ]);
    addTearDown(c.dispose);
    c.listen(authControllerProvider, (_, _) {});
    await c.read(authControllerProvider.future);
    c.listen(currentPermissionsControllerProvider, (_, _) {});
    await c.read(currentPermissionsControllerProvider.future);
  }

  /// "Visitar o Dashboard": assina o provedor, espera o valor e sai (como o widget ao ser desmontado).
  Future<void> visitar() async {
    final sub = c.listen(dashboardDistribuicoesProvider, (_, _) {});
    await c.read(dashboardDistribuicoesProvider.future);
    sub.close();
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() {
    repo = _RepoContador();
    agora = DateTime(2026, 11, 1, 9);
  });

  test('voltar ao Dashboard várias vezes dentro da validade NÃO refaz a leitura de todos os patrimônios', () async {
    await iniciar();
    for (var i = 0; i < 6; i++) {
      await visitar();
      agora = agora.add(const Duration(seconds: 20));
    }
    expect(repo.distribuicoesLidas, 1, reason: '6 visitas em 2 min = 1 leitura (antes: 6)');
  });

  test('passada a validade, a PRÓXIMA visita recarrega (mantendo o valor anterior enquanto atualiza)', () async {
    await iniciar();
    await visitar();
    agora = agora.add(dashboardDistribuicoesValidade + const Duration(seconds: 1));
    final sub = c.listen(dashboardDistribuicoesProvider, (_, _) {});
    await c.read(dashboardDistribuicoesProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(repo.distribuicoesLidas, 2);
    sub.close();
  });

  test('invalidar (cadastro/importação/movimentação/tentar de novo) recarrega na hora, mesmo dentro da validade', () async {
    await iniciar();
    await visitar();
    c.invalidate(dashboardDistribuicoesProvider);
    await visitar();
    expect(repo.distribuicoesLidas, 2);
  });

  test('falha NÃO fica guardada: sem ninguém olhando o provedor é descartado e a visita seguinte tenta de novo', () async {
    repo.falhar = true;
    await iniciar();
    final sub = c.listen(dashboardDistribuicoesProvider, (_, _) {});
    await Future<void>.delayed(const Duration(milliseconds: 100)); // 1ª tentativa falhou (a nova tentativa automática só vem em 200 ms)
    sub.close();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(repo.distribuicoesLidas, 1, reason: 'descartado: nada continua tentando em segundo plano');
    repo.falhar = false;
    await visitar();
    expect(repo.distribuicoesLidas, 2);
  });

  test('cadastrar um patrimônio invalida o cache: a próxima visita relê (mesmo dentro da validade)', () async {
    await iniciar();
    await visitar();
    await c.read(patrimoniosControllerProvider.notifier).cadastrar(tipoId: 't1', destinoId: 's1');
    await visitar();
    expect(repo.distribuicoesLidas, 2);
  });

  test('troca de usuário no mesmo aparelho NUNCA reaproveita a leitura do anterior', () async {
    await iniciar();
    await visitar();
    await visitar();
    expect(repo.distribuicoesLidas, 1);
    await auth.signOut();
    await c.read(authControllerProvider.future);
    await auth.signIn(email: 'outro@x.com', password: 'x'); // o fake entra como 'fake-user-id' (outro perfil)
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await c.read(authControllerProvider.future);
    await c.read(currentPermissionsControllerProvider.future);
    await visitar();
    expect(repo.distribuicoesLidas, 2, reason: 'outro usuário = nova leitura, nunca o cache do anterior');
  });
}
