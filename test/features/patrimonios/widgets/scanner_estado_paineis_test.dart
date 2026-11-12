import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:invtec/features/patrimonios/presentation/widgets/scanner_estado_paineis.dart";

Widget _comMaterialApp(Widget child) {
  return MaterialApp(home: Scaffold(body: child));
}

void main() {
  group("AvisoAmbiguidadeNoFrame", () {
    testWidgets(
      "mostra o aviso de reenquadrar a etiqueta, sem nenhum botao de acao "
      "(estado nao bloqueante)",
      (tester) async {
        await tester.pumpWidget(_comMaterialApp(const AvisoAmbiguidadeNoFrame()));

        expect(
          find.textContaining("Mais de um código ou número visível"),
          findsOneWidget,
        );
        expect(find.byType(FilledButton), findsNothing);
        expect(find.byType(OutlinedButton), findsNothing);
      },
    );
  });

  group("PainelConsultandoPatrimonio", () {
    testWidgets(
      "mostra o indicador de progresso e o texto Consultando patrimonio",
      (tester) async {
        await tester.pumpWidget(
          _comMaterialApp(const PainelConsultandoPatrimonio()),
        );

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text("Consultando patrimônio..."), findsOneWidget);
      },
    );
  });

  group("PainelConfirmacaoVisual", () {
    testWidgets(
      "mostra o valor lido e os dois botoes de confirmacao, disparando o "
      "callback correto para cada um",
      (tester) async {
        var confirmou = false;
        var rejeitou = false;
        await tester.pumpWidget(
          _comMaterialApp(
            PainelConfirmacaoVisual(
              valorLido: "3583777",
              onConfirmar: () => confirmou = true,
              onRejeitar: () => rejeitou = true,
            ),
          ),
        );

        expect(find.text("3583777"), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, "Sim, é esse número"),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(OutlinedButton, "Não, tentar de novo"),
          findsOneWidget,
        );

        await tester.tap(find.widgetWithText(FilledButton, "Sim, é esse número"));
        expect(confirmou, isTrue);
        expect(rejeitou, isFalse);

        await tester.tap(
          find.widgetWithText(OutlinedButton, "Não, tentar de novo"),
        );
        expect(rejeitou, isTrue);
      },
    );
  });

  group("PainelDivergencia", () {
    testWidgets(
      "mostra os dois valores divergentes e os tres botoes de acao, cada "
      "um disparando o callback correto com o valor correto",
      (tester) async {
        String? usadoCodigoBarras;
        String? usadoOcr;
        var tentouNovamente = false;
        await tester.pumpWidget(
          _comMaterialApp(
            PainelDivergencia(
              codigoBarraBruto: "3583770",
              ocrBruto: "358377O",
              onTentarNovamente: () => tentouNovamente = true,
              onUsarCodigoBarras: (v) => usadoCodigoBarras = v,
              onUsarOcr: (v) => usadoOcr = v,
            ),
          ),
        );

        expect(find.textContaining("3583770"), findsOneWidget);
        expect(find.textContaining("358377O"), findsOneWidget);

        await tester.tap(
          find.widgetWithText(OutlinedButton, "Usar código de barras"),
        );
        expect(usadoCodigoBarras, "3583770");
        expect(usadoOcr, isNull);

        await tester.tap(
          find.widgetWithText(OutlinedButton, "Usar número impresso"),
        );
        expect(usadoOcr, "358377O");

        await tester.tap(find.widgetWithText(OutlinedButton, "Tentar novamente"));
        expect(tentouNovamente, isTrue);
      },
    );
  });
}
