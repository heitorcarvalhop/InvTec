import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/movimentacoes/data/movimentacao_repository_supabase.dart';
import 'package:invtec/features/movimentacoes/domain/evento_historico_patrimonio.dart';
import 'package:invtec/features/movimentacoes/domain/movimentacao.dart';
import 'package:invtec/features/movimentacoes/domain/movimentacao_historico_item.dart';
import 'package:invtec/features/movimentacoes/presentation/movimentacao_historico_providers.dart';
import 'package:invtec/features/movimentacoes/presentation/widgets/patrimonio_historico_unificado_timeline.dart';
import 'package:invtec/features/patrimonios/ajuste_direto/domain/ajuste_direto_patrimonio.dart';
import 'package:invtec/features/patrimonios/data/patrimonio_repository_supabase.dart';

import '../patrimonios/fake_patrimonio_repository.dart';
import 'fake_movimentacao_repository.dart';

/// Cobertura da timeline UNIFICADA de histórico de um patrimônio (feature
/// "Ajuste Direto de Patrimônio"): mescla movimentações normais (ciclo de
/// movimentação/aceite/SEI, via [MovimentacaoRepository]) com ajustes
/// diretos administrativos de setor/localização (via
/// `PatrimonioRepository.buscarAjustesDiretosPorPatrimonio`), que nunca
/// passam por esse ciclo e nunca gravam em `movimentacoes`.
void main() {
  MovimentacaoHistoricoItem movimentacao(
    String id, {
    required DateTime data,
    MovimentacaoTipo tipo = MovimentacaoTipo.transferencia,
  }) {
    return MovimentacaoHistoricoItem(
      id: id,
      tipo: tipo,
      setorOrigemNome: 'Setor Origem',
      setorDestinoNome: 'Setor Destino',
      dataMovimentacao: data,
    );
  }

  AjusteDiretoPatrimonio ajuste(
    String patrimonioId, {
    required DateTime realizadoEm,
    String? observacao,
  }) {
    return AjusteDiretoPatrimonio(
      patrimonioId: patrimonioId,
      numeroPatrimonioSnapshot: '000123',
      realizadoPor: 'admin-uuid-1',
      realizadoEm: realizadoEm,
      setorAnteriorId: 'setor-a',
      setorAnteriorNome: 'Setor Antigo',
      setorNovoId: 'setor-b',
      setorNovoNome: 'Setor Novo',
      localizacaoAnteriorId: null,
      localizacaoAnteriorNome: null,
      localizacaoNovoId: 'loc-1',
      localizacaoNovoNome: 'Sala 101',
      observacao: observacao,
    );
  }

  group('mesclarHistoricoPatrimonio (função pura)', () {
    test('entrelaça movimentações e ajustes diretos por data, mais recente primeiro', () {
      final mov1 = movimentacao('mov-1', data: DateTime(2026, 1, 10));
      final mov2 = movimentacao('mov-2', data: DateTime(2026, 1, 5));
      final ajuste1 = ajuste('p1', realizadoEm: DateTime(2026, 1, 8));
      final ajuste2 = ajuste('p1', realizadoEm: DateTime(2026, 1, 1));

      final resultado = mesclarHistoricoPatrimonio(
        movimentacoes: [mov1, mov2],
        ajustesDiretos: [ajuste1, ajuste2],
      );

      expect(resultado, [
        isA<EventoHistoricoMovimentacao>().having((e) => e.item.id, 'id', 'mov-1'),
        isA<EventoHistoricoAjusteDireto>().having((e) => e.ajuste.realizadoEm, 'realizadoEm', DateTime(2026, 1, 8)),
        isA<EventoHistoricoMovimentacao>().having((e) => e.item.id, 'id', 'mov-2'),
        isA<EventoHistoricoAjusteDireto>().having((e) => e.ajuste.realizadoEm, 'realizadoEm', DateTime(2026, 1, 1)),
      ]);
    });

    test('sem nenhum ajuste direto, preserva exatamente a lista/ordem de movimentações (sem regressão)', () {
      final mov1 = movimentacao('mov-1', data: DateTime(2026, 1, 10));
      final mov2 = movimentacao('mov-2', data: DateTime(2026, 1, 5));
      final mov3 = movimentacao('mov-3', data: DateTime(2026, 1, 1));

      final resultado = mesclarHistoricoPatrimonio(
        movimentacoes: [mov1, mov2, mov3],
        ajustesDiretos: const [],
      );

      expect(resultado.map((e) => (e as EventoHistoricoMovimentacao).item.id).toList(), ['mov-1', 'mov-2', 'mov-3']);
    });

    test('sem nenhuma movimentação, timeline contém só os ajustes diretos, ordenados', () {
      final ajusteRecente = ajuste('p1', realizadoEm: DateTime(2026, 2, 1));
      final ajusteAntigo = ajuste('p1', realizadoEm: DateTime(2026, 1, 1));

      final resultado = mesclarHistoricoPatrimonio(
        movimentacoes: const [],
        ajustesDiretos: [ajusteAntigo, ajusteRecente],
      );

      expect(resultado.map((e) => (e as EventoHistoricoAjusteDireto).ajuste.realizadoEm).toList(), [
        DateTime(2026, 2, 1),
        DateTime(2026, 1, 1),
      ]);
    });
  });

  group('patrimonioHistoricoUnificadoProvider', () {
    test('combina movimentações (MovimentacaoRepository) + ajustes diretos (PatrimonioRepository), ordenados', () async {
      final mov1 = movimentacao('mov-1', data: DateTime(2026, 1, 10));
      final ajuste1 = ajuste('p1', realizadoEm: DateTime(2026, 1, 15));

      final container = ProviderContainer(
        overrides: [
          movimentacaoRepositoryProvider.overrideWithValue(FakeMovimentacaoRepository(historico: [mov1])),
          patrimonioRepositoryProvider.overrideWithValue(
            FakePatrimonioRepository(ajustesDiretosPorPatrimonioId: {'p1': [ajuste1]}),
          ),
        ],
      );
      addTearDown(container.dispose);

      final resultado = await container.read(patrimonioHistoricoUnificadoProvider('p1').future);

      expect(resultado, hasLength(2));
      expect(resultado.first, isA<EventoHistoricoAjusteDireto>());
      expect(resultado.last, isA<EventoHistoricoMovimentacao>());
    });

    test(
      'lista vazia de ajustes diretos nunca altera o histórico de movimentações já existente',
      () async {
        final mov1 = movimentacao('mov-1', data: DateTime(2026, 1, 10));
        final mov2 = movimentacao('mov-2', data: DateTime(2026, 1, 5));

        final container = ProviderContainer(
          overrides: [
            movimentacaoRepositoryProvider.overrideWithValue(FakeMovimentacaoRepository(historico: [mov1, mov2])),
            patrimonioRepositoryProvider.overrideWithValue(FakePatrimonioRepository()),
          ],
        );
        addTearDown(container.dispose);

        final resultado = await container.read(patrimonioHistoricoUnificadoProvider('p1').future);

        expect(resultado.map((e) => (e as EventoHistoricoMovimentacao).item.id).toList(), ['mov-1', 'mov-2']);
      },
    );

    test(
      'nunca aciona registrarMovimentacao nem ajustarPatrimonioAdmin (a leitura do histórico é só LEITURA)',
      () async {
        final movRepo = FakeMovimentacaoRepository(historico: [movimentacao('mov-1', data: DateTime(2026, 1, 10))]);
        final patrimonioRepo = FakePatrimonioRepository(
          ajustesDiretosPorPatrimonioId: {
            'p1': [ajuste('p1', realizadoEm: DateTime(2026, 1, 20))],
          },
        );

        final container = ProviderContainer(
          overrides: [
            movimentacaoRepositoryProvider.overrideWithValue(movRepo),
            patrimonioRepositoryProvider.overrideWithValue(patrimonioRepo),
          ],
        );
        addTearDown(container.dispose);

        final resultado = await container.read(patrimonioHistoricoUnificadoProvider('p1').future);

        expect(resultado, hasLength(2));
        expect(movRepo.registrarCallCount, 0, reason: 'leitura de histórico nunca escreve uma movimentação nova');
        expect(
          patrimonioRepo.ajustarPatrimonioAdminCallCount,
          0,
          reason: 'leitura de histórico nunca aciona o ajuste direto em si (ajustar_patrimonio_admin)',
        );
        expect(patrimonioRepo.buscarAjustesDiretosPorPatrimonioCallCount, 1);
      },
    );
  });

  group('PatrimonioHistoricoUnificadoTimeline (widget)', () {
    testWidgets('exibe o ajuste direto com rótulo "AJUSTE DIRETO ADMINISTRATIVO" distinto da movimentação', (
      tester,
    ) async {
      final mov1 = movimentacao('mov-1', data: DateTime(2026, 1, 10), tipo: MovimentacaoTipo.transferencia);
      final ajuste1 = ajuste('p1', realizadoEm: DateTime(2026, 1, 15), observacao: 'Correção administrativa');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PatrimonioHistoricoUnificadoTimeline(
              eventos: mesclarHistoricoPatrimonio(movimentacoes: [mov1], ajustesDiretos: [ajuste1]),
            ),
          ),
        ),
      );

      expect(find.text('AJUSTE DIRETO ADMINISTRATIVO'), findsOneWidget);
      expect(find.text('TRANSFERÊNCIA'), findsOneWidget);
      expect(find.textContaining('Setor Antigo → Setor Novo'), findsOneWidget);
      expect(find.textContaining('sem localização → Sala 101'), findsOneWidget);
      expect(find.text('Responsável: Administrador'), findsOneWidget);
      expect(find.textContaining('Correção administrativa'), findsOneWidget);
    });

    testWidgets('sem nenhum ajuste direto, renderiza só as movimentações normalmente', (tester) async {
      final mov1 = movimentacao('mov-1', data: DateTime(2026, 1, 10));
      final mov2 = movimentacao('mov-2', data: DateTime(2026, 1, 5));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PatrimonioHistoricoUnificadoTimeline(
              eventos: mesclarHistoricoPatrimonio(movimentacoes: [mov1, mov2], ajustesDiretos: const []),
            ),
          ),
        ),
      );

      expect(find.text('AJUSTE DIRETO ADMINISTRATIVO'), findsNothing);
      expect(find.textContaining('TRANSFERÊNCIA'), findsNWidgets(2));
    });
  });
}
