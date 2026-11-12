import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/routing/back_navigation.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/page_header.dart';
import '../../../../core/widgets/setor_selector_field.dart';
import '../../../auth/domain/profile.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../auth/presentation/current_permissions_controller.dart';
import '../../../localizacoes/presentation/localizacoes_providers.dart';
import '../../domain/patrimonio_detalhe.dart';
import '../../presentation/patrimonio_reference_data.dart';
import 'ajuste_direto_controller.dart';

/// Tela ÚNICA (Windows + Android) de "Ajuste direto de patrimônio" —
/// exclusiva de ADMIN: altera gerência/localização com efeito imediato,
/// sem fluxo de movimentação/transferência/aceite/SEI, sem justificativa
/// obrigatória. A única exigência é a auditoria automática no servidor.
class AjusteDiretoPage extends ConsumerStatefulWidget {
  const AjusteDiretoPage({super.key, this.patrimonioPreCarregado});

  /// Quando informado (botão da tela de detalhe ou opção pós-leitura do
  /// scanner), a tela nunca busca de novo pelo tombamento.
  final PatrimonioDetalhe? patrimonioPreCarregado;

  @override
  ConsumerState<AjusteDiretoPage> createState() => _AjusteDiretoPageState();
}

class _AjusteDiretoPageState extends ConsumerState<AjusteDiretoPage> {
  final _buscaController = TextEditingController();
  final _observacaoController = TextEditingController();
  String? _ultimaObservacaoSincronizada;

  @override
  void initState() {
    super.initState();
    // O controller não é `autoDispose` (mesmo padrão de
    // `RetificacaoController`) — reinicia explicitamente a cada entrada
    // nesta tela, nunca deixando um patrimônio/busca de uma visita anterior
    // "preso" quando esta visita chega sem [widget.patrimonioPreCarregado].
    //
    // Agendado para depois do build inicial (`Future.microtask`, nunca uma
    // escrita síncrona aqui): Riverpod proíbe modificar um provider durante
    // a construção da árvore de widgets (initState é parte dela).
    final preCarregado = widget.patrimonioPreCarregado;
    Future.microtask(() {
      if (!mounted) return;
      final controller = ref.read(ajusteDiretoControllerProvider.notifier);
      if (preCarregado != null) {
        controller.carregarPreCarregado(preCarregado);
      } else {
        controller.reiniciarBusca();
      }
    });
  }

  @override
  void dispose() {
    _buscaController.dispose();
    _observacaoController.dispose();
    super.dispose();
  }

  void _buscar() {
    final termo = _buscaController.text;
    _buscaController.clear();
    ref
        .read(ajusteDiretoControllerProvider.notifier)
        .buscarPorTombamento(termo);
  }

  @override
  Widget build(BuildContext context) {
    final estado = ref.watch(ajusteDiretoControllerProvider);
    // Dupla trava: perfil ADMIN E permissão granular `patrimonio.ajuste_direto`
    // (mesmo padrão de `patrimonio_import_controller.dart` para "Comparar e
    // Atualizar") — um GESTOR/CONSULTA com a permissão concedida por engano
    // via override individual continua bloqueado aqui.
    final perfil = ref.watch(authControllerProvider).value?.profile?.perfil;
    final podeAjustar =
        perfil == ProfilePerfil.admin &&
        ref.hasPermission('patrimonio.ajuste_direto');

    // Mesma observação digitada pelo usuário no controller é refletida no
    // controller de texto SOMENTE quando muda por fora (ex.: logo após um
    // ajuste bem-sucedido, que limpa a observação) — nunca sobrescreve o
    // que o usuário está digitando a cada rebuild.
    if (_ultimaObservacaoSincronizada != estado.observacao &&
        _observacaoController.text != estado.observacao) {
      _observacaoController.text = estado.observacao;
    }
    _ultimaObservacaoSincronizada = estado.observacao;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSpacing.contentMaxWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InvTecPageHeader(
              title: 'Ajuste direto de patrimônio',
              subtitle:
                  'Alteração imediata de gerência/localização — exclusiva de administradores.',
              onBack: () => backOrGo(context, '/patrimonios'),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (!podeAjustar)
              const Card(
                child: EmptyState(
                  icon: Icons.lock_outline,
                  message:
                      'Você não tem permissão para fazer um ajuste direto de patrimônio.',
                ),
              )
            else
              switch (estado.fase) {
                AjusteDiretoFase.carregando => const Padding(
                  padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                  child: Center(child: CircularProgressIndicator()),
                ),
                AjusteDiretoFase.buscando => _BuscaView(
                  controller: _buscaController,
                  erro: estado.erroBusca,
                  candidatosAmbiguos: estado.candidatosAmbiguos,
                  onBuscar: _buscar,
                ),
                AjusteDiretoFase.carregado => _FormularioView(
                  estado: estado,
                  observacaoController: _observacaoController,
                ),
              },
          ],
        ),
      ),
    );
  }
}

