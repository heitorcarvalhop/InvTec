import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../conferencia/presentation/conferencia_providers.dart';
import '../../data/inventario_repository_supabase.dart';
import '../../domain/finalizacao.dart';
import '../../domain/inventario.dart';
import '../../domain/tipo_documento.dart';
import '../../relatorio/domain/relatorio_servico.dart';
import '../../relatorio/domain/relatorio_xlsx.dart' show avisoPlanilhaLocal, mimeXlsx;
import '../../../auth/presentation/current_permissions_controller.dart';
import '../inventario_permissoes.dart';
import '../inventario_providers.dart';
import '../widgets/inventario_comuns.dart';
import 'finalizacao_providers.dart';
import 'integridade_resultado.dart';

/// Relatório, registro confiável, verificação e APROVAÇÃO INTERNA.
///
/// * O documento OFICIAL (relatório PDF, JSON, pacote de análise) é GERADO PELO SERVIDOR a
///   partir do dossiê congelado: o app só PEDE o registro e não envia conteúdo. O PDF gerado
///   no app é RASCUNHO/exportação local e nunca é aprovável.
/// * Aprovar/devolver só habilita para uma revisão OFICIAL, REGISTRADA com integridade
///   CONFIRMADA; o banco revalida tudo (natureza, dossiê, política de aprovador).
/// * Aprovação interna não é assinatura eletrônica nem homologação externa.
class DocumentosTab extends ConsumerStatefulWidget {
  const DocumentosTab({super.key, required this.inventario});
  final Inventario inventario;

  @override
  ConsumerState<DocumentosTab> createState() => _DocumentosTabState();
}

class _DocumentosTabState extends ConsumerState<DocumentosTab> {
  PacoteRelatorio? _pacote;
  bool _gerando = false;
  bool _ocupado = false;
  String _etapa = '';
  double? _fracao;
  String? _erro;
  DocumentoRegistrado? _ultimoRegistro;
  TipoDocumentoInventario? _ultimoTipo;
  final Set<String> _baixando = {};

  String get _id => widget.inventario.id;

  /// Situação impressa na capa do PDF LOCAL: o arquivo, fora do aplicativo, não pode ser confundido com o documento oficial
  /// (gerado pelo servidor, com revisão, digest do dossiê e assinatura). Por isso ele também NÃO traz número de revisão.
  static const _situacaoPdfLocal = 'RASCUNHO LOCAL — exportação gerada pelo aplicativo; NÃO certificada, NÃO assinada e NÃO aprovável';

  Future<void> _gerar() async {
    setState(() {
      _gerando = true;
      _erro = null;
      _pacote = null;
      _etapa = 'Preparando…';
      _fracao = 0;
    });
    try {
      final servico = await ref.read(relatorioServicoProvider.future);
      final pacote = await servico.gerar(
        _id,
        situacao: _situacaoPdfLocal,
        progresso: (e, f) {
          if (mounted) setState(() { _etapa = e; _fracao = f; });
        },
      );
      if (mounted) setState(() => _pacote = pacote);
    } on FalhaGeracaoRelatorio catch (e) {
      if (mounted) setState(() => _erro = '$e');
    } catch (e) {
      if (mounted) setState(() => _erro = 'Falha ao gerar o relatório: ${e is AppException ? e.message : e}');
    } finally {
      if (mounted) setState(() => _gerando = false);
    }
  }

