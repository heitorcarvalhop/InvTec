import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/widgets/setor_compact_text.dart';
import 'package:invtec/features/movimentacoes/domain/movimentacao.dart';
import 'package:invtec/features/movimentacoes/domain/movimentacao_listagem_item.dart';
import 'package:invtec/features/movimentacoes/presentation/widgets/movimentacao_cards_grid.dart';
import 'package:invtec/features/movimentacoes/presentation/widgets/movimentacao_detail_dialog.dart';
import 'package:invtec/features/movimentacoes/presentation/widgets/movimentacoes_desktop_table.dart';

/// Nomes de local e de setor na tela Movimentações:
/// - o cadastro permite o MESMO nome de local em gerências diferentes, então o
///   texto exibido precisa trazer a gerência dona ("NOME · GERÊNCIA");
/// - nome de setor sem sigla não pode ser cortado sem saída (quebra de linha
///   + tooltip com o nome completo).
const _local = 'SEDE - PARQUE AMAZÔNIA - PISO I';
const _setorSemSigla = 'COORDENAÇÃO DE UNIDADE DE CONSERVAÇÃO PARQUE ESTADUAL';

/// JSON como o PostgREST devolve a listagem, com o embed aninhado
/// `localizacoes(nome, setores(nome, sigla))`.
Map<String, dynamic> _json({
  Map<String, dynamic>? localizacaoOrigem,
  Map<String, dynamic>? localizacaoDestino,
}) => {
  'id': 'm1',
  'tipo': 'TRANSFERENCIA',
  'patrimonio_id': 'p1',
  'data_movimentacao': '2026-10-15T20:10:37.129575+00:00',
  'localizacao_origem': localizacaoOrigem,
  'localizacao_destino': localizacaoDestino,
};

Map<String, dynamic> _loc(String nome, {String? sigla, String? setorNome}) => {
  'nome': nome,
  'setores': {'nome': setorNome ?? 'Gerência $sigla', 'sigla': sigla},
};

MovimentacaoListagemItem _item({
  String? setorDestinoNome = _setorSemSigla,
  String? setorDestinoSigla,
  String? localizacaoOrigemNome,
  String? localizacaoOrigemUnidade,
  String? localizacaoDestinoNome,
  String? localizacaoDestinoUnidade,
}) => MovimentacaoListagemItem(
  id: 'm1',
  tipo: MovimentacaoTipo.transferencia,
  patrimonioId: 'p1',
  patrimonioNumero: '3583773',
  patrimonioTipoNome: 'Equipamento de Rede',
  setorOrigemNome: 'Gerência de Tecnologia',
  setorOrigemSigla: 'GETEC',
  setorDestinoNome: setorDestinoNome,
  setorDestinoSigla: setorDestinoSigla,
  localizacaoOrigemNome: localizacaoOrigemNome,
  localizacaoOrigemUnidade: localizacaoOrigemUnidade,
  localizacaoDestinoNome: localizacaoDestinoNome,
  localizacaoDestinoUnidade: localizacaoDestinoUnidade,
  dataMovimentacao: DateTime(2026, 10, 15, 17, 10),
);

void _tamanho(WidgetTester tester, Size tamanho) {
  tester.view.physicalSize = tamanho;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _tabela(WidgetTester tester, MovimentacaoListagemItem item, {Size tamanho = const Size(1280, 720)}) async {
  _tamanho(tester, tamanho);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MovimentacoesDesktopTable(itens: [item], onVisualizar: (_) {}),
        ),
      ),
    ),
  );
}

