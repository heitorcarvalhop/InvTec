import "dart:io";
import "dart:typed_data";
import "dart:ui";

import "package:flutter_test/flutter_test.dart";
import "package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart";
import "package:invtec/features/patrimonios/data/patrimonio_ocr_service_mlkit.dart";

TextLine _linha(String texto, Rect caixa) {
  return TextLine(
    text: texto,
    elements: const [],
    boundingBox: caixa,
    recognizedLanguages: const [],
    cornerPoints: const [],
    confidence: null,
    angle: null,
  );
}

TextBlock _bloco(List<TextLine> linhas, Rect caixa) {
  return TextBlock(
    text: linhas.map((l) => l.text).join("\n"),
    lines: linhas,
    boundingBox: caixa,
    recognizedLanguages: const [],
    cornerPoints: const [],
  );
}

void main() {
  group("PatrimonioOcrServiceMlkit", () {
    late Directory diretorioTemp;

    setUp(() async {
      diretorioTemp = await Directory.systemTemp.createTemp(
        "patrimonio_ocr_service_mlkit_test_",
      );
    });

    tearDown(() async {
      if (await diretorioTemp.exists()) {
        await diretorioTemp.delete(recursive: true);
      }
    });

    const areaLeitura = Rect.fromLTWH(0, 0.33, 1, 0.33);

    PatrimonioOcrServiceMlkit criarServico(
      Future<RecognizedText> Function(InputImage) processarImagem,
    ) {
      return PatrimonioOcrServiceMlkit(
        processarImagem: processarImagem,
        obterDiretorioTemporario: () async => diretorioTemp,
      );
    }

    test(
      "texto dentro da area de leitura e plausivel -> devolvido como "
      "candidato",
      () async {
        final servico = criarServico((imagem) async {
          return RecognizedText(
            text: "3583777",
            blocks: [
              _bloco(
                [_linha("3583777", const Rect.fromLTWH(10, 40, 80, 20))],
                const Rect.fromLTWH(10, 40, 80, 20),
              ),
            ],
          );
        });

        final candidatos = await servico.reconhecerCandidatosTombamento(
          imagemPng: Uint8List(0),
          larguraPx: 100,
          alturaPx: 100,
          areaLeituraRelativa: areaLeitura,
        );

        expect(candidatos, ["3583777"]);
      },
    );

    test(
      "texto FORA da area de leitura (outra etiqueta/numero de serie no "
      "mesmo quadro) e descartado como ruido",
      () async {
        final servico = criarServico((imagem) async {
          return RecognizedText(
            text: "999999",
            blocks: [
              _bloco(
                [_linha("999999", const Rect.fromLTWH(10, 0, 80, 10))],
                const Rect.fromLTWH(10, 0, 80, 10),
              ),
            ],
          );
        });

        final candidatos = await servico.reconhecerCandidatosTombamento(
          imagemPng: Uint8List(0),
          larguraPx: 100,
          alturaPx: 100,
          areaLeituraRelativa: areaLeitura,
        );

        expect(candidatos, isEmpty);
      },
    );

    test(
      "texto dentro da area mas que parece ruido (data) nunca e devolvido "
      "como candidato",
      () async {
        final servico = criarServico((imagem) async {
          return RecognizedText(
            text: "12/05/2026",
            blocks: [
              _bloco(
                [_linha("12/05/2026", const Rect.fromLTWH(10, 40, 80, 20))],
                const Rect.fromLTWH(10, 40, 80, 20),
              ),
            ],
          );
        });

        final candidatos = await servico.reconhecerCandidatosTombamento(
          imagemPng: Uint8List(0),
          larguraPx: 100,
          alturaPx: 100,
          areaLeituraRelativa: areaLeitura,
        );

        expect(candidatos, isEmpty);
      },
    );

    test("nenhum bloco reconhecido -> lista vazia", () async {
      final servico = criarServico((imagem) async {
        return RecognizedText(text: "", blocks: const []);
      });

      final candidatos = await servico.reconhecerCandidatosTombamento(
        imagemPng: Uint8List(0),
        larguraPx: 100,
        alturaPx: 100,
        areaLeituraRelativa: areaLeitura,
      );

      expect(candidatos, isEmpty);
    });

    test(
      "multiplos textos plausiveis e DISTINTOS dentro da area sao TODOS "
      "devolvidos (ambiguidade e decidida por quem chama, nunca aqui)",
      () async {
        final servico = criarServico((imagem) async {
          return RecognizedText(
            text: "111\n222",
            blocks: [
              _bloco(
                [
                  _linha("111", const Rect.fromLTWH(10, 35, 30, 10)),
                  _linha("222", const Rect.fromLTWH(50, 35, 30, 10)),
                ],
                const Rect.fromLTWH(10, 35, 70, 10),
              ),
            ],
          );
        });

        final candidatos = await servico.reconhecerCandidatosTombamento(
          imagemPng: Uint8List(0),
          larguraPx: 100,
          alturaPx: 100,
          areaLeituraRelativa: areaLeitura,
        );

        expect(candidatos, containsAll(["111", "222"]));
        expect(candidatos.length, 2);
      },
    );

    test(
      "o mesmo texto repetido em mais de uma linha dentro da area conta "
      "UMA UNICA VEZ na lista de candidatos",
      () async {
        final servico = criarServico((imagem) async {
          return RecognizedText(
            text: "3583777\n3583777",
            blocks: [
              _bloco(
                [
                  _linha("3583777", const Rect.fromLTWH(10, 34, 80, 8)),
                  _linha("3583777", const Rect.fromLTWH(10, 44, 80, 8)),
                ],
                const Rect.fromLTWH(10, 34, 80, 18),
              ),
            ],
          );
        });

        final candidatos = await servico.reconhecerCandidatosTombamento(
          imagemPng: Uint8List(0),
          larguraPx: 100,
          alturaPx: 100,
          areaLeituraRelativa: areaLeitura,
        );

        expect(candidatos, ["3583777"]);
      },
    );

    Future<List<String>> ler(List<String> linhas) {
      final servico = criarServico((imagem) async {
        final caixas = <TextLine>[];
        for (var i = 0; i < linhas.length; i++) {
          caixas.add(
            _linha(linhas[i], Rect.fromLTWH(10, 34.0 + i * 8, 80, 6)),
          );
        }
        return RecognizedText(
          text: linhas.join(" "),
          blocks: [_bloco(caixas, const Rect.fromLTWH(10, 34, 80, 30))],
        );
      });
      return servico.reconhecerCandidatosTombamento(
        imagemPng: Uint8List(0),
        larguraPx: 100,
        alturaPx: 100,
        areaLeituraRelativa: areaLeitura,
      );
    }

    test(
      "SEMAD e 03637097 em duas linhas: um unico tombamento, sem "
      "ambiguidade",
      () async {
        expect(await ler(["SEMAD", "03637097"]), ["03637097"]);
      },
    );

    test(
      "SEMAD 03637097 na mesma linha: um unico tombamento",
      () async {
        expect(await ler(["SEMAD 03637097"]), ["03637097"]);
      },
    );

    test(
      "cabecalho institucional (SEMAD, Estado de Goias) isolado nunca "
      "gera candidato",
      () async {
        expect(await ler(["SEMAD"]), isEmpty);
        expect(await ler(["Estado de Goiás", "Secretaria"]), isEmpty);
      },
    );

    test(
      "o mesmo tombamento com e sem zeros a esquerda conta UMA unica vez",
      () async {
        expect(await ler(["03637097", "3637097"]), ["03637097"]);
        expect(await ler(["SEMAD 3637097", "03637097"]), ["3637097"]);
      },
    );

    test(
      "duas etiquetas realmente distintas no mesmo quadro continuam "
      "devolvendo os dois candidatos (ambiguidade preservada)",
      () async {
        expect(
          await ler(["SEMAD", "03637097", "4455667"]),
          ["03637097", "4455667"],
        );
      },
    );

    test("descricao com numero (Mesa 2 gavetas) nao gera candidato", () async {
      expect(await ler(["Mesa 2 gavetas"]), isEmpty);
    });

    test("alfanumerico legado TI-769 continua sendo candidato", () async {
      expect(await ler(["SEMAD", "TI-769"]), ["TI-769"]);
    });

    test(
      "a imagem recebida e escrita em um arquivo temporario que e SEMPRE "
      "apagado depois do processamento (mesmo em caso de sucesso)",
      () async {
        String? caminhoCapturado;
        final servico = criarServico((imagem) async {
          caminhoCapturado = imagem.filePath;
          return RecognizedText(text: "", blocks: const []);
        });

        await servico.reconhecerCandidatosTombamento(
          imagemPng: Uint8List.fromList([1, 2, 3]),
          larguraPx: 10,
          alturaPx: 10,
          areaLeituraRelativa: areaLeitura,
        );

        expect(caminhoCapturado, isNotNull);
        expect(await File(caminhoCapturado!).exists(), isFalse);
      },
    );

    test(
      "o arquivo temporario e apagado mesmo quando processarImagem lanca "
      "uma excecao",
      () async {
        String? caminhoCapturado;
        final servico = criarServico((imagem) async {
          caminhoCapturado = imagem.filePath;
          throw Exception("falha simulada do ML Kit");
        });

        await expectLater(
          servico.reconhecerCandidatosTombamento(
            imagemPng: Uint8List.fromList([1, 2, 3]),
            larguraPx: 10,
            alturaPx: 10,
            areaLeituraRelativa: areaLeitura,
          ),
          throwsException,
        );

        expect(caminhoCapturado, isNotNull);
        expect(await File(caminhoCapturado!).exists(), isFalse);
      },
    );

    test(
      "dispose nunca fecha nenhum TextRecognizer quando processarImagem "
      "foi injetado (nenhuma instancia real criada)",
      () async {
        final servico = criarServico((imagem) async {
          return RecognizedText(text: "", blocks: const []);
        });
        await servico.dispose();
      },
    );
  });
}
