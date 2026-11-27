import 'package:flutter/material.dart';

import '../../../../core/domain/ordenacao_direcao.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/setor_compact_text.dart';
import '../../../../core/widgets/sortable_header_label.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../domain/movimentacao.dart';
import '../../domain/movimentacao_listagem_item.dart';
import '../../domain/movimentacao_ordenacao.dart';
import 'movimentacao_tipo_visual.dart';

/// Altura mínima confortável de uma linha da lista.
const double _alturaMinimaLinha = 56;

/// Largura da coluna do botão de visualizar — comporta o cabeçalho "Ações".
const double _larguraColunaAcoes = 72;

/// Lista estruturada (não `DataTable`, mesmo padrão de
/// `PatrimonioDesktopTable`).
///
/// colunas: Data, Patrimônio, Tipo, Origem → Destino e o
/// botão de abrir. Responsável e Autor (antes colunas próprias, espremidas)
/// e o restante (localização, motivo, observação, documento, chamado) ficam
/// no diálogo de detalhe (`MovimentacaoDetailDialog`), aberto tanto pelo
/// botão quanto pelo clique na linha (`onVisualizar`). Esta lista é do
/// HISTÓRICO de movimentações já executadas — pendências SEI têm lista
/// própria (`SeiPendenciasList`).
class MovimentacoesDesktopTable extends StatelessWidget {
  const MovimentacoesDesktopTable({
    super.key,
    required this.itens,
    required this.onVisualizar,
    this.ordenarPor,
    this.ordenacaoDirecao = OrdenacaoDirecao.asc,
    this.onOrdenarPor,
  });

  final List<MovimentacaoListagemItem> itens;
  final ValueChanged<MovimentacaoListagemItem> onVisualizar;

  /// `null` = ordenação padrão da tela (data mais recente primeiro) — mesma
  /// semântica de `MovimentacoesFiltro.ordenarPor`.
  final MovimentacaoOrdenacaoCampo? ordenarPor;
  final OrdenacaoDirecao ordenacaoDirecao;