void main() {
  group('MovimentacaoListagemItem — gerência do local', () {
    test('fromJson lê a gerência dona de cada localização (sigla, ou nome sem sigla)', () {
      final item = MovimentacaoListagemItem.fromJson(
        _json(
          localizacaoOrigem: _loc(_local, sigla: 'GELOG'),
          localizacaoDestino: _loc(_local, setorNome: 'Gerência de Tecnologia'),
        ),
      );

      expect(item.localizacaoOrigemRotulo, '$_local · GELOG');
      expect(item.localizacaoDestinoRotulo, '$_local · Gerência de Tecnologia');
    });

    test('dois locais homônimos de gerências diferentes geram rótulos diferentes', () {
      final a = MovimentacaoListagemItem.fromJson(_json(localizacaoDestino: _loc(_local, sigla: 'GELOG')));
      final b = MovimentacaoListagemItem.fromJson(_json(localizacaoDestino: _loc(_local, sigla: 'GETEC')));

      expect(a.localizacaoDestinoNome, b.localizacaoDestinoNome);
      expect(a.localizacaoDestinoRotulo, isNot(b.localizacaoDestinoRotulo));
    });

    test('sem a gerência (embed ausente) o rótulo é só o nome; sem local é null', () {
      final semGerencia = MovimentacaoListagemItem.fromJson(
        _json(localizacaoDestino: {'nome': 'Sala 1', 'setores': null}),
      );
      final semLocal = MovimentacaoListagemItem.fromJson(_json());

      expect(semGerencia.localizacaoDestinoRotulo, 'Sala 1');
      expect(semLocal.localizacaoDestinoRotulo, isNull);
      expect(semLocal.localizacaoOrigemRotulo, isNull);
    });
  });

  group('MovimentacaoDetailDialog — locais homônimos', () {
    Future<void> abrir(WidgetTester tester, MovimentacaoListagemItem item) async {
      _tamanho(tester, const Size(1100, 800));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: MovimentacaoDetailDialog(item: item))));
      await tester.pumpAndSettle();
    }

    testWidgets('origem e destino com o mesmo nome em gerências diferentes NÃO viram um texto só', (tester) async {
      await abrir(
        tester,
        _item(
          localizacaoOrigemNome: _local,
          localizacaoOrigemUnidade: 'GELOG',
          localizacaoDestinoNome: _local,
          localizacaoDestinoUnidade: 'GETEC',
        ),
      );

      expect(find.text('$_local · GELOG → $_local · GETEC'), findsOneWidget);
    });

    testWidgets('mostra a gerência dona do local', (tester) async {
      await abrir(tester, _item(localizacaoDestinoNome: _local, localizacaoDestinoUnidade: 'GETEC'));

      expect(find.text('$_local · GETEC'), findsOneWidget);
    });
  });

  group('MovimentacaoCard — localização', () {
    testWidgets('mostra o local com a gerência e o nome completo por tooltip', (tester) async {
      _tamanho(tester, const Size(1280, 720));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MovimentacaoCardsGrid(
              itens: [_item(localizacaoDestinoNome: _local, localizacaoDestinoUnidade: 'GETEC')],
              onVisualizar: (_) {},
            ),
          ),
        ),
      );

      final texto = find.byKey(const ValueKey('movimentacao-card-localizacao'));
      expect(tester.widget<Text>(texto).data, '$_local · GETEC');
      expect(find.byTooltip('$_local · GETEC'), findsOneWidget);
    });

    testWidgets('setor sem sigla: nome completo por tooltip e linha não é cortada em 1 linha', (tester) async {
      _tamanho(tester, const Size(1280, 720));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MovimentacaoCardsGrid(itens: [_item()], onVisualizar: (_) {}),
          ),
        ),
      );

      expect(find.byTooltip(_setorSemSigla), findsOneWidget);
    });
  });

  group('MovimentacoesDesktopTable — nomes longos e locais', () {
    testWidgets('setor sem sigla: nome completo por tooltip (antes o corte era irrecuperável)', (tester) async {
      await _tabela(tester, _item());

      expect(find.byTooltip(_setorSemSigla), findsOneWidget);
      expect(find.text(_setorSemSigla), findsOneWidget, reason: 'o texto contém o nome inteiro (quebra, não perda)');
    });

    testWidgets('setor com sigla continua mostrando a sigla com tooltip do nome', (tester) async {
      await _tabela(tester, _item(setorDestinoSigla: 'CUC'));

      expect(find.text('CUC'), findsOneWidget);
      expect(find.byTooltip(_setorSemSigla), findsOneWidget);
    });

    testWidgets('mostra a localização com a gerência logo abaixo do destino', (tester) async {
      await _tabela(tester, _item(localizacaoDestinoNome: _local, localizacaoDestinoUnidade: 'GETEC'));

      final texto = find.byKey(const ValueKey('movimentacao-localizacao'));
      expect(tester.widget<Text>(texto).data, '$_local · GETEC');
      expect(find.byTooltip('$_local · GETEC'), findsOneWidget);
    });

    testWidgets('sem localização não há linha extra', (tester) async {
      await _tabela(tester, _item());

      expect(find.byKey(const ValueKey('movimentacao-localizacao')), findsNothing);
    });

    for (final largura in [560.0, 760.0, 1024.0, 1440.0]) {
      testWidgets('larguras variadas ($largura px): nomes longos e local não estouram o layout', (tester) async {
        await _tabela(
          tester,
          _item(
            localizacaoOrigemNome: _local,
            localizacaoOrigemUnidade: 'GELOG',
            localizacaoDestinoNome: _local,
            localizacaoDestinoUnidade: 'GETEC',
          ),
          tamanho: Size(largura, 720),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SetorCompactText.tooltipSempre', () {
    Future<void> montar(WidgetTester tester, {required bool sempre, String? sigla}) {
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SetorCompactText(nome: _setorSemSigla, sigla: sigla, tooltipSempre: sempre),
          ),
        ),
      );
    }

    testWidgets('padrão: sem sigla não há tooltip redundante', (tester) async {
      await montar(tester, sempre: false);
      expect(find.byType(Tooltip), findsNothing);
    });

    testWidgets('tooltipSempre: sem sigla mostra o nome completo por tooltip', (tester) async {
      await montar(tester, sempre: true);
      expect(find.byTooltip(_setorSemSigla), findsOneWidget);
    });

    testWidgets('sem nome nenhum não cria tooltip vazio', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SetorCompactText(nome: null, tooltipSempre: true),
          ),
        ),
      );
      expect(find.byType(Tooltip), findsNothing);
      expect(find.text('—'), findsOneWidget);
    });
  });
}
