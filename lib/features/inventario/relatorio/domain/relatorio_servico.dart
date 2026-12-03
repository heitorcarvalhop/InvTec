import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;

import '../../conferencia/domain/conferencia_exportacao.dart' show FontesPdf;
import '../../domain/inventario_repository.dart';
import 'relatorio_dados.dart';
import 'relatorio_exportacao.dart';
import 'relatorio_pdf.dart';
import 'relatorio_xlsx.dart';

/// Pacote completo gerado a partir do resultado congelado.
class PacoteRelatorio {
  const PacoteRelatorio({
    required this.relatorioPdf,
    required this.cadernoPdf,
    required this.json,
    required this.csvItens,
    required this.csvLeituras,
    required this.csvDivergencias,
    required this.csvMovimentacoes,
    required this.promptIa,
    required this.planilhaXlsx,
    required this.sha256Relatorio,
    required this.reconciliacao,
    required this.dados,
  });
  final Uint8List relatorioPdf;
  final Uint8List cadernoPdf;
  final String json;
  final String csvItens;
  final String csvLeituras;
  final String csvDivergencias;
  final String csvMovimentacoes;
  final String promptIa;

  /// Planilha Excel (.xlsx): EXPORTAÇÃO LOCAL do resultado congelado — não é documento institucional.
  final Uint8List planilhaXlsx;
  final String sha256Relatorio;

  /// Vazio = totais dos itens batem com os indicadores congelados.
  final List<String> reconciliacao;
  final DadosRelatorio dados;
}

class FalhaGeracaoRelatorio implements Exception {
  FalhaGeracaoRelatorio(this.etapa, this.causa);
  final String etapa;
  final Object causa;
  @override
  String toString() => 'Falha ao gerar o relatório na etapa "$etapa": $causa';
}

/// Geração do relatório fora da thread de UI (Isolate), com progresso por etapa.
/// Regenerável a qualquer momento a partir do resultado congelado (mesmo
/// conteúdo; só muda o instante de geração).
class RelatorioServico {
  RelatorioServico(this._repo, {required this.bytesFonteRegular, required this.bytesFonteNegrito, this.logo});
  final InventarioRepository _repo;
  final Uint8List bytesFonteRegular;
  final Uint8List bytesFonteNegrito;
  final Uint8List? logo;

  Future<PacoteRelatorio> gerar(
    String inventarioId, {
    int? revisao,
    String situacao = 'Relatório técnico — aguardando aprovação interna',
    void Function(String etapa, double? fracao)? progresso,
    bool incluirImagensNoCaderno = true,
  }) async {
    DadosRelatorio dados;
    try {
      progresso?.call('Carregando resultado congelado…', 0.02);
      dados = await CarregadorRelatorio(_repo).carregar(inventarioId, progresso: (e, n) => progresso?.call('Carregando $e ($n)…', null));
    } catch (e) {
      throw FalhaGeracaoRelatorio('carregar dados', e);
    }
    // Imagens do caderno: baixadas AQUI (rede/Supabase), enviadas ao isolate.
    final imagens = <String, Uint8List>{};
    if (incluirImagensNoCaderno) {
      final validas = dados.evidencias.where((e) => e['posterior'] != true && e['leitura_anulada'] != true).toList();
      for (var i = 0; i < validas.length; i++) {
        progresso?.call('Baixando evidências (${i + 1}/${validas.length})…', 0.1 + 0.4 * (i / validas.length));
        try {
          imagens['${validas[i]['storage_path']}'] = await _repo.baixarEvidencia('${validas[i]['storage_path']}');
        } catch (_) {
          // lacuna é registrada no caderno ("Imagem indisponível")
        }
      }
    }
    progresso?.call('Gerando PDFs…', 0.55);
    try {
      final r = await _emIsolate(_Entrada(dados, bytesFonteRegular, bytesFonteNegrito, logo, imagens, revisao, situacao));
      progresso?.call('Concluído', 1);
      return r;
    } catch (e) {
      throw FalhaGeracaoRelatorio('gerar documentos', e);
    }
  }
}

/// Tudo que atravessa para o isolate: somente dados simples (sendáveis).
class _Entrada {
  _Entrada(this.d, this.reg, this.neg, this.logo, this.imagens, this.revisao, this.situacao);
  final DadosRelatorio d;
  final Uint8List reg;
  final Uint8List neg;
  final Uint8List? logo;
  final Map<String, Uint8List> imagens;
  final int? revisao;
  final String situacao;
}

/// Função NÃO assíncrona e sem `this`: o fechamento captura apenas [e] — um
/// fechamento criado dentro de um método `async` arrastaria o completer da
/// própria função (não sendável) para o isolate.
Future<PacoteRelatorio> _emIsolate(_Entrada e) => Isolate.run(() => _gerarNoIsolate(e));

Future<PacoteRelatorio> _gerarNoIsolate(_Entrada e) async {
  final d = e.d, reg = e.reg, neg = e.neg, logo = e.logo, imagens = e.imagens, revisao = e.revisao, situacao = e.situacao;
  final fontes = FontesPdf(
    regular: pw.Font.ttf(ByteData.sublistView(reg)),
    bold: pw.Font.ttf(ByteData.sublistView(neg)),
  );
  final rel = await gerarRelatorioPdf(d, fontes: fontes, identidade: IdentidadeDocumento(revisao: revisao, situacao: situacao, logoInvTec: logo));
  final cad = await gerarCadernoEvidenciasPdf(d, fontes: fontes, imagem: (p) async => imagens[p]);
  return PacoteRelatorio(
    relatorioPdf: rel,
    cadernoPdf: cad,
    json: jsonRelatorio(d),
    csvItens: csvItens(d),
    csvLeituras: csvLeituras(d),
    csvDivergencias: csvDivergencias(d),
    csvMovimentacoes: csvMovimentacoes(d),
    promptIa: promptPackIa(d),
    planilhaXlsx: gerarPlanilhaXlsx(d),
    sha256Relatorio: sha256Hex(rel),
    reconciliacao: reconciliar(d),
    dados: d,
  );
}

/// Bytes UTF-8 de um texto exportado (CSV já traz BOM).
Uint8List bytesTexto(String s) => Uint8List.fromList(utf8.encode(s));
