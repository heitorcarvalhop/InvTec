import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../auth/domain/profile.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../auth/presentation/current_permissions_controller.dart';

/// Chave da permissão granular do ajuste direto (individual e em lote).
const permissaoAjusteDireto = 'patrimonio.ajuste_direto';

/// Dupla trava do ajuste direto (individual e em lote): perfil ADMIN ativo E
/// a permissão granular `patrimonio.ajuste_direto`. Um GESTOR/OPERADOR/
/// CONSULTA com a permissão concedida por override individual continua
/// bloqueado. Fail closed enquanto perfil/permissões carregam. Primeira
/// camada de UX: o servidor revalida sempre (RPCs `ajustar_patrimonio_admin`
/// e `ajustar_patrimonios_admin_lote`).
extension AjusteDiretoPermissaoWidgetRef on WidgetRef {
  /// Reativa (usa `watch`) — para `build()`.
  bool get podeAjusteDireto {
    final perfil = watch(authControllerProvider).value?.profile?.perfil;
    return perfil == ProfilePerfil.admin &&
        hasPermission(permissaoAjusteDireto);
  }
}

/// Leitura SÍNCRONA (sem `watch`) para controllers — mesma regra de
/// [AjusteDiretoPermissaoWidgetRef.podeAjusteDireto].
bool sessaoPodeAjusteDireto(Ref ref) {
  final perfil = ref.read(authControllerProvider).value?.profile?.perfil;
  final temPermissao =
      ref
          .read(currentPermissionsControllerProvider)
          .value
          ?.hasPermission(permissaoAjusteDireto) ??
      false;
  return perfil == ProfilePerfil.admin && temPermissao;
}
