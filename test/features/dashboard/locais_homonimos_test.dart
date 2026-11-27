import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/theme/app_theme.dart';
import 'package:invtec/features/dashboard/data/dashboard_repository_supabase.dart';
import 'package:invtec/features/dashboard/domain/categoria_contagem.dart';
import 'package:invtec/features/dashboard/presentation/widgets/top_localizacoes_card.dart';

/// Linha como o PostgREST devolve `patrimonios` com os embeds do Dashboard.
Map<String, dynamic> _linha({
  required String setorId,
  required String localId,
  required String localNome,
  required String? setorPaiSigla,
  String setorPaiNome = 'Setor pai',
}) => {
  'setor_atual_id': setorId,
  'setores': {'nome': 'Setor $setorId', 'sigla': setorId.toUpperCase()},
  'tipo_id': 't1',
  'tipos_patrimonio': {'nome': 'Mobiliário'},
  'localizacao_atual_id': localId,
  'localizacoes': {
    'nome': localNome,
    'setores': {'nome': setorPaiNome, 'sigla': setorPaiSigla},
  },
};

void main() {
  group('agregarDistribuicoes — locais homônimos', () {
    test(
      'mesmo nome em setores diferentes = locais distintos (agrupa por id)',
      () {
        const nome = 'SEDE - PARQUE AMAZÔNIA - PISO I';
        final rows = [
          for (var i = 0; i < 3; i++)
            _linha(
              setorId: 'gelog',
              localId: 'l-gelog',
              localNome: nome,
              setorPaiSigla: 'GELOG',
            ),
          for (var i = 0; i < 2; i++)
            _linha(
              setorId: 'getec',
              localId: 'l-getec',
              localNome: nome,
              setorPaiSigla: 'GETEC',
            ),
        ];

        final d = agregarDistribuicoes(rows);

        // Duas entradas (não uma de 5), com a contagem de cada id preservada.
        expect(d.topLocalizacoes, hasLength(2));
        expect(d.topLocalizacoes.map((c) => c.nome), [nome, nome]);
        expect(d.topLocalizacoes.map((c) => c.quantidade), [3, 2]);
        // E distinguíveis pelo setor-pai.
        expect(d.topLocalizacoes.map((c) => c.subtitulo), ['GELOG', 'GETEC']);
        expect(d.topLocalizacoes.map((c) => c.id), ['l-gelog', 'l-getec']);
      },
    );

    test(
      'sem sigla usa o nome do setor-pai; sem setor-pai fica sem subtítulo',
      () {
        final d = agregarDistribuicoes([
          _linha(
            setorId: 'a',
            localId: 'l1',
            localNome: 'Sala 1',
            setorPaiSigla: null,
            setorPaiNome: 'Gerência de Tecnologia',
          ),
          {
            'setor_atual_id': 'a',
            'setores': {'nome': 'Setor a', 'sigla': 'A'},
            'tipo_id': 't1',
            'tipos_patrimonio': {'nome': 'Mobiliário'},
            'localizacao_atual_id': 'l2',
            'localizacoes': {'nome': 'Sala 2', 'setores': null},
          },
        ]);

        final porId = {for (final c in d.topLocalizacoes) c.id: c};
        expect(porId['l1']!.subtitulo, 'Gerência de Tecnologia');
        expect(porId['l2']!.subtitulo, isNull);
      },
    );

    test('setor e tipo continuam agrupados e o total considerado não muda', () {
      final d = agregarDistribuicoes([
        _linha(setorId: 'a', localId: 'l1', localNome: 'X', setorPaiSigla: 'A'),
        _linha(setorId: 'a', localId: 'l1', localNome: 'X', setorPaiSigla: 'A'),
        _linha(setorId: 'b', localId: 'l2', localNome: 'X', setorPaiSigla: 'B'),
      ]);

      expect(d.porSetor.map((c) => c.quantidade), [2, 1]);
      expect(d.porTipo.single.quantidade, 3);
      expect(d.totalConsiderado, 3);
    });
  });

  group('TopLocalizacoesCard', () {
    Future<void> montar(WidgetTester tester, List<CategoriaContagem> itens) {
      return tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(body: TopLocalizacoesCard(itens: itens)),
        ),
      );
    }

    testWidgets('mostra o setor-pai quando dois locais têm o mesmo nome', (
      tester,
    ) async {
      await montar(tester, const [
        CategoriaContagem(
          id: 'l1',
          nome: 'SEDE - PISO I',
          quantidade: 913,
          subtitulo: 'GELOG',
        ),
        CategoriaContagem(
          id: 'l2',
          nome: 'SEDE - PISO I',
          quantidade: 239,
          subtitulo: 'GETEC',
        ),
      ]);

      expect(find.text('SEDE - PISO I'), findsNWidgets(2));
      expect(find.text('GELOG'), findsOneWidget);
      expect(find.text('GETEC'), findsOneWidget);
      expect(find.text('913'), findsOneWidget);
      expect(find.text('239'), findsOneWidget);
    });

    testWidgets('sem subtítulo não renderiza linha extra', (tester) async {
      await montar(tester, const [
        CategoriaContagem(id: 'l1', nome: 'Sala 1', quantidade: 5),
      ]);

      expect(find.byKey(const ValueKey('local-subtitulo-l1')), findsNothing);
    });
  });
}
