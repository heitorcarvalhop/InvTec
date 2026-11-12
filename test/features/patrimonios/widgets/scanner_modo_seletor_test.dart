import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:invtec/features/patrimonios/domain/scanner_leitura_orquestrador.dart";
import "package:invtec/features/patrimonios/presentation/widgets/scanner_modo_seletor.dart";

void main() {
  testWidgets(
    "mostra os tres chips com os rotulos esperados e marca o modo "
    "selecionado como selecionado",
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ScannerModoSeletor(
              modoSelecionado: ScannerModoLeitura.automatico,
              onModoSelecionado: (_) {},
            ),
          ),
        ),
      );

      expect(find.text("Automático"), findsOneWidget);
      expect(find.text("Código de barras"), findsOneWidget);
      expect(find.text("Número impresso"), findsOneWidget);

      final chipAutomatico = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, "Automático"),
      );
      expect(chipAutomatico.selected, isTrue);

      final chipCodigo = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, "Código de barras"),
      );
      expect(chipCodigo.selected, isFalse);
    },
  );

  testWidgets(
    "tocar em um chip chama onModoSelecionado com o modo correto",
    (tester) async {
      ScannerModoLeitura? selecionado;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ScannerModoSeletor(
              modoSelecionado: ScannerModoLeitura.automatico,
              onModoSelecionado: (modo) => selecionado = modo,
            ),
          ),
        ),
      );

      await tester.tap(find.text("Número impresso"));
      expect(selecionado, ScannerModoLeitura.numero);

      await tester.tap(find.text("Código de barras"));
      expect(selecionado, ScannerModoLeitura.codigoBarras);
    },
  );
}
