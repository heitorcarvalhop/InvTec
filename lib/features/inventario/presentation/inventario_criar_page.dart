import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/responsive/breakpoints.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/page_header.dart';
import '../../../core/widgets/status_chip.dart';
import '../../setores/data/setor_repository_supabase.dart';
import '../../setores/domain/setor.dart';
import '../data/inventario_repository_supabase.dart';
import '../domain/inventario.dart';
import 'inventario_detalhe_page.dart';
import 'inventario_permissoes.dart';
import 'widgets/administracao_tabs.dart';
import 'widgets/inventario_comuns.dart';

/// Gerências habilitadas para abrir campanha NESTA versão. A estrutura aceita
/// outras no futuro (basta incluí-las aqui); por ora só a GETEC — e sempre
/// identificada pelo `setores.id` real, nunca por texto solto.
const gerenciasHabilitadasInventario = {'GETEC'};

String _chave(String s) => s.trim().toUpperCase();

final gerenciasHabilitadasProvider = FutureProvider.autoDispose<List<Setor>>((ref) async {
  final todos = await ref.watch(setorRepositoryProvider).listarAtivos();
  return todos
      .where((s) =>
          gerenciasHabilitadasInventario.contains(_chave(s.sigla ?? '')) ||
          gerenciasHabilitadasInventario.contains(_chave(s.nome)))
      .toList();
});

class InventarioCriarPage extends ConsumerWidget {
  const InventarioCriarPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => InventarioPermissaoGate(
    builder: (context) => ref.podeGerirInventario
        ? const _Formulario()
        : const EmptyState(
            icon: Icons.lock_outline,
            message: 'Somente ADMIN/GESTOR autorizados podem abrir campanhas de inventário.',
          ),
  );
}

class _Formulario extends ConsumerStatefulWidget {
  const _Formulario();
  @override
  ConsumerState<_Formulario> createState() => _FormularioState();
}

class _FormularioState extends ConsumerState<_Formulario> {
  final _form = GlobalKey<FormState>();
  final _nome = TextEditingController();
  final _ident = TextEditingController();
  final _desc = TextEditingController();
  late final _exercicio = TextEditingController(text: '${DateTime.now().year}');
  DateTime? _inicio;
  DateTime? _fim;
  DateTime _referencia = DateTime.now();
  Setor? _setor;
  final Set<String> _criterios = {'DISPONIVEL', 'EM_USO', 'EMPRESTADO', 'EM_MANUTENCAO'};
  String _fotos = 'OPCIONAIS';
  String _conservacao = 'OPCIONAL';
  String _aprovacao = 'EXIGE_OUTRO_APROVADOR';
  String _bloqueio = 'NENHUM';
  final List<(CandidatoEquipe, String)> _equipe = [];
  PreviaEscopo? _previa;
  bool _ocupado = false;
  String? _erro;

  @override
  void dispose() {
    for (final c in [_nome, _ident, _desc, _exercicio]) {
      c.dispose();
    }
    super.dispose();
  }

  void _invalidarPrevia() => _previa = null;

  Future<DateTime?> _escolherData(DateTime? atual) => showDatePicker(
    context: context,
    initialDate: atual ?? DateTime.now(),
    firstDate: DateTime(2000),
    lastDate: DateTime(2200),
  );

