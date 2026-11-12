import "dart:ui";

import "package:flutter_test/flutter_test.dart";
import "package:invtec/features/patrimonios/domain/patrimonio_ocr_service.dart";

void main() {
  group("ocrAreaLeituraRelativaParaPixels", () {
    test("converte coordenadas relativas 0..1 para pixels da imagem", () {
      final area = ocrAreaLeituraRelativaParaPixels(
        const Rect.fromLTWH(0.1, 0.2, 0.5, 0.25),
        larguraPx: 1000,
        alturaPx: 800,
      );
      expect(area.left, 100);
      expect(area.top, 160);
      expect(area.right, 600);
      expect(area.bottom, 360);
    });

    test("area relativa inteira (0,0,1,1) cobre toda a imagem", () {
      final area = ocrAreaLeituraRelativaParaPixels(
        const Rect.fromLTWH(0, 0, 1, 1),
        larguraPx: 300,
        alturaPx: 200,
      );
      expect(area, const Rect.fromLTWH(0, 0, 300, 200));
    });
  });

  group("ocrCaixaEstaDentroDaArea", () {
    const area = Rect.fromLTWH(100, 100, 200, 200);

    test("caixa totalmente dentro da area -> true", () {
      expect(
        ocrCaixaEstaDentroDaArea(const Rect.fromLTWH(120, 120, 50, 50), area),
        isTrue,
      );
    });

    test("caixa totalmente fora da area -> false", () {
      expect(
        ocrCaixaEstaDentroDaArea(const Rect.fromLTWH(0, 0, 50, 50), area),
        isFalse,
      );
    });

    test(
      "caixa com overlap de 50 porcento exatos da PROPRIA area (no limiar "
      "padrao) -> true",
      () {
        // caixa de 100x100 com metade (50x100) dentro da area.
        final caixa = Rect.fromLTWH(50, 100, 100, 100);
        expect(ocrCaixaEstaDentroDaArea(caixa, area), isTrue);
      },
    );

    test(
      "caixa com overlap abaixo do limiar minimo exigido -> false",
      () {
        // caixa de 100x100 com so 40x100 (40 porcento da PROPRIA caixa)
        // dentro da area -- abaixo do limiar padrao de 50 porcento.
        final caixa = Rect.fromLTWH(260, 100, 100, 100);
        expect(ocrCaixaEstaDentroDaArea(caixa, area), isFalse);
      },
    );

    test(
      "fracaoMinima customizada muda o limiar de aceitacao",
      () {
        // mesma caixa do teste anterior (40 porcento de overlap): rejeitada
        // no limiar padrao (50 porcento), aceita com um limiar mais baixo.
        final caixa = Rect.fromLTWH(260, 100, 100, 100);
        expect(
          ocrCaixaEstaDentroDaArea(caixa, area, fracaoMinima: 0.3),
          isTrue,
        );
      },
    );

    test("caixa com area zero (largura ou altura zero) -> false", () {
      expect(
        ocrCaixaEstaDentroDaArea(const Rect.fromLTWH(150, 150, 0, 50), area),
        isFalse,
      );
    });
  });

  group("ocrTextoPareceCandidatoTombamentoPlausivel", () {
    test("texto vazio nunca e plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel(""), isFalse);
    });

    test("texto com espaco (varias palavras) nunca e plausivel", () {
      expect(
        ocrTextoPareceCandidatoTombamentoPlausivel("Patrimonio 1234"),
        isFalse,
      );
    });

    test("texto que parece uma data dd/mm/aaaa nunca e plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("12/05/2026"), isFalse);
    });

    test("texto que parece uma data dd-mm-aaaa nunca e plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("12-05-2026"), isFalse);
    });

    test("texto que parece uma data aaaa-mm-dd nunca e plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("2026-05-12"), isFalse);
    });

    test(
      "texto que parece um numero decimal com virgula nunca e plausivel",
      () {
        expect(ocrTextoPareceCandidatoTombamentoPlausivel("12,34"), isFalse);
      },
    );

    test(
      "texto que parece um numero decimal com milhar e virgula nunca e "
      "plausivel",
      () {
        expect(
          ocrTextoPareceCandidatoTombamentoPlausivel("1.234,56"),
          isFalse,
        );
      },
    );

    test("texto so de zeros (somenteZeros) nunca e plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("0000000"), isFalse);
    });

    test("texto numerico plausivel (tombamento tipico) -> true", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("3583777"), isTrue);
    });

    test(
      "texto numerico com zeros a esquerda ainda e plausivel (a remocao "
      "de zeros e so na comparacao, nunca aqui)",
      () {
        expect(ocrTextoPareceCandidatoTombamentoPlausivel("03583777"), isTrue);
      },
    );

    test(
      "texto alfanumerico plausivel (tombamento legado tipo TI-769) -> true",
      () {
        expect(ocrTextoPareceCandidatoTombamentoPlausivel("TI-769"), isTrue);
      },
    );

    test("texto com apenas espacos nunca e plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("   "), isFalse);
    });

    test(
      "palavra so de letras nunca e plausivel (cabecalho/descricao, nao "
      "tombamento)",
      () {
        expect(ocrTextoPareceCandidatoTombamentoPlausivel("SEMAD"), isFalse);
        expect(ocrTextoPareceCandidatoTombamentoPlausivel("Mesa"), isFalse);
        expect(
          ocrTextoPareceCandidatoTombamentoPlausivel("Secretaria"),
          isFalse,
        );
      },
    );

    test("termo institucional nunca e plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("Goiás"), isFalse);
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("estado"), isFalse);
    });

    test("alfanumerico com digito continua plausivel", () {
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("TI-769"), isTrue);
      expect(ocrTextoPareceCandidatoTombamentoPlausivel("A1"), isTrue);
    });
  });

  group("ocrEhTermoInstitucional", () {
    test("ignora caixa e acento", () {
      expect(ocrEhTermoInstitucional("SEMAD"), isTrue);
      expect(ocrEhTermoInstitucional("semad"), isTrue);
      expect(ocrEhTermoInstitucional("Goiás"), isTrue);
      expect(ocrEhTermoInstitucional("GOIAS"), isTrue);
      expect(ocrEhTermoInstitucional("Patrimônio"), isTrue);
    });

    test("ignora pontuacao nas bordas", () {
      expect(ocrEhTermoInstitucional("Patrimônio:"), isTrue);
      expect(ocrEhTermoInstitucional("Nº"), isTrue);
      expect(ocrEhTermoInstitucional("N."), isTrue);
    });

    test("reconhece os termos esperados", () {
      for (final t in [
        "Secretaria",
        "Estado",
        "Governo",
        "de",
        "do",
        "da",
        "Tombamento",
      ]) {
        expect(ocrEhTermoInstitucional(t), isTrue, reason: t);
      }
    });

    test("numeros e tombamentos nao sao termo institucional", () {
      expect(ocrEhTermoInstitucional("03637097"), isFalse);
      expect(ocrEhTermoInstitucional("TI-769"), isFalse);
      expect(ocrEhTermoInstitucional("Mesa"), isFalse);
    });

    test("texto so de simbolos conta como ruido institucional", () {
      expect(ocrEhTermoInstitucional("--"), isTrue);
    });
  });

  group("ocrSemAcentoEmMinusculas", () {
    test("remove acentos e converte para minusculas", () {
      expect(ocrSemAcentoEmMinusculas("GoiÁs"), "goias");
      expect(ocrSemAcentoEmMinusculas("AÇÃO"), "acao");
    });
  });

  group("ocrExtrairCandidatosTombamentoDaLinha", () {
    test("numero sozinho e o candidato", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha("03637097"), ["03637097"]);
    });

    test("cabecalho e numero na mesma linha: so o numero", () {
      expect(
        ocrExtrairCandidatosTombamentoDaLinha("SEMAD 03637097"),
        ["03637097"],
      );
      expect(
        ocrExtrairCandidatosTombamentoDaLinha("  semad   03637097  "),
        ["03637097"],
      );
    });

    test("rotulo com pontuacao: Patrimonio: 03637097", () {
      expect(
        ocrExtrairCandidatosTombamentoDaLinha("Patrimônio: 03637097"),
        ["03637097"],
      );
    });

    test("so cabecalho gera lista vazia", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha("SEMAD"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("Secretaria"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("Estado de Goiás"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("Governo de Goiás"), isEmpty);
    });

    test("descricao com varias palavras uteis nao gera candidato", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha("Mesa 2 gavetas"), isEmpty);
    });

    test("linha vazia ou so simbolos gera lista vazia", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha(""), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("   "), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("- -"), isEmpty);
    });

    test("alfanumerico legado TI-769 e aceito", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha("TI-769"), ["TI-769"]);
      expect(ocrExtrairCandidatosTombamentoDaLinha("SEMAD TI-769"), ["TI-769"]);
    });

    test("datas e decimais sao rejeitados", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha("12/05/2026"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("2026-05-12"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("12,34"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("1.234,56"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("SEMAD 12/05/2026"), isEmpty);
    });

    test("so zeros e rejeitado", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha("0000000"), isEmpty);
    });

    test("palavra so de letras que nao e institucional nunca e tombamento", () {
      expect(ocrExtrairCandidatosTombamentoDaLinha("Mesa"), isEmpty);
      expect(ocrExtrairCandidatosTombamentoDaLinha("SEMAD Mesa"), isEmpty);
    });
  });
}
