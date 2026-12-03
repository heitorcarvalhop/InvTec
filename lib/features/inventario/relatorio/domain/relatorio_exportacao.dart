import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../conferencia/domain/conferencia_exportacao.dart' show FontesPdf;
import 'relatorio_dados.dart';

const versaoFormatoExportacao = 1;

// ============================================================ CSV
/// Texto livre (descrições, observações, nomes…) vindo de cadastro/importação/usuário: se começar com `=`, `+`, `-`, `@`, TAB ou
/// CR o Excel/LibreOffice o executaria como FÓRMULA ao abrir o CSV (injeção de fórmula: `=HYPERLINK(...)`, DDE). O apóstrofo
/// inicial o mantém como texto (mitigação padrão OWASP; o apóstrofo fica visível, o conteúdo nunca é executado).
final _csvInicioPerigoso = RegExp(r'^[=+\-@\t\r]');

String _csvCel(Object? v, {bool neutralizarFormula = true}) {
  var t = v == null ? '' : '$v';
  if (neutralizarFormula && _csvInicioPerigoso.hasMatch(t)) t = "'$t";
  // Tombamentos/identificadores são TEXTO: o prefixo ="..." impede o Excel de
  // transformar 00045872 em 45872 — aplicado só às colunas de identificação.
  if (t.contains(RegExp(r'[";,\r\n]'))) t = '"${t.replaceAll('"', '""')}"';
  return t;
}

