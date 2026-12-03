import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../conferencia/domain/conferencia_exportacao.dart' show FontesPdf;
import 'relatorio_dados.dart';

/// Identificação documental exibida na capa.
class IdentidadeDocumento {
  const IdentidadeDocumento({
    this.revisao,
    this.situacao = 'Relatório técnico — aguardando aprovação interna',
    this.logoInvTec,
  });

  /// `null` = ainda NÃO registrado como documento (rascunho local).
  final int? revisao;
  final String situacao;

  /// Só se o arquivo existir e for autorizado no projeto (hoje: logotipo do InvTec).
  final Uint8List? logoInvTec;

  String get rotuloVersao => revisao == null ? 'Rascunho local (ainda não registrado)' : 'Revisão $revisao';
}

String _s(Object? v) {
  final t = v?.toString().trim() ?? '';
  return t.isEmpty ? '—' : t;
}

String _n(Object? v) => v == null ? '—' : '$v';

DateTime? _parse(Object? v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();

String _dh(Object? v) {
  final d = _parse(v);
  if (d == null) return '—';
  String p(int n) => n.toString().padLeft(2, '0');
  return '${p(d.day)}/${p(d.month)}/${d.year} ${p(d.hour)}:${p(d.minute)}';
}

String _d(Object? v) {
  final d = _parse(v);
  if (d == null) return '—';
  String p(int n) => n.toString().padLeft(2, '0');
  return '${p(d.day)}/${p(d.month)}/${d.year}';
}

/// Quebra tokens muito longos sem espaço (o PDF só quebra em espaços).
String _q(Object? v, {int max = 30}) {
  final t = _s(v).replaceAll(RegExp(r'[\r\n\t]+'), ' ');
  return t.split(' ').map((p) {
    if (p.length <= max) return p;
    final b = StringBuffer();
    for (var i = 0; i < p.length; i += max) {
      if (i > 0) b.write(' ');
      b.write(p.substring(i, (i + max).clamp(0, p.length)));
    }
    return b.toString();
  }).join(' ');
}

const _resultadoRotulo = {
  'ENCONTRADO_SEM_DIVERGENCIA': 'Encontrado, sem divergência',
  'ENCONTRADO_COM_DIVERGENCIA': 'Encontrado, com divergência',
  'NAO_ENCONTRADO': 'Não encontrado na conferência',
  'ENCONTRADO': 'Encontrado',
  'DIVERGENTE_LOCALIZACAO': 'Localização divergente',
  'OUTRA_GERENCIA': 'Outra gerência',
  'NAO_IDENTIFICADO': 'Não identificado',
  'FORA_DO_ESCOPO': 'Fora do escopo',
};
const _divTipo = {
  'LOCALIZACAO_DIVERGENTE': 'Localização divergente',
  'OUTRA_GERENCIA': 'Bem de outra gerência',
  'NAO_IDENTIFICADO': 'Etiqueta não identificada',
  'FORA_DO_ESCOPO': 'Fora do escopo',
  'CONFLITO_ENTRE_CONFERENCIAS': 'Conflito entre conferências',
};
const _divStatus = {'PENDENTE': 'Pendente de revisão', 'ENCAMINHADA': 'Em análise', 'CONFIRMADA': 'Confirmada', 'DESCARTADA': 'Descartada'};
const _consRotulo = {'BOM': 'Bom', 'REGULAR': 'Regular', 'RUIM': 'Ruim', 'POSSIVELMENTE_INSERVIVEL': 'Possivelmente inservível', 'NAO_AVALIADO': 'Não avaliado', 'NAO_INFORMADO': 'Não informado'};
const _faseRotulo = {'ANTERIOR_AO_INVENTARIO': 'Anterior ao inventário', 'DURANTE_CAMPANHA': 'Durante a campanha', 'POSTERIOR_A_FINALIZACAO': 'Posterior à finalização'};
const _statusPat = {'DISPONIVEL': 'Disponível', 'EM_USO': 'Em uso', 'EMPRESTADO': 'Emprestado', 'EM_MANUTENCAO': 'Em manutenção', 'BAIXADO': 'Baixado'};

// Mesmos rótulos do relatório, reaproveitados pela planilha Excel (uma só fonte de tradução dos códigos).
const rotulosResultado = _resultadoRotulo;
const rotulosDivergenciaTipo = _divTipo;
const rotulosDivergenciaStatus = _divStatus;
const rotulosConservacao = _consRotulo;
const rotulosStatusPatrimonio = _statusPat;

const _secoes = <(String, String)>[
  ('ident', '1. Identificação e metodologia'),
  ('resumo', '2. Resumo executivo'),
  ('patrimonios', '3. Patrimônios e localizações'),
  ('movimentacoes', '4. Movimentações patrimoniais'),
  ('conferencias', '5. Conferências e sessões'),
  ('divergencias', '6. Divergências e pendências'),
  ('conservacao', '7. Conservação e fotografias'),
  ('auditoria', '8. Escopo, bloqueios e auditoria'),
  ('conclusao', '9. Conclusão'),
  ('anexoA', 'Anexo A — Bens não encontrados na conferência'),
  ('anexoB', 'Anexo B — Histórico completo das leituras'),
  ('anexoC', 'Anexo C — Referências às evidências fotográficas'),
  ('anexoD', 'Anexo D — Histórico de posse'),
  ('anexoE', 'Anexo E — Eventos administrativos'),
];

/// Relatório Técnico de Inventário Patrimonial (GETEC/SEMAD-GO).
///
/// Duas passagens de layout: a 1ª descobre em que página cada seção começa; a
/// 2ª imprime o sumário COM os números reais. Sem limite artificial de páginas.
/// Texto 100 % Unicode (Roboto). Só usa os dados recebidos — dado ausente
/// aparece como "—", nunca inventado.
Future<Uint8List> gerarRelatorioPdf(
  DadosRelatorio d, {
  required FontesPdf fontes,
  IdentidadeDocumento identidade = const IdentidadeDocumento(),
}) async {
  final paginas = <String, int>{};
  await _montar(d, fontes, identidade, paginas, <String, int>{});
  return _montar(d, fontes, identidade, <String, int>{}, paginas);
}

Future<Uint8List> _montar(
  DadosRelatorio d,
  FontesPdf f,
  IdentidadeDocumento id,
  Map<String, int> coletar,
  Map<String, int> toc,
) {
  final doc = pw.Document(
    title: 'Relatório Técnico de Inventário Patrimonial — ${d.campanha['nome'] ?? ''}',
    author: 'InvTec',
    subject: 'Inventário patrimonial GETEC/SEMAD-GO',
    keywords: 'invtec-resultado:${d.hashResultado}',
    theme: pw.ThemeData.withFont(base: f.regular, bold: f.bold),
  );
  const corpo = pw.TextStyle(fontSize: 9);

  pw.Widget secao(String chave, String titulo) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
    pw.Builder(builder: (ctx) {
      coletar[chave] = ctx.pageNumber;
      return pw.SizedBox();
    }),
    pw.SizedBox(height: 6),
    pw.Header(level: 0, text: titulo, textStyle: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
  ]);
  pw.Widget sub(String t) => pw.Padding(padding: const pw.EdgeInsets.only(top: 8, bottom: 3), child: pw.Text(t, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)));
  pw.Widget par(String t) => pw.Padding(padding: const pw.EdgeInsets.only(bottom: 3), child: pw.Text(t, style: corpo));
  pw.Widget kv(String k, Object? v) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 1),
    child: pw.RichText(text: pw.TextSpan(children: [pw.TextSpan(text: '$k: ', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)), pw.TextSpan(text: _s(v), style: corpo)])),
  );
  // Tabelas em BLOCOS de linhas: um pw.Table gigante dentro do MultiPage é
  // re-medido a cada página (custo quadrático — 3.000 bens levavam > 6 min).
  // Em blocos pequenos o custo é linear; o cabeçalho se repete a cada bloco.
  List<pw.Widget> tabela(List<String> cab, List<List<String>> linhas, {Map<int, pw.TableColumnWidth>? larguras, double fonte = 7.5}) {
    if (linhas.isEmpty) return [par('Nenhum registro.')];
    const bloco = 25;
    return [
      for (var i = 0; i < linhas.length; i += bloco)
        pw.TableHelper.fromTextArray(
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: fonte),
          cellStyle: pw.TextStyle(fontSize: fonte),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
          cellPadding: const pw.EdgeInsets.all(2.5),
          columnWidths: larguras,
          headerCount: 1,
          data: [cab, ...linhas.sublist(i, (i + bloco).clamp(0, linhas.length))],
        ),
    ];
  }

  final c = d.campanha, r = d.resultado, ind = d.indicadores;
  final previstos = (ind['previstos'] as num?)?.toInt() ?? 0;
  final encontrados = (ind['encontrados_unicos'] as num?)?.toInt() ?? 0;
  final pct = previstos == 0 ? null : (100.0 * encontrados / previstos);
  final pendencias = Map<String, dynamic>.from(r['pendencias_na_finalizacao'] as Map? ?? const {});
  final equipe = (d.cabecalho['equipe'] as List? ?? const []).cast<Map>();
  final sessoes = (d.cabecalho['sessoes'] as List? ?? const []).cast<Map>();
  final versoes = (d.cabecalho['versoes_escopo'] as List? ?? const []).cast<Map>();
  final bloqueios = (d.cabecalho['bloqueios'] as List? ?? const []).cast<Map>();
  final excecoes = (d.cabecalho['excecoes_bloqueio'] as List? ?? const []).cast<Map>();
  final eventos = (d.cabecalho['eventos'] as List? ?? const []).cast<Map>();
  final datas = Map<String, dynamic>.from(d.cabecalho['datas'] as Map? ?? const {});
  final cons = Map<String, dynamic>.from(d.cabecalho['conservacao'] as Map? ?? const {});
  final evMeta = Map<String, dynamic>.from(d.cabecalho['evidencias'] as Map? ?? const {});
  final aprovacoes = (d.cabecalho['aprovacoes'] as List? ?? const []).cast<Map>();
  final porResultado = <String, int>{};
  for (final i in d.itens) {
    final k = '${i['resultado_final']}';
    porResultado[k] = (porResultado[k] ?? 0) + 1;
  }
  final naoEncontrados = d.itens.where((i) => i['resultado_final'] == 'NAO_ENCONTRADO').toList();
  final leiturasPorResultado = Map<String, dynamic>.from(d.cabecalho['leituras_por_resultado'] as Map? ?? const {});
  int lr(String chave) => (leiturasPorResultado[chave] as num?)?.toInt() ?? 0;

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.fromLTRB(32, 30, 32, 34),
      maxPages: 100000,
      header: (ctx) => ctx.pageNumber == 1
          ? pw.SizedBox()
          : pw.Text('InvTec — Relatório Técnico de Inventário Patrimonial — GETEC/SEMAD-GO — ${_s(c['nome'])} (${_s(c['exercicio'])})', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      footer: (ctx) => ctx.pageNumber == 1
          ? pw.SizedBox()
          : pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
              pw.Text('${id.rotuloVersao} · resultado ${d.hashResultado.length >= 12 ? d.hashResultado.substring(0, 12) : d.hashResultado}', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey700)),
              pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 8)),
            ]),
      build: (ctx) => [
        // ----------------------------------------------------------------- CAPA
        pw.SizedBox(height: 40),
        if (id.logoInvTec != null) pw.Container(height: 50, alignment: pw.Alignment.centerLeft, child: pw.Image(pw.MemoryImage(id.logoInvTec!))),
        pw.SizedBox(height: 24),
        pw.Text('InvTec — Controle de Posse Patrimonial', style: const pw.TextStyle(fontSize: 12, color: PdfColors.grey700)),
        pw.SizedBox(height: 8),
        pw.Text('RELATÓRIO TÉCNICO DE INVENTÁRIO PATRIMONIAL', style: pw.TextStyle(fontSize: 26, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 10),
        pw.Text('${_s(c['gerencia_nome'])} (${_s(c['gerencia_sigla'])}) / SEMAD-GO', style: const pw.TextStyle(fontSize: 15)),
        pw.SizedBox(height: 30),
        kv('Inventário', c['nome']),
        kv('Identificação', '${_s(c['identificacao'])} — exercício ${_s(c['exercicio'])}'),
        kv('Período da campanha', '${_d(c['periodo_inicio'])} a ${_d(c['periodo_fim'])}'),
        kv('Data de referência', _d(c['data_referencia'])),
        kv('Versão documental', id.rotuloVersao),
        kv('Situação', id.situacao),
        kv('Escopo congelado', 'versão ${_n(r['versao_escopo'])}'),
        kv('Hash (SHA-256) do resultado congelado', d.hashResultado),
        kv('Gerado em', _dh(d.geradoEm.toIso8601String())),
        pw.SizedBox(height: 14),
        pw.Text(
          'A aprovação interna registrada no InvTec NÃO equivale a assinatura eletrônica formal nem a homologação externa. '
          'Este documento reúne exclusivamente informações preservadas no banco de dados do InvTec e no resultado congelado do inventário.',
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
        ),
        pw.NewPage(),

        // -------------------------------------------------------------- SUMÁRIO
        pw.Header(level: 0, text: 'Sumário', textStyle: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
        for (final s in _secoes)
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 2),
            child: pw.Row(children: [
              pw.Expanded(child: pw.Text(s.$2, style: const pw.TextStyle(fontSize: 10))),
              pw.Text(toc[s.$1] == null ? '' : '${toc[s.$1]}', style: const pw.TextStyle(fontSize: 10)),
            ]),
          ),
        if (d.avisos.isNotEmpty) ...[
          sub('Limitações na coleta dos dados deste relatório'),
          for (final a in d.avisos) par('• $a'),
        ],
        pw.NewPage(),

        // ---------------------------------------------- 1. IDENTIFICAÇÃO E MÉTODO
        secao('ident', _secoes[0].$2),
        sub('Campanha'),
        kv('Nome', c['nome']), kv('Identificação', c['identificacao']), kv('Descrição', c['descricao']),
        kv('Gerência abrangida', '${_s(c['gerencia_nome'])} (${_s(c['gerencia_sigla'])})'),
        kv('Aberta por', c['criado_por_nome']),
        kv('Critérios de inclusão (situação patrimonial)', ((c['criterios_status'] as List?) ?? const []).map((s) => _statusPat['$s'] ?? '$s').join(', ')),
        kv('Política de fotografias', c['politica_fotos']), kv('Política de conservação', c['politica_conservacao']),
        kv('Política de aprovação', c['politica_aprovacao']),
        sub('Datas'),
        kv('Abertura', _dh(datas['abertura'])), kv('Primeira conferência recebida', _dh(datas['primeira_leitura'])),
        kv('Última conferência contabilizada', _dh(datas['ultima_leitura_contabilizada'])),
        kv('Consolidação iniciada', _dh(datas['consolidacao_iniciada'])), kv('Finalização', _dh(datas['finalizacao'])),
        sub('Responsáveis e integrantes'),
        ...tabela(['Nome', 'Perfil', 'Função na campanha', 'Situação'], [for (final e in equipe) [_q(e['nome']), _s(e['perfil']), _s(e['funcao']), e['ativo'] == true ? 'Ativo' : 'Removido em ${_d(e['removido_em'])}']]),
        sub('Métodos empregados'),
        par('As conferências foram registradas pelo aplicativo InvTec por leitura de código de barras da etiqueta de tombamento ou por digitação manual do número, '
            'em sessões individuais de cada funcionário, no modo de envio automático ou reservado (lista revisada antes do envio). '
            'O servidor valida cada leitura, atribui o resultado e conta cada patrimônio uma única vez, preservando o histórico de todas as conferências.'),
        par('Métodos por leitura registrada: ${d.leituras.where((l) => l['metodo'] == 'CODIGO_BARRAS').length} por código de barras, ${d.leituras.where((l) => l['metodo'] == 'MANUAL').length} manuais, ${d.leituras.where((l) => l['metodo'] == 'OCR').length} por OCR.'),
        sub('Limitações de sincronização e cobertura'),
        par(_s(r['ressalva_sincronizacao'])),
        par('O sistema registra apenas o que foi enviado ao servidor. A ausência de pendências no banco não comprova que todos os dispositivos estejam sincronizados.'),
        par('Pendências conhecidas na finalização: ${_n(pendencias['sessoes_abertas'])} sessão(ões) aberta(s); ${_n(pendencias['leituras_pendentes_declaradas'])} leitura(s) pendente(s) declarada(s) por dispositivos; '
            '${_n(pendencias['divergencias_pendentes_revisao'])} divergência(s) pendente(s) de revisão; ${_n(pendencias['evidencias_pendentes'])} exigência(s) de evidência fotográfica pendente(s).'),
        par('Tipo de finalização: ${r['tipo_finalizacao'] == 'EXCEPCIONAL' ? 'EXCEPCIONAL (com justificativa registrada)' : 'normal'}. ${r['justificativa'] != null ? 'Justificativa: ${_s(r['justificativa'])}. ' : ''}${r['ressalvas'] != null ? 'Ressalvas: ${_s(r['ressalvas'])}.' : ''}'),

        // ------------------------------------------------------ 2. RESUMO EXECUTIVO
        pw.NewPage(),
        secao('resumo', _secoes[1].$2),
        ...tabela(['Indicador', 'Quantidade'], [
          ['Patrimônios previstos (escopo v${_n(r['versao_escopo'])})', '$previstos'],
          ['Patrimônios encontrados (únicos)', '$encontrados'],
          ['   dos quais, encontrados sem divergência', _n(ind['encontrados_sem_divergencia'])],
          ['   dos quais, encontrados com divergência (já incluídos acima)', _n(ind['encontrados_com_divergencia'])],
          ['Patrimônios não encontrados na conferência', _n(ind['pendentes_conferencia'])],
          ['Percentual de conferência', pct == null ? '—' : '${pct.toStringAsFixed(2).replaceAll('.', ',')}%'],
          ['Ocorrências fora do escopo', _n(ind['ocorrencias_fora_do_escopo'])],
          ['Bens de outra gerência (ocorrências)', _n(ind['ocorrencias_outra_gerencia'])],
          ['Etiquetas não identificadas', _n(ind['nao_identificados'])],
          ['Divergências pendentes de revisão', _n(ind['divergencias_pendentes_revisao'])],
          ['Divergências em análise (encaminhadas)', _n(ind['divergencias_em_analise'])],
          ['Divergências confirmadas', _n(ind['divergencias_confirmadas'])],
          ['Leituras válidas (histórico, inclusive repetidas deliberadas)', _n(ind['leituras_validas'])],
          ['Leituras anuladas administrativamente', _n(ind['leituras_anuladas'])],
          ['Evidências posteriores ao encerramento (não contadas)', _n(ind['evidencias_posteriores'])],
          ['Sessões de conferência', '${_n(ind['sessoes_encerradas'])} encerradas (+ ${_n(ind['sessoes_abertas'])} abertas na finalização)'],
        ], larguras: {0: const pw.FlexColumnWidth(4), 1: const pw.FlexColumnWidth(1.5)}, fonte: 9),
        par('Os patrimônios encontrados com divergência fazem parte do total de encontrados e NÃO são somados novamente. '
            'Um bem conferido várias vezes conta uma única vez.'),
        par('Reconciliação com os itens do relatório: ${porResultado['ENCONTRADO_SEM_DIVERGENCIA'] ?? 0} sem divergência + ${porResultado['ENCONTRADO_COM_DIVERGENCIA'] ?? 0} com divergência + ${porResultado['NAO_ENCONTRADO'] ?? 0} não encontrados = ${d.itens.length} bens do escopo.'),

        // ------------------------------------------------- 3. PATRIMÔNIOS
        pw.NewPage(),
        secao('patrimonios', _secoes[2].$2),
        par('Relação dos ${d.itens.length} bens do escopo, conforme a fotografia inicial da campanha (dados cadastrais à época da abertura ou da inclusão no escopo) e o resultado congelado. '
            'Tombamentos exibidos exatamente como cadastrados.'),
        ...tabela(
          ['Tombamento', 'Descrição / tipo · marca · modelo · série', 'Gerência · localização cadastral', 'Posse (na fotografia)', 'Aquisição', 'Resultado', 'Local observado', 'Conserv.', 'Observação', 'Conferente'],
          [
            for (final i in d.itens)
              [
                _q(i['numero_patrimonio']),
                _q('${_s(i['descricao'])} · ${_s(i['tipo_nome'])} · ${_s(i['marca'])} · ${_s(i['modelo'])} · ${_s(i['numero_serie'])}', max: 24),
                _q('${_s(i['gerencia_nome'])} · ${_s(i['localizacao_cadastral'])}', max: 24),
                _q(i['posse_atual_nome']),
                _d(i['data_aquisicao']),
                '${_resultadoRotulo['${i['resultado_final']}'] ?? i['resultado_final']}${(i['qtd_conferencias'] as num? ?? 0) > 1 ? ' (${i['qtd_conferencias']} conferências)' : ''}',
                _q(i['localizacao_observada']),
                _consRotulo['${i['estado_conservacao']}'] ?? '—',
                _q(i['observacao_leitura'], max: 24),
                _q(i['conferente_nome']),
              ],
          ],
          larguras: {0: const pw.FlexColumnWidth(1.2), 1: const pw.FlexColumnWidth(3), 2: const pw.FlexColumnWidth(2.2), 3: const pw.FlexColumnWidth(1.4), 4: const pw.FixedColumnWidth(48), 5: const pw.FlexColumnWidth(1.7), 6: const pw.FlexColumnWidth(1.3), 7: const pw.FlexColumnWidth(1.1), 8: const pw.FlexColumnWidth(2), 9: const pw.FlexColumnWidth(1.3)},
          fonte: 6.5,
        ),

        // ------------------------------------------------- 4. MOVIMENTAÇÕES
        pw.NewPage(),
        secao('movimentacoes', _secoes[3].$2),
        par('Movimentações registradas no InvTec para os bens do escopo. Registros anteriores ao InvTec ou não lançados no sistema NÃO constam. '
            'As operações feitas sob exceção administrativa ao bloqueio são identificadas.'),
        if (d.avisos.any((a) => a.startsWith('Movimentações'))) par('• ${d.avisos.firstWhere((a) => a.startsWith('Movimentações'))}'),
        par('Total: ${d.movimentacoes.length} (anteriores ao inventário: ${d.movimentacoes.where((m) => m['fase'] == 'ANTERIOR_AO_INVENTARIO').length}; durante a campanha: ${d.movimentacoes.where((m) => m['fase'] == 'DURANTE_CAMPANHA').length}; '
            'posteriores à finalização: ${d.movimentacoes.where((m) => m['fase'] == 'POSTERIOR_A_FINALIZACAO').length}; excepcionais: ${d.movimentacoes.where((m) => m['excepcional'] == true).length}).'),
        ...tabela(
          ['Data', 'Tombamento', 'Tipo', 'Origem (gerência · local)', 'Destino (gerência · local)', 'Responsáveis (origem > destino)', 'Motivo / observação', 'SEI / chamado', 'Realizado por', 'Fase'],
          [
            for (final m in d.movimentacoes)
              [
                _dh(m['data_movimentacao']), _q(m['numero_patrimonio']), _s(m['tipo']),
                _q('${_s(m['origem_nome'])} · ${_s(m['origem_localizacao'])}', max: 22), _q('${_s(m['destino_nome'])} · ${_s(m['destino_localizacao'])}', max: 22),
                _q('${_s(m['responsavel_origem'])} > ${_s(m['responsavel_destino'])}', max: 22), _q('${_s(m['motivo'])} ${m['observacao'] ?? ''}', max: 24),
                _q('${_s(m['numero_documento'])} ${m['numero_chamado'] ?? ''}', max: 22), _q(m['realizado_por_nome']),
                '${_faseRotulo['${m['fase']}'] ?? m['fase']}${m['excepcional'] == true ? ' — EXCEPCIONAL' : ''}',
              ],
          ],
          fonte: 6.5,
        ),

        // ------------------------------------------------ 5. CONFERÊNCIAS
        pw.NewPage(),
        secao('conferencias', _secoes[4].$2),
        sub('Sessões de conferência'),
        ...tabela(['Funcionário', 'Início', 'Fim', 'Local', 'Envio', 'Pesquisa', 'Enviadas', 'Válidas', 'Pend. declaradas'], [
          for (final s in sessoes)
            [_q(s['usuario_nome']), _dh(s['iniciada_em']), _dh(s['encerrada_em']), _q(s['localizacao']), s['modo_envio'] == 'AUTOMATICO' ? 'Automático' : 'Reservado', s['modo_pesquisa'] == 'GERAL' ? 'Geral' : 'Gerência', _n(s['leituras_enviadas']), _n(s['leituras_validas']), _n(s['pendentes_declarados'])],
        ]),
        sub('Resultado das leituras recebidas'),
        ...tabela(['Resultado / contagem', 'Quantidade'], [
          ['Encontrado (contabilizável)', '${lr('ENCONTRADO/CONTABILIZAVEL')}'],
          ['Localização divergente (contabilizável)', '${lr('DIVERGENTE_LOCALIZACAO/CONTABILIZAVEL')}'],
          ['Outra gerência', '${lr('OUTRA_GERENCIA/CONTABILIZAVEL')}'],
          ['Fora do escopo', '${lr('FORA_DO_ESCOPO/CONTABILIZAVEL')}'],
          ['Não identificado', '${lr('NAO_IDENTIFICADO/CONTABILIZAVEL')}'],
          ['Recebidas após o encerramento (evidência posterior)', '${leiturasPorResultado.entries.where((e) => e.key.endsWith('/EVIDENCIA_POSTERIOR')).fold<int>(0, (a, e) => a + ((e.value as num).toInt()))}'],
        ], larguras: {0: const pw.FlexColumnWidth(4), 1: const pw.FlexColumnWidth(1.5)}, fonte: 9),
        par('Conferências duplicadas ou deliberadamente repetidas permanecem no histórico (Anexo B); o patrimônio conta uma vez. '
            'Conflitos entre conferências (observações diferentes do mesmo bem) estão no item 6.'),

        // ------------------------------------------------ 6. DIVERGÊNCIAS
        pw.NewPage(),
        secao('divergencias', _secoes[5].$2),
        par('Divergências NÃO alteram automaticamente o cadastro, a localização, a posse ou a situação do patrimônio. Um bem não encontrado na conferência não é, por si só, bem extraviado.'),
        ...tabela(['Tipo', 'Situação', 'Tombamento', 'Lido como', 'Detalhe', 'Decisão da revisão', 'Revisado por', 'Observação da revisão'], [
          for (final v in d.divergencias)
            [
              _divTipo['${v['tipo']}'] ?? _s(v['tipo']), _divStatus['${v['status']}'] ?? _s(v['status']), _q(v['numero_patrimonio']), _q(v['tombamento_lido']),
              v['leitura_anulada'] == true ? 'Leitura anulada administrativamente' : '—', _s(v['decisao']), _q(v['revisado_por_nome']), _q(v['observacao_revisao'], max: 28),
            ],
        ]),
        sub('Bens não encontrados na conferência (${naoEncontrados.length})'),
        par('Lista completa no Anexo A. A ausência de leitura registrada não permite concluir extravio.'),
        sub('Ocorrências sem vínculo com o escopo'),
        par('Outra gerência: ${_n(ind['ocorrencias_outra_gerencia'])}; fora do escopo: ${_n(ind['ocorrencias_fora_do_escopo'])}; etiquetas não identificadas: ${_n(ind['nao_identificados'])}. Detalhe na tabela acima e no Anexo B.'),

        // ----------------------------------------------- 7. CONSERVAÇÃO
        pw.NewPage(),
        secao('conservacao', _secoes[6].$2),
        par('Distribuição das condições observadas (última conferência de cada bem encontrado). É uma AVALIAÇÃO VISUAL do conferente, '
            'distinta de classificação patrimonial oficial; não implica baixa, desfazimento ou alteração cadastral.'),
        ...tabela(['Condição observada', 'Bens'], [for (final e in cons.entries) [_consRotulo[e.key] ?? e.key, '${e.value}']], larguras: {0: const pw.FlexColumnWidth(3), 1: const pw.FlexColumnWidth(1)}, fonte: 9),
        sub('Evidências fotográficas'),
        par('Evidências confirmadas pelo servidor: ${_n(evMeta['total'])} (posteriores ao encerramento, não contadas: ${_n(evMeta['posteriores'])}). '
            'Por tipo: ${((evMeta['por_tipo'] as Map?) ?? const {}).entries.map((e) => '${e.key}: ${e.value}').join('; ')}. '
            'As imagens estão no Caderno de Evidências; o Anexo C lista as referências por tombamento.'),

        // ----------------------------------------------- 8. AUDITORIA
        pw.NewPage(),
        secao('auditoria', _secoes[7].$2),
        sub('Revisões do conjunto de bens (escopo)'),
        ...tabela(['Versão', 'Data', 'Responsável', 'Critérios', 'Previstos', '+/-', 'Justificativa'], [
          for (final v in versoes)
            ['${v['versao']}', _dh(v['criado_em']), _q(v['criado_por_nome']), ((v['criterios_status'] as List?) ?? const []).map((s) => _statusPat['$s'] ?? '$s').join(', '), _n(v['qtd_previstos']), '+${_n(v['qtd_adicionados'])} / -${_n(v['qtd_retirados'])}', _q(v['justificativa'], max: 36)],
        ]),
        sub('Bloqueios de movimentação'),
        ...tabela(['Escopo', 'Ativado em', 'Por', 'Justificativa', 'Liberado em', 'Motivo da liberação'], [
          for (final b in bloqueios)
            [b['escopo'] == 'GLOBAL' ? 'Global' : 'Gerência', _dh(b['ativado_em']), _q(b['ativado_por_nome']), _q(b['justificativa'], max: 30), _dh(b['suspenso_em']), _q(b['motivo_suspensao'], max: 30)],
        ]),
        sub('Exceções administrativas ao bloqueio'),
        ...tabela(['Registrada em', 'ADMIN', 'Válida até', 'Operações realizadas', 'Justificativa'], [
          for (final e in excecoes) [_dh(e['criado_em']), _q(e['admin_nome']), _dh(e['valido_ate']), _n(e['usos']), _q(e['justificativa'], max: 40)],
        ]),
        sub('Encerramento'),
        par('Finalizado por ${_s(r['finalizado_por_nome'])} em ${_dh(r['finalizado_em'])} (${r['tipo_finalizacao'] == 'EXCEPCIONAL' ? 'excepcional' : 'normal'}). Bloqueios liberados na finalização: ${_n(r['bloqueios_liberados'])}.'),

        // ----------------------------------------------- 9. CONCLUSÃO
        pw.NewPage(),
        secao('conclusao', _secoes[8].$2),
        par('Foram previstos $previstos bens no escopo (versão ${_n(r['versao_escopo'])}), dos quais $encontrados foram encontrados e registrados na conferência '
            '(${pct == null ? '—' : '${pct.toStringAsFixed(2).replaceAll('.', ',')}%'}), sendo ${_n(ind['encontrados_sem_divergencia'])} sem divergência e ${_n(ind['encontrados_com_divergencia'])} com divergência. '
            '${_n(ind['pendentes_conferencia'])} bens não foram encontrados na conferência.'),
        par('Foram registradas ${_n(ind['ocorrencias_outra_gerencia'])} ocorrência(s) de bens de outra gerência, ${_n(ind['ocorrencias_fora_do_escopo'])} fora do escopo e ${_n(ind['nao_identificados'])} etiqueta(s) não identificada(s). '
            'Das divergências, ${_n(ind['divergencias_pendentes_revisao'])} estão pendentes de revisão, ${_n(ind['divergencias_em_analise'])} em análise e ${_n(ind['divergencias_confirmadas'])} confirmadas.'),
        par('Este relatório não conclui sobre extravio, responsabilidade ou irregularidade: apresenta o que foi conferido e registrado, e as limitações descritas no item 1. '
            'Recomenda-se que as divergências pendentes e os bens não encontrados sejam tratados pelo processo administrativo próprio.'),
        sub('Responsáveis e estado da aprovação interna'),
        ...tabela(['Papel', 'Nome', 'Data'], [
          ['Abertura da campanha', _s(c['criado_por_nome']), _dh(c['criado_em'])],
          ['Finalização técnica', _s(r['finalizado_por_nome']), _dh(r['finalizado_em'])],
          for (final a in aprovacoes) ['${a['decisao'] == 'APROVADO' ? 'Aprovação interna' : 'Devolução'} (revisão ${_n(a['documento_revisao'])})', _s(a['decidido_por_nome']), _dh(a['decidido_em'])],
        ]),
        par('Situação deste documento: ${id.situacao}. Aprovação interna do InvTec não equivale a assinatura eletrônica nem a homologação externa. Espaço reservado para assinaturas formais, se exigidas pelo processo administrativo:'),
        pw.SizedBox(height: 30),
        pw.Row(children: [pw.Expanded(child: pw.Container(decoration: const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide())), child: pw.Text('Responsável pela GETEC', style: const pw.TextStyle(fontSize: 8)))), pw.SizedBox(width: 40), pw.Expanded(child: pw.Container(decoration: const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide())), child: pw.Text('Autoridade competente', style: const pw.TextStyle(fontSize: 8))))]),

        // -------------------------------------------------------- ANEXOS
        pw.NewPage(),
        secao('anexoA', _secoes[9].$2),
        ...tabela(['Tombamento', 'Descrição / tipo · marca · modelo · série', 'Gerência · localização cadastral', 'Posse (na fotografia)', 'Última movimentação registrada'], [
          for (final i in naoEncontrados)
            [_q(i['numero_patrimonio']), _q('${_s(i['descricao'])} · ${_s(i['tipo_nome'])} · ${_s(i['marca'])} · ${_s(i['modelo'])} · ${_s(i['numero_serie'])}', max: 28), _q('${_s(i['gerencia_nome'])} · ${_s(i['localizacao_cadastral'])}', max: 26), _q(i['posse_atual_nome']), _dh(i['ultima_movimentacao_em'])],
        ]),
        pw.NewPage(),
        secao('anexoB', _secoes[10].$2),
        ...tabela(['#', 'Recebida em', 'Lida em', 'Funcionário', 'Tombamento lido', 'Método', 'Resultado', 'Contagem', 'Local observado', 'Conserv.', 'Obs.', 'Situação'], [
          for (var i = 0; i < d.leituras.length; i++)
            [
              '${i + 1}', _dh(d.leituras[i]['recebido_em']), _dh(d.leituras[i]['lido_em']), _q(d.leituras[i]['usuario_nome']), _q(d.leituras[i]['tombamento_lido']),
              _s(d.leituras[i]['metodo']), _resultadoRotulo['${d.leituras[i]['resultado']}'] ?? _s(d.leituras[i]['resultado']),
              d.leituras[i]['aceite'] == 'CONTABILIZAVEL' ? 'Contabilizável' : 'Posterior', _q(d.leituras[i]['localizacao_observada']),
              _consRotulo['${d.leituras[i]['estado_conservacao']}'] ?? '—', _q(d.leituras[i]['observacao'], max: 22), d.leituras[i]['anulada'] == true ? 'ANULADA' : '—',
            ],
        ], fonte: 6.3),
        pw.NewPage(),
        secao('anexoC', _secoes[11].$2),
        ...tabela(['Tombamento lido', 'Tipo', 'Registrada em', 'Tamanho', 'Arquivo (Storage privado)', 'Situação', 'Observação'], [
          for (final e in d.evidencias)
            [_q(e['tombamento_lido']), _s(e['tipo']), _dh(e['registrada_em']), '${(((e['tamanho_bytes'] as num?) ?? 0) / 1024).round()} KB', _q(e['storage_path'], max: 34), e['posterior'] == true ? 'Posterior (não conta)' : (e['leitura_anulada'] == true ? 'Leitura anulada' : 'Confirmada'), _q(e['observacao'], max: 26)],
        ], fonte: 6.8),
        pw.NewPage(),
        secao('anexoD', _secoes[12].$2),
        if (d.avisos.any((a) => a.startsWith('Histórico de posse'))) par('• ${d.avisos.firstWhere((a) => a.startsWith('Histórico de posse'))}'),
        ...tabela(['Data', 'Tombamento', 'Operação', 'Posse anterior', 'Posse nova', 'Registrado por', 'Durante a campanha'], [
          for (final h in d.posse) [_dh(h['realizado_em']), _q(h['numero_patrimonio']), _s(h['tipo_operacao']), _q(h['posse_anterior_nome']), _q(h['posse_nova_nome']), _q(h['realizado_por_nome']), h['durante_campanha'] == true ? 'Sim' : 'Não'],
        ]),
        pw.NewPage(),
        secao('anexoE', _secoes[13].$2),
        ...tabela(['Data', 'Evento', 'Responsável', 'Detalhes'], [
          for (final e in eventos) [_dh(e['realizado_em']), _s(e['tipo']), _q(e['realizado_por_nome']), _q(((e['detalhes'] as Map?) ?? const {}).entries.where((x) => x.value is String || x.value is num || x.value is bool).map((x) => '${x.key}: ${x.value}').join('; '), max: 40)],
        ]),
      ],
    ),
  );
  return doc.save();
}
