import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/theme/app_theme.dart';
import 'package:invtec/core/widgets/texto_atomico.dart';
import 'package:invtec/features/inventario/presentation/widgets/inventario_comuns.dart';

Widget _app(Widget filho, {double largura = 320}) => MaterialApp(
  theme: AppTheme.light,
  home: Scaffold(
    body: Center(
      child: SizedBox(key: const Key('caixa'), width: largura, child: filho),
    ),
  ),
);

void main() {
  group('TextoAtomico: identificadores nunca são quebrados', () {
    for (final escala in [1.0, 1.5, 2.0]) {
      testWidgets('tombamento longo fica em UMA linha e dentro da largura (fonte ${escala}x)', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = escala;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        const id = '00000012345678901234567890';
        await tester.pumpWidget(_app(const TextoAtomico(id), largura: 120));
        expect(tester.takeException(), isNull);
        final texto = find.text(id);
        expect(texto, findsOneWidget, reason: 'valor íntegro, com zeros à esquerda');
        final rp = tester.renderObject<RenderParagraph>(find.descendant(of: texto, matching: find.byType(RichText)).first);
        expect(rp.size.height, lessThanOrEqualTo(rp.textScaler.scale(rp.text.style?.fontSize ?? 14) * 1.7), reason: 'uma única linha');
        expect(tester.getRect(texto).right, lessThanOrEqualTo(tester.getRect(find.byKey(const Key('caixa'))).right + 0.5));
      });
    }

    testWidgets('data e hora completas não quebram', (tester) async {
      await tester.pumpWidget(_app(const TextoAtomico('30/11/2026 13:22'), largura: 90));
      expect(tester.takeException(), isNull);
      expect(find.text('30/11/2026 13:22'), findsOneWidget);
    });
  });

  group('AvisoExpansivel', () {
    testWidgets('mostra só o resumo e expande/recolhe os detalhes sob demanda', (tester) async {
      await tester.pumpWidget(_app(const AvisoExpansivel(resumo: 'Resumo curto.', detalhes: 'Texto completo e detalhado.')));
      expect(find.text('Resumo curto.'), findsOneWidget);
      expect(find.byKey(const Key('aviso-detalhes')), findsNothing);
      await tester.tap(find.byKey(const Key('aviso-alternar')));
      await tester.pump();
      expect(find.text('Texto completo e detalhado.'), findsOneWidget);
      expect(find.text('Ocultar detalhes'), findsOneWidget);
      await tester.tap(find.byKey(const Key('aviso-alternar')));
      await tester.pump();
      expect(find.byKey(const Key('aviso-detalhes')), findsNothing);
    });

    testWidgets('botão de alternar tem alvo de toque de pelo menos 48 dp', (tester) async {
      await tester.pumpWidget(_app(const AvisoExpansivel(resumo: 'r', detalhes: 'd')));
      final r = tester.getRect(find.byKey(const Key('aviso-alternar')));
      expect(r.height, greaterThanOrEqualTo(48));
      expect(r.width, greaterThanOrEqualTo(48));
    });
  });

  group('CartaoRegistro', () {
    for (final (largura, escala) in [(260.0, 1.0), (300.0, 1.5), (360.0, 1.3), (412.0, 1.0)]) {
      testWidgets('identificador, situação e data sem overflow — ${largura.toInt()} dp, fonte ${escala}x', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = escala;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(_app(
          CartaoRegistro(
            titulo: '00045872',
            situacao: const Chip(label: Text('Aguardando envio')),
            dataHora: '30/11/2026 13:22',
            detalhes: const ['Notebook Dell Latitude 5440 com observação bastante longa para forçar quebra entre palavras'],
            acoes: [IconButton(onPressed: () {}, icon: const Icon(Icons.edit))],
          ),
          largura: largura,
        ));
        expect(tester.takeException(), isNull);
        expect(find.text('00045872'), findsOneWidget);
        expect(find.text('30/11/2026 13:22'), findsOneWidget);
        expect(tester.getRect(find.text('00045872')).right, lessThanOrEqualTo(tester.getRect(find.byKey(const Key('caixa'))).right + 0.5));
      });
    }
  });
}