String _csvTexto(Object? v) {
  if (v == null || '$v'.isEmpty) return '';
  // o `="..."` é gerado AQUI (literal de texto com aspas dobradas), não vem do usuário: não é neutralizado.
  return _csvCel('="${'$v'.replaceAll('"', '""')}"', neutralizarFormula: false);
}

String _linha(Iterable<String> cels) => '${cels.join(';')}\r\n';

/// CSV dos itens do escopo congelado (UTF-8 com BOM, separador `;`).
/// Colunas de tombamento/série saem como texto, preservando zeros à esquerda.
String csvItens(DadosRelatorio d) {
  const cab = [
    'tombamento', 'descricao', 'tipo', 'marca', 'modelo', 'numero_serie', 'situacao_cadastral', 'gerencia',
    'localizacao_cadastral', 'posse_na_fotografia', 'data_aquisicao', 'resultado_final', 'qtd_conferencias',
    'primeira_conferencia', 'ultima_conferencia', 'localizacao_observada', 'conservacao', 'observacao', 'conferente',
  ];
  final b = StringBuffer('\u{FEFF}')..write(_linha(cab));
  for (final i in d.itens) {
    b.write(_linha([
      _csvTexto(i['numero_patrimonio']), _csvCel(i['descricao']), _csvCel(i['tipo_nome']), _csvCel(i['marca']), _csvCel(i['modelo']),
      _csvTexto(i['numero_serie']), _csvCel(i['status_cadastral']), _csvCel(i['gerencia_nome']), _csvCel(i['localizacao_cadastral']),
      _csvCel(i['posse_atual_nome']), _csvCel(i['data_aquisicao']), _csvCel(i['resultado_final']), _csvCel(i['qtd_conferencias']),
      _csvCel(i['primeira_lido_em']), _csvCel(i['ultima_lido_em']), _csvCel(i['localizacao_observada']), _csvCel(i['estado_conservacao']),
      _csvCel(i['observacao_leitura']), _csvCel(i['conferente_nome']),
    ]));
  }
  return b.toString();
}

/// CSV do histórico completo de leituras.
String csvLeituras(DadosRelatorio d) {
  const cab = ['id', 'sessao_id', 'funcionario', 'tombamento_lido', 'metodo', 'lido_em', 'recebido_em', 'resultado', 'contagem', 'localizacao_observada', 'conservacao', 'observacao', 'anulada'];
  final b = StringBuffer('\u{FEFF}')..write(_linha(cab));
  for (final l in d.leituras) {
    b.write(_linha([
      _csvCel(l['id']), _csvCel(l['sessao_id']), _csvCel(l['usuario_nome']), _csvTexto(l['tombamento_lido']), _csvCel(l['metodo']), _csvCel(l['lido_em']),
      _csvCel(l['recebido_em']), _csvCel(l['resultado']), _csvCel(l['aceite']), _csvCel(l['localizacao_observada']), _csvCel(l['estado_conservacao']),
      _csvCel(l['observacao']), l['anulada'] == true ? 'SIM' : 'NAO',
    ]));
  }
  return b.toString();
}

/// CSV de divergências.
String csvDivergencias(DadosRelatorio d) {
  const cab = ['id', 'tipo', 'situacao', 'tombamento', 'tombamento_lido', 'leitura_anulada', 'decisao', 'revisado_por', 'revisado_em', 'observacao_revisao'];
  final b = StringBuffer('\u{FEFF}')..write(_linha(cab));
  for (final v in d.divergencias) {
    b.write(_linha([
      _csvCel(v['id']), _csvCel(v['tipo']), _csvCel(v['status']), _csvTexto(v['numero_patrimonio']), _csvTexto(v['tombamento_lido']),
      v['leitura_anulada'] == true ? 'SIM' : 'NAO', _csvCel(v['decisao']), _csvCel(v['revisado_por_nome']), _csvCel(v['revisado_em']), _csvCel(v['observacao_revisao']),
    ]));
  }
  return b.toString();
}

/// CSV de movimentações do escopo.
String csvMovimentacoes(DadosRelatorio d) {
  const cab = ['data', 'tombamento', 'tipo', 'origem', 'local_origem', 'destino', 'local_destino', 'responsavel_origem', 'responsavel_destino', 'motivo', 'observacao', 'sei', 'chamado', 'realizado_por', 'fase', 'excepcional'];
  final b = StringBuffer('\u{FEFF}')..write(_linha(cab));
  for (final m in d.movimentacoes) {
    b.write(_linha([
      _csvCel(m['data_movimentacao']), _csvTexto(m['numero_patrimonio']), _csvCel(m['tipo']), _csvCel(m['origem_nome']), _csvCel(m['origem_localizacao']),
      _csvCel(m['destino_nome']), _csvCel(m['destino_localizacao']), _csvCel(m['responsavel_origem']), _csvCel(m['responsavel_destino']), _csvCel(m['motivo']),
      _csvCel(m['observacao']), _csvTexto(m['numero_documento']), _csvTexto(m['numero_chamado']), _csvCel(m['realizado_por_nome']), _csvCel(m['fase']),
      m['excepcional'] == true ? 'SIM' : 'NAO',
    ]));
  }
  return b.toString();
}

// ============================================================ JSON
/// Totais recalculados a partir dos ITENS exportados — para o consumidor
/// conferir contra os indicadores congelados do servidor.
Map<String, int> totaisDosItens(DadosRelatorio d) {
  var sem = 0, com = 0, nao = 0;
  for (final i in d.itens) {
    switch (i['resultado_final']) {
      case 'ENCONTRADO_SEM_DIVERGENCIA':
        sem++;
      case 'ENCONTRADO_COM_DIVERGENCIA':
        com++;
      case 'NAO_ENCONTRADO':
        nao++;
    }
  }
  return {'previstos': d.itens.length, 'encontrados_unicos': sem + com, 'encontrados_sem_divergencia': sem, 'encontrados_com_divergencia': com, 'nao_encontrados': nao};
}

/// Lista (vazia = reconcilia) de divergências entre os totais dos itens e os
/// indicadores CONGELADOS do servidor.
List<String> reconciliar(DadosRelatorio d) {
  final t = totaisDosItens(d);
  final ind = d.indicadores;
  final out = <String>[];
  void chk(String nome, int calculado, Object? servidor) {
    if (servidor is num && servidor.toInt() != calculado) out.add('$nome: itens=$calculado, congelado=${servidor.toInt()}');
  }
  chk('previstos', t['previstos']!, ind['previstos']);
  chk('encontrados_unicos', t['encontrados_unicos']!, ind['encontrados_unicos']);
  chk('encontrados_com_divergencia', t['encontrados_com_divergencia']!, ind['encontrados_com_divergencia']);
  chk('pendentes_conferencia', t['nao_encontrados']!, ind['pendentes_conferencia']);
  return out;
}

String jsonRelatorio(DadosRelatorio d) {
  final diverg = reconciliar(d);
  return const JsonEncoder.withIndent('  ').convert({
    'formato': 'invtec.inventario.relatorio',
    'versao_formato': versaoFormatoExportacao,
    'gerado_em': d.geradoEm.toIso8601String(),
    'fonte': 'resultado congelado (inventario_resultados / inventario_resultado_itens)',
    'hash_resultado': d.hashResultado,
    'campanha': d.campanha,
    'resultado': d.resultado,
    'equipe': d.cabecalho['equipe'],
    'sessoes': d.cabecalho['sessoes'],
    'versoes_escopo': d.cabecalho['versoes_escopo'],
    'bloqueios': d.cabecalho['bloqueios'],
    'excecoes_bloqueio': d.cabecalho['excecoes_bloqueio'],
    'eventos': d.cabecalho['eventos'],
    'totais_recalculados_dos_itens': totaisDosItens(d),
    'reconciliacao': {'consistente': diverg.isEmpty, 'divergencias': diverg},
    'itens': d.itens,
    'leituras': d.leituras,
    'divergencias': d.divergencias,
    'movimentacoes': d.movimentacoes,
    'historico_posse': d.posse,
    'evidencias': d.evidencias,
    'avisos_de_coleta': d.avisos,
  });
}

// ============================================================ PROMPT PACK (IA)
const versaoPromptPack = '1.0';

/// Pacote de prompt para análise EXTERNA por IA, escolhida e operada pelo
/// usuário FORA do InvTec. O app NUNCA transmite nada: apenas gera este texto
/// (e o JSON) para o usuário copiar/exportar. Proíbe inventar dados.
String promptPackIa(DadosRelatorio d) {
  final c = d.campanha;
  final t = totaisDosItens(d);
  return '''
# Pacote de análise — Inventário Patrimonial (InvTec) — versão do prompt $versaoPromptPack

## Contexto
Você receberá o RESULTADO CONGELADO de um inventário patrimonial da GETEC/SEMAD-GO, em JSON (formato `invtec.inventario.relatorio`, versão $versaoFormatoExportacao).
Campanha: ${c['nome']} (${c['identificacao']}), exercício ${c['exercicio']}.
Hash do resultado congelado (SHA-256): ${d.hashResultado}
Totais dos itens: ${t['previstos']} previstos; ${t['encontrados_unicos']} encontrados (${t['encontrados_sem_divergencia']} sem divergência + ${t['encontrados_com_divergencia']} com divergência, JÁ incluídos nos encontrados); ${t['nao_encontrados']} não encontrados na conferência.

## Regras OBRIGATÓRIAS
1. Use SOMENTE os dados do JSON anexado. NÃO invente patrimônios, tombamentos, pessoas, datas, números SEI, valores, locais ou fatos.
2. Se um dado não estiver no JSON, escreva "não consta nos dados".
3. NÃO conclua que um bem está "extraviado", "desaparecido" ou "furtado": "não encontrado na conferência" não é extravio.
4. NÃO some encontrados com divergência aos encontrados (já estão incluídos).
5. Preserve os tombamentos exatamente como estão (texto; zeros à esquerda importam).
6. Cite o tombamento ou o id do registro que sustenta cada afirmação.
7. Distinga FATO (está nos dados) de INFERÊNCIA (sua interpretação) e rotule cada uma.
8. Não trate aprovação interna do InvTec como assinatura eletrônica ou homologação externa.
9. Verifique se os totais dos itens batem com os indicadores em `resultado.indicadores`; relate qualquer inconsistência.

## Tarefas sugeridas
- Resumo executivo em linguagem institucional (máx. 1 página).
- Principais divergências e padrões (por local, por funcionário, por tipo), com tombamentos de exemplo.
- Bens não encontrados: agrupe por gerência/localização cadastral e sugira ações de verificação (sem concluir extravio).
- Pontos de atenção de conservação (condição RUIM / possivelmente inservível), sem recomendar baixa.
- Limitações de cobertura e sincronização descritas no JSON (`resultado.ressalva_sincronizacao`, `avisos_de_coleta`).
- Lista de perguntas a esclarecer antes da aprovação.

## Formato da resposta
Seções numeradas, tabelas quando útil, e ao final "Dados ausentes ou inconsistentes encontrados".

## Privacidade
Este pacote contém nomes de funcionários e dados patrimoniais. O InvTec NÃO envia nada a serviços externos; você decide onde colar. Use apenas ferramentas autorizadas pela instituição.
''';
}

// ============================================================ HASH
String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

// ============================================================ CADERNO DE EVIDÊNCIAS
/// Caderno de evidências fotográficas. Só entram fotos CONFIRMADAS pelo
/// servidor (registro existente), de leituras NÃO anuladas e NÃO posteriores
/// ao encerramento. [imagem] devolve os bytes (ou `null` se indisponível — a
/// lacuna é escrita no caderno, nunca ocultada).
Future<Uint8List> gerarCadernoEvidenciasPdf(
  DadosRelatorio d, {
  required FontesPdf fontes,
  required Future<Uint8List?> Function(String storagePath) imagem,
  int tamanhoMiniatura = 220,
}) async {
  final validas = d.evidencias.where((e) => e['posterior'] != true && e['leitura_anulada'] != true).toList();
  final excluidas = d.evidencias.length - validas.length;
  final doc = pw.Document(
    title: 'Caderno de Evidências — ${d.campanha['nome'] ?? ''}',
    keywords: 'invtec-resultado:${d.hashResultado}',
    author: 'InvTec',
    theme: pw.ThemeData.withFont(base: fontes.regular, bold: fontes.bold),
  );
  final blocos = <pw.Widget>[];
  var faltantes = 0;
  for (final e in validas) {
    Uint8List? bytes;
    try {
      bytes = await imagem('${e['storage_path']}');
    } catch (_) {
      bytes = null;
    }
    pw.Widget visual;
    if (bytes == null || bytes.isEmpty) {
      faltantes++;
      visual = pw.Container(width: 150, height: 110, alignment: pw.Alignment.center, color: PdfColors.grey200, child: pw.Text('Imagem indisponível', style: const pw.TextStyle(fontSize: 8)));
    } else {
      try {
        visual = pw.Container(width: 150, height: 110, child: pw.Image(pw.MemoryImage(bytes), fit: pw.BoxFit.contain));
      } catch (_) {
        faltantes++;
        visual = pw.Container(width: 150, height: 110, alignment: pw.Alignment.center, color: PdfColors.grey200, child: pw.Text('Imagem ilegível', style: const pw.TextStyle(fontSize: 8)));
      }
    }
    blocos.add(
      pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 8),
        padding: const pw.EdgeInsets.all(5),
        decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey500, width: 0.5)),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          visual,
          pw.SizedBox(width: 10),
          pw.Expanded(
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('Tombamento: ${e['tombamento_lido'] ?? '—'}', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
              pw.Text('Tipo: ${e['tipo']}  ·  ${((e['tamanho_bytes'] as num?) ?? 0) ~/ 1024} KB', style: const pw.TextStyle(fontSize: 8.5)),
              pw.Text('Registrada em: ${e['registrada_em'] ?? '—'}', style: const pw.TextStyle(fontSize: 8.5)),
              pw.Text('Leitura: ${e['leitura_id']}', style: const pw.TextStyle(fontSize: 7)),
              if ((e['observacao'] ?? '').toString().isNotEmpty) pw.Text('Observação: ${e['observacao']}', style: const pw.TextStyle(fontSize: 8.5)),
            ]),
          ),
        ]),
      ),
    );
  }
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      maxPages: 100000,
      header: (c) => pw.Text('InvTec — Caderno de Evidências — ${d.campanha['nome'] ?? ''} (${d.campanha['exercicio'] ?? ''})', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      footer: (c) => pw.Align(alignment: pw.Alignment.centerRight, child: pw.Text('Página ${c.pageNumber} de ${c.pagesCount}', style: const pw.TextStyle(fontSize: 8))),
      build: (c) => [
        pw.Header(level: 0, text: 'Caderno de Evidências Fotográficas', textStyle: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.Text('Resultado congelado: ${d.hashResultado}', style: const pw.TextStyle(fontSize: 8)),
        pw.Text('Fotografias confirmadas incluídas: ${validas.length}. Excluídas (posteriores ao encerramento ou de leitura anulada): $excluidas. Imagens indisponíveis: $faltantes.', style: const pw.TextStyle(fontSize: 9)),
        pw.Text('Miniaturas: as imagens originais permanecem no armazenamento privado do InvTec.', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        pw.SizedBox(height: 8),
        if (validas.isEmpty) pw.Text('Nenhuma evidência fotográfica confirmada nesta campanha.') else ...blocos,
      ],
    ),
  );
  return doc.save();
}