class _BuscaView extends ConsumerWidget {
  const _BuscaView({
    required this.controller,
    required this.erro,
    required this.candidatosAmbiguos,
    required this.onBuscar,
  });

  final TextEditingController controller;
  final String? erro;
  final List<PatrimonioDetalhe> candidatosAmbiguos;
  final VoidCallback onBuscar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Buscar patrimônio', style: AppTypography.cardTitle(context)),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Busca pelo tombamento ATUAL ou por um tombamento ANTERIOR já registrado.',
              style: AppTypography.pageSubtitle(context),
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('ajuste-direto-busca'),
                    controller: controller,
                    decoration: const InputDecoration(
                      labelText: 'Número do patrimônio',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => onBuscar(),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton(
                  key: const Key('ajuste-direto-buscar'),
                  onPressed: onBuscar,
                  child: const Text('Buscar'),
                ),
              ],
            ),
            if (erro != null) ...[
              const SizedBox(height: AppSpacing.md),
              Text(erro!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            if (candidatosAmbiguos.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                'Mais de um patrimônio corresponde — selecione qual ajustar:',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final candidato in candidatosAmbiguos)
                ListTile(
                  key: Key(
                    'ajuste-direto-candidato-${candidato.patrimonio.id}',
                  ),
                  dense: true,
                  title: Text(
                    'Nº ${candidato.patrimonio.numeroPatrimonio ?? '-'}',
                  ),
                  subtitle: Text(candidato.tipoNome),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => ref
                      .read(ajusteDiretoControllerProvider.notifier)
                      .selecionarCandidato(candidato),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FormularioView extends ConsumerWidget {
  const _FormularioView({
    required this.estado,
    required this.observacaoController,
  });

  final AjusteDiretoState estado;
  final TextEditingController observacaoController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final controller = ref.read(ajusteDiretoControllerProvider.notifier);
    final detalhe = estado.patrimonio!;
    final patrimonio = detalhe.patrimonio;
    final setoresAsync = ref.watch(setoresAtivosParaPatrimonioProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        patrimonio.numeroPatrimonio == null
                            ? 'Sem número patrimonial'
                            : 'Patrimônio ${patrimonio.numeroPatrimonio}',
                        style: AppTypography.cardTitle(context),
                      ),
                    ),
                    TextButton(
                      key: const Key('ajuste-direto-buscar-outro'),
                      onPressed: estado.executando
                          ? null
                          : controller.reiniciarBusca,
                      child: const Text('Buscar outro'),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  detalhe.tipoNome,
                  style: AppTypography.pageSubtitle(context),
                ),
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  spacing: AppSpacing.lg,
                  runSpacing: AppSpacing.sm,
                  children: [
                    _CampoAtual(
                      label: 'Gerência atual',
                      valor: detalhe.setorExibidoCompacto,
                      secundario:
                          detalhe.setorExibidoCompacto == detalhe.setorNome
                          ? null
                          : detalhe.setorNome,
                    ),
                    _CampoAtual(
                      label: 'Localização atual',
                      valor: detalhe.localizacaoNome ?? 'Sem localização',
                    ),
                    _CampoAtual(
                      label: 'Descrição',
                      valor: patrimonio.descricao ?? '—',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Novo ajuste', style: AppTypography.cardTitle(context)),
                const SizedBox(height: AppSpacing.md),
                setoresAsync.when(
                  data: (setores) {
                    final destino = setores
                        .where((s) => s.id == estado.setorSelecionadoId)
                        .firstOrNull;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SetorSelectorField(
                          key: const Key('ajuste-direto-setor-dropdown'),
                          setores: setores,
                          value: estado.setorSelecionadoId,
                          label: 'Nova gerência *',
                          enabled: !estado.executando,
                          onChanged: controller.selecionarSetor,
                        ),
                        if (destino != null) ...[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            'Destino: ${setorSiglaENome(destino)}',
                            key: const Key('ajuste-direto-destino-resumo'),
                            style: AppTypography.auxiliary(context),
                          ),
                        ],
                      ],
                    );
                  },
                  loading: () => const LinearProgressIndicator(),
                  error: (error, stackTrace) => Text(
                    'Não foi possível carregar as gerências.',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                if (estado.setorSelecionadoId != null)
                  AjusteDiretoLocalizacaoDropdown(
                    key: ValueKey('localizacao-${estado.setorSelecionadoId}'),
                    setorId: estado.setorSelecionadoId!,
                    value: estado.localizacaoSelecionadaId,
                    enabled: !estado.executando,
                    onChanged: controller.selecionarLocalizacao,
                  ),
                const SizedBox(height: AppSpacing.md),
                TextField(
                  key: const Key('ajuste-direto-observacao'),
                  controller: observacaoController,
                  enabled: !estado.executando,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Observação administrativa',
                    helperText:
                        'Opcional — fica registrada na auditoria do ajuste.',
                  ),
                  onChanged: controller.definirObservacao,
                ),
                if (estado.erroExecucao != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    estado.erroExecucao!,
                    key: const Key('ajuste-direto-erro'),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
                if (estado.sucessoRecente) ...[
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle,
                        color: theme.colorScheme.primary,
                        size: 18,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        'Ajuste realizado com sucesso.',
                        key: const Key('ajuste-direto-sucesso'),
                        style: TextStyle(color: theme.colorScheme.primary),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: const Key('ajuste-direto-confirmar'),
                    onPressed:
                        estado.executando || estado.setorSelecionadoId == null
                        ? null
                        : controller.confirmarAjuste,
                    icon: estado.executando
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.swap_horiz),
                    label: const Text('Ajustar gerência/localização'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _CampoAtual extends StatelessWidget {
  const _CampoAtual({
    required this.label,
    required this.valor,
    this.secundario,
  });

  final String label;
  final String valor;
  final String? secundario;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 220,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: AppTypography.auxiliary(context)),
          const SizedBox(height: 2),
          Text(valor, style: AppTypography.body(context)),
          if (secundario != null)
            Text(secundario!, style: AppTypography.auxiliary(context)),
        ],
      ),
    );
  }
}

