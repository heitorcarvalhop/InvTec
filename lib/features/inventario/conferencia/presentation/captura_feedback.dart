import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../presentation/widgets/inventario_comuns.dart';

/// Estados que a captura por câmera mostra ao usuário. Um cartão por ALVO (não por quadro):
/// o estado só muda quando o alvo muda, então não há "alerta a cada frame".
enum EstadoCaptura {
  identificado('Patrimônio identificado', Icons.search, AppStatusKind.info),
  registrada('Leitura registrada', Icons.check_circle_outline, AppStatusKind.info),
  jaRegistrada('Já registrado nesta sessão', Icons.repeat, AppStatusKind.warning),
  invalido('Código inválido', Icons.block, AppStatusKind.error),
  naoLocalizado('Patrimônio não localizado no cadastro', Icons.search_off, AppStatusKind.warning),
  offline('Verificação indisponível offline', Icons.cloud_off, AppStatusKind.warning),
  revisao('Requer revisão', Icons.rule, AppStatusKind.warning);

  const EstadoCaptura(this.titulo, this.icone, this.kind);
  final String titulo;
  final IconData icone;
  final AppStatusKind kind;
}

class FeedbackCaptura {
  const FeedbackCaptura(this.estado, {this.valor, this.detalhe, this.acaoRotulo, this.acao});
  final EstadoCaptura estado;

  /// Valor lido (tombamento ou texto bruto) — mostrado literalmente.
  final String? valor;
  final String? detalhe;
  final String? acaoRotulo;
  final VoidCallback? acao;
}

/// Cartão do estado da última captura. Nunca afirma "confirmado pelo servidor": leitura
/// registrada aqui está apenas GUARDADA no aparelho até o servidor aceitá-la.
class CartaoCaptura extends StatelessWidget {
  const CartaoCaptura({super.key, required this.feedback, this.onFechar});
  final FeedbackCaptura feedback;
  final VoidCallback? onFechar;

  @override
  Widget build(BuildContext context) {
    final f = feedback;
    final partes = <String>[
      f.estado.titulo,
      if (f.valor != null) f.valor!,
      if (f.detalhe != null) f.detalhe!,
    ];
    return Column(
      key: Key('captura-estado-${f.estado.name}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: AvisoBox(partes.join(' — '), kind: f.estado.kind, icone: f.estado.icone),
        ),
        if (f.acao != null || onFechar != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Wrap(spacing: AppSpacing.sm, children: [
              if (f.acao != null)
                FilledButton.tonal(
                  key: const Key('captura-acao'),
                  style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: f.acao,
                  child: Text(f.acaoRotulo ?? 'Continuar'),
                ),
              if (onFechar != null)
                TextButton(
                  key: const Key('captura-dispensar'),
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: onFechar,
                  child: const Text('Dispensar'),
                ),
            ]),
          ),
      ],
    );
  }
}
