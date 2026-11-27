import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../domain/inventario.dart';
import '../inventario_providers.dart';
import '../widgets/inventario_comuns.dart';

/// Situação da verificação de integridade do resultado congelado, como a
/// interface a entende. SÓ [integro] libera registrar, aprovar e devolver
/// relatório; todas as outras bloqueiam (falha fechada).
enum SituacaoIntegridade {
  /// consulta em andamento (inclui recarga): ainda NÃO se sabe
  verificando,
  /// o servidor confirmou: hash recalculado = gravado, itens reconciliados, cópias coerentes
  integro,
  /// o servidor respondeu e o conteúdo NÃO confere
  comprometido,
  /// a consulta falhou (rede, permissão, função ausente, resposta inesperada): NÃO significa íntegro
  indisponivel,
  /// campanha sem resultado congelado: não há o que verificar
  naoAplicavel,
}

SituacaoIntegridade situacaoIntegridade(AsyncValue<VerificacaoIntegridade?> v) {
  if (v.isLoading) return SituacaoIntegridade.verificando;
  if (v.hasError) return SituacaoIntegridade.indisponivel;
  final r = v.value;
  if (r == null) return SituacaoIntegridade.naoAplicavel;
  return r.integro ? SituacaoIntegridade.integro : SituacaoIntegridade.comprometido;
}

/// `true` somente quando o servidor confirmou a integridade. Usado para bloquear
/// os botões de registrar/aprovar/devolver/submeter (o banco recusa de qualquer
/// forma: isto é só a camada de interface).
extension IntegridadeResultadoRef on WidgetRef {
  SituacaoIntegridade situacaoIntegridadeDe(String inventarioId) =>
      situacaoIntegridade(watch(integridadeResultadoProvider(inventarioId)));
}

/// Indicador de integridade do resultado congelado, com os três estados que o
/// usuário precisa distinguir: íntegro, comprometido e verificação indisponível.
class IntegridadeResultadoIndicador extends ConsumerWidget {
  const IntegridadeResultadoIndicador({super.key, required this.inventarioId});
  final String inventarioId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final valor = ref.watch(integridadeResultadoProvider(inventarioId));
    void verificar() => ref.invalidate(integridadeResultadoProvider(inventarioId));
    switch (situacaoIntegridade(valor)) {
      case SituacaoIntegridade.naoAplicavel:
        return const SizedBox.shrink();
      case SituacaoIntegridade.verificando:
        return const Row(
          key: Key('integridade-verificando'),
          children: [
            SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: AppSpacing.sm),
            Expanded(child: Text('Verificando a integridade do resultado congelado… (registro, aprovação e devolução aguardam)')),
          ],
        );
      case SituacaoIntegridade.integro:
        final r = valor.requireValue!;
        return Wrap(
          key: const Key('integridade-integro'),
          spacing: AppSpacing.sm,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const StatusChip(label: 'Integridade do resultado verificada', kind: AppStatusKind.success),
            Text(
              '${r.itens} itens recalculados; hash conferido'
              '${r.verificadoEm == null ? '' : ' em ${formatarDataHora(r.verificadoEm)}'}.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            TextButton(key: const Key('btn-reverificar-integridade'), onPressed: verificar, child: const Text('Verificar novamente')),
          ],
        );
      case SituacaoIntegridade.comprometido:
        final r = valor.requireValue!;
        final motivos = r.falhas.isEmpty
            ? ['o servidor não confirmou a integridade']
            : r.falhas.map((f) => rotulosFalhaIntegridade[f] ?? f).toList();
        return Column(
          key: const Key('integridade-comprometida'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AvisoBox(
              'INTEGRIDADE DO RESULTADO COMPROMETIDA. O conteúdo gravado não confere com o hash congelado:\n'
              '${motivos.map((m) => '• $m').join('\n')}\n'
              'Não registre, aprove nem devolva relatório desta campanha. Comunique a administração do sistema/banco; '
              'o servidor também recusa essas operações.',
              icone: Icons.gpp_bad_outlined,
              kind: AppStatusKind.error,
            ),
            const SizedBox(height: AppSpacing.xs),
            TextButton(key: const Key('btn-reverificar-integridade'), onPressed: verificar, child: const Text('Verificar novamente')),
          ],
        );
      case SituacaoIntegridade.indisponivel:
        return Column(
          key: const Key('integridade-indisponivel'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AvisoBox(
              'Não foi possível verificar a integridade do resultado congelado. Isto NÃO significa que ele esteja íntegro: '
              'registro, aprovação e devolução ficam bloqueados até a verificação funcionar.',
              icone: Icons.help_outline,
              kind: AppStatusKind.warning,
            ),
            const SizedBox(height: AppSpacing.xs),
            TextButton(key: const Key('btn-reverificar-integridade'), onPressed: verificar, child: const Text('Tentar verificar novamente')),
          ],
        );
    }
  }
}
