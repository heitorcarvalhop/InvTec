import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../auth/domain/profile.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../auth/presentation/current_permissions_controller.dart';

/// Chave da permissão granular da posse — distinta de
/// `patrimonio.ajuste_direto` (ajuste administrativo de gerência/local).
const permissaoAlterarPosse = 'patrimonio.alterar_posse';

bool _perfilPodeAlterarPosse(ProfilePerfil? perfil) =>
    perfil == ProfilePerfil.admin ||
    perfil == ProfilePerfil.gestor ||
    perfil == ProfilePerfil.operador;

/// Dupla trava (espelha a RPC): perfil ADMIN/GESTOR/OPERADOR E permissão
/// `patrimonio.alterar_posse`. CONSULTA nunca — nem com override concedido.
/// Fail closed enquanto perfil/permissões carregam. Só UX: o servidor
/// revalida sempre (`alterar_posse_patrimonio`).
extension PossePermissaoWidgetRef on WidgetRef {
  bool get podeAlterarPosse {
    final perfil = watch(authControllerProvider).value?.profile?.perfil;
    return _perfilPodeAlterarPosse(perfil) &&
        hasPermission(permissaoAlterarPosse);
  }
}
