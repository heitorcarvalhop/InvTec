import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/widgets/setor_selector_field.dart';
import 'package:invtec/features/setores/domain/setor.dart';

Setor _s(String id, String nome, {String? sigla}) => Setor(
  id: id,
  nome: nome,
  sigla: sigla,
  ativo: true,
  criadoEm: DateTime(2026),
);

final _setores = [
  _s('1', 'Gerência de Tecnologia da Informação', sigla: 'GETEC'),
  _s('2', 'Gerência de Pós-Venda', sigla: 'GEPOS'),
  _s('3', 'Unidade Sem Sigla Cadastrada'),
  _s(
    '4',
    'Gerência Extremamente Longa de Planejamento Estratégico e Orçamento '
        'Institucional da Secretaria Executiva',
    sigla: 'GEPLAN',
  ),
  _s('5', 'Outra Gerência A', sigla: 'DUP'),
  _s('6', 'Outra Gerência B', sigla: 'DUP'),
];

Future<void> _pump(
  WidgetTester tester, {
  String? value,
  required ValueChanged<String> onChanged,
  Size size = const Size(400, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: SetorSelectorField(
            key: const Key('campo'),
            setores: _setores,
            value: value,
            onChanged: onChanged,
            label: 'Nova gerência *',
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('helpers', () {
    test('setorSiglaENome usa sigla real e cai para o nome sem sigla', () {
      expect(
        setorSiglaENome(_setores[0]),
        'GETEC — Gerência de Tecnologia da Informação',
      );
      expect(setorSiglaENome(_setores[2]), 'Unidade Sem Sigla Cadastrada');
    });

    test('filtrarSetores ignora caixa e acentos, por sigla ou nome', () {
      expect(filtrarSetores(_setores, 'getec').map((s) => s.id), ['1']);
      expect(filtrarSetores(_setores, 'POS-VENDA').map((s) => s.id), ['2']);
      expect(filtrarSetores(_setores, 'pós-venda').map((s) => s.id), ['2']);
      expect(filtrarSetores(_setores, 'gerencia de tecnologia').length, 1);
      expect(filtrarSetores(_setores, '').length, _setores.length);
    });

    test('siglas duplicadas são desambiguadas no campo fechado', () {
      expect(setorRotuloFechado(_setores[0], _setores), 'GETEC');
      expect(
        setorRotuloFechado(_setores[4], _setores),
        'DUP — Outra Gerência A',
      );
    });
  });

  testWidgets('campo fechado mostra só a sigla', (tester) async {
    await _pump(tester, value: '1', onChanged: (_) {});
    expect(find.text('GETEC'), findsOneWidget);
    expect(find.textContaining('Tecnologia'), findsNothing);
  });

  testWidgets('campo fechado sem sigla mostra o nome completo', (tester) async {
    await _pump(tester, value: '3', onChanged: (_) {});
    expect(find.text('Unidade Sem Sigla Cadastrada'), findsOneWidget);
  });

  testWidgets('lista aberta mostra sigla + nome; seleção devolve o UUID', (
    tester,
  ) async {
    String? escolhido;
    await _pump(tester, onChanged: (id) => escolhido = id);
    await tester.tap(find.byKey(const Key('campo')));
    await tester.pumpAndSettle();

    expect(find.text('GETEC'), findsOneWidget);
    expect(find.text('Gerência de Tecnologia da Informação'), findsOneWidget);
    // Nome muito longo não é cortado com reticências: quebra em linhas.
    expect(find.textContaining('Secretaria Executiva'), findsOneWidget);

    await tester.tap(find.byKey(const Key('setor-opcao-2')));
    await tester.pumpAndSettle();
    expect(escolhido, '2');
  });

  testWidgets('pesquisa por sigla e por nome (sem acento/caixa)', (
    tester,
  ) async {
    await _pump(tester, onChanged: (_) {});
    await tester.tap(find.byKey(const Key('campo')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('setor-selector-busca')), 'gepos');
    await tester.pump();
    expect(find.byKey(const Key('setor-opcao-2')), findsOneWidget);
    expect(find.byKey(const Key('setor-opcao-1')), findsNothing);

    await tester.enterText(find.byKey(const Key('setor-selector-busca')), 'POS VENDA');
    await tester.pump();
    expect(find.byKey(const Key('setor-selector-vazio')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('setor-selector-busca')), 'pós-venda');
    await tester.pump();
    expect(find.byKey(const Key('setor-opcao-2')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('setor-selector-busca')), 'sem sigla');
    await tester.pump();
    expect(find.byKey(const Key('setor-opcao-3')), findsOneWidget);
  });

  testWidgets('siglas duplicadas: lista mostra os dois nomes', (tester) async {
    await _pump(tester, onChanged: (_) {});
    await tester.tap(find.byKey(const Key('campo')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('setor-selector-busca')), 'dup');
    await tester.pump();
    expect(find.text('Outra Gerência A'), findsOneWidget);
    expect(find.text('Outra Gerência B'), findsOneWidget);
  });

  testWidgets('layout Windows (largo): folha limitada e sem overflow', (
    tester,
  ) async {
    await _pump(
      tester,
      onChanged: (_) {},
      size: const Size(1400, 900),
    );
    await tester.tap(find.byKey(const Key('campo')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final folha = tester.getSize(find.byKey(const Key('setor-selector-busca')));
    expect(folha.width, lessThanOrEqualTo(560));
    expect(folha.height, lessThan(900));
  });

  testWidgets('celular pequeno com teclado: sem overflow', (tester) async {
    await _pump(tester, onChanged: (_) {}, size: const Size(360, 640));
    await tester.tap(find.byKey(const Key('campo')));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
