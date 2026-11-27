import 'dart:math' as math;

/// Lê TODAS as linhas de uma consulta limitada pelo `max_rows` do PostgREST
/// (1000 por padrão), em páginas de [tamanhoPagina] com `range()`.
///
/// Antes cada página só era pedida depois que a anterior chegava (12
/// idas-e-voltas encadeadas para ~11,4 mil patrimônios ≈ 2–3 s de spinner no
/// Dashboard, refeitas a cada visita). Como o total é conhecido de antemão
/// ([contarTotal], um `HEAD` barato), as páginas são pedidas em paralelo, em
/// janelas de até [concorrencia] requisições — a ordem do resultado é sempre
/// a das páginas, nunca a de chegada.
///
/// Robustez (mantém a garantia da correção de paginação original):
/// * se [contarTotal] falhar, cai para leitura sequencial (a falha real, se
///   houver, aparece na própria leitura das páginas);
/// * se a última página pedida vier cheia (tabela cresceu entre a contagem e
///   a leitura, ou contagem defasada), continua sequencialmente até uma
///   página curta — nunca devolve uma lista truncada em silêncio.
Future<List<T>> lerTodasAsPaginas<T>({
  required Future<int> Function() contarTotal,
  required Future<List<T>> Function(int inicio, int fim) lerPagina,
  int tamanhoPagina = 1000,
  int concorrencia = 6,
}) async {
  assert(tamanhoPagina > 0);
  assert(concorrencia > 0);

  int? total;
  try {
    total = await contarTotal();
  } catch (_) {
    total = null; // sem total confiável: segue sequencial
  }

  final resultado = <T>[];
  var proximaPagina = 0;
  var ultimaPaginaCheia = true;

  if (total != null) {
    final paginas = math.max(1, (total + tamanhoPagina - 1) ~/ tamanhoPagina);
    while (proximaPagina < paginas) {
      final fim = math.min(paginas, proximaPagina + concorrencia);
      final lote = await Future.wait([
        for (var p = proximaPagina; p < fim; p++)
          lerPagina(p * tamanhoPagina, (p + 1) * tamanhoPagina - 1),
      ]);
      for (final pagina in lote) {
        resultado.addAll(pagina);
      }
      ultimaPaginaCheia = lote.last.length >= tamanhoPagina;
      proximaPagina = fim;
    }
  }

  // Sequencial: fallback sem total, ou continuação se a última página cheia
  // indica que ainda há linhas além do que foi contado.
  while (ultimaPaginaCheia) {
    final pagina = await lerPagina(
      proximaPagina * tamanhoPagina,
      (proximaPagina + 1) * tamanhoPagina - 1,
    );
    resultado.addAll(pagina);
    ultimaPaginaCheia = pagina.length >= tamanhoPagina;
    proximaPagina++;
  }

  return resultado;
}
