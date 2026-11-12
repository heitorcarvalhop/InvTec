import "dart:async";
import "dart:typed_data";
import "dart:ui";

import "package:flutter_test/flutter_test.dart";
import "package:invtec/features/patrimonios/domain/patrimonio.dart";
import "package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart";
import "package:invtec/features/patrimonios/domain/patrimonio_scanner.dart";
import "package:invtec/features/patrimonios/domain/scanner_estabilizador_leitura.dart";
import "package:invtec/features/patrimonios/domain/scanner_leitura_orquestrador.dart";

import "fake_patrimonio_ocr_service.dart";
import "fake_patrimonio_repository.dart";

PatrimonioDetalhe _patrimonio({required String id, String? numero}) {
  return PatrimonioDetalhe(
    patrimonio: Patrimonio(
      id: id,
      numeroPatrimonio: numero,
      tipoId: "tipo-1",
      status: PatrimonioStatus.disponivel,
      setorAtualId: "setor-1",
      dataCadastro: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
    ),
    tipoNome: "Tipo",
    setorNome: "Setor",
  );
}

/// Represa [FakePatrimonioRepository.buscarPorTombamentoAtualExato] -- usado
/// para testar a trava de consulta simultanea e o descarte por geracao do
/// orquestrador, sem nenhum widget envolvido (mesmo papel do helper
/// equivalente em patrimonio_scanner_page_test.dart).
class _RepositorioComPorta extends FakePatrimonioRepository {
  _RepositorioComPorta({super.itens});

  Completer<void>? portao;
  int chamadasIniciadas = 0;

  @override
  Future<List<PatrimonioDetalhe>> buscarPorTombamentoAtualExato(
    String codigo,
  ) async {
    chamadasIniciadas++;
    final porta = portao;
    if (porta != null) await porta.future;
    return super.buscarPorTombamentoAtualExato(codigo);
  }
}

/// Aguarda, via listener sincrono no ValueNotifier (nunca via timers/sleep
/// arbitrarios), o estado do orquestrador satisfazer [condicao] -- robusto
/// contra qualquer profundidade de await interna (resolverCodigoEscaneado,
/// repositorio fake etc).
Future<void> _ateEstado(
  ScannerLeituraOrquestrador orquestrador,
  bool Function(ScannerEstadoLeitura) condicao,
) async {
  if (condicao(orquestrador.estado.value)) return;
  final completer = Completer<void>();
  void listener() {
    if (condicao(orquestrador.estado.value)) {
      completer.complete();
    }
  }
  orquestrador.estado.addListener(listener);
  await completer.future;
  orquestrador.estado.removeListener(listener);
}

/// Dispara um quadro de OCR com imagem/dimensoes/area fixas -- o conteudo
/// nunca importa para o [FakePatrimonioOcrService] (que ignora os bytes e
/// devolve o que foi programado), so a chamada em si.
Future<void> _ocrFrame(ScannerLeituraOrquestrador orquestrador) {
  return orquestrador.registrarQuadroParaOcr(
    imagemPng: Uint8List(0),
    larguraPx: 100,
    alturaPx: 100,
    areaLeituraRelativa: const Rect.fromLTWH(0, 0, 1, 1),
  );
}

