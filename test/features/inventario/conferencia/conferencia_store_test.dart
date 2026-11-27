import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';

SessaoLocal sessaoDe(String id, {String user = 'user-a', String inv = 'inv-1'}) => SessaoLocal(
  id: id, inventarioId: inv, inventarioNome: 'Inventário GETEC', userId: user, setorObservadoId: 'setor-1',
  localizacaoId: 'loc-1', localizacaoNome: 'SALA 1', modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'RESERVADO',
  iniciadaEm: DateTime.utc(2026, 11, 20, 9), estado: EstadoSessaoLocal.ativa,
  politicaConservacao: 'OPCIONAL', politicaFotos: 'OPCIONAIS', versaoEscopoConhecida: 1,
);

LeituraLocal leituraDe(String id, String sessao, {String tomb = '00045872', EstadoLeitura estado = EstadoLeitura.reservada, String user = 'user-a', int tent = 0}) => LeituraLocal(
  id: id, sessaoId: sessao, inventarioId: 'inv-1', userId: user, tombamento: tomb, metodo: 'MANUAL',
  lidoEm: DateTime.utc(2026, 11, 20, 10, 0, int.parse(id.replaceAll(RegExp(r'\D'), '').padLeft(1, '0')) % 59),
  estado: estado, tentativas: tent,
);

