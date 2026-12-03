import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/responsive/breakpoints.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../data/inventario_repository_supabase.dart';
import '../../domain/inventario.dart';
import '../../domain/inventario_repository.dart';
import '../inventario_permissoes.dart';
import '../inventario_providers.dart';
import '../localizacao_rotulo.dart';
import 'inventario_comuns.dart';
import 'lista_paginada_view.dart';

Widget _dropdown<T>({
  required String rotulo,
  required T? valor,
  required Map<T, String> opcoes,
  required ValueChanged<T?> onChanged,
  String todos = 'Todos',
  Key? key,
}) => Builder(
  // Celular: filtro em largura total (alvo de toque confortável, rótulo legível); telas largas: 240.
  builder: (context) => SizedBox(
    width: context.screenSize == ScreenSize.mobile ? double.infinity : 240,
    child: DropdownButtonFormField<T?>(
      key: key,
      // Valor restaurado de um filtro já aplicado: se as opções ainda não
      // carregaram, evita o assert do Dropdown (valor sem item correspondente).
      initialValue: opcoes.containsKey(valor) ? valor : null,
      isExpanded: true,
      decoration: InputDecoration(labelText: rotulo, isDense: true),
      items: [
        DropdownMenuItem<T?>(value: null, child: Text(todos)),
        for (final e in opcoes.entries) DropdownMenuItem<T?>(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
      ],
      onChanged: onChanged,
    ),
  ),
);

/// Busca por prefixo de tombamento. A consulta roda no servidor e a lista é
/// paginada por cursor, por isso só dispara ao confirmar (Enter ou o ícone) —
/// não a cada tecla. [inicial] restaura o filtro já aplicado quando a aba é
/// recriada (o TabBarView desmonta a aba ao trocar).
class _CampoBusca extends StatefulWidget {
  const _CampoBusca({super.key, required this.rotulo, required this.inicial, required this.onSubmit});
  final String rotulo;
  final String? inicial;
  final ValueChanged<String> onSubmit;

  @override
  State<_CampoBusca> createState() => _CampoBuscaState();
}

class _CampoBuscaState extends State<_CampoBusca> {
  late final TextEditingController _controller = TextEditingController(text: widget.inicial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: context.screenSize == ScreenSize.mobile ? double.infinity : 240,
    child: TextField(
      controller: _controller,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        labelText: widget.rotulo,
        isDense: true,
        suffixIcon: IconButton(
          key: const Key('busca-aplicar'),
          tooltip: 'Buscar (Enter)',
          icon: const Icon(Icons.search),
          onPressed: () => widget.onSubmit(_controller.text),
        ),
      ),
      onSubmitted: widget.onSubmit,
    ),
  );
}

// =============================================================================
// Divergências
// =============================================================================
class DivergenciasTab extends ConsumerStatefulWidget {
  const DivergenciasTab({super.key, required this.inventario});
  final Inventario inventario;

  @override
  ConsumerState<DivergenciasTab> createState() => _DivergenciasTabState();
}

class _DivergenciasTabState extends ConsumerState<DivergenciasTab> {
  // Filtro aplicado: vive em `filtroDivergenciasProvider` (por campanha), não
  // aqui — o TabBarView desmonta esta aba ao trocar de aba.
  FiltroDivergencias get _filtro => ref.read(filtroDivergenciasProvider(widget.inventario.id));
  void _aplicar(FiltroDivergencias f) => ref.read(filtroDivergenciasProvider(widget.inventario.id).notifier).definir(f);

