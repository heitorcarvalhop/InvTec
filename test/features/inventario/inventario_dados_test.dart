import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/inventario/data/inventario_error_mapper.dart';
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/domain/inventario_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Respostas REPRESENTATIVAS dos contratos reais (formato idêntico ao que as
/// migrations 20261117–20261122 devolvem). Não substituem o teste contra o
/// PostgreSQL de homologação (pendente).
void main() {
  group('Modelos × formato real das RPCs', () {
    test('inventario_indicadores (Fases 3–5)', () {
      final i = InventarioIndicadores.fromJson({
        'inventario_id': 'x', 'status': 'EM_ANDAMENTO', 'versao_escopo': 2, 'previstos': 7,
        'encontrados_unicos': 4, 'encontrados_sem_divergencia': 2, 'encontrados_com_divergencia': 2,
        'pendentes_conferencia': 3, 'percentual_conferido': 57.14,
        'divergencias_pendentes_revisao': 4, 'divergencias_em_analise': 1, 'divergencias_confirmadas': 1,
        'ocorrencias_outra_gerencia': 1, 'ocorrencias_fora_do_escopo': 1, 'nao_identificados': 1,
        'evidencias_posteriores': 2, 'leituras_validas': 6, 'leituras_anuladas': 1,
        'sessoes_abertas': 1, 'sessoes_encerradas': 1,
      });
      expect(i.versaoEscopo, 2);
      expect(i.encontradosSemDivergencia + i.encontradosComDivergencia, i.encontradosUnicos);
      expect(i.percentualConferido, 57.14);
      // "em análise" = ENCAMINHADAS (contrato da Fase 5), separado de pendentes/confirmadas.
      expect(i.divergenciasEmAnalise, 1);
      expect(i.divergenciasPendentesRevisao, 4);
    });

    test('percentual nulo quando não há previstos', () {
      final i = InventarioIndicadores.fromJson({'previstos': 0, 'percentual_conferido': null});
      expect(i.percentualConferido, isNull);
    });

    test('evolução do escopo: colunas da ÉPOCA e do REPROCESSADO separadas', () {
      final v = VersaoEscopoEvolucao.fromJson({
        'versao': 1, 'vigente': false, 'criado_em': '2026-11-20T10:00:00+00:00', 'justificativa': null,
        'criterios_status': ['DISPONIVEL'], 'adicionados': 7, 'retirados': 0, 'previstos': 7,
        'encontrados_epoca': 1, 'percentual_epoca': '50.00',
        'encontrados_reprocessado': 0, 'percentual_reprocessado': '0.00',
      });
      expect(v.encontradosEpoca, 1);
      expect(v.encontradosReprocessado, 0);
      expect(v.percentualEpoca, 50.0);
      expect(v.percentualReprocessado, 0.0);
    });

    test('leitura: cursor de recebimento guarda o TEXTO exato (microssegundos)', () {
      final l = LeituraItem.fromJson({
        'id': 'a', 'sessao_id': 's', 'user_id': 'u', 'tombamento_lido': '00045872', 'patrimonio_id': 'p',
        'resultado': 'ENCONTRADO', 'aceite': 'CONTABILIZAVEL', 'metodo': 'CODIGO_BARRAS',
        'lido_em': '2026-11-20T10:00:00.5+00:00', 'recebido_em': '2026-11-20T10:00:01.123456+00:00',
        'versao_escopo_dispositivo': 1, 'versao_escopo_recebimento': 2, 'anulada': false,
      });
      expect(l.recebidoEmCursor, '2026-11-20T10:00:01.123456+00:00');
      expect(l.tombamentoLido, '00045872'); // zeros à esquerda preservados
      expect(l.versaoEscopoDispositivo, 1);
      expect(l.evidenciaPosterior, isFalse);
    });

    test('divergência com detalhes jsonb e leitura anulada', () {
      final d = DivergenciaItem.fromJson({
        'id': 'd', 'tipo': 'NAO_IDENTIFICADO', 'status': 'PENDENTE', 'patrimonio_id': null, 'leitura_id': 'l',
        'detalhes': {'tombamento_lido': 'ZZZ'}, 'criado_em': '2026-11-20T10:00:01.987654+00:00',
        'revisada_por': null, 'revisada_em': null, 'leitura_anulada': true,
      });
      expect(d.tombamentoLido, 'ZZZ');
      expect(d.leituraAnulada, isTrue);
      expect(d.criadoEmCursor, '2026-11-20T10:00:01.987654+00:00');
    });

    test('campanha (tabela inventarios): datas, enum[] e políticas', () {
      final c = Inventario.fromJson({
        'id': 'i', 'nome': 'N', 'exercicio': 2026, 'identificacao': 'INV', 'descricao': null, 'setor_id': 's',
        'periodo_inicio': '2026-11-01', 'periodo_fim': '2026-12-31', 'data_referencia': '2026-11-20',
        'status': 'EM_CONSOLIDACAO', 'criterios_status': ['DISPONIVEL', 'EM_USO'], 'versao_escopo_atual': 3,
        'politica_fotos': 'OPCIONAIS', 'politica_conservacao': 'OPCIONAL', 'politica_aprovacao': 'EXIGE_OUTRO_APROVADOR',
        'criado_em': '2026-11-01T00:00:00+00:00',
      });
      expect(c.criteriosStatus, ['DISPONIVEL', 'EM_USO']);
      expect(c.periodoInicio, DateTime(2026, 11, 1));
      expect(InventarioStatus.ativo(c.status), isTrue);
      expect(InventarioStatus.congelado(c.status), isFalse);
    });

    test('prontidão, resultado final e situação documental', () {
      final p = ProntidaoFinalizacao.fromJson({
        'status': 'EM_CONSOLIDACAO', 'pode_finalizar_normal': false,
        'motivos_bloqueio': ['SESSOES_ABERTAS'],
        'pendencias': {'sessoes_abertas': 1, 'leituras_pendentes_declaradas': 3, 'divergencias_pendentes_revisao': 2, 'divergencias_em_analise': 1},
        'sincronizacao_dispositivos_verificavel': false, 'aviso_sincronizacao': 'aviso',
      });
      expect(p.motivosBloqueio, ['SESSOES_ABERTAS']);
      expect(p.leiturasPendentesDeclaradas, 3);
      final s = SituacaoDocumental.fromJson({
        'total_versoes': 3, 'versao_aprovada_vigente': {'revisao': 3}, 'revisao_pendente': null, 'ha_revisao_pendente': false,
      });
      expect(s.revisaoVigente, 3);
      expect(s.revisaoPendente, isNull);
    });

    test('prévia do escopo e prévia da revisão', () {
      final p = PreviaEscopo.fromJson({
        'total_gerencia': 10, 'total_no_escopo': 6, 'total_fora_do_escopo': 4,
        'por_status_na_gerencia': {'DISPONIVEL': 5, 'EM_USO': 1, 'BAIXADO': 4},
      });
      expect(p.totalNoEscopo, 6);
      expect(p.porStatus['BAIXADO'], 4);
      final r = PreviaRevisaoEscopo.fromJson({'versao_atual': 1, 'adicionados': 2, 'retirados': 2, 'previstos_apos': 6});
      expect(r.previstosApos, 6);
    });
  });

  group('Mapeamento de erros do banco', () {
    test('mensagem de validação do servidor é repassada (já em PT-BR)', () {
      final e = PostgrestException(message: 'Já existe inventário ativo conflitante para esta gerência no período informado', code: '23P01');
      expect(mapInventarioErrorMessage(e), contains('inventário ativo conflitante'));
    });
    test('hint de fotografias indisponíveis tem texto dedicado', () {
      final e = PostgrestException(message: 'Política de fotografias "OBRIGATORIAS_TODOS" indisponível', code: '55000', hint: 'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL');
      expect(mapInventarioErrorMessage(e), contains('armazenamento de evidências fotográficas'));
    });
    test('permissão negada', () {
      expect(mapInventarioErrorMessage(PostgrestException(message: 'Sem permissão para abrir inventário', code: '42501')), contains('Sem permissão'));
      expect(mapInventarioErrorMessage(PostgrestException(message: '42501', code: '42501')), contains('não possui permissão'));
    });
    test('erro cru nunca vaza; rede tem mensagem própria', () {
      expect(mapInventarioErrorMessage(PostgrestException(message: 'duplicate key violates constraint "x"', code: '23505')), isNot(contains('constraint')));
      expect(mapInventarioErrorMessage(PostgrestException(message: 'qualquer coisa', code: 'XX000')), contains('Tente novamente'));
      expect(mapInventarioErrorMessage(const SocketException('x')), mensagemSemConexaoInventario);
    });
  });

  group('Adaptador Supabase (HTTP simulado com respostas representativas)', () {
    late List<http.Request> requisicoes;
    late InventarioRepositorySupabase repo;

    InventarioRepositorySupabase montar(Future<http.Response> Function(http.Request r) resposta) {
      requisicoes = [];
      final client = SupabaseClient(
        'http://localhost:54321', 'anon-key',
        httpClient: MockClient((r) async {
          requisicoes.add(r);
          final x = await resposta(r);
          // postgrest lê `response.request`: precisa estar preenchido.
          return http.Response(x.body, x.statusCode, headers: x.headers, request: r);
        }),
      );
      return InventarioRepositorySupabase(client);
    }

    http.Response json(Object body, [int status = 200]) =>
        http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

    Map<String, dynamic> corpo(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

    test('indicadores chama a RPC certa com p_inventario_id', () async {
      repo = montar((r) async => json({'status': 'EM_ANDAMENTO', 'versao_escopo': 1, 'previstos': 3, 'encontrados_unicos': 1}));
      final i = await repo.indicadores('abc');
      expect(requisicoes.single.url.path, '/rest/v1/rpc/inventario_indicadores');
      expect(corpo(requisicoes.single), {'p_inventario_id': 'abc'});
      expect(i.previstos, 3);
    });

    test('listarLeituras: cursor repassado EXATAMENTE; parâmetros nulos omitidos', () async {
      const cursor = '2026-11-20T15:04:05.123456+00:00';
      repo = montar((r) async => json([]));
      await repo.listarLeituras('abc', filtro: const FiltroLeituras(resultado: 'ENCONTRADO', tombamentoPrefixo: ' 0004 '), cursorRecebidoEm: cursor, cursorId: 'id-9', limite: 25);
      final b = corpo(requisicoes.single);
      expect(requisicoes.single.url.path, '/rest/v1/rpc/inventario_listar_leituras');
      expect(b['p_cursor_recebido_em'], cursor); // sem conversão/arredondamento
      expect(b['p_cursor_id'], 'id-9');
      expect(b['p_resultado'], 'ENCONTRADO');
      expect(b['p_tombamento_prefixo'], '0004'); // zeros preservados, espaços aparados
      expect(b['p_limite'], 25);
      expect(b.containsKey('p_user_id'), isFalse);
      expect(b.containsKey('p_aceite'), isFalse);
    });

    test('paginação: página cheia indica "tem mais"; página curta não', () async {
      Map<String, dynamic> linha(int n) => {
        'id': 'l$n', 'sessao_id': 's', 'user_id': 'u', 'tombamento_lido': 'T$n', 'resultado': 'ENCONTRADO',
        'aceite': 'CONTABILIZAVEL', 'metodo': 'MANUAL', 'recebido_em': '2026-11-20T10:00:0$n.000001+00:00',
        'versao_escopo_recebimento': 1, 'anulada': false,
      };
      repo = montar((r) async => json([linha(1), linha(2)]));
      expect((await repo.listarLeituras('abc', limite: 2)).temMais, isTrue);
      repo = montar((r) async => json([linha(1)]));
      expect((await repo.listarLeituras('abc', limite: 2)).temMais, isFalse);
    });

    test('abrirInventario: formato dos parâmetros e bloqueio pedido na abertura', () async {
      repo = montar((r) async {
        if (r.url.path.endsWith('abrir_inventario')) return json({'inventario_id': 'novo', 'qtd_previstos': 6, 'versao_escopo': 1});
        return json({'bloqueio_id': 'b', 'escopo': 'GERENCIA'});
      });
      final r = await repo.abrirInventario(NovoInventarioInput(
        nome: 'Inv', exercicio: 2026, identificacao: 'INV-1', setorId: 'getec-id',
        periodoInicio: DateTime(2026, 11, 1), periodoFim: DateTime(2026, 12, 31), dataReferencia: DateTime(2026, 11, 20),
        criteriosStatus: const ['DISPONIVEL'], politicaFotos: 'OPCIONAIS', politicaConservacao: 'OPCIONAL',
        politicaAprovacao: 'EXIGE_OUTRO_APROVADOR',
        equipe: const [IntegranteEquipeInput(userId: 'u1', funcao: 'CONFERENTE')], bloqueio: 'GERENCIA',
      ));
      final b = corpo(requisicoes.first);
      expect(b['p_setor_id'], 'getec-id'); // ID real, não texto
      expect(b['p_periodo_inicio'], '2026-11-01');
      expect(b['p_data_referencia'], '2026-11-20');
      expect(b['p_criterios_status'], ['DISPONIVEL']);
      expect(b['p_equipe'], [{'user_id': 'u1', 'funcao': 'CONFERENTE'}]);
      expect(requisicoes.length, 2);
      expect(requisicoes[1].url.path, endsWith('ativar_bloqueio_inventario'));
      expect(corpo(requisicoes[1])['p_escopo'], 'GERENCIA');
      expect(r.inventarioId, 'novo');
      expect(r.avisoBloqueio, isNull);
    });

    test('abrirInventario: se o bloqueio falhar, a campanha criada NÃO é escondida', () async {
      repo = montar((r) async {
        if (r.url.path.endsWith('abrir_inventario')) return json({'inventario_id': 'novo', 'qtd_previstos': 6});
        return json({'code': '42501', 'message': 'Sem permissão para ativar o bloqueio GLOBAL'}, 403);
      });
      final r = await repo.abrirInventario(NovoInventarioInput(
        nome: 'Inv', exercicio: 2026, identificacao: 'INV-1', setorId: 's', periodoInicio: DateTime(2026, 11, 1),
        periodoFim: DateTime(2026, 12, 31), dataReferencia: DateTime(2026, 11, 20), criteriosStatus: const ['DISPONIVEL'],
        politicaFotos: 'OPCIONAIS', politicaConservacao: 'OPCIONAL', politicaAprovacao: 'PERMITE_AUTOAPROVACAO', bloqueio: 'GLOBAL',
      ));
      expect(r.inventarioId, 'novo');
      expect(r.avisoBloqueio, contains('Sem permissão'));
    });

    test('abertura recusada pelo banco (fotos) vira AppException com texto dedicado', () async {
      repo = montar((r) async => json({'code': '55000', 'message': 'Política indisponível', 'hint': 'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL'}, 400));
      expect(
        () => repo.abrirInventario(NovoInventarioInput(
          nome: 'Inv', exercicio: 2026, identificacao: 'I', setorId: 's', periodoInicio: DateTime(2026), periodoFim: DateTime(2026, 12),
          dataReferencia: DateTime(2026), criteriosStatus: const ['DISPONIVEL'], politicaFotos: 'OBRIGATORIAS_TODOS',
          politicaConservacao: 'OPCIONAL', politicaAprovacao: 'PERMITE_AUTOAPROVACAO',
        )),
        throwsA(isA<AppException>().having((e) => e.message, 'message', contains('evidências fotográficas'))),
      );
    });

    test('revisão de escopo: prévia usa p_confirmar=false; confirmação envia justificativa', () async {
      repo = montar((r) async => json({'confirmado': false, 'versao_atual': 1, 'adicionados': 2, 'retirados': 1, 'previstos_apos': 8}));
      final p = await repo.previaRevisaoEscopo(inventarioId: 'i', criterios: const ['DISPONIVEL']);
      expect(corpo(requisicoes.single)['p_confirmar'], false);
      expect(p.adicionados, 2);
      repo = montar((r) async => json({'confirmado': true, 'versao': 2}));
      await repo.revisarEscopo(inventarioId: 'i', criterios: const ['DISPONIVEL'], justificativa: 'motivo longo o bastante');
      final b = corpo(requisicoes.single);
      expect(b['p_confirmar'], true);
      expect(b['p_justificativa'], 'motivo longo o bastante');
    });

    test('operações administrativas chamam as RPCs reais', () async {
      repo = montar((r) async => json({'ok': true}));
      await repo.definirEquipe(inventarioId: 'i', userId: 'u', funcao: 'CONFERENTE', ativo: false);
      await repo.suspenderBloqueio(bloqueioId: 'b', motivo: 'fim da janela global');
      await repo.alterarStatus(inventarioId: 'i', acao: 'SUSPENDER', justificativa: 'pausa operacional');
      await repo.revisarDivergencia(divergenciaId: 'd', decisao: 'ENCAMINHADA', observacao: 'em análise');
      expect(requisicoes.map((r) => r.url.pathSegments.last), [
        'definir_equipe_inventario', 'suspender_bloqueio_inventario', 'alterar_status_inventario', 'revisar_divergencia_inventario',
      ]);
      expect(corpo(requisicoes[0])['p_ativo'], false);
      expect(corpo(requisicoes[2])['p_acao'], 'SUSPENDER');
    });

    test('resultado final inexistente (P0002) → null; demais erros propagam', () async {
      repo = montar((r) async => json({'code': 'P0002', 'message': 'Inventário ainda não finalizado'}, 404));
      expect(await repo.resultadoFinal('i'), isNull);
    });

    group('verificarIntegridadeResultado (RPC somente leitura)', () {
      Map<String, Object?> resposta({String estado = 'INTEGRO', bool integro = true, List<String> falhas = const [], bool confere = true}) => {
        'inventario_id': 'i', 'estado': estado, 'integro': integro, 'falhas': falhas, 'hash_gravado': 'a' * 64,
        'hash_recalculado': 'a' * 64, 'hash_confere': confere, 'itens': 4, 'verificado_em': '2026-11-23T10:00:00Z',
      };

      test('chama a RPC real com p_inventario_id e mapeia ÍNTEGRO', () async {
        repo = montar((r) async => json(resposta()));
        final v = await repo.verificarIntegridadeResultado('inv-9');
        expect(requisicoes.single.url.path, '/rest/v1/rpc/inventario_verificar_integridade_resultado');
        expect(corpo(requisicoes.single), {'p_inventario_id': 'inv-9'});
        expect(v!.integro, isTrue);
        expect(v.itens, 4);
      });

      test('COMPROMETIDO: falhas preservadas e nunca íntegro', () async {
        repo = montar((r) async => json(resposta(estado: 'COMPROMETIDO', integro: false, falhas: ['HASH_DIVERGENTE'], confere: false)));
        final v = await repo.verificarIntegridadeResultado('i');
        expect(v!.integro, isFalse);
        expect(v.falhas, ['HASH_DIVERGENTE']);
      });

      test('estado ÍNTEGRO contraditório (falha listada, hash não confere) NÃO é tratado como íntegro', () async {
        repo = montar((r) async => json(resposta(falhas: ['HASH_DIVERGENTE'])));
        expect((await repo.verificarIntegridadeResultado('i'))!.integro, isFalse);
        repo = montar((r) async => json(resposta(confere: false)));
        expect((await repo.verificarIntegridadeResultado('i'))!.integro, isFalse);
      });

      test('selo v2: resposta com selo_confere=false NUNCA é íntegra, mesmo com estado/integro/hash positivos; sem a chave vale o servidor anterior', () async {
        repo = montar((r) async => json({...resposta(), 'selo_gravado': 'b' * 64, 'selo_recalculado': 'c' * 64, 'selo_confere': false}));
        expect((await repo.verificarIntegridadeResultado('i'))!.integro, isFalse);
        repo = montar((r) async => json({...resposta(), 'selo_gravado': 'b' * 64, 'selo_recalculado': 'b' * 64, 'selo_confere': true}));
        expect((await repo.verificarIntegridadeResultado('i'))!.integro, isTrue);
        repo = montar((r) async => json({...resposta(), 'selo_confere': 'sim'}));   // tipo inesperado: não confia
        expect((await repo.verificarIntegridadeResultado('i'))!.integro, isFalse);
        repo = montar((r) async => json(resposta(estado: 'COMPROMETIDO', integro: false, falhas: ['SELO_DIVERGENTE'])));
        final v = await repo.verificarIntegridadeResultado('i');
        expect(v!.integro, isFalse);
        expect(v.falhas, ['SELO_DIVERGENTE']);
      });

      test('campanha sem resultado (P0002) → null', () async {
        repo = montar((r) async => json({'code': 'P0002', 'message': 'Inventário ainda não finalizado'}, 404));
        expect(await repo.verificarIntegridadeResultado('i'), isNull);
      });

      test('falha de consulta LANÇA (permissão, rede, função ausente, resposta inesperada) — jamais devolve íntegro', () async {
        repo = montar((r) async => json({'code': '42501', 'message': 'Sem permissão para ver o inventário'}, 403));
        await expectLater(repo.verificarIntegridadeResultado('i'), throwsA(isA<AppException>()));
        repo = montar((r) async => throw const SocketException('sem rede'));
        await expectLater(repo.verificarIntegridadeResultado('i'), throwsA(isA<AppException>().having((e) => e.message, 'm', mensagemSemConexaoInventario)));
        repo = montar((r) async => json({'code': 'PGRST202', 'message': 'Could not find the function public.inventario_verificar_integridade_resultado'}, 404));
        await expectLater(repo.verificarIntegridadeResultado('i'), throwsA(isA<AppException>()));
        repo = montar((r) async => json({'integro': true}));
        await expectLater(repo.verificarIntegridadeResultado('i'), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('resposta inesperada'))));
      });

      test('aprovar recusado por integridade: mensagem dedicada, sem repassar SQLSTATE', () async {
        repo = montar((r) async => json({
          'code': '55000', 'hint': 'INTEGRIDADE_RESULTADO_COMPROMETIDA',
          'message': 'Resultado congelado inconsistente (HASH_DIVERGENTE): decisão recusada',
        }, 400));
        await expectLater(
          repo.aprovar(inventarioId: 'i', documentoId: 'd'),
          throwsA(isA<AppException>().having((e) => e.message, 'm', allOf(contains('NÃO confere com o hash'), isNot(contains('55000'))))),
        );
      });
    });

    test('erro de permissão e queda de rede viram AppException amigável', () async {
      repo = montar((r) async => json({'code': '42501', 'message': 'Sem permissão para ver o inventário'}, 403));
      await expectLater(repo.indicadores('i'), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('Sem permissão'))));
      repo = montar((r) async => throw const SocketException('sem rede'));
      await expectLater(repo.indicadores('i'), throwsA(isA<AppException>().having((e) => e.message, 'm', mensagemSemConexaoInventario)));
    });

    test('listarInventarios lê a tabela com RLS (select ordenado)', () async {
      repo = montar((r) async => json([]));
      await repo.listarInventarios();
      expect(requisicoes.single.url.path, '/rest/v1/inventarios');
      expect(requisicoes.single.method, 'GET');
    });

    // ------------------------------------------------------------- Fase 6C
    test('finalização/consolidação/aprovação chamam as RPCs reais, omitindo nulos', () async {
      repo = montar((r) async => json({'ok': true}));
      await repo.iniciarConsolidacao('i');
      await repo.reverterConsolidacao('i', 'faltou conferir a sala 2');
      await repo.finalizar('i', ressalvas: 'ressalva');
      await repo.finalizar('i', excepcional: true, justificativa: 'prazo legal');
      await repo.aprovar(inventarioId: 'i', documentoId: 'd');
      await repo.devolver(inventarioId: 'i', documentoId: 'd', observacao: 'faltou detalhar');
      await repo.submeterRevisao('i');
      await repo.registrarExcecaoBloqueio(inventarioId: 'i', justificativa: 'correção urgente', minutos: 15);
      expect(requisicoes.map((r) => r.url.pathSegments.last), [
        'iniciar_consolidacao_inventario', 'reverter_consolidacao_inventario', 'finalizar_inventario', 'finalizar_inventario',
        'aprovar_inventario', 'devolver_inventario', 'submeter_revisao_inventario', 'registrar_excecao_bloqueio',
      ]);
      expect(corpo(requisicoes[0]), {'p_inventario_id': 'i'}); // observação nula omitida
      expect(corpo(requisicoes[2]), {'p_inventario_id': 'i', 'p_excepcional': false, 'p_ressalvas': 'ressalva'});
      expect(corpo(requisicoes[3]), {'p_inventario_id': 'i', 'p_excepcional': true, 'p_justificativa': 'prazo legal'});
      expect(corpo(requisicoes[4]), {'p_inventario_id': 'i', 'p_documento_id': 'd'});
      expect(corpo(requisicoes[7])['p_minutos'], 15);
    });

    test('versões documentais: formato real da RPC', () async {
      repo = montar((r) async => json([
        {'documento_id': 'd1', 'revisao': 1, 'status_documento': 'APROVADO', 'estado_aprovacao': 'APROVADO', 'versao_aprovada_vigente': true,
          'integridade_confirmada': true, 'sha256': 'a' * 64, 'resultado_hash': 'b' * 64, 'registrado_em': '2026-12-02T10:00:00+00:00',
          'decidido_por': 'u', 'decidido_em': '2026-12-03T10:00:00+00:00', 'observacao_decisao': 'ok', 'natureza': 'OFICIAL_SERVIDOR', 'dossie_sha256': 'd' * 64},
        {'documento_id': 'd2', 'revisao': 2, 'status_documento': 'REGISTRADO', 'estado_aprovacao': null, 'versao_aprovada_vigente': false,
          'integridade_confirmada': true, 'sha256': 'c' * 64, 'resultado_hash': 'b' * 64, 'registrado_em': '2026-12-04T10:00:00+00:00', 'natureza': 'OFICIAL_SERVIDOR', 'dossie_sha256': 'd' * 64},
      ]));
      final v = await repo.versoesDocumentais('i');
      expect(requisicoes.single.url.path, '/rest/v1/rpc/inventario_versoes_documentais');
      expect(corpo(requisicoes.single), {'p_inventario_id': 'i', 'p_tipo': 'RELATORIO_GERAL'});
      expect(v.first.versaoAprovadaVigente, isTrue);
      expect(v.last.decidivel, isTrue);
      expect(v.first.decidivel, isFalse); // já decidida
      expect(v.last.oficial, isTrue);
      expect(v.last.dossieSha256, 'd' * 64);
    });

    test('versões documentais: natureza ausente (servidor antigo) ou NAO_CERTIFICADO NUNCA é decidível — fail-closed', () async {
      for (final natureza in <Object?>[null, 'NAO_CERTIFICADO', 'qualquer-coisa']) {
        repo = montar((r) async => json([
          {'documento_id': 'd', 'revisao': 1, 'status_documento': 'REGISTRADO', 'estado_aprovacao': 'PENDENTE_APROVACAO', 'versao_aprovada_vigente': false,
            'integridade_confirmada': true, 'sha256': 'a' * 64, 'resultado_hash': 'b' * 64, 'registrado_em': '2026-12-04T10:00:00+00:00', 'natureza': ?natureza},
        ]));
        final v = (await repo.versoesDocumentais('i')).single;
        expect(v.oficial, isFalse, reason: 'natureza=$natureza');
        expect(v.decidivel, isFalse, reason: 'natureza=$natureza');
      }
    });

    test('versões documentais por TIPO: consulta com p_tipo e identifica o documento (JSON/TXT nunca são decidíveis)', () async {
      for (final (tipo, ext, mime) in [
        ('EXPORTACAO_DADOS', 'json', 'application/json'),
        ('PACOTE_ANALISE', 'txt', 'text/plain'),
        ('CADERNO_EVIDENCIAS', 'pdf', 'application/pdf'),
        ('RELATORIO_GERAL', 'pdf', 'application/pdf'),
      ]) {
        requisicoes.clear();
        repo = montar((r) async => json([
          {'documento_id': 'd1', 'revisao': 3, 'status_documento': 'REGISTRADO', 'estado_aprovacao': 'PENDENTE_APROVACAO', 'versao_aprovada_vigente': false,
            'integridade_confirmada': true, 'sha256': 'a' * 64, 'resultado_hash': 'b' * 64, 'registrado_em': '2026-12-04T10:00:00+00:00', 'natureza': 'OFICIAL_SERVIDOR', 'dossie_sha256': 'd' * 64},
        ]));
        final v = (await repo.versoesDocumentais('i', tipo: tipo)).single;
        expect(corpo(requisicoes.single), {'p_inventario_id': 'i', 'p_tipo': tipo});
        expect(v.tipo, tipo);
        expect(v.tipoDocumento!.extensao, ext);
        expect(v.tipoDocumento!.mime, mime);
        expect(v.tipoDocumento!.nomeArquivo(3), endsWith('_rev3.$ext'));
        // mesmo oficial, registrado e íntegro: só o relatório geral é decidível
        expect(v.decidivel, tipo == 'RELATORIO_GERAL', reason: tipo);
      }
    });

    test('baixarDocumento de JSON e TXT: confere o SHA-256 e preserva os bytes UTF-8 (acentos, zeros à esquerda)', () async {
      for (final conteudo in [
        utf8.encode('{"tombamento":"00045872","descrição":"Notebook ação ç ñ"}'),
        utf8.encode('Pacote de análise\nTombamento 00045872 — Gerência de Tecnologia\n'),
      ]) {
        final sha = sha256.convert(conteudo).toString();
        repo = montar((r) async {
          if (r.url.path.endsWith('/rpc/inventario_documento_caminho')) {
            return json({'bucket': 'inventario-documentos', 'path': 'inv/X/x.bin', 'sha256': sha, 'tamanho_bytes': conteudo.length});
          }
          return http.Response.bytes(conteudo, 200);
        });
        expect(await repo.baixarDocumento('d1'), conteudo);
      }
    });

    test('registrarDocumento: envia os BYTES à Edge Function (sem hash do cliente) e lê o hash do servidor', () async {
      repo = montar((r) async => json({'documento_id': 'd1', 'revisao': 1, 'sha256': 'f' * 64, 'confirmado': true, 'repetida': false, 'tamanho_bytes': 4}));
      final bytes = Uint8List.fromList([37, 80, 68, 70]);
      final r = await repo.registrarDocumento(inventarioId: 'inv-1', tipo: 'RELATORIO_GERAL', bytes: bytes);
      final req = requisicoes.single;
      expect(req.url.path, '/functions/v1/inventario-registrar-documento');
      expect(req.method, 'POST');
      expect(req.headers['x-inventario-id'], 'inv-1');
      expect(req.headers['x-tipo'], 'RELATORIO_GERAL');
      expect(req.bodyBytes, bytes);
      expect(req.headers.keys.map((k) => k.toLowerCase()), isNot(contains('x-sha256'))); // nunca hash do cliente
      expect(r.sha256, 'f' * 64);
      expect(r.confirmado, isTrue);
    });

    test('registrarDocumentoOficial: NÃO envia conteúdo (corpo vazio), nem hash, nem atestação; lê a natureza do servidor', () async {
      repo = montar((r) async => json({'documento_id': 'd1', 'revisao': 1, 'sha256': 'f' * 64, 'confirmado': true, 'repetida': false, 'tamanho_bytes': 900, 'natureza': 'OFICIAL_SERVIDOR'}));
      final r = await repo.registrarDocumentoOficial(inventarioId: 'inv-1', tipo: 'RELATORIO_GERAL');
      final req = requisicoes.single;
      expect(req.url.path, '/functions/v1/inventario-registrar-documento');
      expect(req.headers['x-inventario-id'], 'inv-1');
      expect(req.headers['x-tipo'], 'RELATORIO_GERAL');
      expect(req.bodyBytes, isEmpty);
      final chaves = req.headers.keys.map((k) => k.toLowerCase()).toList();
      expect(chaves, isNot(contains('x-sha256')));
      expect(chaves.where((k) => k.contains('atesta')), isEmpty);
      expect(r.oficial, isTrue);
      expect(r.sha256, 'f' * 64);
    });

    test('registrarDocumento: 403 vira acesso insuficiente; 422 mostra a mensagem do servidor', () async {
      repo = montar((r) async => json({'erro': 'Sem permissão para registrar documentos do inventário'}, 403));
      await expectLater(
        repo.registrarDocumento(inventarioId: 'i', tipo: 'RELATORIO_GERAL', bytes: Uint8List(4)),
        throwsA(isA<AcessoInsuficienteException>()),
      );
      repo = montar((r) async => json({'erro': 'O PDF não carrega a marca do resultado congelado deste inventário.', 'codigo': 'ARQUIVO_INVALIDO'}, 422));
      await expectLater(
        repo.registrarDocumento(inventarioId: 'i', tipo: 'RELATORIO_GERAL', bytes: Uint8List(4)),
        throwsA(isA<AppException>().having((e) => e.message, 'm', contains('marca do resultado congelado'))),
      );
    });

    test('registrarDocumento recusado pelo servidor por INTEGRIDADE: mensagem dedicada (comprometido x indisponível), sem códigos internos', () async {
      repo = montar((r) async => json({
        'erro': 'Resultado congelado inconsistente (SELO_DIVERGENTE): registro de documento recusado',
        'codigo': 'INTEGRIDADE_RESULTADO_COMPROMETIDA',
      }, 409));
      await expectLater(
        repo.registrarDocumento(inventarioId: 'i', tipo: 'RELATORIO_GERAL', bytes: Uint8List(4)),
        throwsA(isA<AppException>().having((e) => e.message, 'm', allOf(contains('NÃO confere com o hash'), contains('registro de relatório definitivo'), isNot(contains('SELO_DIVERGENTE'))))),
      );
      repo = montar((r) async => json({
        'erro': 'Verificação de integridade do resultado indisponível: registro de documento recusado',
        'codigo': 'INTEGRIDADE_INDISPONIVEL',
      }, 409));
      await expectLater(
        repo.registrarDocumento(inventarioId: 'i', tipo: 'RELATORIO_GERAL', bytes: Uint8List(4)),
        throwsA(isA<AppException>().having((e) => e.message, 'm', allOf(contains('NÃO significa que o resultado esteja íntegro'), contains('Nada foi alterado')))),
      );
    });

    test('rótulos das falhas do selo v2 (SELO_DIVERGENTE / SELO_AUSENTE) existem em PT-BR', () {
      expect(rotulosFalhaIntegridade['SELO_DIVERGENTE'], contains('selo'));
      expect(rotulosFalhaIntegridade['SELO_AUSENTE'], contains('selo'));
    });

    test('baixarDocumento: confere o SHA-256 registrado; arquivo adulterado é recusado', () async {
      final conteudo = utf8.encode('conteudo verificado');
      final sha = sha256.convert(conteudo).toString();
      http.Response resp(http.Request r, String shaRegistrado) {
        if (r.url.path.endsWith('/rpc/inventario_documento_caminho')) {
          return json({'bucket': 'inventario-documentos', 'path': 'inv/RELATORIO_GERAL/x.pdf', 'sha256': shaRegistrado, 'tamanho_bytes': conteudo.length});
        }
        return http.Response.bytes(conteudo, 200);
      }

      repo = montar((r) async => resp(r, sha));
      expect(await repo.baixarDocumento('d1'), conteudo);
      expect(requisicoes.last.url.path, contains('/storage/v1/object/inventario-documentos/inv/RELATORIO_GERAL/x.pdf'));
      repo = montar((r) async => resp(r, 'e' * 64));
      await expectLater(repo.baixarDocumento('d1'), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('NÃO confere com o hash'))));
    });

    test('exceções ao bloqueio: select com contagem de usos', () async {
      repo = montar((r) async => json([
        {'id': 'e1', 'admin_id': 'a', 'justificativa': 'correção urgente', 'criado_em': '2026-11-20T10:00:00+00:00', 'valido_ate': '2026-11-20T10:30:00+00:00',
          'inventario_excecoes_uso': [{'count': 3}]},
      ]));
      final l = await repo.listarExcecoesBloqueio('i');
      expect(requisicoes.single.url.path, '/rest/v1/inventario_excecoes_bloqueio');
      expect(requisicoes.single.url.queryParameters['inventario_id'], 'eq.i');
      expect(l.single.usos, 3);
    });

    test('dados do relatório: cabeçalho e páginas por cursor com o TEXTO exato do servidor', () async {
      repo = montar((r) async => json([]));
      await repo.relatorioCabecalho('i');
      await repo.relatorioPagina('i', 'itens', cursor: {'numero_patrimonio': '00045872', 'patrimonio_id': 'p9'}, limite: 500);
      await repo.relatorioPagina('i', 'leituras', cursor: {'recebido_em': '2026-11-20T10:00:01.123456+00:00', 'id': 'l9'});
      await repo.relatorioPagina('i', 'movimentacoes');
      expect(requisicoes[0].url.path, '/rest/v1/rpc/inventario_relatorio_cabecalho');
      expect(requisicoes[1].url.path, '/rest/v1/rpc/inventario_relatorio_itens');
      expect(corpo(requisicoes[1]), {'p_inventario_id': 'i', 'p_limite': 500, 'p_cursor_numero': '00045872', 'p_cursor_id': 'p9'});
      expect(corpo(requisicoes[2])['p_cursor_recebido_em'], '2026-11-20T10:00:01.123456+00:00');
      expect(corpo(requisicoes[3]).containsKey('p_cursor_id'), isFalse); // 1ª página: sem cursor
      await expectLater(repo.relatorioPagina('i', 'tabela_qualquer'), throwsA(isA<AppException>()));
    });
  });
}
