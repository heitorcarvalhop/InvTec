import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_info_provider.dart';
import '../../../core/shell/widgets/theme_toggle_button.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/page_header.dart';
import '../../atualizacao/presentation/app_update_controller.dart';
import '../../atualizacao/presentation/widgets/app_update_listener.dart';

/// Configurações do InvTec. Por ora só a seção "Aparência" — o mesmo
/// estado de tema controlado pelo botão do header (nenhuma lógica
/// duplicada, ambos leem/escrevem [themeModeControllerProvider]).
class ConfiguracoesPage extends ConsumerWidget {
  const ConfiguracoesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppUpdateListener(child: _buildConteudo(context, ref));
  }

  Widget _buildConteudo(BuildContext context, WidgetRef ref) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSpacing.contentMaxWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const InvTecPageHeader(
              title: 'Configurações',
              subtitle: 'Preferências do sistema e da sua conta.',
            ),
            const SizedBox(height: AppSpacing.lg),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Aparência', style: AppTypography.cardTitle(context)),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Escolha entre o tema claro ou escuro. A preferência fica salva '
                      'neste dispositivo e é aplicada assim que o InvTec é aberto.',
                      style: AppTypography.auxiliary(context),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    Text('Tema', style: AppTypography.label(context)),
                    const SizedBox(height: AppSpacing.sm),
                    const ThemeToggleButton(),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            const _SobreCard(),
          ],
        ),
      ),
    );
  }
}

class _SobreCard extends ConsumerWidget {
  const _SobreCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appInfo = ref.watch(appInfoProvider);
    // Acessível a qualquer perfil autenticado — nenhuma checagem de
    // permissão/perfil aqui, de propósito: verificar a versão instalada
    // não é uma operação administrativa.
    final updateState = ref.watch(appUpdateControllerProvider);
    final updateController = ref.read(appUpdateControllerProvider.notifier);
    final verificando = updateState.fase == AppUpdateFase.verificando;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Sobre', style: AppTypography.cardTitle(context)),
            const SizedBox(height: AppSpacing.xs),
            appInfo.when(
              data: (info) => Text(
                '${info.appName} — Versão ${info.version}',
                style: AppTypography.auxiliary(context),
              ),
              loading: () => Text(
                'Carregando versão...',
                style: AppTypography.auxiliary(context),
              ),
              error: (_, _) => Text(
                'Não foi possível obter a versão instalada.',
                style: AppTypography.auxiliary(context),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            OutlinedButton.icon(
              // `emAndamento` também cobre "baixando" — evita um segundo
              // disparo manual enquanto um download já está em andamento
              // (ex.: usuário reabre Configurações durante o download).
              onPressed: updateState.emAndamento ? null : () => updateController.verificar(),
              icon: verificando
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.system_update_rounded, size: 18),
              label: Text(verificando ? 'Verificando...' : 'Verificar atualizações'),
            ),
          ],
        ),
      ),
    );
  }
}
