import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'conferencia_models.dart';

String _dh(DateTime d) {
  final l = d.toLocal();
  String p(int n) => n.toString().padLeft(2, '0');
  return '${p(l.day)}/${p(l.month)}/${l.year} ${p(l.hour)}:${p(l.minute)}:${p(l.second)}';
}

String _resultado(LeituraLocal l) => l.resultado == null ? '' : (rotulosResultadoServidor[l.resultado] ?? l.resultado!);

const _aviso =
    'Esta lista mostra o estado LOCAL das leituras. Somente as "Confirmada pelo servidor" '
    '(e "Duplicada") foram aceitas oficialmente; as demais ainda não contam no inventário.';

String _linhaUnica(String s) => s.replaceAll(RegExp(r'[\r\n\t]+'), ' ');

/// Texto da exportação TXT de UMA sessão (qualquer modo de envio), em Unicode
/// (acentos e símbolos preservados). Uma linha por leitura, na ordem em que
/// foram feitas; tombamentos exatamente como lidos.
String gerarTxtSessao(SessaoLocal s, List<LeituraLocal> leituras, {DateTime? geradoEm}) {
  final c = ContagemSessao.de(leituras);
  final b = StringBuffer()
    ..writeln('INVTEC — LISTA DE CONFERÊNCIA DE INVENTÁRIO')
    ..writeln('Campanha: ${_linhaUnica(s.inventarioNome)}')
    ..writeln('Sessão: ${s.id}')
    ..writeln('Usuário: ${_linhaUnica(s.userNome ?? s.userId)}')
    ..writeln('Local de conferência: ${_linhaUnica(s.localizacaoNome ?? 'não informado')}')
    ..writeln('Modo de envio: ${s.automatico ? 'automático' : 'reservado'}')
    ..writeln('Pesquisa: ${s.modoPesquisa == 'GERAL' ? 'geral' : 'somente na gerência'}')
    ..writeln('Início: ${_dh(s.iniciadaEm)}')
    ..writeln('Gerado em: ${_dh(geradoEm ?? DateTime.now())}')
    ..writeln('')
    ..writeln('Leituras: ${c.total} | Confirmadas: ${c.confirmadas} | Reservadas: ${c.reservadas} | '
        'Pendentes de sincronização: ${c.pendentesSincronizacao} | Requer atenção: ${c.requerAtencao} | '
        'Evidências posteriores: ${c.evidenciasPosteriores}')
    ..writeln(_aviso)
    ..writeln('');
  var n = 0;
  for (final l in leituras.where((x) => x.estado != EstadoLeitura.descartada)) {
    n++;
    b.writeln([
      '#$n',
      _dh(l.lidoEm),
      _linhaUnica(l.tombamento),
      l.estado.rotulo,
      _resultado(l),
      if (l.infoNome != null) 'equipamento=${_linhaUnica(l.infoNome!)}',
      if (l.infoGerencia != null) 'gerência=${_linhaUnica(l.infoGerencia!)}',
      if (l.infoLocalizacao != null) 'localização cadastrada=${_linhaUnica(l.infoLocalizacao!)}',
      if (l.estadoConservacao != null) 'conservação=${rotulosConservacao[l.estadoConservacao] ?? l.estadoConservacao}',
      if (l.observacao != null) 'obs=${_linhaUnica(l.observacao!)}',
      if (l.ultimoErro != null) 'erro=${_linhaUnica(l.ultimoErro!)}',
      'id=${l.id}',
    ].where((e) => e.isNotEmpty).join(' | '));
  }
  return b.toString();
}

/// Bytes do TXT: UTF-8 com BOM (Bloco de Notas/Excel em português reconhecem).
Uint8List bytesTxtSessao(SessaoLocal s, List<LeituraLocal> leituras, {DateTime? geradoEm}) =>
    Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(gerarTxtSessao(s, leituras, geradoEm: geradoEm))]);

/// Fontes Unicode do PDF: Roboto (Apache-2.0, a mesma distribuída com o Flutter;
/// licença em `assets/fonts/roboto_license.txt`).
class FontesPdf {
  const FontesPdf({required this.regular, required this.bold});
  final pw.Font regular;
  final pw.Font bold;

  static Future<FontesPdf> carregar({AssetBundle? bundle}) async {
    final b = bundle ?? rootBundle;
    return FontesPdf(
      regular: pw.Font.ttf(await b.load('assets/fonts/roboto-regular.ttf')),
      bold: pw.Font.ttf(await b.load('assets/fonts/roboto-bold.ttf')),
    );
  }
}