void main() {
  group("ScannerLeituraOrquestrador", () {
    var agora = Duration.zero;
    void avancar(int ms) => agora += Duration(milliseconds: ms);

    ScannerLeituraOrquestrador criar({
      required FakePatrimonioRepository repo,
      FakePatrimonioOcrService? ocr,
      ScannerModoLeitura modo = ScannerModoLeitura.automatico,
    }) {
      return ScannerLeituraOrquestrador(
        repositorio: repo,
        ocrService: ocr ?? FakePatrimonioOcrService(),
        modoInicial: modo,
        relogio: () => agora,
      );
    }

    void codigo(ScannerLeituraOrquestrador o, List<String> valores, {int ms = 50}) {
      o.registrarDeteccaoCodigoBarras(valores);
      avancar(ms);
    }

    Future<void> ocrQuadro(ScannerLeituraOrquestrador o, {int ms = 50}) async {
      await _ocrFrame(o);
      avancar(ms);
    }

    setUp(() => agora = Duration.zero);

    test("estado inicial e AguardandoEstabilidade", () {
      final o = criar(repo: FakePatrimonioRepository());
      expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
      expect(o.aceitaQuadrosOcr, isTrue);
    });

    group("codigo de barras sem espera fixa", () {
      test(
        "2 deteccoes iguais, SEM nenhum quadro de OCR e com relogio falso, "
        "ja consultam o banco automaticamente",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "3583777")],
          );
          final ocr = FakePatrimonioOcrService();
          final o = criar(repo: repo, ocr: ocr);

          codigo(o, ["3583777"]);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          codigo(o, ["3583777"]);

          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.tipo, ScannerResultadoTipo.encontradoAtual);
          expect(resultado.encontrados.single.patrimonio.id, "p1");
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
          expect(ocr.chamadasCount, 0);
        },
      );

      test("uma unica deteccao NUNCA consulta", () async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: "p1", numero: "42")],
        );
        final o = criar(repo: repo);
        codigo(o, ["42"]);
        await Future<void>.delayed(Duration.zero);
        expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
      });

      test("deteccoes alternando (A, B, A, B) nunca consultam", () async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: "p1", numero: "42")],
        );
        final o = criar(repo: repo);
        for (var i = 0; i < 6; i++) {
          codigo(o, [i.isEven ? "42" : "99"]);
        }
        await Future<void>.delayed(Duration.zero);
        expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
      });

      test(
        "frame ausente no meio (A, vazio, A) e tolerado e consulta",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final o = criar(repo: repo);
          codigo(o, ["42"]);
          codigo(o, []);
          codigo(o, ["42"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );

      test(
        "uma leitura errada antiga (fora da janela temporal) nao impede a "
        "estabilizacao do valor correto, mas dentro da janela bloqueia",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final o = criar(repo: repo);
          codigo(o, ["42"]);
          codigo(o, ["99"]);
          codigo(o, ["42"]);
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);

          avancar(900);
          codigo(o, ["42"]);
          codigo(o, ["42"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );
    });

    group("zeros a esquerda", () {
      test(
        "codigo 03637097 localiza o patrimonio cadastrado como 3637097: o "
        "repositorio recebe o valor bruto lido e o encontra por equivalencia",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "3637097")],
          );
          final o = criar(repo: repo);
          codigo(o, ["03637097"]);
          codigo(o, ["03637097"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.tipo, ScannerResultadoTipo.encontradoAtual);
          expect(resultado.codigoLido, "03637097");
          expect(resultado.encontrados.single.patrimonio.id, "p1");
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );

      test(
        "codigo 03637097 com OCR 3637097 (equivalentes) consulta sem "
        "divergencia",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "3637097")],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["3637097"];
          final o = criar(repo: repo, ocr: ocr);
          codigo(o, ["03637097"]);
          await ocrQuadro(o);
          await ocrQuadro(o);
          codigo(o, ["03637097"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.tipo, ScannerResultadoTipo.encontradoAtual);
          expect(resultado.codigoLido, "03637097");
        },
      );

      test(
        "tombamento alfanumerico (TI-769) pelos dois caminhos consulta "
        "automaticamente",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "TI-769")],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["TI-769"];
          final o = criar(repo: repo, ocr: ocr);
          codigo(o, ["TI-769"]);
          await ocrQuadro(o);
          codigo(o, ["TI-769"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.tipo, ScannerResultadoTipo.encontradoAtual);
        },
      );
    });

    group("OCR", () {
      test(
        "OCR sozinho estavel (2 quadros) vira ConfirmacaoVisualNecessaria e "
        "NUNCA consulta sem confirmacao; confirmarLeituraVisual consulta com "
        "o valor de OCR",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "TI-769")],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["TI-769"];
          final o = criar(repo: repo, ocr: ocr);

          await ocrQuadro(o);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          await ocrQuadro(o);
          expect(
            o.estado.value,
            isA<ScannerEstadoConfirmacaoVisualNecessaria>(),
          );
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
          expect(o.aceitaQuadrosOcr, isFalse);

          o.confirmarLeituraVisual();
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.tipo, ScannerResultadoTipo.encontradoAtual);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );

      test(
        "rejeitarLeituraVisual volta para Aguardando e reseta a "
        "estabilizacao, sem consultar o repositorio",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "TI-769")],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["TI-769"];
          final o = criar(repo: repo, ocr: ocr);
          await ocrQuadro(o);
          await ocrQuadro(o);
          expect(
            o.estado.value,
            isA<ScannerEstadoConfirmacaoVisualNecessaria>(),
          );

          o.rejeitarLeituraVisual();
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);

          await ocrQuadro(o);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
        },
      );

      test(
        "OCR com valor contendo a letra O (confundivel com zero) estavel "
        "sozinho tambem exige confirmacao visual, nunca consulta sozinho",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "358377O")],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["358377O"];
          final o = criar(repo: repo, ocr: ocr);
          await ocrQuadro(o);
          await ocrQuadro(o);
          expect(
            o.estado.value,
            isA<ScannerEstadoConfirmacaoVisualNecessaria>(),
          );
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
        },
      );

      test(
        "divergencia codigo x OCR plausivel (OCR viu 2x outro tombamento) "
        "vira Divergencia e NAO abre patrimonio: nenhuma consulta",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [
              _patrimonio(id: "p1", numero: "111"),
              _patrimonio(id: "p2", numero: "222"),
            ],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["222"];
          final o = criar(repo: repo, ocr: ocr);

          codigo(o, ["111"]);
          await ocrQuadro(o);
          await ocrQuadro(o);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          codigo(o, ["111"]);

          expect(o.estado.value, isA<ScannerEstadoDivergencia>());
          final d = o.estado.value as ScannerEstadoDivergencia;
          expect(d.codigoBarraBruto, "111");
          expect(d.ocrBruto, "222");
          await Future<void>.delayed(Duration.zero);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);

          o.tentarNovamente();
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
        },
      );

      test(
        "um unico quadro de OCR divergente NAO bloqueia o codigo de barras "
        "estavel (consulta com o valor do codigo)",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "111")],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["222"];
          final o = criar(repo: repo, ocr: ocr);
          codigo(o, ["111"]);
          await ocrQuadro(o);
          codigo(o, ["111"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.codigoLido, "111");
        },
      );

      test(
        "duas etiquetas realmente distintas no mesmo quadro (03637097 e "
        "4455667) continuam gerando AmbiguidadeNoFrame, sem consulta",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "3637097")],
          );
          final ocr = FakePatrimonioOcrService()
            ..respostaPadrao = ["03637097", "4455667"];
          final o = criar(repo: repo, ocr: ocr);
          await ocrQuadro(o);
          await ocrQuadro(o);
          expect(o.estado.value, isA<ScannerEstadoAmbiguidadeNoFrame>());
          expect(
            (o.estado.value as ScannerEstadoAmbiguidadeNoFrame).origens,
            {ScannerOrigemLeitura.ocr},
          );
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
          expect(o.aceitaQuadrosOcr, isTrue);
        },
      );

      test(
        "o mesmo tombamento em duas formas (03637097 e 3637097) no mesmo "
        "quadro NAO e ambiguidade",
        () async {
          final repo = FakePatrimonioRepository();
          final ocr = FakePatrimonioOcrService()
            ..respostaPadrao = ["03637097", "3637097"];
          final o = criar(repo: repo, ocr: ocr);
          await ocrQuadro(o);
          await ocrQuadro(o);
          expect(
            o.estado.value,
            isA<ScannerEstadoConfirmacaoVisualNecessaria>(),
          );
        },
      );

      test(
        "OCR ausente (lista vazia) nunca bloqueia o codigo de barras estavel",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final ocr = FakePatrimonioOcrService();
          final o = criar(repo: repo, ocr: ocr);
          await ocrQuadro(o);
          codigo(o, ["42"]);
          await ocrQuadro(o);
          codigo(o, ["42"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          expect(ocr.chamadasCount, 2);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );

      test(
        "OCR lancando excecao e tratado como quadro vazio: nao propaga e "
        "nunca bloqueia o codigo de barras estavel",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final ocr = FakePatrimonioOcrService()..erro = Exception("falha");
          final o = criar(repo: repo, ocr: ocr);
          await ocrQuadro(o);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          codigo(o, ["42"]);
          await ocrQuadro(o);
          codigo(o, ["42"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          expect(ocr.chamadasCount, 2);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );

      test(
        "quadros de OCR sem candidato (cabecalho institucional filtrado) "
        "nunca geram alerta de multiplos candidatos",
        () async {
          final ocr = FakePatrimonioOcrService()..respostaPadrao = const [];
          final o = criar(repo: FakePatrimonioRepository(), ocr: ocr);
          for (var i = 0; i < 4; i++) {
            await ocrQuadro(o);
          }
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
        },
      );
    });

    group("ambiguidade de codigo de barras", () {
      test(
        "AmbiguidadeNoFrame nunca consulta e o orquestrador continua "
        "processando; passada a janela, o valor unico resolve",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final o = criar(repo: repo);
          codigo(o, ["42", "99"]);
          codigo(o, ["42", "99"]);
          expect(o.estado.value, isA<ScannerEstadoAmbiguidadeNoFrame>());
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);

          avancar(900);
          codigo(o, ["42"]);
          codigo(o, ["42"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );
    });

    group("modos de leitura", () {
      test(
        "modo CODIGO DE BARRAS: registrarQuadroParaOcr nunca aciona o OCR "
        "(chamadasCount 0) e aceitaQuadrosOcr e false",
        () async {
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["42"];
          final o = criar(
            repo: FakePatrimonioRepository(),
            ocr: ocr,
            modo: ScannerModoLeitura.codigoBarras,
          );
          expect(o.aceitaQuadrosOcr, isFalse);
          await ocrQuadro(o);
          await ocrQuadro(o);
          await ocrQuadro(o);
          expect(ocr.chamadasCount, 0);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
        },
      );

      test(
        "modo CODIGO DE BARRAS ainda resolve por codigo de barras",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final o = criar(repo: repo, modo: ScannerModoLeitura.codigoBarras);
          codigo(o, ["42"]);
          codigo(o, ["42"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        },
      );

      test(
        "modo NUMERO ignora o codigo de barras e, com OCR estavel, ainda "
        "exige confirmacao visual explicita",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final ocr = FakePatrimonioOcrService()..respostaPadrao = ["42"];
          final o = criar(repo: repo, ocr: ocr, modo: ScannerModoLeitura.numero);
          expect(o.aceitaQuadrosOcr, isTrue);
          codigo(o, ["42"]);
          codigo(o, ["42"]);
          codigo(o, ["42"]);
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);

          await ocrQuadro(o);
          await ocrQuadro(o);
          expect(
            o.estado.value,
            isA<ScannerEstadoConfirmacaoVisualNecessaria>(),
          );
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
        },
      );

      test(
        "trocarModo reseta a estabilizacao em andamento",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "42")],
          );
          final o = criar(repo: repo);
          codigo(o, ["42"]);
          o.trocarModo(ScannerModoLeitura.numero);
          o.trocarModo(ScannerModoLeitura.automatico);
          codigo(o, ["42"]);
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
        },
      );

      test("aceitaQuadrosOcr e false enquanto consulta/resultado ocupam o orquestrador", () async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: "p1", numero: "42")],
        );
        final o = criar(repo: repo);
        codigo(o, ["42"]);
        codigo(o, ["42"]);
        expect(o.aceitaQuadrosOcr, isFalse);
        await _ateEstado(o, (e) => e is ScannerEstadoResultado);
        expect(o.aceitaQuadrosOcr, isFalse);
        o.tentarNovamente();
        expect(o.aceitaQuadrosOcr, isTrue);
      });
    });

    group("leituras sucessivas", () {
      test(
        "apos um Resultado, tentarNovamente permite uma nova leitura de "
        "outro tombamento",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [
              _patrimonio(id: "p1", numero: "111"),
              _patrimonio(id: "p2", numero: "222"),
            ],
          );
          final o = criar(repo: repo);
          codigo(o, ["111"]);
          codigo(o, ["111"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          expect(
            (o.estado.value as ScannerEstadoResultado).resultado.codigoLido,
            "111",
          );

          o.tentarNovamente();
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          codigo(o, ["222"]);
          codigo(o, ["222"]);
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.codigoLido, "222");
          expect(resultado.encontrados.single.patrimonio.id, "p2");
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 2);
        },
      );

      test(
        "tentarNovamente reinicia o estabilizador: uma deteccao antiga nao "
        "soma com a nova leitura do mesmo valor",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "111")],
          );
          final o = criar(repo: repo);
          codigo(o, ["111"]);
          o.tentarNovamente();
          codigo(o, ["111"]);
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
        },
      );

      test(
        "o mesmo tombamento pode ser lido de novo apos tentarNovamente",
        () async {
          final repo = FakePatrimonioRepository(
            itens: [_patrimonio(id: "p1", numero: "111")],
          );
          final o = criar(repo: repo);
          for (var rodada = 0; rodada < 2; rodada++) {
            codigo(o, ["111"]);
            codigo(o, ["111"]);
            await _ateEstado(o, (e) => e is ScannerEstadoResultado);
            o.tentarNovamente();
          }
          expect(repo.buscarPorTombamentoAtualExatoCallCount, 2);
        },
      );
    });

    group("concorrencia e descarte", () {
      test(
        "nunca duas consultas simultaneas: leituras novas durante a consulta "
        "em voo sao ignoradas",
        () async {
          final repo = _RepositorioComPorta(
            itens: [_patrimonio(id: "p1", numero: "42")],
          )..portao = Completer<void>();
          final o = criar(repo: repo);

          codigo(o, ["42"]);
          codigo(o, ["42"]);
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoConsultando>());

          codigo(o, ["99"]);
          codigo(o, ["99"]);
          codigo(o, ["99"]);
          await Future<void>.delayed(Duration.zero);
          expect(repo.chamadasIniciadas, 1);

          repo.portao!.complete();
          await _ateEstado(o, (e) => e is ScannerEstadoResultado);
          final resultado = (o.estado.value as ScannerEstadoResultado).resultado;
          expect(resultado.codigoLido, "42");
        },
      );

      test(
        "tentarNovamente durante uma consulta em voo descarta a resposta "
        "obsoleta quando ela chegar",
        () async {
          final repo = _RepositorioComPorta(
            itens: [_patrimonio(id: "p1", numero: "42")],
          )..portao = Completer<void>();
          final o = criar(repo: repo);

          codigo(o, ["42"]);
          codigo(o, ["42"]);
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoConsultando>());

          o.tentarNovamente();
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());

          repo.portao!.complete();
          await Future<void>.delayed(Duration.zero);
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
        },
      );

      test(
        "resposta de OCR obsoleta (apos tentarNovamente) e descartada e "
        "nao conta como observacao",
        () async {
          final ocr = FakePatrimonioOcrService()
            ..respostaPadrao = ["TI-769"]
            ..portao = Completer<void>();
          final o = criar(repo: FakePatrimonioRepository(), ocr: ocr);

          final pendente = _ocrFrame(o);
          o.tentarNovamente();
          ocr.portao!.complete();
          await pendente;
          await Future<void>.delayed(Duration.zero);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());

          await ocrQuadro(o);
          expect(o.estado.value, isA<ScannerEstadoAguardandoEstabilidade>());
          await ocrQuadro(o);
          expect(
            o.estado.value,
            isA<ScannerEstadoConfirmacaoVisualNecessaria>(),
          );
        },
      );
    });

    test(
      "dispose libera o ValueNotifier de estado e chama dispose do servico "
      "de OCR injetado",
      () async {
        final ocr = FakePatrimonioOcrService();
        final o = criar(repo: FakePatrimonioRepository(), ocr: ocr);
        await o.dispose();
        expect(ocr.disposeChamado, true);
      },
    );

    test(
      "nenhuma consulta e disparada fora de Confiavel/confirmado: percorre "
      "ambiguo e duvidoso sem confirmar, e so a leitura confiavel consulta "
      "(exatamente 1 vez)",
      () async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: "p1", numero: "42")],
        );
        final ocr = FakePatrimonioOcrService();
        final o = criar(repo: repo, ocr: ocr);

        codigo(o, ["1", "2"]);
        codigo(o, ["1", "2"]);
        expect(o.estado.value, isA<ScannerEstadoAmbiguidadeNoFrame>());
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
        o.tentarNovamente();
        avancar(900);

        ocr.respostaPadrao = ["42"];
        await ocrQuadro(o);
        await ocrQuadro(o);
        expect(
          o.estado.value,
          isA<ScannerEstadoConfirmacaoVisualNecessaria>(),
        );
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);

        o.tentarNovamente();
        avancar(3000);
        codigo(o, ["42"]);
        codigo(o, ["42"]);
        await _ateEstado(o, (e) => e is ScannerEstadoResultado);
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
      },
    );
  });
}
