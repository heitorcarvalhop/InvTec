import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/domain/profile.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../auth/presentation/current_permissions_controller.dart';

const permissaoInventarioVer = 'inventario.view';
const permissaoInventarioGerir = 'inventario.manage';
const permissaoInventarioBloqueioGlobal = 'inventario.bloqueio_global';

/// Reflexo, na interface, das regras do banco (as RPCs revalidam SEMPRE).
/// Fail closed enquanto perfil/permissões carregam.
extension InventarioPermissaoWidgetRef on WidgetRef {
  ProfilePerfil? get _perfil => watch(authControllerProvider).value?.profile?.perfil;

  bool get _admin => _perfil == ProfilePerfil.admin;
  bool get _adminOuGestor => _admin || _perfil == ProfilePerfil.gestor;

  bool get podeVerInventario => hasPermission(permissaoInventarioVer);

  /// Abrir campanha, equipe, bloqueio da gerência, suspender/retomar,
  /// revisar divergências: ADMIN/GESTOR com `inventario.manage`.
  bool get podeGerirInventario =>
      _adminOuGestor && hasPermission(permissaoInventarioGerir);

  /// Revisar critérios de inclusão e cancelar campanha: somente ADMIN.
  bool get podeAdministrarInventario =>
      _admin && hasPermission(permissaoInventarioGerir);

  /// Bloqueio GLOBAL exige permissão especial (ADMIN por padrão).
  bool get podeBloqueioGlobalInventario =>
      _adminOuGestor && hasPermission(permissaoInventarioBloqueioGlobal);
}
