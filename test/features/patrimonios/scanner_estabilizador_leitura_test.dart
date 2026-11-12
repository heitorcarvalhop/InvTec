import "package:flutter_test/flutter_test.dart";
import "package:invtec/features/patrimonios/domain/scanner_estabilizador_leitura.dart";

void main() {
  group("ScannerEstabilizadorLeitura", () {
    var agora = Duration.zero;
    void avancar(int ms) => agora += Duration(milliseconds: ms);

    ScannerEstabilizadorLeitura criar({
      int observacoes = 2,
      int observacoesOcrContradicao = 2,
    }) {
      return ScannerEstabilizadorLeitura(
        observacoesParaEstabilizar: observacoes,
        observacoesOcrParaContradicao: observacoesOcrContradicao,
        relogio: () => agora,
      );
    }

    setUp(() => agora = Duration.zero);

    test("estado inicial e Aguardando", () {
      expect(criar().veredito, isA<ScannerVeredictoAguardando>());
    });

    group("codigo de barras isolado", () {
      test(
        "duas observacoes do mesmo valor na janela viram Confiavel (uma so "
        "ainda e Aguardando), sem confirmacao do OCR",
        () {
          final e = criar();
          expect(
            e.registrarCodigoBarra(["123"]),
            isA<ScannerVeredictoAguardando>(),
          );
          avancar(100);
          final segundo = e.registrarCodigoBarra(["123"]);
          expect(segundo, isA<ScannerVeredictoConfiavel>());
          final confiavel = segundo as ScannerVeredictoConfiavel;
          expect(confiavel.valorBruto, "123");
          expect(confiavel.origem, ScannerOrigemLeitura.codigoBarras);
          expect(confiavel.confirmadoPelaOutraFonte, isFalse);
        },
      );

      test(
        "observacoesParaEstabilizar configuravel: com limiar 1 uma unica "
        "leitura ja estabiliza; com 3 so a terceira",
        () {
          expect(
            criar(observacoes: 1).registrarCodigoBarra(["42"]),
            isA<ScannerVeredictoConfiavel>(),
          );
          final e = criar(observacoes: 3);
          expect(
            e.registrarCodigoBarra(["42"]),
            isA<ScannerVeredictoAguardando>(),
          );
          expect(
            e.registrarCodigoBarra(["42"]),
            isA<ScannerVeredictoAguardando>(),
          );
          expect(
            e.registrarCodigoBarra(["42"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );

      test(
        "valores alternando (A, B, A) nunca estabilizam enquanto estiverem "
        "na mesma janela",
        () {
          final e = criar();
          e.registrarCodigoBarra(["111"]);
          avancar(100);
          e.registrarCodigoBarra(["222"]);
          avancar(100);
          expect(
            e.registrarCodigoBarra(["111"]),
            isA<ScannerVeredictoAguardando>(),
          );
          avancar(100);
          expect(
            e.registrarCodigoBarra(["222"]),
            isA<ScannerVeredictoAguardando>(),
          );
        },
      );

      test(
        "quadro ausente/vazio no meio ([A, [], A]) e tolerado e estabiliza",
        () {
          final e = criar();
          e.registrarCodigoBarra(["123"]);
          avancar(100);
          expect(
            e.registrarCodigoBarra([]),
            isA<ScannerVeredictoAguardando>(),
          );
          avancar(100);
          expect(
            e.registrarCodigoBarra(["123"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );

      test(
        "observacoes fora da janela (700 ms) sao descartadas: duas leituras "
        "iguais muito espacadas no tempo NAO estabilizam",
        () {
          final e = criar();
          e.registrarCodigoBarra(["123"]);
          avancar(800);
          expect(
            e.registrarCodigoBarra(["123"]),
            isA<ScannerVeredictoAguardando>(),
          );
          avancar(100);
          expect(
            e.registrarCodigoBarra(["123"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );

      test(
        "um valor diferente fora da janela deixa de bloquear: leitura errada "
        "antiga nao impede a estabilizacao do valor correto",
        () {
          final e = criar();
          e.registrarCodigoBarra(["999"]);
          avancar(800);
          e.registrarCodigoBarra(["123"]);
          avancar(50);
          expect(
            e.registrarCodigoBarra(["123"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );

      test(
        "candidatos vazios ou so-zeros dentro da lista sao descartados como "
        "ruido, nunca contam para estabilidade nem para ambiguidade",
        () {
          final e = criar();
          e.registrarCodigoBarra(["123", "", "0000"]);
          final segundo = e.registrarCodigoBarra(["0000", "123"]);
          expect(segundo, isA<ScannerVeredictoConfiavel>());
        },
      );

      test(
        "dois candidatos distintos no MESMO quadro, persistentes por 2 "
        "quadros, viram AmbiguidadeNoFrame (origem codigo de barras)",
        () {
          final e = criar();
          expect(
            e.registrarCodigoBarra(["123", "456"]),
            isA<ScannerVeredictoAguardando>(),
          );
          final segundo = e.registrarCodigoBarra(["123", "456"]);
          expect(segundo, isA<ScannerVeredictoAmbiguidadeNoFrame>());
          expect(
            (segundo as ScannerVeredictoAmbiguidadeNoFrame).origens,
            {ScannerOrigemLeitura.codigoBarras},
          );
        },
      );

      test(
        "dois candidatos que so diferem por zeros a esquerda (equivalentes) "
        "NAO sao ambiguidade",
        () {
          final e = criar();
          e.registrarCodigoBarra(["0123", "123"]);
          expect(
            e.registrarCodigoBarra(["123", "0123"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );
    });

    group("OCR isolado, NUNCA sozinho identifica automaticamente", () {
      test(
        "OCR estavel (2 observacoes na janela) sem nenhum codigo de barras "
        "vira Duvidoso, NUNCA Confiavel",
        () {
          final e = criar();
          e.registrarOcr(["TI-769"]);
          avancar(500);
          final segundo = e.registrarOcr(["TI-769"]);
          expect(segundo, isA<ScannerVeredictoDuvidoso>());
          expect(
            (segundo as ScannerVeredictoDuvidoso).valorOcrBruto,
            "TI-769",
          );
        },
      );

      test("a janela do OCR (2500 ms) e bem maior que a do codigo", () {
        final e = criar();
        e.registrarOcr(["TI-769"]);
        avancar(2000);
        expect(e.registrarOcr(["TI-769"]), isA<ScannerVeredictoDuvidoso>());
      });

      test("OCR fora da janela de 2500 ms nao estabiliza", () {
        final e = criar();
        e.registrarOcr(["TI-769"]);
        avancar(2600);
        expect(e.registrarOcr(["TI-769"]), isA<ScannerVeredictoAguardando>());
      });

      test("OCR alternando (A, B, A) nunca estabiliza", () {
        final e = criar();
        e.registrarOcr(["111"]);
        avancar(300);
        e.registrarOcr(["222"]);
        avancar(300);
        expect(e.registrarOcr(["111"]), isA<ScannerVeredictoAguardando>());
      });

      test("quadro de OCR vazio entre duas leituras e tolerado", () {
        final e = criar();
        e.registrarOcr(["111"]);
        avancar(300);
        e.registrarOcr([]);
        avancar(300);
        expect(e.registrarOcr(["111"]), isA<ScannerVeredictoDuvidoso>());
      });

      test(
        "OCR estavel NAO vira Duvidoso se um codigo de barras foi visto na "
        "janela do codigo (o codigo, quando existe, tem prioridade); depois "
        "que o codigo sai da janela, o OCR volta a poder ser Duvidoso",
        () {
          final e = criar();
          e.registrarCodigoBarra(["555"]);
          avancar(100);
          e.registrarOcr(["777"]);
          avancar(100);
          expect(e.registrarOcr(["777"]), isA<ScannerVeredictoAguardando>());
          avancar(800);
          expect(e.registrarOcr(["777"]), isA<ScannerVeredictoDuvidoso>());
        },
      );

      test(
        "ambiguidade persistente do OCR (sem codigo de barras) vira "
        "AmbiguidadeNoFrame com origem apenas OCR",
        () {
          final e = criar();
          e.registrarOcr(["111", "222"]);
          final segundo = e.registrarOcr(["111", "222"]);
          expect(segundo, isA<ScannerVeredictoAmbiguidadeNoFrame>());
          expect(
            (segundo as ScannerVeredictoAmbiguidadeNoFrame).origens,
            {ScannerOrigemLeitura.ocr},
          );
        },
      );

      test(
        "registrarOcr nunca afeta a janela do codigo de barras (fontes "
        "independentes)",
        () {
          final e = criar();
          e.registrarCodigoBarra(["999"]);
          e.registrarOcr(["888"]);
          final veredito = e.registrarCodigoBarra(["999"]);
          expect(veredito, isA<ScannerVeredictoConfiavel>());
          expect((veredito as ScannerVeredictoConfiavel).valorBruto, "999");
        },
      );
    });

    group("codigo de barras e OCR juntos", () {
      test(
        "codigo estavel NAO espera o OCR: Confiavel imediato com "
        "confirmadoPelaOutraFonte false quando o OCR nunca viu nada",
        () {
          final e = criar();
          e.registrarCodigoBarra(["3583777"]);
          final v = e.registrarCodigoBarra(["3583777"]);
          expect(v, isA<ScannerVeredictoConfiavel>());
          expect(
            (v as ScannerVeredictoConfiavel).confirmadoPelaOutraFonte,
            isFalse,
          );
        },
      );

      test(
        "OCR que viu o mesmo valor deixa Confiavel com "
        "confirmadoPelaOutraFonte true, origem SEMPRE codigoBarras",
        () {
          final e = criar();
          e.registrarOcr(["3583777"]);
          e.registrarCodigoBarra(["3583777"]);
          final v = e.registrarCodigoBarra(["3583777"]);
          final confiavel = v as ScannerVeredictoConfiavel;
          expect(confiavel.confirmadoPelaOutraFonte, isTrue);
          expect(confiavel.origem, ScannerOrigemLeitura.codigoBarras);
        },
      );

      test(
        "zeros a esquerda: codigo 03637097 e OCR 3637097 sao EQUIVALENTES, "
        "Confiavel (nunca Divergente), confirmado pela outra fonte e "
        "preservando o valor BRUTO do codigo (com o zero)",
        () {
          final e = criar();
          for (var i = 0; i < 3; i++) {
            e.registrarCodigoBarra(["03637097"]);
            e.registrarOcr(["3637097"]);
          }
          final v = e.veredito as ScannerVeredictoConfiavel;
          expect(v.valorBruto, "03637097");
          expect(v.confirmadoPelaOutraFonte, isTrue);
        },
      );

      test(
        "e o inverso: OCR 03637097 com codigo 3637097 tambem e equivalente",
        () {
          final e = criar();
          e.registrarOcr(["03637097"]);
          e.registrarOcr(["03637097"]);
          e.registrarCodigoBarra(["3637097"]);
          final v = e.registrarCodigoBarra(["3637097"]);
          expect(v, isA<ScannerVeredictoConfiavel>());
          expect(
            (v as ScannerVeredictoConfiavel).confirmadoPelaOutraFonte,
            isTrue,
          );
        },
      );

      test("tombamento alfanumerico (TI-769) pelos dois caminhos e Confiavel", () {
        final e = criar();
        e.registrarCodigoBarra(["TI-769"]);
        e.registrarOcr(["TI-769"]);
        e.registrarCodigoBarra(["TI-769"]);
        e.registrarOcr(["TI-769"]);
        expect(e.veredito, isA<ScannerVeredictoConfiavel>());
      });

      test(
        "OCR que viu outro tombamento 2x e nunca o do codigo leva a "
        "Divergente, nunca escolhido automaticamente",
        () {
          final e = criar();
          e.registrarOcr(["222"]);
          e.registrarOcr(["222"]);
          e.registrarCodigoBarra(["111"]);
          final v = e.registrarCodigoBarra(["111"]);
          expect(v, isA<ScannerVeredictoDivergente>());
          final divergente = v as ScannerVeredictoDivergente;
          expect(divergente.codigoBarraBruto, "111");
          expect(divergente.ocrBruto, "222");
        },
      );

      test(
        "contradicao do OCR chegando DEPOIS do codigo ja Confiavel tambem "
        "resulta em Divergente quando completa 2 observacoes",
        () {
          final e = criar();
          e.registrarCodigoBarra(["111"]);
          expect(
            e.registrarCodigoBarra(["111"]),
            isA<ScannerVeredictoConfiavel>(),
          );
          expect(e.registrarOcr(["222"]), isA<ScannerVeredictoConfiavel>());
          expect(e.registrarOcr(["222"]), isA<ScannerVeredictoDivergente>());
        },
      );

      test(
        "um unico quadro de OCR divergente NAO bloqueia o codigo estavel",
        () {
          final e = criar();
          e.registrarOcr(["222"]);
          e.registrarCodigoBarra(["111"]);
          expect(
            e.registrarCodigoBarra(["111"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );

      test(
        "contradicao do OCR fora da janela de 2500 ms deixa de valer",
        () {
          final e = criar();
          e.registrarOcr(["222"]);
          e.registrarOcr(["222"]);
          avancar(2600);
          e.registrarCodigoBarra(["111"]);
          expect(
            e.registrarCodigoBarra(["111"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );

      test(
        "OCR que viu o valor do codigo E outro valor nao e contradicao "
        "(o codigo foi confirmado)",
        () {
          final e = criar();
          e.registrarOcr(["111"]);
          e.registrarOcr(["222"]);
          e.registrarOcr(["222"]);
          e.registrarCodigoBarra(["111"]);
          final v = e.registrarCodigoBarra(["111"]);
          expect(v, isA<ScannerVeredictoConfiavel>());
        },
      );

      test(
        "confusoes de caracteres (letra O x zero, I x 1, S x 5, B x 8) "
        "NUNCA sao corrigidas: cada par e tratado como leituras diferentes "
        "(Divergente)",
        () {
          final pares = <List<String>>[
            ["3583770", "358377O"],
            ["111", "11I"],
            ["555", "55S"],
            ["888", "88B"],
          ];
          for (final par in pares) {
            final e = criar();
            e.registrarOcr([par[1]]);
            e.registrarOcr([par[1]]);
            e.registrarCodigoBarra([par[0]]);
            e.registrarCodigoBarra([par[0]]);
            expect(
              e.veredito,
              isA<ScannerVeredictoDivergente>(),
              reason: par.join(" vs "),
            );
          }
        },
      );

      test(
        "codigo estavel com OCR persistentemente AMBIGUO (sem valor "
        "contraditorio repetido) segue Confiavel",
        () {
          final e = criar();
          e.registrarOcr(["111", "222"]);
          e.registrarOcr(["111", "222"]);
          e.registrarCodigoBarra(["999"]);
          final v = e.registrarCodigoBarra(["999"]);
          expect(v, isA<ScannerVeredictoConfiavel>());
          expect((v as ScannerVeredictoConfiavel).valorBruto, "999");
        },
      );
    });

    group("ambiguidade", () {
      test(
        "ambiguidade persistente do codigo tem prioridade sobre tudo, mesmo "
        "com OCR estavel: origem apenas codigoBarras",
        () {
          final e = criar();
          e.registrarOcr(["333"]);
          e.registrarOcr(["333"]);
          e.registrarCodigoBarra(["111", "222"]);
          final v = e.registrarCodigoBarra(["111", "222"]);
          expect(v, isA<ScannerVeredictoAmbiguidadeNoFrame>());
          expect(
            (v as ScannerVeredictoAmbiguidadeNoFrame).origens,
            {ScannerOrigemLeitura.codigoBarras},
          );
        },
      );

      test(
        "ambiguidade persistente das DUAS fontes reporta as duas origens",
        () {
          final e = criar();
          e.registrarOcr(["333", "444"]);
          e.registrarOcr(["333", "444"]);
          e.registrarCodigoBarra(["111", "222"]);
          final v = e.registrarCodigoBarra(["111", "222"]);
          expect(
            (v as ScannerVeredictoAmbiguidadeNoFrame).origens,
            {ScannerOrigemLeitura.codigoBarras, ScannerOrigemLeitura.ocr},
          );
        },
      );

      test(
        "a ambiguidade expira com a janela: depois dela o valor unico "
        "estabiliza normalmente",
        () {
          final e = criar();
          e.registrarCodigoBarra(["111", "222"]);
          e.registrarCodigoBarra(["111", "222"]);
          expect(e.veredito, isA<ScannerVeredictoAmbiguidadeNoFrame>());
          avancar(800);
          e.registrarCodigoBarra(["111"]);
          expect(
            e.registrarCodigoBarra(["111"]),
            isA<ScannerVeredictoConfiavel>(),
          );
        },
      );
    });

    test(
      "reiniciar volta para Aguardando e zera as duas fontes, inclusive "
      "depois de Confiavel",
      () {
        final e = criar();
        e.registrarCodigoBarra(["123"]);
        e.registrarCodigoBarra(["123"]);
        expect(e.veredito, isA<ScannerVeredictoConfiavel>());

        e.reiniciar();
        expect(e.veredito, isA<ScannerVeredictoAguardando>());

        expect(
          e.registrarCodigoBarra(["123"]),
          isA<ScannerVeredictoAguardando>(),
        );
      },
    );

    test("sem relogio injetado usa o relogio real e funciona", () {
      final e = ScannerEstabilizadorLeitura();
      e.registrarCodigoBarra(["123"]);
      expect(
        e.registrarCodigoBarra(["123"]),
        isA<ScannerVeredictoConfiavel>(),
      );
    });
  });
}