/// Quebra tokens SEM espaço muito longos (o PDF só quebra em espaços) para o
/// texto nunca vazar da célula.
String _quebrar(String s, {int max = 32}) {
  final partes = _linhaUnica(s).split(' ').map((p) {
    if (p.length <= max) return p;
    final b = StringBuffer();
    for (var i = 0; i < p.length; i += max) {
      if (i > 0) b.write(' ');
      b.write(p.substring(i, (i + max).clamp(0, p.length)));
    }
    return b.toString();
  });
  return partes.join(' ');
}

/// Exportação PDF da sessão: Unicode (Roboto embutida), paginação automática
/// (sem limite de linhas), quebra de textos longos. Só listas de conferência —
/// NÃO é o relatório institucional.
Future<Uint8List> gerarPdfSessao(
  SessaoLocal s,
  List<LeituraLocal> leituras, {
  DateTime? geradoEm,
  FontesPdf? fontes,
}) async {
  final f = fontes ?? await FontesPdf.carregar();
  final c = ContagemSessao.de(leituras);
  final doc = pw.Document(title: 'Conferência de inventário', author: 'InvTec', theme: pw.ThemeData.withFont(base: f.regular, bold: f.bold));
  final visiveis = leituras.where((x) => x.estado != EstadoLeitura.descartada).toList();
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(28),
      header: (ctx) => pw.Text('InvTec · Conferência de inventário · ${_quebrar(s.inventarioNome, max: 60)}', style: const pw.TextStyle(fontSize: 9)),
      footer: (ctx) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text('Página ${ctx.pageNumber} de ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 9)),
      ),
      build: (ctx) => [
        pw.Text('Lista de conferência', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 6),
        pw.Text('Campanha: ${_quebrar(s.inventarioNome, max: 90)}'),
        pw.Text('Sessão: ${s.id}'),
        pw.Text('Usuário: ${_quebrar(s.userNome ?? s.userId, max: 90)}'),
        pw.Text('Local de conferência: ${_quebrar(s.localizacaoNome ?? 'não informado', max: 90)}'),
        pw.Text('Modo de envio: ${s.automatico ? 'automático' : 'reservado'} · Início: ${_dh(s.iniciadaEm)} · Gerado em: ${_dh(geradoEm ?? DateTime.now())}'),
        pw.SizedBox(height: 6),
        pw.Text('Leituras: ${c.total} · Confirmadas: ${c.confirmadas} · Reservadas: ${c.reservadas} · '
            'Pendentes de sincronização: ${c.pendentesSincronizacao} · Requer atenção: ${c.requerAtencao} · '
            'Evidências posteriores: ${c.evidenciasPosteriores}'),
        pw.Text(_aviso, style: const pw.TextStyle(fontSize: 9)),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
          cellStyle: const pw.TextStyle(fontSize: 8),
          headerCount: 1,
          columnWidths: const {
            0: pw.FixedColumnWidth(24),
            1: pw.FixedColumnWidth(88),
            2: pw.FlexColumnWidth(2),
            3: pw.FlexColumnWidth(2),
            4: pw.FlexColumnWidth(2.4),
            5: pw.FlexColumnWidth(2.2),
            6: pw.FlexColumnWidth(1.6),
            7: pw.FlexColumnWidth(2.6),
          },
          data: [
            ['#', 'Lida em', 'Tombamento / equipamento', 'Estado', 'Resultado', 'Cadastro (gerência · localização)', 'Conservação', 'Observação'],
            for (var i = 0; i < visiveis.length; i++)
              [
                '${i + 1}',
                _dh(visiveis[i].lidoEm),
                _quebrar('${visiveis[i].tombamento}${visiveis[i].infoNome == null ? '' : ' — ${visiveis[i].infoNome}'}'),
                visiveis[i].estado.rotulo,
                _resultado(visiveis[i]),
                _quebrar([visiveis[i].infoGerencia, visiveis[i].infoLocalizacao].whereType<String>().join(' · '), max: 28),
                rotulosConservacao[visiveis[i].estadoConservacao] ?? '',
                _quebrar(visiveis[i].observacao ?? '', max: 40),
              ],
          ],
        ),
      ],
    ),
  );
  return doc.save();
}
