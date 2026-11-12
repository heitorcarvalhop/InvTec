import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/setor_selector_field.dart';
import '../../../localizacoes/presentation/localizacoes_providers.dart';
import '../../ajuste_direto/presentation/ajuste_direto_page.dart';
import '../patrimonio_reference_data.dart';
import 'ajuste_lote_controller.dart';
import 'scanner_coleta_controller.dart';

/// Abre o modal de alteração coletiva. [itens] é o SNAPSHOT dos selecionados
/// no momento da abertura — a alteração só atinge estes.
Future<void> mostrarAjusteLoteSheet(
  BuildContext context, {
  required List<ColetaItem> itens,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => AjusteLoteSheet(itens: itens),
  );
}

class AjusteLoteSheet extends ConsumerWidget {
  const AjusteLoteSheet({super.key, required this.itens});

  final List<ColetaItem> itens;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final estado = ref.watch(ajusteLoteControllerProvider);
    final controller = ref.read(ajusteLoteControllerProvider.notifier);
    final setoresAsync = ref.watch(setoresAtivosParaPatrimonioProvider);
    final n = itens.length;
    final setorUnico = AjusteLoteController.setorUnicoDosItens(itens);
    final setorEfetivo = estado.alterarSetor ? estado.setorId : setorUnico;
    final bloqueado = estado.executando || estado.concluido;

    final podeAplicar =
        !bloqueado &&
        (estado.alterarSetor || estado.alterarLocalizacao) &&
        (!estado.alterarSetor || estado.setorId != null) &&
        (!estado.alterarLocalizacao || setorEfetivo != null);

    String? nomeSetor(String? id) {
      for (final s in setoresAsync.value ?? const []) {
        if (s.id == id) return setorSiglaENome(s);
      }
      return null;
    }

    final nomeLocalizacao = estado.alterarLocalizacao
        ? (estado.localizacaoId == null
              ? 'Não informada'
              : (setorEfetivo == null
                    ? null
                    : ref
                          .watch(
                            localizacoesAtivasPorSetorProvider(setorEfetivo),
                          )
                          .value
                          ?.where((l) => l.id == estado.localizacaoId)
                          .map((l) => l.nome)
                          .firstOrNull))
        : null;

    return Padding(
      padding: EdgeInsets.only(
        left: AppSpacing.md,
        right: AppSpacing.md,
        bottom: MediaQuery.of(context).viewInsets.bottom + AppSpacing.md,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Alterar localização dos selecionados',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              n == 1
                  ? '1 patrimônio selecionado'
                  : '$n patrimônios selecionados',
              key: const Key('lote-quantidade'),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: AppSpacing.sm),
            SwitchListTile(
              key: const Key('lote-alterar-setor'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Alterar gerência'),
              value: estado.alterarSetor,
              onChanged: bloqueado ? null : controller.definirAlterarSetor,
            ),
            if (estado.alterarSetor)
              setoresAsync.when(
                data: (setores) => SetorSelectorField(
                  key: const Key('lote-setor-dropdown'),
                  setores: setores,
                  value: estado.setorId,
                  label: 'Nova gerência *',
                  enabled: !bloqueado,
                  onChanged: controller.selecionarSetor,
                ),
                loading: () => const LinearProgressIndicator(),
                error: (_, _) => Text(
                  'Não foi possível carregar as gerências.',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            SwitchListTile(
              key: const Key('lote-alterar-localizacao'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Alterar localização'),
              value: estado.alterarLocalizacao,
              onChanged: bloqueado
                  ? null
                  : controller.definirAlterarLocalizacao,
            ),
            if (estado.alterarLocalizacao)
              if (setorEfetivo != null)
                AjusteDiretoLocalizacaoDropdown(
                  key: ValueKey('lote-loc-$setorEfetivo'),
                  fieldKey: const Key('lote-localizacao-dropdown'),
                  label: 'Nova localização',
                  setorId: setorEfetivo,
                  value: estado.localizacaoId,
                  enabled: !bloqueado,
                  onChanged: controller.selecionarLocalizacao,
                )
              else
                Text(
                  estado.alterarSetor
                      ? 'Escolha a nova gerência para listar as localizações.'
                      : 'Os selecionados estão em gerências diferentes. Altere '
                            'também a gerência ou ajuste a seleção.',
                  key: const Key('lote-aviso-setores'),
                  style: theme.textTheme.bodySmall,
                ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const Key('lote-observacao'),
              enabled: !bloqueado,
              maxLines: 1,
              decoration: const InputDecoration(
                labelText: 'Observação (opcional)',
                isDense: true,
              ),
              onChanged: controller.definirObservacao,
            ),
            const SizedBox(height: AppSpacing.sm),
            _Resumo(
              alterarSetor: estado.alterarSetor,
              nomeSetor: nomeSetor(estado.setorId),
              alterarLocalizacao: estado.alterarLocalizacao,
              nomeLocalizacao: nomeLocalizacao,
            ),
            if (estado.erro != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                estado.erro!,
                key: const Key('lote-erro'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
              Text(
                'Nenhum patrimônio foi alterado. Você pode corrigir e tentar '
                'novamente, ou fechar e ajustar a seleção.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (estado.resultado != null) ...[
              const SizedBox(height: AppSpacing.sm),
              _ResultadoLote(
                atualizados: estado.resultado!.alterados,
                jaIguais: estado.resultado!.ignoradosJaIguais,
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const Key('lote-fechar'),
                    onPressed: estado.executando
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: Text(estado.concluido ? 'Concluir' : 'Cancelar'),
                  ),
                ),
                if (!estado.concluido) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      key: const Key('lote-aplicar'),
                      onPressed: podeAplicar
                          ? () => controller.aplicar(itens)
                          : null,
                      icon: estado.executando
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check),
                      label: Text('Aplicar aos $n selecionados'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Resumo extends StatelessWidget {
  const _Resumo({
    required this.alterarSetor,
    required this.nomeSetor,
    required this.alterarLocalizacao,
    required this.nomeLocalizacao,
  });

  final bool alterarSetor;
  final String? nomeSetor;
  final bool alterarLocalizacao;
  final String? nomeLocalizacao;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final String setor = alterarSetor
        ? 'alterar para ${nomeSetor ?? '...'}'
        : 'mantida';
    final String localizacao;
    if (alterarLocalizacao) {
      localizacao = 'alterar para ${nomeLocalizacao ?? '...'}';
    } else if (alterarSetor) {
      localizacao =
          'mantida se pertencer à nova gerência; senão, ficará Não informada';
    } else {
      localizacao = 'mantida';
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          key: const Key('lote-resumo'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Resumo das mudanças', style: theme.textTheme.labelLarge),
            Text('Gerência: $setor', style: theme.textTheme.bodySmall),
            Text('Localização: $localizacao', style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

class _ResultadoLote extends StatelessWidget {
  const _ResultadoLote({required this.atualizados, required this.jaIguais});

  final int atualizados;
  final int jaIguais;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      key: const Key('lote-resultado'),
      children: [
        Icon(Icons.check_circle, color: theme.colorScheme.primary, size: 18),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            'Atualizados: $atualizados · Já estavam iguais: $jaIguais · Erros: 0',
          ),
        ),
      ],
    );
  }
}