  Future<void> _revisar(DivergenciaItem d) async {
    final r = await showDialog<(String, String)>(
      context: context,
      builder: (_) => const _RevisaoDialog(),
    );
    if (r == null || !mounted) return;
    final ok = await executarOperacao(
      context,
      () => ref.read(inventarioRepositoryProvider).revisarDivergencia(
        divergenciaId: d.id,
        decisao: r.$1,
        observacao: r.$2,
      ),
      sucesso: 'Revisão registrada.',
    );
    if (ok) recarregarInventario(ref, widget.inventario.id);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(filtroDivergenciasProvider(widget.inventario.id)); // reconstrói ao aplicar filtro
    final inv = widget.inventario;
    final podeRevisar = ref.podeGerirInventario &&
        !InventarioStatus.congelado(inv.status) &&
        inv.status != InventarioStatus.cancelado;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
          _dropdown<String>(key: const Key('filtro-div-status'), rotulo: 'Situação', valor: _filtro.status, opcoes: statusDivergencia,
              onChanged: (v) => _aplicar(FiltroDivergencias(tipo: _filtro.tipo, status: v))),
          _dropdown<String>(key: const Key('filtro-div-tipo'), rotulo: 'Tipo', valor: _filtro.tipo, opcoes: tiposDivergencia,
              onChanged: (v) => _aplicar(FiltroDivergencias(tipo: v, status: _filtro.status))),
        ]),
        const SizedBox(height: AppSpacing.sm),
        if (!podeRevisar)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.sm),
            child: AvisoBox('Revisão de divergências: somente ADMIN/GESTOR autorizados, com a campanha ainda aberta (resultados congelados não são alterados).'),
          ),
        ListaPaginadaView<DivergenciaItem>(
          inventarioId: inv.id,
          filtro: _filtro,
          vazio: 'Nenhuma divergência para os filtros selecionados.',
          carregar: (u) => ref.read(inventarioRepositoryProvider).listarDivergencias(
            inv.id,
            filtro: _filtro,
            cursorCriadoEm: u?.criadoEmCursor,
            cursorId: u?.id,
          ),
          // Tombamento (íntegro, em linha própria) + situação; tipo, anulação e revisão como apoio.
          itemBuilder: (context, d) => CartaoRegistro(
            key: Key('div-${d.id}'),
            titulo: d.tombamentoLido ?? (tiposDivergencia[d.tipo] ?? d.tipo),
            situacao: StatusChip(
              label: statusDivergencia[d.status] ?? d.status,
              kind: switch (d.status) {
                'PENDENTE' => AppStatusKind.warning,
                'ENCAMINHADA' => AppStatusKind.info,
                'CONFIRMADA' => AppStatusKind.error,
                _ => AppStatusKind.neutral,
              },
              icon: switch (d.status) {
                'PENDENTE' => Icons.hourglass_empty,
                'ENCAMINHADA' => Icons.forward_to_inbox_outlined,
                'CONFIRMADA' => Icons.gavel_outlined,
                _ => Icons.remove_circle_outline,
              },
            ),
            detalhes: [
              if (d.tombamentoLido != null) tiposDivergencia[d.tipo] ?? d.tipo,
              if (d.leituraAnulada) 'Leitura anulada',
              if (d.revisadaEm != null) 'Revisada em ${formatarDataHora(d.revisadaEm)}',
            ],
            acoes: [
              if (podeRevisar && !d.leituraAnulada)
                TextButton(
                  key: Key('revisar-${d.id}'),
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: () => _revisar(d),
                  child: const Text('Revisar'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RevisaoDialog extends StatefulWidget {
  const _RevisaoDialog();
  @override
  State<_RevisaoDialog> createState() => _RevisaoDialogState();
}

class _RevisaoDialogState extends State<_RevisaoDialog> {
  String _decisao = 'CONFIRMADA';
  final _obs = TextEditingController();
  @override
  void dispose() {
    _obs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Revisar divergência'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const AvisoBox(
            'A revisão fica registrada e NÃO altera o cadastro, a localização, a posse '
            'nem a situação do patrimônio. Descartar retira a marca de divergência do bem.',
          ),
          RadioGroup<String>(
            groupValue: _decisao,
            onChanged: (v) => setState(() => _decisao = v ?? _decisao),
            child: Column(children: [
              for (final e in const {
                'CONFIRMADA': 'Confirmar a divergência',
                'ENCAMINHADA': 'Encaminhar para análise',
                'DESCARTADA': 'Descartar',
              }.entries)
                RadioListTile<String>(value: e.key, title: Text(e.value), dense: true),
            ]),
          ),
          TextField(
            key: const Key('obs-revisao'),
            controller: _obs,
            maxLines: 3,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Observação (mín. 5 caracteres)'),
          ),
        ]),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      FilledButton(
        onPressed: _obs.text.trim().length >= 5 ? () => Navigator.pop(context, (_decisao, _obs.text.trim())) : null,
        child: const Text('Registrar revisão'),
      ),
    ],
  );
}

// =============================================================================
// Pendentes de conferência
// =============================================================================
class PendentesTab extends ConsumerStatefulWidget {
  const PendentesTab({super.key, required this.inventarioId});
  final String inventarioId;

  @override
  ConsumerState<PendentesTab> createState() => _PendentesTabState();
}

class _PendentesTabState extends ConsumerState<PendentesTab> {
  // Filtro aplicado: vive em `filtroPendentesProvider` (por campanha).
  FiltroPendentes get _filtro => ref.read(filtroPendentesProvider(widget.inventarioId));
  void _aplicar(FiltroPendentes f) => ref.read(filtroPendentesProvider(widget.inventarioId).notifier).definir(f);

  @override
  Widget build(BuildContext context) {
    final id = widget.inventarioId;
    ref.watch(filtroPendentesProvider(id)); // reconstrói ao aplicar filtro
    final locs = ref.watch(progressoLocalizacaoProvider(id)).value ?? const [];
    final unidades = ref.watch(unidadesDasLocalizacoesProvider).value ?? const <String, String>{};
    final opcoesLoc = {
      for (final l in locs)
        if (l.localizacaoId != null) l.localizacaoId!: rotuloLocalizacao(l.nome, unidades[l.localizacaoId]),
    };
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        const AvisoBox(
          'Pendentes = bens do escopo vigente ainda sem conferência aceita pelo servidor. '
          'Dados cadastrais da fotografia inicial da campanha.',
        ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
          _dropdown<String>(key: const Key('filtro-pend-loc'), rotulo: 'Localização', valor: _filtro.localizacaoId, opcoes: opcoesLoc,
              onChanged: (v) => _aplicar(FiltroPendentes(localizacaoId: v, status: _filtro.status, tombamentoPrefixo: _filtro.tombamentoPrefixo))),
          _dropdown<String>(key: const Key('filtro-pend-status'), rotulo: 'Situação do bem', valor: _filtro.status, opcoes: statusPatrimonioRotulos,
              onChanged: (v) => _aplicar(FiltroPendentes(localizacaoId: _filtro.localizacaoId, status: v, tombamentoPrefixo: _filtro.tombamentoPrefixo))),
          _CampoBusca(key: const Key('filtro-pend-busca'), rotulo: 'Tombamento (início)', inicial: _filtro.tombamentoPrefixo,
              onSubmit: (v) => _aplicar(FiltroPendentes(localizacaoId: _filtro.localizacaoId, status: _filtro.status, tombamentoPrefixo: v))),
        ]),
        const SizedBox(height: AppSpacing.sm),
        ListaPaginadaView<PendenteItem>(
          inventarioId: id,
          filtro: _filtro,
          vazio: 'Nenhum bem pendente para os filtros selecionados.',
          carregar: (u) => ref.read(inventarioRepositoryProvider).listarPendentes(
            id,
            filtro: _filtro,
            cursorNumero: u?.numeroPatrimonio ?? '',
            cursorPatrimonioId: u?.patrimonioId,
          ),
          itemBuilder: (context, p) => CartaoRegistro(
            // Tombamento íntegro em linha própria; descrição e localização embaixo (podem quebrar entre palavras).
            titulo: p.numeroPatrimonio ?? 'Sem tombamento',
            detalhes: [
              if ((p.descricao ?? p.tipoNome ?? '').isNotEmpty) p.descricao ?? p.tipoNome!,
              [
                // "NOME · GERÊNCIA": gerência resolvida pelo ID da localização; sem vínculo conhecido, só o nome.
                if (p.localizacaoNome != null) rotuloLocalizacao(p.localizacaoNome!, p.localizacaoId == null ? null : unidades[p.localizacaoId]),
                statusPatrimonioRotulos[p.status] ?? p.status,
                if (p.posseAtualNome != null) 'Posse: ${p.posseAtualNome}',
              ].join(' · '),
            ],
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// Leituras
// =============================================================================
class LeiturasTab extends ConsumerStatefulWidget {
  const LeiturasTab({super.key, required this.inventarioId});
  final String inventarioId;

  @override
  ConsumerState<LeiturasTab> createState() => _LeiturasTabState();
}

class _LeiturasTabState extends ConsumerState<LeiturasTab> {
  // Filtro aplicado: vive em `filtroLeiturasProvider` (por campanha).
  FiltroLeituras get _filtro => ref.read(filtroLeiturasProvider(widget.inventarioId));
  void _aplicar(FiltroLeituras f) => ref.read(filtroLeiturasProvider(widget.inventarioId).notifier).definir(f);

  FiltroLeituras _com({String? resultado, String? aceite, String? busca, bool? anuladas, bool limparResultado = false, bool limparAceite = false}) =>
      FiltroLeituras(
        resultado: limparResultado ? null : (resultado ?? _filtro.resultado),
        aceite: limparAceite ? null : (aceite ?? _filtro.aceite),
        tombamentoPrefixo: busca ?? _filtro.tombamentoPrefixo,
        userId: _filtro.userId,
        incluirAnuladas: anuladas ?? _filtro.incluirAnuladas,
      );

  @override
  Widget build(BuildContext context) {
    final id = widget.inventarioId;
    ref.watch(filtroLeiturasProvider(id)); // reconstrói ao aplicar filtro
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, crossAxisAlignment: WrapCrossAlignment.center, children: [
          _dropdown<String>(key: const Key('filtro-leit-resultado'), rotulo: 'Resultado', valor: _filtro.resultado, opcoes: resultadosLeitura,
              onChanged: (v) => _aplicar(_com(resultado: v, limparResultado: v == null))),
          _dropdown<String>(key: const Key('filtro-leit-aceite'), rotulo: 'Contagem', valor: _filtro.aceite,
              opcoes: const {'CONTABILIZAVEL': 'Contabilizável', 'EVIDENCIA_POSTERIOR': 'Evidência posterior'},
              onChanged: (v) => _aplicar(_com(aceite: v, limparAceite: v == null))),
          _CampoBusca(key: const Key('filtro-leit-busca'), rotulo: 'Tombamento (início)', inicial: _filtro.tombamentoPrefixo,
              onSubmit: (v) => _aplicar(_com(busca: v))),
          FilterChip(
            key: const Key('filtro-leit-anuladas'),
            label: const Text('Incluir anuladas'),
            selected: _filtro.incluirAnuladas,
            onSelected: (v) => _aplicar(_com(anuladas: v)),
          ),
        ]),
        const SizedBox(height: AppSpacing.sm),
        ListaPaginadaView<LeituraItem>(
          inventarioId: id,
          filtro: _filtro,
          vazio: 'Nenhuma leitura recebida pelo servidor para os filtros selecionados.',
          carregar: (u) => ref.read(inventarioRepositoryProvider).listarLeituras(
            id,
            filtro: _filtro,
            // Cursor = texto EXATO do servidor (microssegundos preservados).
            cursorRecebidoEm: u?.recebidoEmCursor,
            cursorId: u?.id,
          ),
          itemBuilder: (context, l) => CartaoRegistro(
            titulo: l.tombamentoLido,
            situacao: l.evidenciaPosterior
                ? const StatusChip(label: 'Evidência posterior', kind: AppStatusKind.neutral, icon: Icons.history_toggle_off)
                : const StatusChip(label: 'Contabilizável', kind: AppStatusKind.success, icon: Icons.check_circle_outline),
            dataHora: 'Lida em ${formatarDataHora(l.lidoEm)}',
            detalhes: [
              resultadosLeitura[l.resultado] ?? l.resultado,
              if (l.versaoEscopoDispositivo != null && l.versaoEscopoDispositivo! < l.versaoEscopoRecebimento)
                'Escopo defasado (v${l.versaoEscopoDispositivo} → v${l.versaoEscopoRecebimento})',
              if (l.anulada) 'ANULADA',
            ],
          ),
        ),
      ],
    );
  }
}
