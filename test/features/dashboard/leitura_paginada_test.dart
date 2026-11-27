import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/dashboard/data/leitura_paginada.dart';

/// Tabela falsa com [linhas] itens (0..linhas-1) que respeita `range()`
/// inclusivo. Cada leitura demora um pouco e fora de ordem (páginas mais
/// altas respondem mais rápido) para provar que a ordem do resultado é a das
/// páginas, não a de chegada. Registra o pico de leituras simultâneas.
class _TabelaFalsa {
  _TabelaFalsa(this.linhas);

  int linhas;
  final chamadas = <(int, int)>[];
  var emVoo = 0;
  var picoEmVoo = 0;

  Future<List<int>> ler(int inicio, int fim) async {
    chamadas.add((inicio, fim));
    emVoo++;
    picoEmVoo = math.max(picoEmVoo, emVoo);
    await Future<void>.delayed(Duration(milliseconds: 30 - (inicio ~/ 1000) * 3));
    emVoo--;
    final ate = math.min(fim + 1, linhas);
    return inicio >= linhas ? <int>[] : [for (var i = inicio; i < ate; i++) i];
  }
}

void main() {
  group('lerTodasAsPaginas', () {
    test('lê todas as linhas, em ordem, mesmo acima do limite de 1000', () async {
      final tabela = _TabelaFalsa(11446);

      final rows = await lerTodasAsPaginas<int>(
        contarTotal: () async => tabela.linhas,
        lerPagina: tabela.ler,
      );

      expect(rows, hasLength(11446));
      expect(rows, [for (var i = 0; i < 11446; i++) i]);
      // 12 páginas (11 cheias + 1 com 446), sem leitura extra.
      expect(tabela.chamadas, hasLength(12));
    });

    test('pede as páginas em paralelo, limitado por concorrencia', () async {
      final tabela = _TabelaFalsa(11446);

      await lerTodasAsPaginas<int>(
        contarTotal: () async => tabela.linhas,
        lerPagina: tabela.ler,
        concorrencia: 4,
      );

      expect(tabela.picoEmVoo, greaterThan(1), reason: 'não pode ser sequencial');
      expect(tabela.picoEmVoo, lessThanOrEqualTo(4));
    });

    test('tabela vazia faz uma única leitura e devolve lista vazia', () async {
      final tabela = _TabelaFalsa(0);

      final rows = await lerTodasAsPaginas<int>(
        contarTotal: () async => 0,
        lerPagina: tabela.ler,
      );

      expect(rows, isEmpty);
      expect(tabela.chamadas, hasLength(1));
    });

    test('total múltiplo exato do tamanho da página não perde nem duplica', () async {
      final tabela = _TabelaFalsa(3000);

      final rows = await lerTodasAsPaginas<int>(
        contarTotal: () async => 3000,
        lerPagina: tabela.ler,
      );

      expect(rows, [for (var i = 0; i < 3000; i++) i]);
    });

    test('tabela que cresceu depois da contagem continua até a página curta', () async {
      final tabela = _TabelaFalsa(2500);

      final rows = await lerTodasAsPaginas<int>(
        // Contagem defasada: dizia 1500, mas já há 2500 linhas.
        contarTotal: () async => 1500,
        lerPagina: tabela.ler,
      );

      expect(rows, hasLength(2500));
      expect(rows.last, 2499);
    });

    test('falha na contagem cai para leitura sequencial completa', () async {
      final tabela = _TabelaFalsa(2300);

      final rows = await lerTodasAsPaginas<int>(
        contarTotal: () async => throw StateError('HEAD falhou'),
        lerPagina: tabela.ler,
      );

      expect(rows, hasLength(2300));
      expect(tabela.picoEmVoo, 1, reason: 'sem total, lê uma página por vez');
    });

    test('erro numa página propaga (nunca devolve resultado truncado)', () async {
      final tabela = _TabelaFalsa(5000);

      expect(
        lerTodasAsPaginas<int>(
          contarTotal: () async => 5000,
          lerPagina: (inicio, fim) =>
              inicio == 2000 ? Future.error(StateError('página 3 falhou')) : tabela.ler(inicio, fim),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
