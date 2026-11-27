import 'package:flutter/material.dart';

import '../../features/auth/domain/profile.dart';

class NavigationItem {
  const NavigationItem({
    required this.route,
    required this.label,
    required this.icon,
    this.perfisPermitidos,
  });

  final String route;
  final String label;
  final IconData icon;

  /// `null` = visível para qualquer perfil ativo. Isto é só controle
  /// visual: a autorização real continua em RLS/RPCs no banco.
  final List<ProfilePerfil>? perfisPermitidos;

  bool visivelPara(ProfilePerfil perfil) {
    return perfisPermitidos == null || perfisPermitidos!.contains(perfil);
  }

  /// A rota atual é esta própria rota, ou uma página filha dela (ex.:
  /// `/patrimonios/novo` continua marcando "Patrimônios" como ativa na
  /// navegação) — evita a sidebar/drawer ficarem sem nenhum item destacado
  /// ao entrar em uma subpágina.
  bool ativoPara(String currentRoute) {
    return currentRoute == route || currentRoute.startsWith('$route/');
  }
}

const navigationItems = [
  NavigationItem(
    route: '/dashboard',
    label: 'Dashboard',
    icon: Icons.dashboard_outlined,
  ),
  NavigationItem(
    route: '/patrimonios',
    label: 'Patrimônios',
    icon: Icons.inventory_2_outlined,
  ),
  NavigationItem(
    route: '/movimentacoes',
    label: 'Movimentações',
    icon: Icons.swap_horiz_outlined,
  ),
  NavigationItem(
    route: '/inventario',
    label: 'Inventário',
    icon: Icons.fact_check_outlined,
  ),
  NavigationItem(
    route: '/setores',
    label: 'Setores',
    icon: Icons.apartment_outlined,
  ),
  NavigationItem(
    route: '/administracao/usuarios',
    label: 'Administração',
    icon: Icons.admin_panel_settings_outlined,
    perfisPermitidos: [ProfilePerfil.admin],
  ),
];

const configuracoesItem = NavigationItem(
  route: '/configuracoes',
  label: 'Configurações',
  icon: Icons.settings_outlined,
);

List<NavigationItem> navigationItemsFor(ProfilePerfil perfil) {
  return navigationItems.where((item) => item.visivelPara(perfil)).toList();
}