  Future<PreviaEscopo?> _calcularPrevia() async {
    if (_setor == null || _criterios.isEmpty) return null;
    setState(() { _ocupado = true; _erro = null; });
    try {
      final p = await ref.read(inventarioRepositoryProvider).previaEscopo(
        setorId: _setor!.id,
        criterios: _criterios.toList(),
      );
      if (mounted) setState(() => _previa = p);
      return p;
    } on AppException catch (e) {
      if (mounted) setState(() => _erro = e.message);
      return null;
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _criar() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    if (_setor == null) { setState(() => _erro = 'Gerência GETEC não encontrada entre os setores ativos.'); return; }
    if (_inicio == null || _fim == null) { setState(() => _erro = 'Informe o período da campanha.'); return; }
    if (_fim!.isBefore(_inicio!)) { setState(() => _erro = 'O fim do período não pode ser anterior ao início.'); return; }
    if (_criterios.isEmpty) { setState(() => _erro = 'Selecione ao menos um critério de inclusão.'); return; }

    final previa = _previa ?? await _calcularPrevia();
    if (previa == null || !mounted) return;
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (_) => _ConfirmarCriacao(
        previa: previa,
        criterios: _criterios.toList(),
        bloqueio: _bloqueio,
        qtdEquipe: _equipe.length,
        aprovacao: _aprovacao,
      ),
    );
    if (confirmou != true || !mounted) return;

    setState(() { _ocupado = true; _erro = null; });
    try {
      final r = await ref.read(inventarioRepositoryProvider).abrirInventario(
        NovoInventarioInput(
          nome: _nome.text.trim(),
          exercicio: int.parse(_exercicio.text.trim()),
          identificacao: _ident.text.trim(),
          descricao: _desc.text.trim().isEmpty ? null : _desc.text.trim(),
          setorId: _setor!.id,
          periodoInicio: _inicio!,
          periodoFim: _fim!,
          dataReferencia: _referencia,
          criteriosStatus: _criterios.toList(),
          politicaFotos: _fotos,
          politicaConservacao: _conservacao,
          politicaAprovacao: _aprovacao,
          equipe: [for (final e in _equipe) IntegranteEquipeInput(userId: e.$1.userId, funcao: e.$2)],
          bloqueio: _bloqueio,
        ),
      );
      if (!mounted) return;
      final aviso = r.avisoBloqueio;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(aviso == null
            ? 'Campanha criada com ${r.qtdPrevistos} bens previstos.'
            : 'Campanha criada, mas o bloqueio solicitado NÃO foi ativado: $aviso'),
        duration: const Duration(seconds: 8),
      ));
      context.go('/inventario/${r.inventarioId}');
    } on AppException catch (e) {
      if (mounted) setState(() => _erro = e.message); // validação do servidor, como veio
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mobile = context.screenSize == ScreenSize.mobile;
    final gerencias = ref.watch(gerenciasHabilitadasProvider);
    final global = ref.podeBloqueioGlobalInventario;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Form(
          key: _form,
          child: ListView(
            padding: EdgeInsets.all(mobile ? AppSpacing.md : AppSpacing.lg),
            children: [
              InvTecPageHeader(
                title: 'Nova campanha de inventário',
                subtitle: 'A campanha é aberta no servidor; o escopo e a fotografia inicial são registrados na criação.',
                compact: mobile,
                onBack: () => context.canPop() ? context.pop() : context.go('/inventario'),
              ),
              const SizedBox(height: AppSpacing.md),
              SecaoCard(
                titulo: 'Identificação',
                child: Column(children: [
                  TextFormField(
                    key: const Key('campo-nome'),
                    controller: _nome,
                    decoration: const InputDecoration(labelText: 'Nome da campanha'),
                    validator: (v) => (v ?? '').trim().length < 3 ? 'Informe ao menos 3 caracteres.' : null,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(children: [
                    Expanded(
                      child: TextFormField(
                        key: const Key('campo-identificacao'),
                        controller: _ident,
                        decoration: const InputDecoration(labelText: 'Identificação (ex.: INV-2026-01)'),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Obrigatório.' : null,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    SizedBox(
                      width: 120,
                      child: TextFormField(
                        key: const Key('campo-exercicio'),
                        controller: _exercicio,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Exercício'),
                        validator: (v) {
                          final n = int.tryParse((v ?? '').trim());
                          return (n == null || n < 2000 || n > 2200) ? 'Inválido.' : null;
                        },
                      ),
                    ),
                  ]),
                  const SizedBox(height: AppSpacing.sm),
                  TextFormField(controller: _desc, maxLines: 2, decoration: const InputDecoration(labelText: 'Descrição (opcional)')),
                  const SizedBox(height: AppSpacing.sm),
                  gerencias.when(
                    loading: () => const LinearProgressIndicator(),
                    error: (e, _) => AvisoBox(mensagemDeErro(e), kind: AppStatusKind.error, icone: Icons.error_outline),
                    data: (lista) {
                      if (lista.isEmpty) {
                        return const AvisoBox(
                          'Nenhuma gerência habilitada (GETEC) encontrada entre os setores ativos.',
                          kind: AppStatusKind.error, icone: Icons.error_outline,
                        );
                      }
                      _setor ??= lista.first;
                      return DropdownButtonFormField<Setor>(
                        key: const Key('campo-gerencia'),
                        initialValue: _setor,
                        decoration: const InputDecoration(labelText: 'Gerência abrangida'),
                        items: [for (final s in lista) DropdownMenuItem(value: s, child: Text(s.sigla ?? s.nome))],
                        onChanged: (s) => setState(() { _setor = s; _invalidarPrevia(); }),
                      );
                    },
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  const Text('Nesta versão, somente a GETEC pode abrir campanhas.', style: TextStyle(fontSize: 12)),
                ]),
              ),
              const SizedBox(height: AppSpacing.md),
              SecaoCard(
                titulo: 'Período e referência',
                child: Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
                  _CampoData(key: const Key('campo-inicio'), rotulo: 'Início', valor: _inicio, onTap: () async { final d = await _escolherData(_inicio); if (d != null) setState(() => _inicio = d); }),
                  _CampoData(key: const Key('campo-fim'), rotulo: 'Fim', valor: _fim, onTap: () async { final d = await _escolherData(_fim); if (d != null) setState(() => _fim = d); }),
                  _CampoData(key: const Key('campo-referencia'), rotulo: 'Data de referência', valor: _referencia, onTap: () async { final d = await _escolherData(_referencia); if (d != null) setState(() => _referencia = d); }),
                ]),
              ),
              const SizedBox(height: AppSpacing.md),
              SecaoCard(
                titulo: 'Critérios de inclusão',
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Bens da gerência com a situação patrimonial marcada entram no escopo.'),
                  for (final e in statusPatrimonioRotulos.entries)
                    CheckboxListTile(
                      key: Key('criterio-${e.key}'),
                      dense: true,
                      value: _criterios.contains(e.key),
                      title: Text(e.value),
                      onChanged: (v) => setState(() { v == true ? _criterios.add(e.key) : _criterios.remove(e.key); _invalidarPrevia(); }),
                    ),
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton.icon(
                    key: const Key('btn-previa'),
                    icon: const Icon(Icons.calculate_outlined),
                    label: const Text('Calcular prévia dos bens abrangidos'),
                    onPressed: _ocupado || _setor == null || _criterios.isEmpty ? null : _calcularPrevia,
                  ),
                  if (_previa != null) _PreviaView(previa: _previa!),
                ]),
              ),
              const SizedBox(height: AppSpacing.md),
              SecaoCard(
                titulo: 'Políticas da campanha',
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const AvisoBox(
                    'Políticas que exigem fotografias dependem do Storage privado de evidências estar configurado no '
                    'servidor. O servidor valida: se não estiver, a abertura é recusada com uma mensagem explicativa.',
                    icone: Icons.photo_camera_outlined, kind: AppStatusKind.warning,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text('Fotografias', style: Theme.of(context).textTheme.labelLarge),
                  RadioGroup<String>(
                    groupValue: _fotos,
                    onChanged: (v) => setState(() => _fotos = v ?? _fotos),
                    child: Column(children: [
                      for (final e in politicasFotos.entries)
                        RadioListTile<String>(
                          key: Key('foto-${e.key}'),
                          dense: true,
                          value: e.key,
                          title: Text(e.value),
                          subtitle: e.key == 'OPCIONAIS' ? null : const Text('Exige o Storage de evidências no servidor'),
                        ),
                    ]),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  DropdownButtonFormField<String>(
                    key: const Key('campo-conservacao'),
                    initialValue: _conservacao,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Avaliação do estado de conservação'),
                    items: [for (final e in politicasConservacao.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => setState(() => _conservacao = v ?? _conservacao),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  DropdownButtonFormField<String>(
                    key: const Key('campo-aprovacao'),
                    initialValue: _aprovacao,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Política de aprovação'),
                    items: [for (final e in politicasAprovacao.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
                    onChanged: (v) => setState(() => _aprovacao = v ?? _aprovacao),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  DropdownButtonFormField<String>(
                    key: const Key('campo-bloqueio'),
                    initialValue: _bloqueio,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Bloqueio de movimentações'),
                    items: [
                      const DropdownMenuItem(value: 'NENHUM', child: Text('Sem bloqueio agora')),
                      const DropdownMenuItem(value: 'GERENCIA', child: Text('Bloquear a gerência GETEC')),
                      if (global) const DropdownMenuItem(value: 'GLOBAL', child: Text('Bloqueio global (todas as gerências)')),
                    ],
                    onChanged: (v) => setState(() => _bloqueio = v ?? _bloqueio),
                  ),
                  if (!global)
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text('O bloqueio global exige permissão especial.', style: TextStyle(fontSize: 12)),
                    ),
                ]),
              ),
              const SizedBox(height: AppSpacing.md),
              SecaoCard(
                titulo: 'Equipe',
                acoes: [
                  OutlinedButton.icon(
                    key: const Key('btn-add-equipe-criar'),
                    icon: const Icon(Icons.person_add_alt_1_outlined),
                    label: const Text('Adicionar'),
                    onPressed: () async {
                      final r = await showDialog<(CandidatoEquipe, String)>(context: context, builder: (_) => const AdicionarIntegranteDialog());
                      if (r != null) setState(() => _equipe.add(r));
                    },
                  ),
                ],
                child: _equipe.isEmpty
                    ? const Text('Nenhum integrante agora. A equipe pode ser definida depois, na campanha.')
                    : Column(children: [
                        for (var i = 0; i < _equipe.length; i++)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(_equipe[i].$1.nome),
                            subtitle: Text(funcoesEquipe[_equipe[i].$2] ?? _equipe[i].$2),
                            trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _equipe.removeAt(i))),
                          ),
                      ]),
              ),
              if (_erro != null) ...[
                const SizedBox(height: AppSpacing.md),
                AvisoBox(_erro!, kind: AppStatusKind.error, icone: Icons.error_outline),
              ],
              const SizedBox(height: AppSpacing.lg),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  key: const Key('btn-criar'),
                  icon: _ocupado ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check),
                  label: const Text('Revisar e criar campanha'),
                  onPressed: _ocupado ? null : _criar,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CampoData extends StatelessWidget {
  const _CampoData({super.key, required this.rotulo, required this.valor, required this.onTap});
  final String rotulo;
  final DateTime? valor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 220,
    child: InkWell(
      onTap: onTap,
      child: InputDecorator(
        decoration: InputDecoration(labelText: rotulo, suffixIcon: const Icon(Icons.calendar_today_outlined, size: 18)),
        child: Text(valor == null ? 'Selecionar' : formatarData(valor)),
      ),
    ),
  );
}

class _PreviaView extends StatelessWidget {
  const _PreviaView({required this.previa});
  final PreviaEscopo previa;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.sm),
    child: AvisoBox(
      key: const Key('previa-resultado'),
      'Bens abrangidos: ${previa.totalNoEscopo} de ${previa.totalGerencia} da gerência '
      '(${previa.totalForaDoEscopo} fora dos critérios). '
      'Por situação: ${previa.porStatus.entries.map((e) => '${statusPatrimonioRotulos[e.key] ?? e.key}: ${e.value}').join(' · ')}',
      icone: Icons.fact_check_outlined,
    ),
  );
}

class _ConfirmarCriacao extends StatelessWidget {
  const _ConfirmarCriacao({
    required this.previa,
    required this.criterios,
    required this.bloqueio,
    required this.qtdEquipe,
    required this.aprovacao,
  });
  final PreviaEscopo previa;
  final List<String> criterios;
  final String bloqueio;
  final int qtdEquipe;
  final String aprovacao;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Confirmar abertura da campanha'),
    content: SizedBox(
      width: 460,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${previa.totalNoEscopo} bens previstos', key: const Key('confirma-previstos'), style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: AppSpacing.sm),
        Dado('Critérios', criterios.map((s) => statusPatrimonioRotulos[s] ?? s).join(', ')),
        Dado('Equipe', '$qtdEquipe integrante(s)'),
        Dado('Aprovação', politicasAprovacao[aprovacao] ?? aprovacao),
        Dado('Bloqueio', switch (bloqueio) { 'GERENCIA' => 'Gerência GETEC', 'GLOBAL' => 'GLOBAL (todas as gerências)', _ => 'Nenhum' }),
        const SizedBox(height: AppSpacing.sm),
        const AvisoBox(
          'A fotografia inicial do escopo é registrada agora e não pode ser alterada. '
          'Os critérios só poderão ser revisados depois por ADMIN, com justificativa.',
          icone: Icons.warning_amber_outlined, kind: AppStatusKind.warning,
        ),
      ]),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Voltar')),
      FilledButton(key: const Key('btn-confirmar-criacao'), onPressed: () => Navigator.pop(context, true), child: const Text('Criar campanha')),
    ],
  );
}
