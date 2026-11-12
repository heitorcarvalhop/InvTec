import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../app_update_controller.dart';
import '../app_update_error_text.dart';

/// Mostra o diálogo de atualização — único ponto de entrada; nunca
/// construído diretamente fora daqui, para garantir que o
/// `barrierDismissible: false` (o usuário sempre decide por um botão
/// explícito, nunca tocando fora) seja consistente em toda a aplicação.
Future<void> mostrarDialogoAtualizacao(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const AppUpdateDialog(),
  );
}

String _formatarBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return '';
  final mb = bytes / (1024 * 1024);
  return '${mb.toStringAsFixed(1)} MB';
}

/// Diálogo único para todo o fluxo de atualização: oferta → progresso →
/// erro. Nunca fecha por si só, exceto quando o `AppUpdateController` volta
/// para [AppUpdateFase.ocioso] (download cancelado por completo/dispensado,
/// ou instalador já aberto com sucesso) — todos os botões aqui só mudam o
/// estado do controller, nunca chamam `Navigator.pop` diretamente, para
/// nunca fechar o diálogo duas vezes.
class AppUpdateDialog extends ConsumerWidget {
  const AppUpdateDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<AppUpdateControllerState>(appUpdateControllerProvider, (previous, next) {
      if (next.fase == AppUpdateFase.ocioso) {
        final navigator = Navigator.of(context);
        if (navigator.canPop()) navigator.pop();
      }
    });

    final state = ref.watch(appUpdateControllerProvider);
    final controller = ref.read(appUpdateControllerProvider.notifier);
    final manifesto = state.manifesto;

    // Nunca deveria acontecer (o diálogo só é aberto com um manifesto já
    // carregado) — fail-safe: fecha sozinho em vez de mostrar um diálogo
    // vazio sem sentido.
    if (manifesto == null) {
      return const SizedBox.shrink();
    }

    return AlertDialog(
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.system_update_rounded, color: Theme.of(context).colorScheme.primary, size: 22),
          const SizedBox(width: AppSpacing.sm),
          const Flexible(child: Text('Atualização disponível')),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Uma nova versão do InvTec está disponível: ${manifesto.version}.'),
            if (manifesto.releaseNotes != null) ...[
              const SizedBox(height: AppSpacing.md),
              Text(manifesto.releaseNotes!),
            ],
            if (state.fase == AppUpdateFase.baixando) ...[
              const SizedBox(height: AppSpacing.lg),
              LinearProgressIndicator(value: state.progresso),
              const SizedBox(height: AppSpacing.sm),
              Text(
                state.bytesTotais != null
                    ? '${_formatarBytes(state.bytesRecebidos)} / ${_formatarBytes(state.bytesTotais)}'
                    : _formatarBytes(state.bytesRecebidos),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (state.fase == AppUpdateFase.prontoParaInstalar) ...[
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: const [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: AppSpacing.sm),
                  Text('Abrindo o instalador...'),
                ],
              ),
            ],
            if (state.fase == AppUpdateFase.erro) ...[
              const SizedBox(height: AppSpacing.lg),
              Text(
                descreverErroAtualizacao(state.erro),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: _acoes(context, state, controller),
    );
  }

  List<Widget> _acoes(BuildContext context, AppUpdateControllerState state, AppUpdateController controller) {
    switch (state.fase) {
      case AppUpdateFase.baixando:
        return [
          TextButton(onPressed: controller.cancelarDownload, child: const Text('Cancelar')),
        ];
      case AppUpdateFase.prontoParaInstalar:
        return const [];
      case AppUpdateFase.erro:
        return [
          TextButton(onPressed: controller.dispensar, child: const Text('Fechar')),
          FilledButton(onPressed: controller.baixarEInstalar, child: const Text('Tentar novamente')),
        ];
      // Nunca atingido na prática: este diálogo só é aberto pelo
      // `AppUpdateListener` quando a fase é `disponivel` (ver
      // `mostrarDialogoAtualizacao`); `dispositivoIncompativel` é
      // sinalizado por um `SnackBar`, nunca por este diálogo. Caso
      // presente aqui mesmo assim, por segurança (ex. fase mudou enquanto
      // o diálogo ainda estava na tela).
      case AppUpdateFase.dispositivoIncompativel:
        return [
          TextButton(onPressed: controller.dispensar, child: const Text('Fechar')),
        ];
      case AppUpdateFase.disponivel:
      case AppUpdateFase.ocioso:
      case AppUpdateFase.verificando:
      case AppUpdateFase.semAtualizacaoDisponivel:
        return [
          TextButton(onPressed: controller.dispensar, child: const Text('Agora não')),
          FilledButton(onPressed: controller.baixarEInstalar, child: const Text('Atualizar agora')),
        ];
    }
  }
}
