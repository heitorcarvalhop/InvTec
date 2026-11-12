import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../coleta/scanner_coleta_controller.dart';

enum _AcaoMenuColeta { selecionarTodos, desmarcarTodos, limpar }

/// Painel inferior do scanner em modo Em massa: contadores, ações da lista e
/// a lista rolável de patrimônios coletados. Observa só o estado da coleta —
/// a câmera acima nunca é reconstruída por causa dele.
///
/// [onAlterarLocalizacao] é `null` para quem não tem a dupla trava do ajuste
/// direto (ADMIN + `patrimonio.ajuste_direto`): o botão simplesmente não
/// existe para esses perfis.
class ColetaListaPanel extends ConsumerStatefulWidget {
  const ColetaListaPanel({
    super.key,
    required this.alturaMaximaLista,
    required this.onAbrirItem,
    required this.onPedirLimpar,
    this.onAlterarLocalizacao,
  });

  final double alturaMaximaLista;
  final void Function(String patrimonioId) onAbrirItem;
  final VoidCallback onPedirLimpar;
  final VoidCallback? onAlterarLocalizacao;

  @override
  ConsumerState<ColetaListaPanel> createState() => _ColetaListaPanelState();
}

class _ColetaListaPanelState extends ConsumerState<ColetaListaPanel> {
  bool _listaVisivel = true;

  static String _contadores(int escaneados, int selecionados) {
    final e = escaneados == 1 ? 'escaneado' : 'escaneados';
    final s = selecionados == 1 ? 'selecionado' : 'selecionados';
    return '$escaneados $e · $selecionados $s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final estado = ref.watch(scannerColetaControllerProvider);
    final controller = ref.read(scannerColetaControllerProvider.notifier);
    final temItens = estado.itens.isNotEmpty;

    return Material(
      color: theme.colorScheme.surface,
      elevation: 2,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: AppSpacing.md),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _contadores(
                      estado.totalEscaneados,
                      estado.totalSelecionados,
                    ),
                    key: const Key('coleta-contadores'),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                IconButton(
                  key: const Key('coleta-alternar-lista'),
                  tooltip: _listaVisivel ? 'Recolher lista' : 'Mostrar lista',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _listaVisivel ? Icons.expand_more : Icons.expand_less,
                  ),
                  onPressed: () =>
                      setState(() => _listaVisivel = !_listaVisivel),
                ),
                PopupMenuButton<_AcaoMenuColeta>(
                  key: const Key('coleta-menu'),
                  tooltip: 'Ações da lista',
                  enabled: temItens,
                  onSelected: (acao) {
                    switch (acao) {
                      case _AcaoMenuColeta.selecionarTodos:
                        controller.selecionarTodos();
                      case _AcaoMenuColeta.desmarcarTodos:
                        controller.desmarcarTodos();
                      case _AcaoMenuColeta.limpar:
                        widget.onPedirLimpar();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: _AcaoMenuColeta.selecionarTodos,
                      child: Text('Selecionar todos'),
                    ),
                    PopupMenuItem(
                      value: _AcaoMenuColeta.desmarcarTodos,
                      child: Text('Desmarcar todos'),
                    ),
                    PopupMenuItem(
                      value: _AcaoMenuColeta.limpar,
                      child: Text('Limpar lista'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (widget.onAlterarLocalizacao != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                0,
                AppSpacing.sm,
                AppSpacing.xs,
              ),
              child: FilledButton.tonalIcon(
                key: const Key('coleta-alterar-lote'),
                onPressed: estado.totalSelecionados == 0
                    ? null
                    : widget.onAlterarLocalizacao,
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Alterar localização dos selecionados'),
              ),
            ),
          if (_listaVisivel)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: widget.alturaMaximaLista),
              child: temItens
                  ? ListView.builder(
                      key: const Key('coleta-lista'),
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      itemCount: estado.itens.length,
                      itemBuilder: (context, index) {
                        final item = estado.itens[index];
                        return ColetaItemTile(
                          key: ValueKey('coleta-item-${item.id}'),
                          item: item,
                          destacar: item.id == estado.ultimoAdicionadoId,
                          onAlternar: () => controller.alternarSelecao(item.id),
                          onAbrir: () => widget.onAbrirItem(item.id),
                          onRemover: () => controller.remover(item.id),
                        );
                      },
                    )
                  : Padding(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      child: Text(
                        'Aponte a câmera para as etiquetas ou digite o '
                        'número do patrimônio para montar a lista.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

/// Uma linha da lista de coleta — checkbox, tombamento, descrição resumida,
/// gerência/localização atuais e a situação da leitura.
class ColetaItemTile extends StatelessWidget {
  const ColetaItemTile({
    super.key,
    required this.item,
    required this.destacar,
    required this.onAlternar,
    required this.onAbrir,
    required this.onRemover,
  });

  final ColetaItem item;
  final bool destacar;
  final VoidCallback onAlternar;
  final VoidCallback onAbrir;
  final VoidCallback onRemover;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = item.detalhe.patrimonio;
    final descricao = (p.descricao ?? '').trim();
    final numero = p.numeroPatrimonio ?? '-';
    final localizacao = item.detalhe.localizacaoNome ?? 'Sem localização';

    final conteudo = InkWell(
      onTap: onAlternar,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          children: [
            Checkbox(
              key: Key('coleta-check-${item.id}'),
              value: item.selecionado,
              visualDensity: VisualDensity.compact,
              onChanged: (_) => onAlternar(),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    descricao.isEmpty
                        ? 'Nº $numero'
                        : 'Nº $numero · $descricao',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${item.detalhe.setorExibidoCompacto} · $localizacao',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    item.origem.rotuloColeta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: Key('coleta-abrir-${item.id}'),
              tooltip: 'Abrir detalhe / editar',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.open_in_new, size: 20),
              onPressed: onAbrir,
            ),
            IconButton(
              key: Key('coleta-remover-${item.id}'),
              tooltip: 'Remover da lista',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 20),
              onPressed: onRemover,
            ),
          ],
        ),
      ),
    );

    if (!destacar) return conteudo;
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(
        begin: theme.colorScheme.primary.withValues(alpha: 0.18),
        end: Colors.transparent,
      ),
      duration: const Duration(milliseconds: 1200),
      builder: (context, cor, child) =>
          ColoredBox(color: cor ?? Colors.transparent, child: child!),
      child: conteudo,
    );
  }
}
