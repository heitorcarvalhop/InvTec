import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../domain/inventario.dart';
import '../inventario_providers.dart';
import 'inventario_comuns.dart';

/// Lista paginada POR CURSOR (nunca por offset). A 1ª página é recarregada
/// quando o [filtro] muda ou quando o relógio ao vivo da campanha avança
/// (evento Realtime já agrupado / recarga manual). "Carregar mais" continua
/// a partir do último item — o cursor sai do próprio item, sem converter
/// timestamps. Reaproveitado por Leituras, Pendentes e Divergências.
class ListaPaginadaView<T> extends ConsumerStatefulWidget {
  const ListaPaginadaView({
    super.key,
    required this.inventarioId,
    required this.filtro,
    required this.carregar,
    required this.itemBuilder,
    required this.vazio,
    this.cabecalho,
  });

  final String inventarioId;

  /// Qualquer valor com `==` correto; ao mudar, recarrega do início.
  final Object filtro;

  /// Carrega uma página; [ultimo] é o último item já exibido (ou `null`).
  final Future<Pagina<T>> Function(T? ultimo) carregar;
  final Widget Function(BuildContext context, T item) itemBuilder;
  final String vazio;
  final Widget? cabecalho;

  @override
  ConsumerState<ListaPaginadaView<T>> createState() => _ListaPaginadaViewState<T>();
}

class _ListaPaginadaViewState<T> extends ConsumerState<ListaPaginadaView<T>> {
  final List<T> _itens = [];
  bool _carregando = true;
  bool _carregandoMais = false;
  bool _temMais = false;
  Object? _erro;
  int _geracao = 0;

  @override
  void initState() {
    super.initState();
    _recarregar();
  }

  @override
  void didUpdateWidget(covariant ListaPaginadaView<T> old) {
    super.didUpdateWidget(old);
    if (old.filtro != widget.filtro || old.inventarioId != widget.inventarioId) {
      _recarregar();
    }
  }

  Future<void> _recarregar() async {
    final g = ++_geracao;
    setState(() {
      _carregando = _itens.isEmpty;
      _erro = null;
    });
    try {
      final p = await widget.carregar(null);
      if (!mounted || g != _geracao) return;
      setState(() {
        _itens
          ..clear()
          ..addAll(p.itens);
        _temMais = p.temMais;
        _carregando = false;
      });
    } catch (e) {
      if (!mounted || g != _geracao) return;
      setState(() {
        _erro = e;
        _carregando = false;
      });
    }
  }

  Future<void> _maisUm() async {
    if (_carregandoMais || _itens.isEmpty) return;
    final g = _geracao;
    setState(() => _carregandoMais = true);
    try {
      final p = await widget.carregar(_itens.last);
      if (!mounted || g != _geracao) return;
      setState(() {
        _itens.addAll(p.itens);
        _temMais = p.temMais;
        _carregandoMais = false;
      });
    } catch (e) {
      if (!mounted || g != _geracao) return;
      setState(() => _carregandoMais = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(mensagemDeErro(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Relógio ao vivo: recarrega a 1ª página a cada novo valor.
    ref.listen(inventarioTickProvider(widget.inventarioId), (prev, next) {
      if (prev != null && next.hasValue && !next.isLoading) _recarregar();
    });

    if (_carregando) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_erro != null && _itens.isEmpty) {
      return EmptyState(
        icon: Icons.error_outline,
        message: mensagemDeErro(_erro!),
        actionLabel: 'Tentar novamente',
        onAction: _recarregar,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.cabecalho != null) widget.cabecalho!,
        if (_itens.isEmpty)
          EmptyState(icon: Icons.inbox_outlined, message: widget.vazio)
        else ...[
          for (final item in _itens) widget.itemBuilder(context, item),
          if (_temMais)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Center(
                child: OutlinedButton(
                  onPressed: _carregandoMais ? null : _maisUm,
                  child: Text(_carregandoMais ? 'Carregando…' : 'Carregar mais'),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
