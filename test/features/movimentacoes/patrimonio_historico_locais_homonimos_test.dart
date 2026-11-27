import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/utils/setor_display.dart';
import 'package:invtec/features/movimentacoes/domain/evento_historico_patrimonio.dart';
import 'package:invtec/features/movimentacoes/domain/movimentacao_historico_item.dart';
import 'package:invtec/features/movimentacoes/presentation/widgets/patrimonio_historico_unificado_timeline.dart';

/// Histórico de movimentações de UM patrimônio (tela de detalhe): o cadastro
/// permite o MESMO nome de local em gerências diferentes, então o texto
/// "Localização: ..." precisa trazer a gerência dona ("NOME · GERÊNCIA"), no
/// mesmo padrão da listagem geral de Movimentações.
const _local = 'SEDE - PARQUE AMAZÔNIA - PISO I';

/// JSON como o PostgREST devolve o histórico, com o embed aninhado
/// `localizacoes(nome, setores(nome, sigla))`.
Map<String, dynamic> _json({Map<String, dynamic>? localizacaoOrigem, Map<String, dynamic>? localizacaoDestino}) => {
  'id': 'm1',
  'tipo': 'ENTRADA',
  'data_movimentacao': '2026-10-15T20:10:37.129575+00:00',
  'setor_destino': {'nome': 'Gerência de Tecnologia', 'sigla': 'GETEC'},
  'localizacao_origem': localizacaoOrigem,
  'localizacao_destino': localizacaoDestino,
};

Map<String, dynamic> _loc(String nome, {String? sigla, String? setorNome}) => {
  'nome': nome,
  'setores': {'nome': setorNome ?? 'Gerência $sigla', 'sigla': sigla},
};

Future<void> _timeline(WidgetTester tester, MovimentacaoHistoricoItem item) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PatrimonioHistoricoUnificadoTimeline(eventos: [EventoHistoricoMovimentacao(item)]),
        ),
      ),
    ),
  );
}

void main() {
  group('rotuloLocalComGerencia / gerenciaDaLocalizacao (regra compartilhada)', () {
    test('"NOME · GERÊNCIA"; sem gerência só o nome; sem nome null', () {
      expect(rotuloLocalComGerencia(nome: _local, gerencia: 'GETEC'), '$_local · GETEC');
      expect(rotuloLocalComGerencia(nome: _local, gerencia: '  '), _local);
      expect(rotuloLocalComGerencia(nome: _local), _local);
      expect(rotuloLocalComGerencia(nome: '  ', gerencia: 'GETEC'), isNull);
      expect(rotuloLocalComGerencia(gerencia: 'GETEC'), isNull);
    });

    test('gerência vem da sigla do setor, cai para o nome sem sigla e é null sem embed', () {
      expect(gerenciaDaLocalizacao(_loc(_local, sigla: 'GELOG')), 'GELOG');
      expect(gerenciaDaLocalizacao(_loc(_local, setorNome: 'Gerência de Tecnologia')), 'Gerência de Tecnologia');
      expect(gerenciaDaLocalizacao({'nome': _local, 'setores': null}), isNull);
      expect(gerenciaDaLocalizacao({'nome': _local}), isNull);
      expect(gerenciaDaLocalizacao(null), isNull);
    });
  });

  group('MovimentacaoHistoricoItem — gerência do local', () {
    test('fromJson lê a gerência dona de origem e destino', () {
      final item = MovimentacaoHistoricoItem.fromJson(
        _json(localizacaoOrigem: _loc(_local, sigla: 'GELOG'), localizacaoDestino: _loc(_local, sigla: 'GETEC')),
      );

      expect(item.localizacaoOrigemRotulo, '$_local · GELOG');
      expect(item.localizacaoDestinoRotulo, '$_local · GETEC');
    });

    test('dois locais homônimos de gerências diferentes geram rótulos diferentes', () {
      final a = MovimentacaoHistoricoItem.fromJson(_json(localizacaoDestino: _loc(_local, sigla: 'GELOG')));
      final b = MovimentacaoHistoricoItem.fromJson(_json(localizacaoDestino: _loc(_local, sigla: 'GETEC')));

      expect(a.localizacaoDestinoNome, b.localizacaoDestinoNome);
      expect(a.localizacaoDestinoRotulo, isNot(b.localizacaoDestinoRotulo));
    });

    test('sem a gerência (embed ausente) o rótulo é só o nome; sem local é null', () {
      final semGerencia = MovimentacaoHistoricoItem.fromJson(
        _json(localizacaoDestino: {'nome': 'Sala 1', 'setores': null}),
      );
      final semLocal = MovimentacaoHistoricoItem.fromJson(_json());

      expect(semGerencia.localizacaoDestinoRotulo, 'Sala 1');
      expect(semLocal.localizacaoDestinoRotulo, isNull);
      expect(semLocal.localizacaoOrigemRotulo, isNull);
    });
  });

  group('PatrimonioHistoricoUnificadoTimeline — local com gerência', () {
    testWidgets('mostra "Localização: NOME · GERÊNCIA" (antes só o nome do local)', (tester) async {
      await _timeline(tester, MovimentacaoHistoricoItem.fromJson(_json(localizacaoDestino: _loc(_local, sigla: 'GETEC'))));

      expect(find.text('Localização: $_local · GETEC'), findsOneWidget);
      expect(find.text('Localização: $_local'), findsNothing);
    });

    testWidgets('o mesmo nome em outra gerência aparece com a outra gerência', (tester) async {
      await _timeline(tester, MovimentacaoHistoricoItem.fromJson(_json(localizacaoDestino: _loc(_local, sigla: 'GELOG'))));

      expect(find.text('Localização: $_local · GELOG'), findsOneWidget);
    });

    testWidgets('sem a gerência cai para só o nome; sem local não há linha', (tester) async {
      await _timeline(
        tester,
        MovimentacaoHistoricoItem.fromJson(_json(localizacaoDestino: {'nome': 'Sala 1', 'setores': null})),
      );
      expect(find.text('Localização: Sala 1'), findsOneWidget);

      await _timeline(tester, MovimentacaoHistoricoItem.fromJson(_json()));
      expect(find.textContaining('Localização:'), findsNothing);
    });
  });
}