  /// `null` quando o chamador não oferece ordenação por cabeçalho (ex.: um
  /// teste isolado da tabela) — nesse caso os cabeçalhos ficam estáticos,
  /// sem `SortableHeaderLabel` reagir a toque.
  final ValueChanged<MovimentacaoOrdenacaoCampo>? onOrdenarPor;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _HeaderRow(ordenarPor: ordenarPor, ordenacaoDirecao: ordenacaoDirecao, onOrdenarPor: onOrdenarPor),
          const Divider(height: 1),
          for (var i = 0; i < itens.length; i++) ...[
            _DataRow(item: itens[i], onVisualizar: () => onVisualizar(itens[i])),
            if (i < itens.length - 1) const Divider(height: 1),
          ],
        ],
      ),
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({required this.ordenarPor, required this.ordenacaoDirecao, required this.onOrdenarPor});

  final MovimentacaoOrdenacaoCampo? ordenarPor;
  final OrdenacaoDirecao ordenacaoDirecao;
  final ValueChanged<MovimentacaoOrdenacaoCampo>? onOrdenarPor;

  SortIndicatorState _estadoDe(MovimentacaoOrdenacaoCampo campo) {
    if (ordenarPor != campo) return SortIndicatorState.none;
    return ordenacaoDirecao == OrdenacaoDirecao.asc ? SortIndicatorState.ascending : SortIndicatorState.descending;
  }

  @override
  Widget build(BuildContext context) {
    final style = AppTypography.label(context);
    final onOrdenarPor = this.onOrdenarPor;

    Widget cabecalho(String label, MovimentacaoOrdenacaoCampo campo) {
      if (onOrdenarPor == null) return Text(label, style: style);
      return SortableHeaderLabel(label: label, state: _estadoDe(campo), onTap: () => onOrdenarPor(campo));
    }

    return Container(
      color: Theme.of(context).surfaceColors.tableHeader,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
      child: Row(
        children: [
          Expanded(flex: 2, child: cabecalho('Data', MovimentacaoOrdenacaoCampo.data)),
          Expanded(flex: 2, child: cabecalho('Patrimônio', MovimentacaoOrdenacaoCampo.patrimonio)),
          Expanded(flex: 2, child: cabecalho('Tipo', MovimentacaoOrdenacaoCampo.tipo)),
          Expanded(
            flex: 5,
            child: Row(
              children: [
                Flexible(child: cabecalho('Origem', MovimentacaoOrdenacaoCampo.origem)),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                  child: Icon(Icons.arrow_forward, size: 14),
                ),
                Flexible(child: cabecalho('Destino', MovimentacaoOrdenacaoCampo.destino)),
              ],
            ),
          ),
          SizedBox(
            width: _larguraColunaAcoes,
            child: Text('Ações', style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }
}

class _DataRow extends StatefulWidget {
  const _DataRow({required this.item, required this.onVisualizar});

  final MovimentacaoListagemItem item;
  final VoidCallback onVisualizar;

  @override
  State<_DataRow> createState() => _DataRowState();
}

class _DataRowState extends State<_DataRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final (icon, kind) = visualDoTipoMovimentacao(item.tipo);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      cursor: SystemMouseCursors.click,
      child: Container(
        color: _hovering ? theme.surfaceColors.rowHover : null,
        child: InkWell(
          onTap: widget.onVisualizar,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _alturaMinimaLinha),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    flex: 2,
                    child: Text(
                      _formatarDataHora(item.dataMovimentacao),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.body(context),
                    ),
                  ),
                  Expanded(flex: 2, child: _PatrimonioCell(item: item)),
                  Expanded(
                    flex: 2,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: StatusChip(label: item.tipo.label, kind: kind, icon: icon),
                    ),
                  ),
                  Expanded(flex: 5, child: _OrigemDestinoCell(item: item)),
                  SizedBox(
                    width: _larguraColunaAcoes,
                    child: Tooltip(
                      message: 'Visualizar',
                      child: IconButton(
                        style: IconButton.styleFrom(
                          minimumSize: const Size(36, 36),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        iconSize: 18,
                        icon: const Icon(Icons.visibility_outlined),
                        onPressed: widget.onVisualizar,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "Origem → Destino" numa única célula; cada lado usa a sigla cadastrada com
/// o nome completo por tooltip (`SetorCompactText`), e a seta nunca some.
/// O nome longo quebra em até 3 linhas (e o tooltip cobre o que ainda assim
/// não couber) e, quando existe, a localização aparece abaixo com a gerência
/// dona ("NOME · GERÊNCIA") — o mesmo nome de local existe em gerências
/// diferentes.
class _OrigemDestinoCell extends StatelessWidget {
  const _OrigemDestinoCell({required this.item});

  final MovimentacaoListagemItem item;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Flexible(
          child: _LadoCell(
            nome: item.setorOrigemNome,
            sigla: item.setorOrigemSigla,
            localizacao: item.localizacaoOrigemRotulo,
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Icon(Icons.arrow_forward, size: 16),
        ),
        Flexible(
          child: _LadoCell(
            nome: item.setorDestinoNome,
            sigla: item.setorDestinoSigla,
            localizacao: item.localizacaoDestinoRotulo,
          ),
        ),
      ],
    );
  }
}

class _LadoCell extends StatelessWidget {
  const _LadoCell({required this.nome, required this.sigla, required this.localizacao});

  final String? nome;
  final String? sigla;
  final String? localizacao;

  @override
  Widget build(BuildContext context) {
    final localizacao = this.localizacao;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SetorCompactText(
          nome: nome,
          sigla: sigla,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          tooltipSempre: true,
          style: AppTypography.body(context),
        ),
        if (localizacao != null)
          Tooltip(
            message: localizacao,
            child: Text(
              localizacao,
              key: const ValueKey('movimentacao-localizacao'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.auxiliary(context),
            ),
          ),
      ],
    );
  }
}

/// Número do patrimônio em destaque + tipo/equipamento como apoio, quando
/// disponível — nunca mostra "null".
class _PatrimonioCell extends StatelessWidget {
  const _PatrimonioCell({required this.item});

  final MovimentacaoListagemItem item;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          item.patrimonioNumero ?? '—',
          overflow: TextOverflow.ellipsis,
          style: AppTypography.body(context)?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (item.patrimonioTipoNome != null)
          Text(item.patrimonioTipoNome!, overflow: TextOverflow.ellipsis, style: AppTypography.auxiliary(context)),
      ],
    );
  }
}

String _formatarDataHora(DateTime data) {
  final local = data.toLocal();
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${pad(local.day)}/${pad(local.month)}/${local.year} ${pad(local.hour)}:${pad(local.minute)}';
}
