import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_cifra.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';

import 'conferencia_store_test.dart' show sessaoDe, leituraDe;

/// Segurança do armazenamento local (Fase 6B.1). Cobre CIFRA em repouso,
/// recuperação e isolamento com a implementação REAL do diário e do AES-GCM.
/// NÃO cobre o armazenamento seguro de um aparelho real (Keystore/Windows):
/// isso exige teste em dispositivo.
void main() {
  late Directory raiz;
  late ProvedorChaveMemoria chaves;
  setUp(() {
    raiz = Directory.systemTemp.createTempSync('invtec_seg_');
    chaves = ProvedorChaveMemoria();
  });
  tearDown(() {
    if (raiz.existsSync()) raiz.deleteSync(recursive: true);
  });

  ConferenciaStoreArquivo store(String user, {ProvedorChaveLocal? chave, Directory? dir}) =>
      ConferenciaStoreArquivo(raiz: dir ?? raiz, userId: user, chave: chave ?? chaves);

  List<File> arquivos(String user, [String ext = '.jsonl']) => Directory(
    '${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}$user',
  ).listSync().whereType<File>().where((f) => f.path.endsWith(ext)).toList();

  String tudo(String user) => Directory('${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}$user')
      .listSync()
      .whereType<File>()
      .map((f) => String.fromCharCodes(f.readAsBytesSync()))
      .join('\n');

  test('em repouso NADA fica legível: tombamento, observação e equipamento não aparecem nos arquivos', () async {
    final st = store('user-a');
    await st.salvarSessao(sessaoDe('s1'));
    await st.salvarLeitura(leituraDe('l1', 's1', tomb: '00045872').copyWith(observacao: 'caixa amassada no canto'));
    final bruto = tudo('user-a');
    expect(bruto, isNot(contains('00045872')));
    expect(bruto, isNot(contains('caixa amassada')));
    expect(bruto, isNot(contains('Inventário GETEC')));
    expect(bruto, isNot(contains('SALA 1')));
    expect(arquivos('user-a').single.readAsLinesSync().every((l) => l.startsWith('E1.')), isTrue);
    // e o dono ainda lê tudo
    final l = (await store('user-a').leituras('s1')).single;
    expect((l.tombamento, l.observacao), ('00045872', 'caixa amassada no canto'));
  });

  test('cifra: mesma linha cifrada duas vezes dá textos diferentes (nonce aleatório)', () async {
    final c = CifraDiario(await chaves.criar('u'));
    final a = await c.cifrar('x', 'ctx');
    final b = await c.cifrar('x', 'ctx');
    expect(a, isNot(b));
    expect(await c.decifrar(a, 'ctx'), 'x');
    await expectLater(c.decifrar(a, 'outro-contexto'), throwsA(anything)); // dado autenticado
  });

  test('sobrevive a reinício COM cifra e preserva a fila (zeros, alfanumérico, estados, tentativas)', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1', tomb: '00045872', estado: EstadoLeitura.aguardandoEnvio, tent: 2));
    await a.salvarLeitura(leituraDe('l2', 's1', tomb: 'AB-12x'));
    final b = store('user-a'); // novo processo, mesma chave
    final ls = await b.leituras('s1');
    expect(ls.map((x) => x.tombamento), ['00045872', 'AB-12x']);
    expect(ls.first.tentativas, 2);
  });

  test('MIGRAÇÃO: diário antigo em texto puro é lido e reescrito cifrado, sem perder leituras', () async {
    final legado = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a'); // sem chave = formato da 6B
    await legado.salvarSessao(sessaoDe('s1'));
    await legado.salvarLeitura(leituraDe('l1', 's1', tomb: '00045872'));
    await legado.salvarLeitura(leituraDe('l2', 's1', tomb: 'T2', estado: EstadoLeitura.confirmada));
    expect(tudo('user-a'), contains('00045872')); // antes: legível

    final novo = store('user-a');
    final ls = await novo.leituras('s1'); // dispara a migração
    expect(ls.map((x) => x.tombamento), ['00045872', 'T2']);
    expect(novo.registrosEmQuarentena, 0);
    final bruto = tudo('user-a');
    expect(bruto, isNot(contains('00045872')));
    expect(arquivos('user-a').single.readAsLinesSync().every((l) => l.startsWith('E1.')), isTrue);
    expect(arquivos('user-a', '.tmp'), isEmpty); // sem resíduo em texto puro
    expect((await store('user-a').leituras('s1')).length, 2); // e continua legível depois
  });

  test('chave ausente com dados cifrados: erro explícito, NENHUM arquivo alterado, nenhuma chave nova gerada', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1'));
    final antes = arquivos('user-a').single.readAsBytesSync();

    final semChave = ProvedorChaveMemoria(); // "armazenamento seguro foi limpo"
    final b = store('user-a', chave: semChave);
    await expectLater(b.leituras('s1'), throwsA(isA<ChaveLocalIndisponivelException>()));
    await expectLater(b.salvarLeitura(leituraDe('l9', 's1')), throwsA(isA<ChaveLocalIndisponivelException>()));
    expect(semChave.chaves, isEmpty); // não criou chave nova por cima
    expect(arquivos('user-a').single.readAsBytesSync(), antes); // intacto
    // recuperando a chave original, tudo volta
    expect((await store('user-a').leituras('s1')).length, 1);
  });

  test('chave ERRADA (nenhuma linha autentica): erro, arquivo intacto — não trata como corrupção', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1'));
    final antes = arquivos('user-a').single.readAsBytesSync();
    final outra = ProvedorChaveMemoria()..chaves['user-a'] = List<int>.filled(32, 7);
    await expectLater(store('user-a', chave: outra).leituras('s1'), throwsA(isA<ChaveLocalIndisponivelException>()));
    expect(arquivos('user-a').single.readAsBytesSync(), antes);
    expect(arquivos('user-a', '.quarentena'), isEmpty);
  });

  test('linha ADULTERADA: vai para a quarentena cifrada (não é apagada em silêncio), o resto continua', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1', tomb: 'T1'));
    await a.salvarLeitura(leituraDe('l2', 's1', tomb: 'T2'));
    final f = arquivos('user-a').single;
    final linhas = f.readAsLinesSync();
    final adulterada = '${linhas[2].substring(0, linhas[2].length - 6)}AAAAAA'; // corrompe a tag
    f.writeAsStringSync('${[linhas[0], linhas[1], adulterada].join(r'\n')}\n'.replaceAll(r'\n', '\n'));

    final b = store('user-a');
    final ls = await b.leituras('s1');
    expect(ls.map((x) => x.tombamento), ['T1']); // a íntegra permanece
    expect(b.registrosEmQuarentena, 1); // visível para a UI avisar
    final q = arquivos('user-a', '.quarentena').single.readAsLinesSync();
    expect(q.single.startsWith('E1.'), isTrue); // quarentena também cifrada
    // diário reescrito limpo: o próximo append não é colado numa linha quebrada
    await b.salvarLeitura(leituraDe('l3', 's1', tomb: 'T3'));
    expect((await store('user-a').leituras('s1')).map((x) => x.tombamento), ['T1', 'T3']);
  });

  test('cauda truncada (queda no meio do append) COM cifra: isolada, resto preservado', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1', tomb: 'T1'));
    arquivos('user-a').single.writeAsStringSync('E1.AAAAAAAAAAAA', mode: FileMode.append); // sem newline
    final b = store('user-a');
    expect((await b.leituras('s1')).map((x) => x.tombamento), ['T1']);
    expect(b.registrosEmQuarentena, 1);
  });

  test('ISOLAMENTO: arquivo copiado para outro usuário não é aceito; pastas separadas; chaves distintas', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1', tomb: 'SEGREDO-A'));
    final pastaB = Directory('${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}user-b')..createSync(recursive: true);
    arquivos('user-a').single.copySync('${pastaB.path}${Platform.pathSeparator}s1.jsonl');

    final b = store('user-b');
    await expectLater(b.leituras('s1'), throwsA(isA<ChaveLocalIndisponivelException>())); // não autentica
    expect(chaves.chaves['user-a'], isNot(chaves.chaves['user-b']));
    await expectLater(store('user-b').sessoes(), throwsA(isA<ChaveLocalIndisponivelException>())); // nunca expõe conteúdo de A
  });

  test('índice de pendências por usuário só tem CONTAGENS (sem tombamento) e dispensa chaves', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    await a.salvarLeitura(leituraDe('l1', 's1', tomb: 'SEGREDO-X'));
    await a.salvarLeitura(leituraDe('l2', 's1', tomb: 'T2', estado: EstadoLeitura.confirmada));
    final idx = File('${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}user-a${Platform.pathSeparator}indice.json').readAsStringSync();
    expect(idx, isNot(contains('SEGREDO-X')));
    expect(jsonDecode(idx), {'s1': 1});
    expect(await ConferenciaStoreArquivo.pendenciasPorUsuario(raiz), {'user-a': 1});
  });

  test('provedor de chave seguro: cria 32 bytes, relê a mesma chave, isola por usuário (storage simulado)', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final p = ProvedorChaveSecureStorage();
    expect(await p.obter('user-a'), isNull);
    final k = await p.criar('user-a');
    expect(k.length, 32);
    expect(await p.obter('user-a'), k);
    expect(await p.obter('user-b'), isNull);
    // chave de 256 bits aleatória
    expect((await p.criar('user-c')), isNot(k));
  });

  test('2000 leituras cifradas: gravar e recarregar em tempo razoável, sem perda', () async {
    final a = store('user-a');
    await a.salvarSessao(sessaoDe('s1'));
    final sw = Stopwatch()..start();
    for (var i = 0; i < 2000; i++) {
      await a.salvarLeitura(leituraDe('l$i', 's1', tomb: '0000$i'));
    }
    final novo = store('user-a');
    final ls = await novo.leituras('s1');
    expect(ls.length, 2000);
    expect(sw.elapsed, lessThan(const Duration(seconds: 180)));
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('guarda estática: o módulo de inventário não escreve dados em logs (print/debugPrint/log)', () {
    final proibidos = RegExp(r'\b(print|debugPrint|log)\(');
    final ofensas = <String>[];
    for (final f in Directory('lib/features/inventario').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final linhas = f.readAsLinesSync();
      for (var i = 0; i < linhas.length; i++) {
        if (proibidos.hasMatch(linhas[i]) && !linhas[i].trimLeft().startsWith('//')) ofensas.add('${f.path}:${i + 1}');
      }
    }
    expect(ofensas, isEmpty);
  });
}
