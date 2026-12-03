import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/captura_tombamento.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_models.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_sessao_page.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../fake_inventario_repository.dart';

/// Instalar o APK novo SOBRE o antigo mantém os dados do aplicativo (mesmo pacote e mesma assinatura):
/// estes testes provam que o ARMAZENAMENTO e o MODELO continuam lendo o que a versão anterior gravou, que
/// as fotos seguem ligadas às leituras retidas e que nada é enviado nem apagado sozinho.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory raiz;
  late FakeInventarioRepository repo;
  late ConferenciaStoreArquivo store;

  setUp(() {
    raiz = Directory.systemTemp.createTempSync('invtec_apk_');
    repo = FakeInventarioRepository(campanhas: [campanhaExemplo()]);
    store = ConferenciaStoreArquivo(raiz: raiz, userId: 'user-a');
  });
  tearDown(() {
    repo.dispose();
    if (raiz.existsSync()) raiz.deleteSync(recursive: true);
  });

  ConferenciaServico novo() => ConferenciaServico(
    repositorio: repo, store: store, userId: 'user-a', userNome: 'A', agora: () => DateTime.utc(2026, 11, 30, 12),
  );

  /// JSON de uma leitura EXATAMENTE como a versão anterior gravava (sem nenhum dos campos novos).
  Map<String, dynamic> jsonAntigo(String id, String tombamento, int minuto) => {
    'id': id,
    'sessaoId': 'sessao-x',
    'inventarioId': 'inv-1',
    'userId': 'user-a',
    'tombamento': tombamento,
    'metodo': 'CODIGO_BARRAS',
    'lidoEm': DateTime.utc(2026, 11, 30, 9, minuto).toIso8601String(),
    'estado': 'aguardandoEnvio',
    'versaoDefasada': false,
    'conflito': false,
    'tentativas': 0,
  };

  group('Compatibilidade com os dados da versão anterior', () {
    test('JSON antigo (sem verificacao/reconferencia/origem/retida) é lido; campos novos assumem o neutro', () {
      final l = LeituraLocal.fromJson(jsonAntigo('l1', 'GF451809', 3));
      expect(l.tombamento, 'GF451809', reason: 'valor preservado, sem correção');
      expect(l.estado, EstadoLeitura.aguardandoEnvio);
      expect(l.verificacao, isNull);
      expect(l.origem, isNull);
      expect(l.reconferencia, isFalse);
      expect(l.revisaoConfirmada, isFalse);
      expect(l.retidaMotivo, isNull);
      expect(l.retidaParaRevisao, isFalse, reason: 'ainda não retida — quem retém é o portão no envio');
    });

    test('ida e volta do JSON novo preserva os campos novos', () {
      final l = LeituraLocal.fromJson(jsonAntigo('l1', '3607097', 1)).copyWith(retidaMotivo: 'DUPLICADA_NA_SESSAO');
      final volta = LeituraLocal.fromJson(l.toJson());
      expect(volta.retidaMotivo, 'DUPLICADA_NA_SESSAO');
      expect(volta.tombamento, '3607097');
    });

    test('as seis leituras antigas + FOTOS: depois de "atualizar" (nova instância) nada sumiu e NADA foi enviado', () async {
      final svc = novo();
      final s = await svc.abrirSessao(
        inventario: campanhaExemplo(), modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'AUTOMATICO',
        localizacaoId: 'loc-1', localizacaoNome: 'SALA 1',
      );
      final tombs = ['3607097', '3607097', 'GF451809', '451809', '1234567', '7654321'];
      for (var i = 0; i < tombs.length; i++) {
        final j = jsonAntigo('leg-$i', tombs[i], i + 1)..['sessaoId'] = s.id;
        await store.salvarLeitura(LeituraLocal.fromJson(j));
      }
      final foto = EvidenciaLocal(
        id: 'ev-1', leituraId: 'leg-2', sessaoId: s.id, inventarioId: 'inv-1', userId: 'user-a', tipo: 'FOTO',
        mime: 'image/jpeg', tamanhoBytes: 4, sha256: 'x', criadaEm: DateTime.utc(2026, 11, 30, 9, 5),
      );
      await store.salvarEvidencia(foto, bytes: Uint8List.fromList([1, 2, 3, 4]));

      // "instalou o APK novo": outra instância do serviço sobre os MESMOS arquivos (o app abre e recupera)
      final depois = novo();
      await depois.recuperar();
      expect(repo.lotesEnviados, isEmpty, reason: 'abrir o app novo não envia nada sozinho');
      expect((await depois.leituras(s.id)).map((l) => l.tombamento), ['3607097', '3607097', 'GF451809', '451809', '1234567', '7654321']);
      expect((await store.evidencias(s.id)).single.leituraId, 'leg-2');
      expect(await store.lerBytesEvidencia((await store.evidencias(s.id)).single), [1, 2, 3, 4]);

      // primeiro envio (automático): o portão retém inválida + repetida; as fotos permanecem
      final r = await depois.sincronizar(s.id);
      expect(r.retidas, 2);
      expect(repo.lotesEnviados.expand((x) => x).map((l) => l.id), ['leg-0', 'leg-3', 'leg-4', 'leg-5']);
      final ev = await store.evidencias(s.id);
      expect(ev, hasLength(1), reason: 'a foto da leitura retida é preservada até a pessoa decidir');
      expect(await store.lerBytesEvidencia(ev.single), [1, 2, 3, 4]);
      expect((await depois.leituras(s.id)).where((l) => l.retidaParaRevisao).map((l) => l.id).toSet(), {'leg-1', 'leg-2'});
    });
  });

  group('Registro automático por OCR: as mesmas regras no serviço e no envio', () {
    test('OCR com letras é recusado e duplicata é recusada, mesmo com método MANUAL', () async {
      final svc = novo();
      final s = await svc.abrirSessao(
        inventario: campanhaExemplo(), modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'RESERVADO',
        localizacaoId: 'loc-1', localizacaoNome: 'SALA 1',
      );
      await expectLater(
        svc.registrarLeitura(sessaoId: s.id, tombamento: 'GF451809', metodo: 'MANUAL', origem: 'OCR', automatica: true),
        throwsA(isA<TombamentoInvalidoException>()),
      );
      final a = await svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', metodo: 'MANUAL', origem: 'OCR', automatica: true, verificacao: 'VERIFICADA');
      expect(a.origem, 'OCR');
      await expectLater(
        svc.registrarLeitura(sessaoId: s.id, tombamento: '3607097', metodo: 'MANUAL', origem: 'OCR', automatica: true),
        throwsA(isA<LeituraDuplicadaException>()),
      );
      // e também contra uma leitura anterior por código de barras
      await svc.registrarLeitura(sessaoId: s.id, tombamento: '451809', automatica: true);
      await expectLater(
        svc.registrarLeitura(sessaoId: s.id, tombamento: '451809', metodo: 'MANUAL', origem: 'OCR', automatica: true),
        throwsA(isA<LeituraDuplicadaException>()),
      );
    });

    test('portão de envio: leitura de ORIGEM OCR gravada como MANUAL (ex.: versão intermediária) também é retida; MANUAL digitada não', () async {
      final svc = novo();
      final s = await svc.abrirSessao(
        inventario: campanhaExemplo(), modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'AUTOMATICO',
        localizacaoId: 'loc-1', localizacaoNome: 'SALA 1',
      );
      LeituraLocal l(String id, String t, int min, {String? origem}) => LeituraLocal(
        id: id, sessaoId: s.id, inventarioId: 'inv-1', userId: 'user-a', tombamento: t, metodo: 'MANUAL', origem: origem,
        lidoEm: DateTime.utc(2026, 11, 30, 9, min), estado: EstadoLeitura.aguardandoEnvio,
      );
      await store.salvarLeitura(l('o1', '3607097', 1, origem: 'OCR'));
      await store.salvarLeitura(l('o2', '3607097', 2, origem: 'OCR')); // repetida
      await store.salvarLeitura(l('o3', 'AB-12x', 3, origem: 'OCR')); // inválida
      await store.salvarLeitura(l('m1', 'AB-12x', 4)); // digitada pela pessoa: livre
      final r = await svc.sincronizar(s.id);
      expect(r.retidas, 2);
      expect(repo.lotesEnviados.expand((x) => x).map((x) => x.id), ['o1', 'm1']);
    });
  });

  group('codigosDoQuadro: posição normalizada vinda do detector', () {
    test('centro = média dos cantos / tamanho do quadro; sem cantos ou sem tamanho = posição desconhecida', () {
      final c = BarcodeCapture(
        size: const Size(1000, 500),
        barcodes: [
          Barcode(rawValue: '3607097', corners: const [Offset(400, 200), Offset(600, 200), Offset(600, 300), Offset(400, 300)]),
          Barcode(rawValue: '451809'),
          Barcode(),
        ],
      );
      final r = codigosDoQuadro(c);
      expect(r, hasLength(2), reason: 'código sem texto (rawValue nulo) é descartado');
      expect(r[0].centro, const Offset(0.5, 0.5));
      expect(r[1].centro, isNull);
      expect(codigosDoQuadro(BarcodeCapture(barcodes: [Barcode(rawValue: '3607097', corners: const [Offset(1, 1)])])).single.centro, isNull);
    });

    test('integração com a captura: um código no centro e outro na borda → só o central', () {
      var t = Duration.zero;
      final cap = CapturaConferencia(relogio: () => t, jaRegistradoNaSessao: (_) => false);
      final quadro = BarcodeCapture(
        size: const Size(1000, 1000),
        barcodes: [
          Barcode(rawValue: '451809', corners: const [Offset(900, 50), Offset(980, 50), Offset(980, 120), Offset(900, 120)]),
          Barcode(rawValue: '3607097', corners: const [Offset(450, 450), Offset(550, 450), Offset(550, 550), Offset(450, 550)]),
        ],
      );
      EventoCaptura e = const CapturaNenhuma();
      for (var i = 0; i < 3; i++) {
        t += const Duration(milliseconds: 200);
        final r = cap.registrarCodigosNoQuadro(codigosDoQuadro(quadro));
        if (r is! CapturaNenhuma) e = r;
      }
      expect((e as CapturaCandidata).valor, '3607097');
    });
  });
}
