import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/responsive/breakpoints.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/page_header.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../presentation/widgets/campanha_textos.dart';
import '../../presentation/widgets/inventario_comuns.dart';
import '../domain/captura_tombamento.dart';
import '../domain/conferencia_exportacao.dart';
import '../domain/conferencia_models.dart';
import '../domain/conferencia_servico.dart';
import 'conferencia_providers.dart';
import 'conferencia_widgets.dart';

/// Lista completa da sessão: revisar, editar observações, remover leituras
/// equivocadas AINDA NÃO ENVIADAS, selecionar, enviar parte ou tudo, exportar
/// e (com confirmação reforçada) descartar o que não foi enviado.
class ConferenciaListaPage extends ConsumerStatefulWidget {
  const ConferenciaListaPage({super.key, required this.inventarioId, required this.sessaoId});
  final String inventarioId;
  final String sessaoId;

  @override
  ConsumerState<ConferenciaListaPage> createState() => _ConferenciaListaPageState();
}

class _ConferenciaListaPageState extends ConsumerState<ConferenciaListaPage> {
  ConferenciaServico? _svc;
  SessaoLocal? _sessao;
  List<LeituraLocal> _leituras = const [];
  final Set<String> _selecionadas = {};
  EstadoLeitura? _filtro;
  bool _carregando = true;
  bool _enviando = false;
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _iniciar();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _iniciar() async {
    final svc = await ref.read(conferenciaServicoProvider.future);
    _svc = svc;
    if (svc != null) {
      _sub = svc.mudancas.listen((_) => _recarregar());
      await _recarregar();
    }
    if (mounted) setState(() => _carregando = false);
  }

  Future<void> _recarregar() async {
    final svc = _svc;
    if (svc == null) return;
    final s = await svc.sessao(widget.sessaoId);
    final l = await svc.leituras(widget.sessaoId);
    if (!mounted) return;
    setState(() {
      _sessao = s;
      _leituras = l.where((x) => x.estado != EstadoLeitura.descartada).toList();
      _selecionadas.removeWhere((id) => !_leituras.any((x) => x.id == id && x.estado.pendente));
    });
  }