  Future<void> _salvar(String nome, List<int> bytes, String mime) async {
    String mensagem;
    try {
      final ok = await ref.read(salvarArquivoProvider)(nome, Uint8List.fromList(bytes), mime);
      mensagem = ok ? 'Arquivo salvo: $nome' : 'Salvamento cancelado ou não concluído.';
    } catch (e) {
      // falha do sistema de arquivos/seletor: o usuário precisa saber que NADA foi salvo
      mensagem = 'Não foi possível salvar "$nome": ${e is AppException ? e.message : e}';
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(mensagem), duration: const Duration(seconds: 7)));
  }

  /// [bytes] == null: documento OFICIAL (gerado pelo servidor, nada é enviado). Com bytes: upload NÃO CERTIFICADO (caderno).
  Future<void> _registrar(String tipo, {Uint8List? bytes}) async {
    if (_ocupado) return;
    setState(() => _ocupado = true);
    try {
      DocumentoRegistrado? r;
      final ok = await executarOperacao(context, () async {
        final repo = ref.read(inventarioRepositoryProvider);
        r = bytes == null
            ? await repo.registrarDocumentoOficial(inventarioId: _id, tipo: tipo)
            : await repo.registrarDocumento(inventarioId: _id, tipo: tipo, bytes: bytes);
      }, sucesso: bytes == null ? 'Documento oficial gerado e registrado pelo servidor.' : 'Arquivo enviado (NÃO CERTIFICADO).');
      if (!ok || r == null || !mounted) return;
      setState(() {
        _ultimoRegistro = r;
        _ultimoTipo = TipoDocumentoInventario.porCodigo(tipo);
      });
      recarregarInventario(ref, _id);
      ref.invalidate(versoesDocumentaisProvider(_id));
      for (final t in TipoDocumentoInventario.values) {
        ref.invalidate(documentosPorTipoProvider((inventarioId: _id, tipo: t)));
      }
      ref.invalidate(situacaoDocumentalProvider(_id));
      if (!r!.confirmado && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('ATENÇÃO: a integridade NÃO foi confirmada pelo servidor. Não use este documento.')),
        );
      }
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _decidir(VersaoDocumental v, {required bool aprovar}) async {
    final obs = await pedirJustificativa(
      context,
      titulo: aprovar ? 'Aprovar relatório (revisão ${v.revisao})' : 'Devolver relatório (revisão ${v.revisao})',
      consequencias: aprovar
          ? 'Aprovação INTERNA do InvTec sobre o documento OFICIAL gerado pelo servidor a partir do dossiê congelado (SHA-256 ${v.sha256.substring(0, 12)}…). '
              'NÃO equivale a assinatura eletrônica nem a homologação externa. Baixe o documento e confira-o antes de aprovar: a aprovação vale para ESTE arquivo, '
              'não para PDFs gerados no aplicativo. A política da campanha '
              '(${widget.inventario.politicaAprovacao == 'EXIGE_OUTRO_APROVADOR' ? 'exige aprovador diferente de quem finalizou' : 'permite autoaprovação'}) é verificada no servidor.'
          : 'O relatório volta para correção: peça ao servidor uma nova revisão oficial e submeta-a. A campanha NÃO reabre para leituras.',
      rotuloCampo: aprovar ? 'Observação (opcional)' : 'Motivo da devolução',
      minimo: aprovar ? 0 : 10,
      confirmar: aprovar ? 'Aprovar' : 'Devolver',
      destrutivo: !aprovar,
    );
    if (obs == null || !mounted) return;
    final repo = ref.read(inventarioRepositoryProvider);
    setState(() => _ocupado = true);
    try {
      final ok = await executarOperacao(
        context,
        () => aprovar
            ? repo.aprovar(inventarioId: _id, documentoId: v.documentoId, observacao: obs.isEmpty ? null : obs)
            : repo.devolver(inventarioId: _id, documentoId: v.documentoId, observacao: obs),
        sucesso: aprovar ? 'Relatório aprovado internamente.' : 'Relatório devolvido.',
      );
      if (ok && mounted) _recarregar();
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _submeter() async {
    setState(() => _ocupado = true);
    try {
      final ok = await executarOperacao(
        context,
        () => ref.read(inventarioRepositoryProvider).submeterRevisao(_id),
        sucesso: 'Revisão submetida para nova decisão.',
      );
      if (ok && mounted) _recarregar();
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  void _aviso(String texto) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(texto), duration: const Duration(seconds: 7)));
  }

  /// Baixa um documento registrado (PDF, JSON, TXT ou caderno). O repositório confere o SHA-256 contra o registro;
  /// o nome, a extensão e o tipo MIME vêm do TIPO do documento, nunca do conteúdo.
  Future<void> _baixar(VersaoDocumental v) async {
    final tipo = v.tipoDocumento;
    if (tipo == null) {
      _aviso('Tipo de documento desconhecido (${v.tipo}): este aplicativo não sabe baixá-lo com segurança.');
      return;
    }
    if (_baixando.contains(v.documentoId)) return;
    setState(() => _baixando.add(v.documentoId));
    try {
      final bytes = await ref.read(inventarioRepositoryProvider).baixarDocumento(v.documentoId);
      if (bytes.isEmpty) {
        _aviso('O servidor devolveu um arquivo vazio para ${tipo.rotulo} (revisão ${v.revisao}). Nada foi salvo.');
        return;
      }
      await _salvar(tipo.nomeArquivo(v.revisao), bytes, tipo.mime);
    } on AppException catch (e) {
      _aviso('Falha ao baixar ${tipo.rotulo} (revisão ${v.revisao}): ${e.message}');
    } catch (e) {
      _aviso('Falha ao baixar ${tipo.rotulo} (revisão ${v.revisao}). Verifique a conexão e tente novamente. ($e)');
    } finally {
      if (mounted) setState(() => _baixando.remove(v.documentoId));
    }
  }

  void _recarregar() {
    recarregarInventario(ref, _id);
    ref.invalidate(versoesDocumentaisProvider(_id));
    for (final t in TipoDocumentoInventario.values) {
      ref.invalidate(documentosPorTipoProvider((inventarioId: _id, tipo: t)));
    }
    ref.invalidate(situacaoDocumentalProvider(_id));
    ref.invalidate(resultadoFinalProvider(_id));
    ref.invalidate(integridadeResultadoProvider(_id));
  }

  /// Registrar, aprovar, devolver e submeter só habilitam com a integridade do
  /// resultado CONFIRMADA pelo servidor. Verificando, comprometido ou
  /// indisponível bloqueiam (o banco recusa decisões sobre resultado
  /// comprometido de qualquer forma; esta é só a camada de interface).
  bool get _integridadeConfirmada =>
      situacaoIntegridade(ref.watch(integridadeResultadoProvider(_id))) == SituacaoIntegridade.integro;

  @override
  Widget build(BuildContext context) {
    final congelado = InventarioStatus.congelado(widget.inventario.status);
    final gerir = ref.podeGerirInventario;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      children: [
        const AvisoBox(
          'A aprovação é INTERNA ao InvTec: não é assinatura eletrônica nem homologação externa. '
          'Só é aprovável o documento OFICIAL, GERADO PELO SERVIDOR a partir do dossiê congelado do resultado e com integridade verificada. '
          'PDFs/arquivos gerados ou enviados pelo aplicativo são rascunho/não certificados e nunca podem ser aprovados.',
          icone: Icons.verified_outlined,
          kind: AppStatusKind.warning,
        ),
        const SizedBox(height: AppSpacing.md),
        SecaoCard(
          titulo: 'Situação documental',
          child: AsyncCorpo(
            valor: ref.watch(situacaoDocumentalProvider(_id)),
            onRetry: () => ref.invalidate(situacaoDocumentalProvider(_id)),
            builder: (s) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Dado('Versões registradas do relatório', '${s.totalVersoes}'),
                Dado('Versão aprovada vigente', s.revisaoVigente == null ? 'Nenhuma' : 'Revisão ${s.revisaoVigente}'),
                Dado('Revisão pendente de decisão', s.haRevisaoPendente ? 'Revisão ${s.revisaoPendente}' : 'Nenhuma'),
                if (s.revisaoVigente != null && s.haRevisaoPendente)
                  const Padding(
                    padding: EdgeInsets.only(top: AppSpacing.xs),
                    child: Text('A revisão pendente NÃO substitui a versão aprovada vigente até ser aprovada.'),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        if (congelado) ...[
          SecaoCard(titulo: 'Integridade do resultado congelado', child: IntegridadeResultadoIndicador(inventarioId: _id)),
          const SizedBox(height: AppSpacing.md),
        ],
        if (!congelado)
          const SecaoCard(
            titulo: 'Relatório técnico',
            child: Text('O relatório só pode ser gerado depois da finalização, a partir do resultado congelado.'),
          )
        else
          _cartaoGeracao(gerir),
        if (congelado && gerir) ...[const SizedBox(height: AppSpacing.md), _cartaoRegistroOficial()],
        const SizedBox(height: AppSpacing.md),
        if (congelado) _cartaoVersoes(gerir),
        if (congelado) ...[const SizedBox(height: AppSpacing.md), _cartaoOutrosDocumentos()],
      ],
    );
  }

  Widget _cartaoRegistroOficial() {
    final ultimo = _ultimoRegistro;
    final bloqueado = _ocupado || !_integridadeConfirmada;
    return SecaoCard(
      titulo: 'Documentos oficiais (gerados pelo servidor)',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'O servidor GERA o documento a partir do dossiê congelado (resultado, itens, leituras, divergências e revisões), grava no armazenamento privado '
            'e reverifica o arquivo gravado. O aplicativo NÃO envia conteúdo: o arquivo que você aprova é o gerado pelo servidor, não o PDF local. '
            'O aplicativo não declara nem "atesta" nada ao servidor.',
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text(
            'Somente o relatório geral (PDF) passa por aprovação institucional. O JSON e o pacote de análise (TXT) são exportações oficiais '
            'quanto à origem (geradas pelo servidor), mas NÃO são aprovados nem aprováveis.',
            key: Key('aviso-aprovacao-so-pdf'),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
            FilledButton.icon(
              key: const Key('btn-registrar-relatorio'),
              icon: const Icon(Icons.cloud_done_outlined),
              label: const Text('Gerar relatório oficial (PDF)'),
              onPressed: bloqueado ? null : () => _registrar('RELATORIO_GERAL'),
            ),
            OutlinedButton(
              key: const Key('btn-registrar-json'),
              onPressed: bloqueado ? null : () => _registrar('EXPORTACAO_DADOS'),
              child: const Text('Gerar JSON oficial'),
            ),
            OutlinedButton(
              key: const Key('btn-registrar-pacote'),
              onPressed: bloqueado ? null : () => _registrar('PACOTE_ANALISE'),
              child: const Text('Gerar pacote de análise oficial'),
            ),
          ]),
          if (ultimo != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Dado(
              'Último registro',
              '${_ultimoTipo == null ? '' : '${_ultimoTipo!.titulo} · '}revisão ${ultimo.revisao}${ultimo.repetida ? ' (já existia para este dossiê)' : ''}',
            ),
            Dado('SHA-256 calculado pelo servidor', ultimo.sha256),
            ultimo.oficial
                ? const StatusChip(label: 'Documento oficial (gerado no servidor)', kind: AppStatusKind.success)
                : const StatusChip(label: 'NÃO certificado', kind: AppStatusKind.error),
            ultimo.confirmado
                ? const StatusChip(label: 'Integridade confirmada', kind: AppStatusKind.success)
                : const AvisoBox('Integridade NÃO confirmada pelo servidor.', icone: Icons.error_outline, kind: AppStatusKind.error),
          ],
        ],
      ),
    );
  }

  Widget _cartaoGeracao(bool gerir) {
    final p = _pacote;
    return SecaoCard(
      titulo: 'Gerar relatório e exportações',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Gera o Relatório Técnico (PDF), o caderno de evidências, CSV, JSON, a planilha Excel (.xlsx) e o pacote de prompt para análise externa por IA '
            'a partir do resultado CONGELADO — não do cadastro atual. O app nunca envia dados a serviços de IA. '
            'Estes arquivos são EXPORTAÇÕES LOCAIS: não são documentos institucionais, não são assinados nem aprovados.',
          ),
          const SizedBox(height: AppSpacing.sm),
          FilledButton.icon(
            key: const Key('btn-gerar-relatorio'),
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: Text(p == null ? 'Gerar documentos' : 'Gerar novamente'),
            onPressed: _gerando || _ocupado ? null : () => _gerar(),
          ),
          if (_gerando) ...[
            const SizedBox(height: AppSpacing.sm),
            LinearProgressIndicator(value: _fracao),
            const SizedBox(height: AppSpacing.xs),
            Text(_etapa, key: const Key('etapa-geracao')),
          ],
          if (_erro != null) ...[
            const SizedBox(height: AppSpacing.sm),
            AvisoBox(_erro!, icone: Icons.error_outline, kind: AppStatusKind.error),
          ],
          if (p != null) ..._resumoPacote(p, gerir),
        ],
      ),
    );
  }

  List<Widget> _resumoPacote(PacoteRelatorio p, bool gerir) {
    final consistente = p.reconciliacao.isEmpty;
    final id = _id.length >= 8 ? _id.substring(0, 8) : _id;
    return [
      const SizedBox(height: AppSpacing.md),
      Dado('Relatório (PDF)', '${(p.relatorioPdf.length / 1024).round()} KB'),
      Dado('Caderno de evidências (PDF)', '${(p.cadernoPdf.length / 1024).round()} KB'),
      Dado('SHA-256 local do relatório', p.sha256Relatorio),
      const SizedBox(height: AppSpacing.xs),
      consistente
          ? const StatusChip(label: 'Totais dos itens batem com o resultado congelado', kind: AppStatusKind.success)
          : AvisoBox(
              'INCONSISTÊNCIA entre os itens e o resultado congelado — o registro está bloqueado:\n${p.reconciliacao.join('\n')}',
              icone: Icons.error_outline,
              kind: AppStatusKind.error,
            ),
      for (final a in p.dados.avisos) Padding(padding: const EdgeInsets.only(top: 4), child: Text('• $a')),
      const SizedBox(height: AppSpacing.sm),
      Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
        OutlinedButton(key: const Key('btn-salvar-pdf'), onPressed: () => _salvar('relatorio_inventario_$id.pdf', p.relatorioPdf, 'application/pdf'), child: const Text('Salvar PDF (rascunho)')),
        OutlinedButton(onPressed: () => _salvar('caderno_evidencias_$id.pdf', p.cadernoPdf, 'application/pdf'), child: const Text('Salvar caderno')),
        OutlinedButton(onPressed: () => _salvar('inventario_itens_$id.csv', bytesTexto(p.csvItens), 'text/csv'), child: const Text('CSV (itens)')),
        OutlinedButton(onPressed: () => _salvar('inventario_leituras_$id.csv', bytesTexto(p.csvLeituras), 'text/csv'), child: const Text('CSV (leituras)')),
        OutlinedButton(onPressed: () => _salvar('inventario_divergencias_$id.csv', bytesTexto(p.csvDivergencias), 'text/csv'), child: const Text('CSV (divergências)')),
        OutlinedButton(onPressed: () => _salvar('inventario_movimentacoes_$id.csv', bytesTexto(p.csvMovimentacoes), 'text/csv'), child: const Text('CSV (movimentações)')),
        OutlinedButton.icon(
          key: const Key('btn-salvar-xlsx'),
          icon: const Icon(Icons.table_chart_outlined),
          label: const Text('Planilha Excel (.xlsx) — exportação local'),
          onPressed: () => _salvar('inventario_planilha_$id.xlsx', p.planilhaXlsx, mimeXlsx),
        ),
        OutlinedButton(onPressed: () => _salvar('inventario_$id.json', bytesTexto(p.json), 'application/json'), child: const Text('JSON')),
        OutlinedButton(onPressed: () => _salvar('prompt_ia_$id.txt', bytesTexto(p.promptIa), 'text/plain'), child: const Text('Salvar prompt de IA')),
        OutlinedButton(
          key: const Key('btn-copiar-prompt'),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: p.promptIa));
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Prompt copiado. Cole-o apenas em ferramenta autorizada pela instituição.')));
          },
          child: const Text('Copiar prompt de IA'),
        ),
      ]),
      const SizedBox(height: AppSpacing.sm),
      const AvisoBox(avisoPlanilhaLocal, icone: Icons.info_outline, kind: AppStatusKind.warning),
      if (gerir) ...[
        const SizedBox(height: AppSpacing.md),
        const Divider(),
        const Text('Caderno de evidências (arquivo do aplicativo — NÃO CERTIFICADO)', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: AppSpacing.xs),
        const Text(
          'Pode ser guardado no servidor como anexo, mas o servidor NÃO verifica o conteúdo: fica marcado como NÃO CERTIFICADO e nunca é aprovável.',
        ),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          key: const Key('btn-registrar-caderno'),
          icon: const Icon(Icons.cloud_upload_outlined),
          label: const Text('Enviar caderno (não certificado)'),
          onPressed: _ocupado || !consistente || !_integridadeConfirmada ? null : () => _registrar('CADERNO_EVIDENCIAS', bytes: p.cadernoPdf),
        ),
      ],
    ];
  }

  Widget _cartaoVersoes(bool gerir) => SecaoCard(
    titulo: 'Versões do relatório',
    child: AsyncCorpo(
      valor: ref.watch(versoesDocumentaisProvider(_id)),
      onRetry: () => ref.invalidate(versoesDocumentaisProvider(_id)),
      builder: (versoes) {
        if (versoes.isEmpty) return const Text('Nenhum relatório registrado ainda. A aprovação está bloqueada.');
        final maisRecente = versoes.map((v) => v.revisao).reduce((a, b) => a > b ? a : b);
        final haDevolvida = versoes.any((v) => v.statusDocumento == 'DEVOLVIDO');
        final campanhaDevolvida = widget.inventario.status == InventarioStatus.devolvido;
        final novaRevisaoPronta = versoes.any((v) => v.decidivel && v.revisao == maisRecente);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final v in versoes) _linhaVersao(v, v.revisao == maisRecente, gerir),
            if (gerir && campanhaDevolvida && haDevolvida && novaRevisaoPronta)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: FilledButton.icon(
                  key: const Key('btn-submeter-revisao'),
                  icon: const Icon(Icons.send_outlined),
                  label: const Text('Submeter revisão para nova decisão'),
                  onPressed: _ocupado || !_integridadeConfirmada ? null : _submeter,
                ),
              ),
          ],
        );
      },
    ),
  );

  /// Exportações oficiais (JSON, TXT) e anexo (caderno): cada tipo é consultado à parte e a falha de um não esconde os demais.
  Widget _cartaoOutrosDocumentos() => SecaoCard(
    titulo: 'Exportações oficiais e anexos',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AvisoBox(
          'JSON e pacote de análise (TXT) são gerados pelo servidor a partir do dossiê congelado, mas NÃO possuem aprovação institucional: '
          'só o relatório geral (PDF) é aprovado. O caderno de evidências é enviado pelo aplicativo e NÃO é certificado.',
          icone: Icons.info_outline,
        ),
        for (final t in const [TipoDocumentoInventario.exportacaoDados, TipoDocumentoInventario.pacoteAnalise, TipoDocumentoInventario.cadernoEvidencias])
          _secaoTipo(t),
      ],
    ),
  );

  Widget _secaoTipo(TipoDocumentoInventario tipo) {
    final provider = documentosPorTipoProvider((inventarioId: _id, tipo: tipo));
    return Padding(
      key: Key('secao-${tipo.codigo}'),
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tipo.titulo, style: const TextStyle(fontWeight: FontWeight.bold)),
          Text(tipo.descricao, style: Theme.of(context).textTheme.bodySmall),
          AsyncCorpo(
            valor: ref.watch(provider),
            onRetry: () => ref.invalidate(provider),
            builder: (versoes) {
              if (versoes.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    tipo.geradoPeloServidor ? 'Nenhuma versão registrada ainda.' : 'Nenhum arquivo enviado.',
                    key: Key('vazio-${tipo.codigo}'),
                  ),
                );
              }
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final v in versoes) _linhaVersao(v, false, false)]);
            },
          ),
        ],
      ),
    );
  }

  Widget _linhaVersao(VersaoDocumental v, bool maisRecente, bool gerir) {
    final tipo = v.tipoDocumento;
    final aprovavel = v.aprovavel;
    final prefixo = tipo?.sufixoChave ?? '${v.tipo}-';
    // Decidir exige a permissão específica `inventario.aprovar` (o banco revalida perfil e política).
    final decidirPorPapel = aprovavel &&
        gerir &&
        ref.hasPermission('inventario.aprovar') &&
        v.decidivel &&
        maisRecente &&
        (widget.inventario.status == InventarioStatus.finalizado || widget.inventario.status == InventarioStatus.aprovado);
    // além do papel e do estado, o servidor precisa ter confirmado a integridade do resultado
    final integro = _integridadeConfirmada;
    final decidir = decidirPorPapel && integro;
    final baixando = _baixando.contains(v.documentoId);
    final formato = tipo?.formato;
    return Padding(
      key: Key('versao-$prefixo${v.revisao}'),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(spacing: AppSpacing.sm, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Revisão ${v.revisao}', style: const TextStyle(fontWeight: FontWeight.bold)),
            if (formato != null) StatusChip(label: formato, kind: AppStatusKind.neutral),
            StatusChip(label: _rotuloEstado(v), kind: _tipoEstado(v)),
            v.integridadeConfirmada
                ? const StatusChip(label: 'Integridade verificada', kind: AppStatusKind.success)
                : const StatusChip(label: 'Integridade NÃO verificada', kind: AppStatusKind.error),
            if (v.versaoAprovadaVigente) const StatusChip(label: 'Versão aprovada vigente', kind: AppStatusKind.success),
            v.oficial
                ? const StatusChip(label: 'Oficial (gerado no servidor)', kind: AppStatusKind.success)
                : const StatusChip(label: 'NÃO certificado', kind: AppStatusKind.error),
            if (!aprovavel) const StatusChip(label: 'Sem aprovação institucional', kind: AppStatusKind.neutral),
          ]),
          Text('SHA-256: ${v.sha256}', style: Theme.of(context).textTheme.bodySmall),
          if (v.registradoEm != null) Text('Registrada em ${formatarDataHora(v.registradoEm)}', style: Theme.of(context).textTheme.bodySmall),
          if (v.observacaoDecisao != null) Text('Decisão: ${v.observacaoDecisao}', style: Theme.of(context).textTheme.bodySmall),
          Wrap(spacing: AppSpacing.sm, children: [
            if (v.integridadeConfirmada && tipo != null)
              TextButton.icon(
                key: Key('btn-baixar-$prefixo${v.revisao}'),
                icon: baixando
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download_outlined),
                label: Text(baixando ? 'Baixando…' : (aprovavel ? 'Baixar (confere o hash)' : 'Baixar $formato (confere o hash)')),
                onPressed: baixando ? null : () => _baixar(v),
              ),
            if (decidir) ...[
              FilledButton(key: Key('btn-aprovar-${v.revisao}'), onPressed: _ocupado ? null : () => _decidir(v, aprovar: true), child: const Text('Aprovar')),
              OutlinedButton(key: Key('btn-devolver-${v.revisao}'), onPressed: _ocupado ? null : () => _decidir(v, aprovar: false), child: const Text('Devolver')),
            ],
          ]),
          if (!v.integridadeConfirmada && v.statusDocumento == 'REGISTRADO')
            Text(aprovavel ? 'Aprovação e download bloqueados: integridade ainda não confirmada.' : 'Download bloqueado: integridade ainda não confirmada.'),
          if (aprovavel && !v.oficial && v.statusDocumento == 'REGISTRADO')
            Text('Aprovação bloqueada: documento NÃO certificado (o conteúdo não foi gerado pelo servidor a partir do dossiê congelado).', key: Key('bloqueio-nao-certificado-${v.revisao}')),
          if (!aprovavel && !v.oficial && v.statusDocumento == 'REGISTRADO')
            const Text('Arquivo enviado pelo aplicativo: o servidor não verifica o conteúdo. NÃO é certificado e nunca é aprovável.'),
          if (tipo == null) Text('Tipo de documento desconhecido (${v.tipo}): não é possível baixá-lo por este aplicativo.'),
          if (decidirPorPapel && !integro)
            Text(
              'Aprovar e devolver bloqueados: a integridade do resultado congelado não está confirmada (veja o quadro acima).',
              key: Key('bloqueio-integridade-${v.revisao}'),
            ),
        ],
      ),
    );
  }

  String _rotuloEstado(VersaoDocumental v) {
    if (!v.aprovavel && v.statusDocumento == 'REGISTRADO') return v.oficial ? 'Registrado' : 'Não certificado';
    return switch (v.statusDocumento) {
      'APROVADO' => 'Aprovada',
      'DEVOLVIDO' => 'Devolvida',
      'SUBSTITUIDO' => 'Substituída',
      _ => v.oficial ? 'Aguardando decisão' : 'Não aprovável',
    };
  }

  AppStatusKind _tipoEstado(VersaoDocumental v) {
    if (!v.aprovavel && v.statusDocumento == 'REGISTRADO') return v.oficial ? AppStatusKind.neutral : AppStatusKind.error;
    return switch (v.statusDocumento) {
      'APROVADO' => AppStatusKind.success,
      'DEVOLVIDO' => AppStatusKind.error,
      'SUBSTITUIDO' => AppStatusKind.neutral,
      _ => v.oficial ? AppStatusKind.warning : AppStatusKind.error,
    };
  }
}
