import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_update_controller.dart';
import '../app_update_error_text.dart';
import 'app_update_dialog.dart';

/// Ponto único de reação a mudanças do [appUpdateControllerProvider]: abre
/// o diálogo de atualização quando uma fica disponível, e dá feedback por
/// `SnackBar` para o resultado de uma verificação MANUAL sem atualização ou
/// com erro (a verificação silenciosa de inicialização nunca chega nesses
/// dois estados — ver `AppUpdateController.verificar`).
///
/// Basta envolver qualquer página/subárvore com este widget; quando
/// [verificarAoIniciar] é `true`, ele também dispara uma verificação
/// silenciosa assim que é montado (pensado para envolver a tela inicial do
/// app — ver nota de integração no `README`/handback desta feature: por
/// restrição de escopo desta tarefa, a instância com [verificarAoIniciar]
/// `true` ainda não foi conectada a `lib/app/app.dart`/`app_shell.dart`).
class AppUpdateListener extends ConsumerStatefulWidget {
  const AppUpdateListener({super.key, required this.child, this.verificarAoIniciar = false});

  final Widget child;
  final bool verificarAoIniciar;

  @override
  ConsumerState<AppUpdateListener> createState() => _AppUpdateListenerState();
}

class _AppUpdateListenerState extends ConsumerState<AppUpdateListener> {
  /// Evita abrir um segundo diálogo (ou mostrar um `SnackBar` por cima dele)
  /// enquanto o diálogo de atualização já está na tela — nesse caso, o
  /// próprio diálogo mostra qualquer progresso/erro inline.
  bool _dialogoAberto = false;

  @override
  void initState() {
    super.initState();
    if (widget.verificarAoIniciar) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // Nunca bloqueia a tela inicial: dispara e esquece — qualquer
        // resultado (com ou sem atualização, com ou sem erro de rede) é
        // tratado pelo listener abaixo, e erro/sem-atualização nunca
        // aparecem nesta checagem silenciosa.
        unawaited(ref.read(appUpdateControllerProvider.notifier).verificar(silencioso: true));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AppUpdateControllerState>(appUpdateControllerProvider, (previous, next) {
      if (_dialogoAberto) return;

      switch (next.fase) {
        case AppUpdateFase.disponivel:
          _dialogoAberto = true;
          mostrarDialogoAtualizacao(context).whenComplete(() {
            if (mounted) _dialogoAberto = false;
          });
        case AppUpdateFase.semAtualizacaoDisponivel:
          _mostrarSnackBar(context, 'Você já está usando a versão mais recente do InvTec.');
          ref.read(appUpdateControllerProvider.notifier).dispensar();
        case AppUpdateFase.dispositivoIncompativel:
          // Só atingido por uma verificação MANUAL (a silenciosa de
          // inicialização volta direto para `ocioso` — ver
          // `AppUpdateController.verificar`): dá um feedback explícito em
          // vez de ficar em silêncio ou cair num erro genérico.
          _mostrarSnackBar(context, 'Não há atualização disponível para este dispositivo.');
          ref.read(appUpdateControllerProvider.notifier).dispensar();
        case AppUpdateFase.erro:
          _mostrarSnackBar(context, descreverErroAtualizacao(next.erro));
          ref.read(appUpdateControllerProvider.notifier).dispensar();
        case AppUpdateFase.ocioso:
        case AppUpdateFase.verificando:
        case AppUpdateFase.baixando:
        case AppUpdateFase.prontoParaInstalar:
          break;
      }
    });

    return widget.child;
  }

  void _mostrarSnackBar(BuildContext context, String mensagem) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(mensagem)));
  }
}