void main() {
  late Directory raiz;
  setUp(() => raiz = Directory.systemTemp.createTempSync('invtec_conf_'));
  tearDown(() {
    if (raiz.existsSync()) raiz.deleteSync(recursive: true);
  });

  test('sobrevive a "reiniciar o app": nova instância lê o que foi gravado', () async {
    final a = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1', tomb: '00045872'));
    await a.salvarLeitura(leituraDe('l2', 's1', tomb: 'AB-12x', estado: EstadoLeitura.aguardandoEnvio));

    final b = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a'); // processo "novo"
    final s = await b.sessao('s1');
    final l = await b.leituras('s1');
    expect(s!.localizacaoNome, 'SALA 1');
    expect(l.map((x) => x.tombamento), ['00045872', 'AB-12x']); // zeros e alfanumérico preservados
    expect(l.map((x) => x.estado), [EstadoLeitura.reservada, EstadoLeitura.aguardandoEnvio]);
  });

  test('upsert por id, remoção e ordem pela hora da leitura', () async {
    final st = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    await st.salvarSessao(sessaoDe('s1'));
    await st.salvarLeitura(leituraDe('l3', 's1', tomb: 'T3'));
    await st.salvarLeitura(leituraDe('l1', 's1', tomb: 'T1'));
    await st.salvarLeitura(leituraDe('l1', 's1', tomb: 'T1', estado: EstadoLeitura.confirmada)); // substitui
    await st.salvarLeitura(leituraDe('l2', 's1', tomb: 'T2'));
    await st.removerLeitura('s1', 'l2');
    final l = await ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a').leituras('s1');
    expect(l.map((x) => x.id), ['l1', 'l3']);
    expect(l.first.estado, EstadoLeitura.confirmada);
  });

  test('queda no meio da escrita: última linha truncada é ignorada, o resto permanece', () async {
    final st = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    await st.salvarSessao(sessaoDe('s1'));
    await st.salvarLeitura(leituraDe('l1', 's1'));
    await st.salvarLeitura(leituraDe('l2', 's1', tomb: 'T2'));
    final arq = File('${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}user-a${Platform.pathSeparator}s1.jsonl');
    arq.writeAsStringSync('{"op":"leitura","v":{"id":"l9","sessaoId":"s1","tombam', mode: FileMode.append); // truncada

    final novo = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    final l = await novo.leituras('s1');
    expect(l.map((x) => x.id), ['l1', 'l2']);
    expect(novo.linhasInvalidasIgnoradas, 1);
    // e continua gravando normalmente depois
    await novo.salvarLeitura(leituraDe('l4', 's1', tomb: 'T4'));
    expect((await ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a').leituras('s1')).length, 3);
  });

  test('compactação preserva o estado vivo (diário muito atualizado)', () async {
    final st = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    await st.salvarSessao(sessaoDe('s1'));
    await st.salvarLeitura(leituraDe('l1', 's1'));
    for (var i = 0; i < 260; i++) {
      await st.salvarLeitura(leituraDe('l1', 's1', tent: i));
    }
    final novo = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    final l = await novo.leituras('s1'); // dispara compactação
    expect(l.single.tentativas, 259);
    final linhas = File('${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}user-a${Platform.pathSeparator}s1.jsonl').readAsLinesSync();
    expect(linhas.length, lessThan(5));
    expect((await ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a').leituras('s1')).single.tentativas, 259);
  });

  test('isolamento por usuário: B não vê sessões de A; dados de A permanecem (troca de usuário)', () async {
    final a = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1'));
    await a.salvarLeitura(leituraDe('l2', 's1', tomb: 'T2', estado: EstadoLeitura.confirmada));

    final b = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-b');
    expect(await b.sessoes(), isEmpty);
    expect(await b.sessao('s1'), isNull);
    expect(await b.leituras('s1'), isEmpty);

    // A volta: tudo ainda está lá
    expect((await ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a').leituras('s1')).length, 2);
    // aviso para outro usuário: só pendentes contam
    final p = await ConferenciaStoreArquivo.pendenciasPorUsuario(raiz);
    expect(p, {'user-a': 1});
  });

  test('id de usuário/sessão malicioso não escapa da pasta do app', () async {
    final st = ConferenciaStoreArquivo(raiz: raiz, userId: '../../fora');
    await st.salvarSessao(sessaoDe('../x'));
    final tudo = raiz.listSync(recursive: true).whereType<File>().map((f) => f.path).toList();
    expect(tudo, isNotEmpty);
    expect(tudo.every((p) => p.startsWith(raiz.path)), isTrue);
  });

  test('JSON de ida e volta preserva todos os campos (tombamento, UUID, servidor, tentativas)', () {
    final l = LeituraLocal(
      id: '3f2b6f7e-0000-4000-8000-000000000001', sessaoId: 's', inventarioId: 'i', userId: 'u', tombamento: '000123A',
      metodo: 'CODIGO_BARRAS', lidoEm: DateTime.utc(2026, 11, 20, 10, 0, 0, 123, 456), versaoEscopo: 2, setorObservadoId: 'st',
      localizacaoObservadaId: 'lo', observacao: 'caixa amassada', estadoConservacao: 'RUIM', justificativaConservacao: null,
      estado: EstadoLeitura.confirmada, resultado: 'DIVERGENTE_LOCALIZACAO', aceite: 'CONTABILIZAVEL', patrimonioId: 'p',
      versaoDefasada: true, conflito: true, tentativas: 3, ultimoErro: null, enviadaEm: DateTime.utc(2026, 11, 20, 10, 5),
      infoNome: 'Notebook', infoGerencia: 'GETEC', infoLocalizacao: 'SALA 2',
    );
    final volta = LeituraLocal.fromJson(jsonDecode(jsonEncode(l.toJson())) as Map<String, dynamic>);
    expect(volta.toJson(), l.toJson());
    expect(volta.tombamento, '000123A');
    expect(volta.lidoEm, l.lidoEm);
  });

  test('regras de edição/remoção: só o que o servidor com certeza NÃO tem', () {
    expect(leituraDe('l1', 's').editavelOuRemovivel, isTrue); // reservada nunca tentada
    expect(leituraDe('l1', 's', estado: EstadoLeitura.aguardandoEnvio).editavelOuRemovivel, isTrue);
    expect(leituraDe('l1', 's', estado: EstadoLeitura.aguardandoEnvio, tent: 1).editavelOuRemovivel, isFalse); // pode ter chegado
    expect(leituraDe('l1', 's', estado: EstadoLeitura.requerAtencao, tent: 2).editavelOuRemovivel, isTrue); // rejeitada
    expect(leituraDe('l1', 's', estado: EstadoLeitura.confirmada).editavelOuRemovivel, isFalse);
    expect(leituraDe('l1', 's', estado: EstadoLeitura.enviando).editavelOuRemovivel, isFalse);
    expect(leituraDe('l1', 's', estado: EstadoLeitura.evidenciaPosterior).editavelOuRemovivel, isFalse);
  });

  test('contagens: só aceitas pelo servidor são "confirmadas"; divergência não soma de novo', () {
    final c = ContagemSessao.de([
      leituraDe('l1', 's', estado: EstadoLeitura.confirmada),
      leituraDe('l2', 's', estado: EstadoLeitura.confirmada).copyWith(resultado: 'DIVERGENTE_LOCALIZACAO'),
      leituraDe('l3', 's', estado: EstadoLeitura.duplicada),
      leituraDe('l4', 's'),
      leituraDe('l5', 's', estado: EstadoLeitura.aguardandoEnvio),
      leituraDe('l6', 's', estado: EstadoLeitura.enviando),
      leituraDe('l7', 's', estado: EstadoLeitura.requerAtencao),
      leituraDe('l8', 's', estado: EstadoLeitura.evidenciaPosterior),
      leituraDe('l9', 's', estado: EstadoLeitura.descartada),
    ]);
    expect(c.total, 8);
    expect(c.confirmadas, 3);
    expect(c.divergencias, 1);
    expect(c.reservadas, 1);
    expect(c.pendentesSincronizacao, 2);
    expect(c.requerAtencao, 1);
    expect(c.evidenciasPosteriores, 1);
    expect(c.soNoAparelho, 4);
  });
}
