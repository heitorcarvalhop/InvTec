import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_cifra.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_servico.dart';
import 'package:invtec/features/inventario/domain/conferencia_remoto.dart';

import '../fake_inventario_repository.dart';

class _Identidade implements ProcessadorImagem {
  const _Identidade();
  @override
  Future<ImagemProcessada> processar(Uint8List o) async => ImagemProcessada(bytes: o, mime: 'image/jpeg');
}

Uint8List _foto(int n, {int tamanho = 600}) => Uint8List.fromList([0xFF, 0xD8, 0xFF, ...List<int>.generate(tamanho, (i) => (i * 7 + n) % 256)]);

/// Fotografias (Fase 6C.1): captura, cifra em repouso, sincronização retomável,
/// integridade, políticas, isolamento e retenção. Cliente do servidor = FAKE;
/// o Supabase Storage REAL não foi exercitado.
void main() {
  late Directory raiz;
  late FakeInventarioRepository repo;
  late DateTime agora;
  late ProvedorChaveMemoria chaves;
  var seq = 0;

  setUp(() {
    raiz = Directory.systemTemp.createTempSync('invtec_ev_');
    repo = FakeInventarioRepository(campanhas: [campanhaExemplo()]);
    agora = DateTime.utc(2026, 11, 23, 10);
    chaves = ProvedorChaveMemoria();
    seq = 0;
  });
  tearDown(() {
    repo.dispose();
    if (raiz.existsSync()) raiz.deleteSync(recursive: true);
  });

  String id() => '00000000-0000-4000-8000-${(++seq).toString().padLeft(12, '0')}';

  ConferenciaStore store({String user = 'user-a', ProvedorChaveLocal? chave}) =>
      ConferenciaStoreArquivo(raiz: raiz, userId: user, chave: chave ?? chaves);

  ({ConferenciaServico conf, EvidenciaServico ev, ConferenciaStore st}) servicos({String user = 'user-a', ConferenciaStore? st, FakeInventarioRepository? r, ProcessadorImagem? proc}) {
    final s = st ?? store(user: user);
    final rr = r ?? repo;
    return (
      conf: ConferenciaServico(repositorio: rr, store: s, userId: user, agora: () => agora, novoId: id),
      ev: EvidenciaServico(repositorio: rr, store: s, userId: user, processador: proc ?? const _Identidade(), agora: () => agora, novoId: id),
      st: s,
    );
  }

  /// Sessão com uma leitura JÁ ACEITA pelo servidor.
  Future<(ConferenciaServico, EvidenciaServico, ConferenciaStore, SessaoLocal, LeituraLocal)> cenario({String user = 'user-a', bool confirmar = true, FakeInventarioRepository? r}) async {
    final x = servicos(user: user, r: r);
    final s = await x.conf.abrirSessao(inventario: campanhaExemplo(), modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'AUTOMATICO');
    await x.conf.registrarLeitura(sessaoId: s.id, tombamento: '00045872');
    if (confirmar) await x.conf.sincronizar(s.id);
    return (x.conf, x.ev, x.st, s, (await x.conf.leituras(s.id)).single);
  }

  group('Processamento da imagem (limites e formato)', () {
    test('imagem grande é reduzida (máx. 1600 px) e vira JPEG leve', () async {
      final grande = img.Image(width: 3200, height: 2400);
      img.fill(grande, color: img.ColorRgb8(200, 30, 30));
      final png = Uint8List.fromList(img.encodePng(grande));
      final r = await const ProcessadorImagemReal().processar(png);
      final dec = img.decodeImage(r.bytes)!;
      expect(r.mime, 'image/jpeg');
      expect(dec.width, 1600);
      expect(dec.height, 1200);
      expect(r.bytes.length, lessThan(maxBytesEvidencia));
    });

    test('formato é validado pelos BYTES (extensão não engana); arquivo corrompido é recusado', () async {
      await expectLater(const ProcessadorImagemReal().processar(Uint8List.fromList('não sou imagem'.codeUnits)), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('Formato'))));
      final quebrado = Uint8List.fromList([0xFF, 0xD8, 0xFF, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]);
      await expectLater(const ProcessadorImagemReal().processar(quebrado), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('corrompido'))));
    });

    test('original acima do limite é recusado antes de decodificar', () async {
      await expectLater(const ProcessadorImagemReal(maxOriginalBytes: 10).processar(_foto(1)), throwsA(isA<AppException>()));
    });
  });

  group('Armazenamento cifrado das fotos', () {
    test('em repouso o arquivo NÃO contém a imagem; o dono relê idêntica após reinício; hash e tamanho conferem', () async {
      final (_, ev, st, s, l) = await cenario();
      final original = _foto(1, tamanho: 4000);
      final e = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: original);
      expect(e.sha256, crypto.sha256.convert(original).toString());
      expect(e.tamanhoBytes, original.length);
      final arquivos = raiz.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.enc')).toList();
      expect(arquivos.length, 1);
      final bruto = arquivos.single.readAsBytesSync();
      expect(bruto.length, greaterThan(original.length)); // nonce + tag
      expect(String.fromCharCodes(bruto), isNot(contains(String.fromCharCodes(original.sublist(0, 200)))));
      // "reinicia": novo store com a mesma chave
      final depois = store();
      final ev2 = (await depois.evidencias(s.id)).single;
      expect(await depois.lerBytesEvidencia(ev2), original);
      expect(ev2.estado, EstadoEvidencia.pendente);
      expect(st, isNotNull);
    });

    test('arquivo isolado por usuário: B não lê a foto de A (contexto autenticado)', () async {
      final (_, ev, _, s, l) = await cenario();
      final e = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'DANO', original: _foto(2));
      final enc = raiz.listSync(recursive: true).whereType<File>().firstWhere((f) => f.path.endsWith('.enc'));
      final outroDir = Directory('${raiz.path}${Platform.pathSeparator}inventario_conferencia${Platform.pathSeparator}user-b${Platform.pathSeparator}evidencias')..createSync(recursive: true);
      enc.copySync('${outroDir.path}${Platform.pathSeparator}${e.id}.enc');
      final b = store(user: 'user-b');
      await expectLater(b.lerBytesEvidencia(e), throwsA(anything)); // chave diferente + contexto diferente
      expect(await b.evidencias(s.id), isEmpty);
    });

    test('limite de 5 fotos por leitura, tipo inválido e leitura descartada são recusados', () async {
      final (conf, ev, _, s, l) = await cenario();
      for (var i = 0; i < 5; i++) {
        await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'EQUIPAMENTO', original: _foto(i));
      }
      await expectLater(ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'EQUIPAMENTO', original: _foto(9)), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('Limite de 5'))));
      await expectLater(ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'SELFIE', original: _foto(1)), throwsA(isA<AppException>()));
      final outra = await conf.registrarLeitura(sessaoId: s.id, tombamento: 'T9');
      await conf.descartarPendentes(s.id);
      await expectLater(ev.adicionar(sessaoId: s.id, leituraId: outra.id, tipo: 'ETIQUETA', original: _foto(1)), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('descartada'))));
    });

    test('usuário trocado: não adiciona nem sincroniza fotos da sessão de outro', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      final b = servicos(user: 'user-b');
      await expectLater(b.ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1)), throwsA(isA<AppException>()));
      await expectLater(b.ev.sincronizar(s.id), throwsA(isA<AppException>()));
      expect((await store().evidencias(s.id)).length, 1); // nada se perdeu
    });
  });

  group('Sincronização retomável e idempotente', () {
    test('só envia foto de leitura JÁ aceita pelo servidor', () async {
      final (_, ev, _, s, l) = await cenario(confirmar: false);
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      final r = await ev.sincronizar(s.id, forcar: true);
      expect(r.confirmadas, 0);
      expect(repo.uploads, isEmpty);
      expect((await ev.evidencias(s.id)).single.estado, EstadoEvidencia.pendente);
    });

    test('caminho determinístico, upload + registro; estado confirmada; bytes locais preservados por ora', () async {
      final (_, ev, _, s, l) = await cenario();
      final e = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      final r = await ev.sincronizar(s.id);
      expect(r.confirmadas, 1);
      expect(repo.uploads.single, '${s.inventarioId}/${l.id}/${e.id}.jpg');
      final c = (await ev.evidencias(s.id)).single;
      expect((c.estado, c.bytesRetidos), (EstadoEvidencia.confirmada, true));
      expect(repo.registradas.keys, [e.id]);
    });

    test('queda de rede no UPLOAD: fica pendente com backoff; retomada envia sem duplicar', () async {
      final (_, ev, _, s, l) = await cenario();
      final e = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      repo.erroUpload = const SemConexaoException('sem rede');
      final r1 = await ev.sincronizar(s.id);
      expect(r1.falhaRede, isTrue);
      var x = (await ev.evidencias(s.id)).single;
      expect((x.estado, x.tentativas), (EstadoEvidencia.pendente, 1));
      expect(x.proximaTentativaEm!.isAfter(agora), isTrue);
      repo.erroUpload = null;
      expect((await ev.sincronizar(s.id)).confirmadas, 0); // antes do backoff
      agora = agora.add(const Duration(minutes: 1));
      expect((await ev.sincronizar(s.id)).confirmadas, 1);
      x = (await ev.evidencias(s.id)).single;
      expect((x.id, x.estado), (e.id, EstadoEvidencia.confirmada));
      expect(repo.registradas.length, 1);
    });

    test('UPLOAD INCOMPLETO identificado: arquivo subiu mas o registro falhou → "arquivoEnviado"; retomada NÃO reenvia o arquivo', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      repo.erroRegistroEvidencia = const SemConexaoException('cai a rede entre o upload e o registro');
      await ev.sincronizar(s.id);
      var x = (await ev.evidencias(s.id)).single;
      expect(x.estado, EstadoEvidencia.arquivoEnviado);
      expect(repo.uploads.length, 1);
      repo.erroRegistroEvidencia = null;
      agora = agora.add(const Duration(minutes: 5));
      await ev.sincronizar(s.id);
      x = (await ev.evidencias(s.id)).single;
      expect(x.estado, EstadoEvidencia.confirmada);
      expect(repo.uploads.length, 1); // não subiu de novo
    });

    test('resposta do upload perdida (arquivo já no Storage): reenvio é idempotente', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      repo.perderRespostaUpload = true;
      await ev.sincronizar(s.id);
      agora = agora.add(const Duration(minutes: 5));
      final r = await ev.sincronizar(s.id);
      expect(r.confirmadas, 1);
      expect(repo.storage.length, 1);
      expect(repo.registradas.length, 1);
    });

    test('reinício com "enviando": volta a pendente e conclui com o MESMO UUID', () async {
      final (_, ev, st, s, l) = await cenario();
      final e = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      await st.salvarEvidencia(e.copyWith(estado: EstadoEvidencia.enviando, tentativas: 1)); // app caiu no meio
      final depois = servicos();
      expect(await depois.ev.recuperar(), 1);
      expect((await depois.ev.evidencias(s.id)).single.estado, EstadoEvidencia.pendente);
      await depois.ev.sincronizar(s.id, forcar: true);
      expect(repo.registradas.keys.single, e.id);
    });

    test('registro duplicado (mesmo id) volta "repetida" e não vira segunda evidência', () async {
      final (_, ev, _, s, l) = await cenario();
      final e = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      await ev.sincronizar(s.id);
      final r2 = await repo.registrarEvidencia(id: e.id, leituraId: l.id, tipo: 'ETIQUETA', mime: 'image/jpeg', tamanhoBytes: e.tamanhoBytes, sha256: e.sha256);
      expect(r2.repetida, isTrue);
      expect(repo.registradas.length, 1);
    });

    test('integridade: arquivo local adulterado NÃO é enviado nem apagado; fica "requer atenção"', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      final enc = raiz.listSync(recursive: true).whereType<File>().firstWhere((f) => f.path.endsWith('.enc'));
      final b = enc.readAsBytesSync();
      b[b.length ~/ 2] ^= 0xFF;
      enc.writeAsBytesSync(b);
      final depois = servicos();
      final r = await depois.ev.sincronizar(s.id);
      expect(r.requerAtencao, 1);
      expect(repo.uploads, isEmpty);
      final x = (await depois.ev.evidencias(s.id)).single;
      expect(x.estado, EstadoEvidencia.requerAtencao);
      expect(x.ultimoErro, contains('ilegível ou alterado'));
      expect(enc.existsSync(), isTrue); // NUNCA apagada em silêncio
    });

    test('chave local perdida: fotos permanecem intactas e pendentes; nada é enviado', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      final semChave = servicos(st: store(chave: ProvedorChaveMemoria()));
      await expectLater(semChave.ev.sincronizar(s.id), throwsA(anything)); // chave ausente com dados cifrados
      expect(repo.uploads, isEmpty);
      expect(raiz.listSync(recursive: true).whereType<File>().any((f) => f.path.endsWith('.enc')), isTrue);
    });

    test('campanha suspensa: foto adiada, tentativa devolvida e dados mantidos', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      repo.erroRegistroEvidencia = const InventarioSuspensoException('suspenso');
      final r = await ev.sincronizar(s.id);
      expect(r.campanhaSuspensa, isTrue);
      final x = (await ev.evidencias(s.id)).single;
      expect(x.estado, EstadoEvidencia.arquivoEnviado); // o arquivo já subiu
      expect(x.tentativas, 0);
    });

    test('sem autorização do Storage/RPC: não confirma e informa; recusa do servidor vira "requer atenção" sem apagar', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      repo.erroUpload = const AcessoInsuficienteException('Sem autorização para enviar esta foto.');
      final r = await ev.sincronizar(s.id);
      expect(r.semPermissao, isTrue);
      expect((await ev.evidencias(s.id)).single.estado, EstadoEvidencia.pendente);
      repo.erroUpload = null;
      repo.erroRegistroEvidencia = const AppException('Leitura anulada: não recebe novas evidências');
      agora = agora.add(const Duration(hours: 1));
      await ev.sincronizar(s.id, forcar: true);
      final x = (await ev.evidencias(s.id)).single;
      expect(x.estado, EstadoEvidencia.requerAtencao);
      expect(x.ultimoErro, contains('anulada'));
    });

    test('duas sincronizações simultâneas: a segunda não duplica', () async {
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      final a = ev.sincronizar(s.id);
      final b = await ev.sincronizar(s.id);
      expect(b.jaEmAndamento, isTrue);
      await a;
      expect(repo.uploads.length, 1);
    });

    test('evidência de campanha já encerrada é aceita como POSTERIOR (não conta)', () async {
      repo.statusInventario = 'FINALIZADO';
      final (_, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      await ev.sincronizar(s.id);
      expect((await ev.evidencias(s.id)).single.posterior, isTrue);
    });
  });

  group('Remoção, retenção e limpeza segura', () {
    test('foto nunca enviada pode ser removida; foto já tentada ou enviada, não', () async {
      final (_, ev, _, s, l) = await cenario();
      final a = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      final b = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'DANO', original: _foto(2));
      await ev.remover(s.id, a.id);
      repo.erroUpload = const SemConexaoException('x');
      await ev.sincronizar(s.id); // b é tentada
      await expectLater(ev.remover(s.id, b.id), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('não pode ser removida'))));
      expect((await ev.evidencias(s.id)).map((e) => e.id), [b.id]);
      expect(raiz.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.enc')).length, 1); // o arquivo da removida sumiu
    });

    test('limpeza: só depois de confirmada + retenção + sessão encerrada e sem pendências; metadado permanece', () async {
      final (conf, ev, _, s, l) = await cenario();
      final e = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      await ev.sincronizar(s.id);
      expect(await ev.limparConfirmadas(s.id), 0); // sessão ainda ativa
      await conf.encerrarSessao(s.id);
      expect(await ev.limparConfirmadas(s.id), 0); // dentro do prazo de retenção
      agora = agora.add(const Duration(days: 8));
      expect(await ev.limparConfirmadas(s.id), 1);
      final x = (await ev.evidencias(s.id)).single;
      expect((x.id, x.estado, x.bytesRetidos), (e.id, EstadoEvidencia.confirmada, false));
      expect(raiz.listSync(recursive: true).whereType<File>().any((f) => f.path.endsWith('.enc')), isFalse);
    });

    test('limpeza NÃO ocorre com foto ou leitura ainda pendentes na sessão', () async {
      final (conf, ev, _, s, l) = await cenario();
      await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'ETIQUETA', original: _foto(1));
      await ev.sincronizar(s.id);
      final pendente = await ev.adicionar(sessaoId: s.id, leituraId: l.id, tipo: 'DANO', original: _foto(2));
      await conf.encerrarSessao(s.id, aceitarPendencias: true);
      agora = agora.add(const Duration(days: 30));
      expect(await ev.limparConfirmadas(s.id), 0); // há foto pendente
      expect((await ev.evidencias(s.id)).firstWhere((e) => e.id == pendente.id).bytesRetidos, isTrue);
    });
  });

  group('Políticas de fotografia', () {
    LeituraLocal leitura({String? resultado, bool conflito = false, String? cons}) => LeituraLocal(
      id: 'l', sessaoId: 's', inventarioId: 'i', userId: 'u', tombamento: 'T', metodo: 'MANUAL', lidoEm: DateTime.utc(2026),
      estado: EstadoLeitura.confirmada, resultado: resultado, conflito: conflito, estadoConservacao: cons,
    );
    test('opcionais nunca exigem; obrigatórias exigem sempre; condicionais só com problema', () {
      expect(leituraExigeFoto('OPCIONAIS', leitura(resultado: 'DIVERGENTE_LOCALIZACAO')), isFalse);
      expect(leituraExigeFoto('OBRIGATORIAS_TODOS', leitura(resultado: 'ENCONTRADO')), isTrue);
      const c = 'OBRIGATORIAS_SITUACAO_PROBLEMATICA';
      expect(leituraExigeFoto(c, leitura(resultado: 'ENCONTRADO')), isFalse);
      expect(leituraExigeFoto(c, leitura(resultado: 'DIVERGENTE_LOCALIZACAO')), isTrue);
      expect(leituraExigeFoto(c, leitura(resultado: 'ENCONTRADO', conflito: true)), isTrue);
      expect(leituraExigeFoto(c, leitura(resultado: 'ENCONTRADO', cons: 'RUIM')), isTrue);
      expect(leituraExigeFoto(c, leitura(resultado: 'ENCONTRADO', cons: 'BOM')), isFalse);
    });

    test('justificar a ausência exige texto e vai ao servidor para REVISÃO (não cumpre a exigência sozinha)', () async {
      final (_, ev, _, s, l) = await cenario();
      await expectLater(ev.justificarAusencia(l.id, 'curta'), throwsA(isA<AppException>()));
      await ev.justificarAusencia(l.id, 'câmera do aparelho sem permissão de uso');
      expect(repo.justificativas.single.$1, l.id);
      final ex = ExigenciaEvidencia(patrimonioId: 'p', leituraId: l.id, motivo: 'POLITICA_TODOS', temEvidencia: false, excecaoStatus: 'PENDENTE_REVISAO');
      expect(ex.cumprida, isFalse); // em revisão ≠ cumprida
      expect(ExigenciaEvidencia(patrimonioId: 'p', leituraId: l.id, motivo: 'X', temEvidencia: false, excecaoStatus: 'ACEITA').cumprida, isTrue);
      expect(s.politicaFotos, 'OPCIONAIS'); // política da sessão não é alterada retroativamente
    });
  });
}