  void _msg(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t), duration: const Duration(seconds: 5)));
  }

  Future<void> _enviar(Set<String> ids) async {
    final svc = _svc;
    if (svc == null || ids.isEmpty || _enviando) return;
    setState(() => _enviando = true);
    try {
      final r = await svc.sincronizar(widget.sessaoId, apenasIds: ids, forcar: true);
      if (r.retidas > 0) {
        _msg('${r.retidas} leitura(s) NÃO foram enviadas: inválida(s) ou repetida(s). Revise cada uma abaixo '
            '(Remover ou "Enviar mesmo assim").');
      }
      if (r.semPermissao || r.campanhaSuspensa || r.falhaRede) {
        _msg(r.campanhaSuspensa
            ? mensagemEnvioBloqueadoPorSuspensao
            : (r.mensagem ?? 'Não foi possível enviar agora. As leituras continuam salvas.'));
      } else {
        _msg('${r.aceitas} aceita(s), ${r.duplicadas} já recebida(s), ${r.rejeitadas} requer(em) atenção'
            '${r.evidenciasPosteriores > 0 ? ', ${r.evidenciasPosteriores} evidência(s) posterior(es)' : ''}. Itens não enviados foram mantidos.');
      }
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  Set<String> get _enviaveis => {
    for (final l in _leituras)
      if (l.estado == EstadoLeitura.reservada || l.estado == EstadoLeitura.aguardandoEnvio || l.estado == EstadoLeitura.requerAtencao) l.id,
  };

  Future<void> _remover(LeituraLocal l) async {
    final ok = await showDialog<bool>(
      context: context,
      // `ctx` é o contexto DO DIÁLOGO. Usar o `context` da página aqui fechava a rota errada: o showDialog abre
      // no Navigator raiz e a página vive no Navigator do ShellRoute, então o pop saía da tela e o diálogo ficava.
      builder: (ctx) => AlertDialog(
        title: const Text('Remover leitura deste aparelho'),
        content: Text(
          'Remover "${l.tombamento}" da lista? Ela ainda NÃO foi enviada, então nada muda no servidor. '
          'Isto é diferente da anulação administrativa de uma leitura já aceita.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancelar')),
          FilledButton(key: const Key('btn-confirma-remover'), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Remover')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _svc!.removerLeitura(widget.sessaoId, l.id);
    } on AppException catch (e) {
      _msg(e.message);
    } catch (e) {
      // Falha inesperada (ex.: gravação local): o registro continua intacto e a remoção pode ser tentada de novo.
      _msg('Não foi possível remover a leitura deste aparelho (${e.runtimeType}). Nada foi alterado; tente novamente.');
    }
  }

  Future<void> _confirmarEnvio(LeituraLocal l) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Enviar leitura retida?'),
        content: Text(
          '"${l.tombamento}" foi retida por ${l.retidaMotivo == 'DUPLICADA_NA_SESSAO' ? 'repetir um bem já lido nesta sessão' : 'estar fora do padrão'}. '
          'Se você confirma que é uma conferência legítima, ela será enviada normalmente e a decisão fica registrada na observação.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancelar')),
          FilledButton(key: const Key('btn-confirma-enviar-retida'), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Enviar mesmo assim')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _svc!.confirmarEnvioRevisado(widget.sessaoId, l.id);
      await _enviar({l.id});
    } on AppException catch (e) {
      _msg(e.message);
    }
  }

  Future<void> _editar(LeituraLocal l) async {
    final obs = await showDialog<String>(
      context: context,
      builder: (_) => _ObservacaoDialog(titulo: 'Observação — ${l.tombamento}', inicial: l.observacao ?? ''),
    );
    if (obs == null || !mounted) return;
    String? estado;
    String? just;
    if (_sessao != null && _sessao!.politicaConservacao != 'OPCIONAL' && l.estadoConservacao == null) {
      final r = await pedirConservacao(context, politica: _sessao!.politicaConservacao);
      if (r != null) {
        estado = r.$1;
        just = r.$2;
      }
    }
    try {
      await _svc!.editarLeitura(l.id, sessaoId: widget.sessaoId, observacao: obs, estadoConservacao: estado, justificativaConservacao: just);
    } on AppException catch (e) {
      _msg(e.message);
    }
  }

  Future<void> _exportar(String tipo) async {
    final s = _sessao;
    if (s == null) return;
    final salvar = ref.read(salvarArquivoProvider);
    final base = 'conferencia_${s.id.substring(0, 8)}';
    try {
      final ok = tipo == 'txt'
          ? await salvar('$base.txt', bytesTxtSessao(s, _leituras), 'text/plain')
          : await salvar('$base.pdf', await gerarPdfSessao(s, _leituras), 'application/pdf');
      if (ok) _msg('Lista exportada: $base.$tipo');
    } catch (_) {
      _msg('Não foi possível exportar a lista.');
    }
  }

  Future<void> _descartar() async {
    final c = ContagemSessao.de(_leituras);
    final ok = await showDialog<bool>(context: context, builder: (_) => _DescarteDialog(quantidade: c.soNoAparelho));
    if (ok != true || !mounted) return;
    final (d, m) = await _svc!.descartarPendentes(widget.sessaoId);
    _msg('$d leitura(s) descartada(s)${m > 0 ? '; $m mantida(s) por segurança (já tentadas)' : ''}.');
  }

  bool _selecionavel(LeituraLocal l) =>
      l.estado == EstadoLeitura.reservada || l.estado == EstadoLeitura.aguardandoEnvio || l.estado == EstadoLeitura.requerAtencao;

  @override
  Widget build(BuildContext context) {
    if (_carregando) return const Center(child: CircularProgressIndicator());
    final s = _sessao;
    if (s == null) return const EmptyState(icon: Icons.error_outline, message: 'Sessão não encontrada neste aparelho.');
    final mobile = context.screenSize == ScreenSize.mobile;
    final c = ContagemSessao.de(_leituras);
    final visiveis = _filtro == null ? _leituras : _leituras.where((l) => l.estado == _filtro).toList();
    final selecionaveis = _leituras.where(_selecionavel).toList();

    final chips = <Widget>[
      FilterChip(label: const Text('Todas'), selected: _filtro == null, onSelected: (_) => setState(() => _filtro = null)),
      for (final e in [EstadoLeitura.reservada, EstadoLeitura.aguardandoEnvio, EstadoLeitura.confirmada, EstadoLeitura.requerAtencao, EstadoLeitura.evidenciaPosterior])
        FilterChip(
          key: Key('filtro-${e.name}'),
          avatar: Icon(iconeDoEstadoLeitura(e), size: 16),
          label: Text(e.rotulo),
          selected: _filtro == e,
          onSelected: (v) => setState(() => _filtro = v ? e : null),
        ),
    ];

    final corpo = ListView(
      padding: EdgeInsets.fromLTRB(mobile ? AppSpacing.smd : AppSpacing.lg, mobile ? AppSpacing.sm : AppSpacing.lg, mobile ? AppSpacing.smd : AppSpacing.lg, AppSpacing.md),
      children: [
        InvTecPageHeader(
          title: 'Lista da conferência',
          subtitle: '${s.inventarioNome} · ${s.localizacaoNome ?? 'sem localização'}',
          compact: mobile,
          onBack: () => context.canPop() ? context.pop() : context.go('/inventario/${widget.inventarioId}/conferir/${s.id}'),
          actions: [
            OutlinedButton.icon(key: const Key('btn-exportar-txt'), icon: const Icon(Icons.text_snippet_outlined), label: const Text('TXT'), onPressed: () => _exportar('txt')),
            OutlinedButton.icon(key: const Key('btn-exportar-pdf'), icon: const Icon(Icons.picture_as_pdf_outlined), label: const Text('PDF'), onPressed: () => _exportar('pdf')),
          ],
        ),
        // No celular o cabeçalho do app já traz o título; o contexto da sessão fica numa linha discreta.
        if (mobile) ...[
          const SizedBox(height: AppSpacing.xs),
          Text('${s.inventarioNome} · ${s.localizacaoNome ?? 'sem localização'}', style: AppTypography.auxiliary(context), key: const Key('lista-contexto')),
        ],
        const SizedBox(height: AppSpacing.sm),
        ContagemPainel(contagem: c, compacta: mobile),
        const SizedBox(height: AppSpacing.sm),
        // Alerta crítico: só aparece quando há algo que existe SÓ no aparelho (e nunca é recolhido).
        if (c.soNoAparelho > 0 || !mobile) ...[
          const AvisoBox(
            'Leituras "Reservada", "Aguardando envio" e "Requer atenção" existem SÓ neste aparelho e ainda não contam no inventário. '
            'Só "Confirmada pelo servidor" é conferência oficial.',
            kind: AppStatusKind.warning,
            icone: Icons.phone_android,
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        // Filtros numa faixa rolável (uma linha) no celular, em vez de ocupar várias linhas.
        if (mobile)
          SingleChildScrollView(
            key: const Key('faixa-filtros'),
            scrollDirection: Axis.horizontal,
            child: Row(children: [for (final w in chips) Padding(padding: const EdgeInsets.only(right: AppSpacing.sm), child: w)]),
          )
        else
          Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: chips),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: 0,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              key: const Key('btn-selecionar-todas'),
              onPressed: selecionaveis.isEmpty
                  ? null
                  : () => setState(() => _selecionadas
                    ..clear()
                    ..addAll(selecionaveis.map((e) => e.id))),
              child: const Text('Selecionar pendentes'),
            ),
            TextButton(
              key: const Key('btn-limpar-selecao'),
              onPressed: _selecionadas.isEmpty ? null : () => setState(_selecionadas.clear),
              child: const Text('Limpar seleção'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        if (visiveis.isEmpty)
          const EmptyState(message: 'Nenhuma leitura neste filtro.')
        else
          for (final l in visiveis)
            LeituraTile(
              leitura: l,
              selecionada: _selecionadas.contains(l.id),
              onSelecionar: _selecionavel(l) ? (v) => setState(() => v ? _selecionadas.add(l.id) : _selecionadas.remove(l.id)) : null,
              onEditar: l.editavelOuRemovivel ? () => _editar(l) : null,
              onRemover: l.editavelOuRemovivel ? () => _remover(l) : null,
              onConfirmarEnvio: l.retidaParaRevisao && validarTombamentoScanner(l.tombamento).valido ? () => _confirmarEnvio(l) : null,
            ),
        if (c.soNoAparelho > 0) ...[
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const Key('btn-descartar'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
                side: BorderSide(color: Theme.of(context).colorScheme.error),
                minimumSize: const Size(48, 48),
              ),
              icon: const Icon(Icons.delete_forever_outlined),
              label: const Text('Descartar leituras não enviadas…'),
              onPressed: _descartar,
            ),
          ),
        ],
      ],
    );

    // Ações de envio numa barra fixa ao pé da tela (sempre à mão, nunca no fim de uma rolagem longa).
    final barraEnvio = Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.smd, vertical: AppSpacing.sm),
        child: Center(
          widthFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    key: const Key('btn-enviar-selecionadas'),
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text('Enviar selecionadas (${_selecionadas.length})', textAlign: TextAlign.center),
                    onPressed: _selecionadas.isEmpty || _enviando ? null : () => _enviar(Set.of(_selecionadas)),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: const Key('btn-enviar-todas'),
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                    icon: const Icon(Icons.cloud_upload),
                    label: Text('Enviar todas (${_enviaveis.length})', textAlign: TextAlign.center),
                    onPressed: _enviaveis.isEmpty || _enviando ? null : () => _enviar(_enviaveis),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Column(
      children: [
        Expanded(
          child: Center(
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1000), child: corpo),
          ),
        ),
        barraEnvio,
      ],
    );
  }
}

