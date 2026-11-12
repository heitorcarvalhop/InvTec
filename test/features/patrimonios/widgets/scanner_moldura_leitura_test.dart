import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:invtec/features/patrimonios/presentation/widgets/scanner_moldura_leitura.dart";

void main() {
  testWidgets(
    "aplica a cor e a opacidade informadas na borda, e nunca intercepta "
    "toques (IgnorePointer)",
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ScannerMolduraLeitura(cor: Colors.red, opacidade: 1),
          ),
        ),
      );

      expect(
        find.byWidgetPredicate((w) => w is IgnorePointer && w.ignoring),
        findsOneWidget,
      );
      final decoratedBox = tester.widget<DecoratedBox>(
        find.byType(DecoratedBox),
      );
      final decoration = decoratedBox.decoration as BoxDecoration;
      final border = decoration.border as Border;
      expect(border.top.color, Colors.red.withValues(alpha: 1));
    },
  );

  testWidgets(
    "opacidade reduzida aplica alpha reduzido na cor da borda",
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ScannerMolduraLeitura(cor: Colors.blue, opacidade: 0.35),
          ),
        ),
      );

      final decoratedBox = tester.widget<DecoratedBox>(
        find.byType(DecoratedBox),
      );
      final decoration = decoratedBox.decoration as BoxDecoration;
      final border = decoration.border as Border;
      expect(border.top.color, Colors.blue.withValues(alpha: 0.35));
    },
  );
}
