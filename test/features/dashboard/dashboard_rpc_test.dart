import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/dashboard/data/dashboard_repository_supabase.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Servidor simulado: o cliente Supabase REAL monta as requisições (URL, método, cabeçalhos) e só a camada HTTP
/// é falsa — assim o caminho `rpc(...)` → PostgREST → `PostgrestException` é o de produção.
void main() {
  late List<http.Request> requisicoes;

  bool ehRpc(http.Request r) => r.url.path.endsWith('/rpc/dashboard_distribuicoes');
  int chamadasRpc() => requisicoes.where(ehRpc).length;
  int leiturasPatrimonios() => requisicoes.where((r) => r.url.path.endsWith('/rest/v1/patrimonios')).length;

  DashboardRepositorySupabase montar(Future<http.Response> Function(http.Request r) resposta) {
    requisicoes = [];
    final client = SupabaseClient(
      'http://localhost:54321',
      'anon-key',
      httpClient: MockClient((r) async {
        requisicoes.add(r);
        final x = await resposta(r);
        return http.Response(x.body, x.statusCode, headers: x.headers, request: r); // postgrest lê `response.request`
      }),
    );
    return DashboardRepositorySupabase(client);
  }

  http.Response jsonOk(Object body) =>
      http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});

  http.Response erroPostgrest(int status, String code, String mensagem) => http.Response(
    jsonEncode({'code': code, 'message': mensagem, 'details': null, 'hint': null}),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  /// Resposta válida do RPC (mesmo formato que `public.dashboard_distribuicoes()` devolve).
  Map<String, dynamic> respostaRpc() => {
    'porSetor': [
      {'id': 's-gelog', 'nome': 'GELOG', 'quantidade': 5},
      {'id': 's-getec', 'nome': 'GETEC', 'quantidade': 3},
    ],
    'porTipo': [
      {'id': 't-mob', 'nome': 'Mobiliário', 'quantidade': 6},
      {'id': 't-mon', 'nome': 'Monitor', 'quantidade': 2},
    ],
    'topLocalizacoes': [
      // Mesmo nome em dois setores = dois locais (ids distintos), distinguidos pelo subtítulo.
      {'id': 'l-1', 'nome': 'SEDE - PISO I', 'subtitulo': 'GELOG', 'quantidade': 4},
      {'id': 'l-2', 'nome': 'SEDE - PISO I', 'subtitulo': 'GETEC', 'quantidade': 3},
      {'id': 'l-3', 'nome': 'Sala 3', 'subtitulo': null, 'quantidade': 1},
    ],
    'totalConsiderado': 8,
  };

  /// Servidor SEM o RPC, com 3 patrimônios na leitura paginada.
  Future<http.Response> servidorSemRpc(http.Request r) async {
    if (ehRpc(r)) return erroPostgrest(404, 'PGRST202', 'Could not find the function public.dashboard_distribuicoes');
    if (r.method == 'HEAD') return http.Response('', 200, headers: {'content-range': '*/3'});
    return jsonOk([
      for (var i = 0; i < 3; i++)
        {
          'setor_atual_id': 's-gelog',
          'setores': {'nome': 'Gerência de Logística', 'sigla': 'GELOG'},
          'tipo_id': 't-mob',
          'tipos_patrimonio': {'nome': 'Mobiliário'},
          'localizacao_atual_id': 'l-1',
          'localizacoes': {
            'nome': 'SEDE - PISO I',
            'setores': {'nome': 'Gerência de Logística', 'sigla': 'GELOG'},
          },
        },
    ]);
  }

  group('RPC disponível', () {
    test('uma única chamada RPC (sem ler patrimônios) e valores interpretados', () async {
      final repo = montar((r) async => jsonOk(respostaRpc()));

      final d = await repo.carregarDistribuicoes();

      expect(requisicoes, hasLength(1));
      expect(requisicoes.single.method, 'POST');
      expect(chamadasRpc(), 1);
      expect(leiturasPatrimonios(), 0, reason: 'nada de baixar todas as linhas');
      expect(d.totalConsiderado, 8);
      expect(d.porSetor.map((c) => '${c.nome}:${c.quantidade}'), ['GELOG:5', 'GETEC:3']);
      expect(d.porTipo.map((c) => c.nome), ['Mobiliário', 'Monitor']);
      expect(d.topLocalizacoes.map((c) => c.id), ['l-1', 'l-2', 'l-3']);
    });

    test('locais homônimos ficam separados por id, com o subtítulo da gerência; sem gerência = sem subtítulo', () async {
      final d = await montar((r) async => jsonOk(respostaRpc())).carregarDistribuicoes();

      expect(d.topLocalizacoes.map((c) => c.nome).take(2), ['SEDE - PISO I', 'SEDE - PISO I']);
      expect(d.topLocalizacoes.map((c) => c.subtitulo), ['GELOG', 'GETEC', isNull]);
      expect(d.topLocalizacoes.map((c) => c.quantidade), [4, 3, 1]);
    });

    test('categorias empatadas mantêm a ordem que o servidor definiu (desempate determinístico no SQL)', () async {
      final json = respostaRpc()
        ..['porSetor'] = [
          {'id': 'a', 'nome': 'AAA', 'quantidade': 4},
          {'id': 'b', 'nome': 'BBB', 'quantidade': 4},
        ]
        ..['totalConsiderado'] = 8;
      final d = await montar((r) async => jsonOk(json)).carregarDistribuicoes();
      expect(d.porSetor.map((c) => c.nome), ['AAA', 'BBB']);
    });

    test('banco vazio é um resultado válido (listas vazias, total 0) — não é erro nem fallback', () async {
      final repo = montar(
        (r) async => jsonOk({'porSetor': [], 'porTipo': [], 'topLocalizacoes': [], 'totalConsiderado': 0}),
      );
      final d = await repo.carregarDistribuicoes();
      expect(d.totalConsiderado, 0);
      expect(d.porSetor, isEmpty);
      expect(leiturasPatrimonios(), 0);
    });
  });

  group('RPC inexistente → fallback para a leitura paginada', () {
    test('PGRST202: lê patrimônios e agrega como antes', () async {
      final repo = montar(servidorSemRpc);

      final d = await repo.carregarDistribuicoes();

      expect(chamadasRpc(), 1);
      expect(leiturasPatrimonios(), greaterThan(0), reason: 'caiu para a leitura de patrimônios');
      expect(d.totalConsiderado, 3);
      expect(d.porSetor.single.nome, 'GELOG');
      expect(d.topLocalizacoes.single.subtitulo, 'GELOG');
    });

    test('42883 (undefined_function) também é "inexistente"', () async {
      final repo = montar((r) async {
        if (ehRpc(r)) return erroPostgrest(404, '42883', 'function public.dashboard_distribuicoes() does not exist');
        return servidorSemRpc(r);
      });
      final d = await repo.carregarDistribuicoes();
      expect(d.totalConsiderado, 3);
    });

    test('depois de descobrir que não há RPC, as próximas cargas não repetem a chamada que falha', () async {
      final repo = montar(servidorSemRpc);
      await repo.carregarDistribuicoes();
      await repo.carregarDistribuicoes();
      expect(chamadasRpc(), 1, reason: 'a 2ª carga vai direto à leitura paginada');
    });
  });

  group('Erros que NÃO podem virar fallback', () {
    test('403 / 42501 (sem permissão, RLS): AcessoInsuficienteException e nenhuma leitura de patrimônios', () async {
      final repo = montar((r) async => erroPostgrest(403, '42501', 'Sem permissão para ver patrimônios'));

      await expectLater(repo.carregarDistribuicoes(), throwsA(isA<AcessoInsuficienteException>()));
      expect(leiturasPatrimonios(), 0, reason: 'nunca tenta "contornar" a autorização lendo a tabela');
      expect(requisicoes, hasLength(1));
    });

    test('401 (JWT inválido/expirado): erro, sem fallback', () async {
      final repo = montar((r) async => erroPostgrest(401, 'PGRST301', 'JWT expired'));

      await expectLater(
        repo.carregarDistribuicoes(),
        throwsA(isA<AppException>().having((e) => e, 'não é permissão', isNot(isA<AcessoInsuficienteException>()))),
      );
      expect(leiturasPatrimonios(), 0);
      expect(requisicoes, hasLength(1));
    });

    test('403 sem código PostgREST também não cai para o fallback', () async {
      final repo = montar((r) async => http.Response('Forbidden', 403));
      await expectLater(repo.carregarDistribuicoes(), throwsA(anything));
      expect(leiturasPatrimonios(), 0);
    });

    test('falha de rede: o erro sobe (nada de lista vazia nem de repetir 12 requisições)', () async {
      final repo = montar((r) async => throw http.ClientException('sem rede'));

      await expectLater(repo.carregarDistribuicoes(), throwsA(isA<http.ClientException>()));
      expect(leiturasPatrimonios(), 0);
      expect(requisicoes, hasLength(1));
    });

    test('erro interno 500: erro, sem fallback', () async {
      final repo = montar((r) async => erroPostgrest(500, 'XX000', 'erro interno'));
      await expectLater(repo.carregarDistribuicoes(), throwsA(isA<AppException>()));
      expect(leiturasPatrimonios(), 0);
    });

    test('um erro depois do RPC existir não marca o servidor como "sem RPC"', () async {
      var falhar = true;
      final repo = montar((r) async => falhar ? erroPostgrest(500, 'XX000', 'x') : jsonOk(respostaRpc()));
      await expectLater(repo.carregarDistribuicoes(), throwsA(isA<AppException>()));
      falhar = false;
      final d = await repo.carregarDistribuicoes();
      expect(d.totalConsiderado, 8);
      expect(leiturasPatrimonios(), 0);
    });
  });

  group('Resposta malformada → erro explícito (sem fallback e sem dados parciais)', () {
    Future<void> deveRecusar(Object? corpo) async {
      final repo = montar((r) async => jsonOk(corpo as Object));
      await expectLater(
        repo.carregarDistribuicoes(),
        throwsA(
          isA<AppException>().having((e) => e.cause, 'causa', isA<RespostaDashboardInvalida>()),
        ),
      );
      expect(leiturasPatrimonios(), 0, reason: 'contrato quebrado precisa aparecer, não ser escondido');
    }

    test('não é um objeto', () => deveRecusar([1, 2, 3]));
    test('falta uma das listas', () async {
      final j = respostaRpc()..remove('porTipo');
      await deveRecusar(j);
    });
    test('lista com tipo errado', () async {
      final j = respostaRpc()..['porSetor'] = 'x';
      await deveRecusar(j);
    });
    test('item sem id', () async {
      final j = respostaRpc()
        ..['porSetor'] = [
          {'nome': 'GELOG', 'quantidade': 8},
        ];
      await deveRecusar(j);
    });
    test('quantidade não inteira ou negativa', () async {
      final j = respostaRpc()
        ..['porSetor'] = [
          {'id': 'a', 'nome': 'A', 'quantidade': 8.5},
        ];
      await deveRecusar(j);
      final k = respostaRpc()
        ..['porSetor'] = [
          {'id': 'a', 'nome': 'A', 'quantidade': -8},
        ]
        ..['totalConsiderado'] = -8;
      await deveRecusar(k);
    });
    test('id repetido na mesma lista (agrupamento por id quebrado)', () async {
      final j = respostaRpc()
        ..['porSetor'] = [
          {'id': 'a', 'nome': 'A', 'quantidade': 4},
          {'id': 'a', 'nome': 'A', 'quantidade': 4},
        ];
      await deveRecusar(j);
    });
    test('totalConsiderado ausente', () async {
      final j = respostaRpc()..remove('totalConsiderado');
      await deveRecusar(j);
    });
    test('totalConsiderado diferente da soma dos setores', () async {
      final j = respostaRpc()..['totalConsiderado'] = 999;
      await deveRecusar(j);
    });
    test('mais itens do que o limite "Top N"', () async {
      final j = respostaRpc()
        ..['porTipo'] = [
          for (var i = 0; i < 9; i++) {'id': 't$i', 'nome': 'T$i', 'quantidade': 1},
        ];
      await deveRecusar(j);
    });
    test('resposta nula', () => deveRecusar('null'));
  });

  group('distribuicoesDeJson', () {
    test('campos opcionais ausentes: subtitulo omitido = null', () {
      final d = distribuicoesDeJson({
        'porSetor': [
          {'id': 'a', 'nome': 'A', 'quantidade': 1},
        ],
        'porTipo': [],
        'topLocalizacoes': [
          {'id': 'l', 'nome': 'Sala', 'quantidade': 1},
        ],
        'totalConsiderado': 1,
      });
      expect(d.topLocalizacoes.single.subtitulo, isNull);
    });

    test('subtítulo que não é texto é recusado', () {
      expect(
        () => distribuicoesDeJson({
          'porSetor': [],
          'porTipo': [],
          'topLocalizacoes': [
            {'id': 'l', 'nome': 'Sala', 'quantidade': 1, 'subtitulo': 7},
          ],
          'totalConsiderado': 0,
        }),
        throwsA(isA<RespostaDashboardInvalida>()),
      );
    });
  });
}