class _ObservacaoDialog extends StatefulWidget {
  const _ObservacaoDialog({required this.titulo, required this.inicial});
  final String titulo;
  final String inicial;
  @override
  State<_ObservacaoDialog> createState() => _ObservacaoDialogState();
}

class _ObservacaoDialogState extends State<_ObservacaoDialog> {
  late final _c = TextEditingController(text: widget.inicial);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.titulo),
    content: TextField(key: const Key('campo-observacao'), controller: _c, maxLines: 3, autofocus: true),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      FilledButton(onPressed: () => Navigator.pop(context, _c.text), child: const Text('Salvar')),
    ],
  );
}

class _DescarteDialog extends StatefulWidget {
  const _DescarteDialog({required this.quantidade});
  final int quantidade;
  @override
  State<_DescarteDialog> createState() => _DescarteDialogState();
}

class _DescarteDialogState extends State<_DescarteDialog> {
  final _c = TextEditingController();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Descartar leituras não enviadas'),
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      AvisoBox(
        'IRREVERSÍVEL neste aparelho: ${widget.quantidade} leitura(s) só existem aqui e serão descartadas. '
        'Leituras já tentadas (que podem ter chegado ao servidor) NÃO são descartadas. '
        'Leituras já aceitas nunca são afetadas. Considere exportar a lista antes.',
        kind: AppStatusKind.warning, icone: Icons.warning_amber_outlined,
      ),
      const SizedBox(height: AppSpacing.sm),
      TextField(
        key: const Key('campo-confirma-descartar'),
        controller: _c,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(labelText: 'Digite DESCARTAR para confirmar'),
      ),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
      FilledButton(
        key: const Key('btn-descartar-ok'),
        style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
        onPressed: _c.text.trim() == 'DESCARTAR' ? () => Navigator.pop(context, true) : null,
        child: const Text('Descartar'),
      ),
    ],
  );
}