/// Mesmo padrão de `_LocalizacaoSelector` (`patrimonio_form_page.dart`) —
/// localizações ATIVAS do setor selecionado, com "Não informada" explícito
/// enviando `null` (limpa a localização).
class AjusteDiretoLocalizacaoDropdown extends ConsumerWidget {
  const AjusteDiretoLocalizacaoDropdown({
    super.key,
    required this.setorId,
    required this.value,
    required this.enabled,
    required this.onChanged,
    this.label = 'Nova localização',
    this.fieldKey = const Key('ajuste-direto-localizacao-dropdown'),
  });

  final String setorId;
  final String? value;
  final bool enabled;
  final ValueChanged<String?> onChanged;
  final String label;
  final Key fieldKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final localizacoesAsync = ref.watch(
      localizacoesAtivasPorSetorProvider(setorId),
    );

    return localizacoesAsync.when(
      data: (localizacoes) {
        // O valor atual pode não estar mais entre as localizações ATIVAS
        // deste setor (ex.: foi desativada, ou pertence a outro setor
        // ainda não refletido no dropdown) — nunca mostrado como seleção
        // inválida: cai para "Não informada", mesma defesa do controller
        // ao revalidar antes de enviar.
        final valorValido = localizacoes.any((l) => l.id == value)
            ? value
            : null;
        return DropdownButtonFormField<String>(
          key: fieldKey,
          initialValue: valorValido,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: [
            const DropdownMenuItem(value: null, child: Text('Não informada')),
            for (final localizacao in localizacoes)
              DropdownMenuItem(
                value: localizacao.id,
                child: Text(localizacao.nome),
              ),
          ],
          onChanged: enabled ? onChanged : null,
        );
      },
      loading: () => const LinearProgressIndicator(),
      error: (error, stackTrace) => Text(
        'Não foi possível carregar as localizações.',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}
