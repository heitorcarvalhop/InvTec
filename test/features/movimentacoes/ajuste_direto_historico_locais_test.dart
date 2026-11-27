import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/movimentacoes/domain/evento_historico_patrimonio.dart';
import 'package:invtec/features/movimentacoes/presentation/widgets/patrimonio_historico_unificado_timeline.dart';
import 'package:invtec/features/patrimonios/ajuste_direto/domain/ajuste_direto_patrimonio.dart';

/// Eventos de AJUSTE DIRETO na timeline do patrimônio: o nome da localização
/// se repete entre gerências, então o texto "Localização: A → B" precisa
/// trazer a gerência dona de cada lado ("NOME · GERÊNCIA") — resolvida pelo ID
/// de localização gravado no evento (embed `localizacoes!localizacao_*_id`),
/// nunca pelo nome. Evento sem ID/embed mostra só o nome (snapshot original).
const _local = 'SEDE - PARQUE AMAZÔNIA - PISO I';

/// JSON como o PostgREST devolve `patrimonio_ajustes_diretos` com os embeds
/// `localizacao_anterior` / `localizacao_novo`.
Map<String, dynamic> _json({
  String? localizacaoAnteriorId,
  String? localizacaoAnteriorNome,
  Map<String, dynamic>? localizacaoAnterior,
  String? localizacaoNovoId,
  String? localizacaoNovoNome,
  Map<String, dynamic>? localizacaoNovo,
}) => {
  'patrimonio_id': 'p1',
  'numero_patrimonio_snapshot': '3583773',
  'realizado_por': 'admin-1',
  'realizado_em': '2026-10-20T14:00:00+00:00',
  'setor_anterior_id': 's-a',
  'setor_anterior_nome': 'Gerência de Logística',
  'setor_novo_id': 's-b',
  'setor_novo_nome': 'Gerência de Tecnologia',
  'localizacao_anterior_id': localizacaoAnteriorId,
  'localizacao_anterior_nome': localizacaoAnteriorNome,
  'localizacao_novo_id': localizacaoNovoId,
  'localizacao_novo_nome': localizacaoNovoNome,
  'localizacao_anterior': localizacaoAnterior,
  'localizacao_novo': localizacaoNovo,
};

Map<String, dynamic> _embed({String? sigla, String? setorNome}) => {
  'setores': {'nome': setorNome ?? 'Gerência $sigla', 'sigla': sigla},
};

Future<void> _timeline(WidgetTester tester, AjusteDiretoPatrimonio ajuste) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PatrimonioHistoricoUnificadoTimeline(eventos: [EventoHistoricoAjusteDireto(ajuste)]),
        ),
      ),
    ),
  );
}

void main() {
  group('AjusteDiretoPatrimonio — gerência do local', () {
    test('fromJson resolve a gerência de cada lado pelo embed do ID da localização', () {
      final ajuste = AjusteDiretoPatrimonio.fromJson(
        _json(
          localizacaoAnteriorId: 'l1',
          localizacaoAnteriorNome: _local,
          localizacaoAnterior: _embed(sigla: 'GELOG'),
          localizacaoNovoId: 'l2',
          localizacaoNovoNome: _local,
          localizacaoNovo: _embed(sigla: 'GETEC'),
        ),
      );

      expect(ajuste.localizacaoAnteriorRotulo, '$_local · GELOG');
      expect(ajuste.localizacaoNovoRotulo, '$_local · GETEC');
    });

    test('locais homônimos em gerências diferentes geram rótulos diferentes', () {
      AjusteDiretoPatrimonio com(String sigla) => AjusteDiretoPatrimonio.fromJson(
        _json(localizacaoNovoId: 'l', localizacaoNovoNome: _local, localizacaoNovo: _embed(sigla: sigla)),
      );

      final a = com('GELOG');
      final b = com('GETEC');

      expect(a.localizacaoNovoNome, b.localizacaoNovoNome);
      expect(a.localizacaoNovoRotulo, isNot(b.localizacaoNovoRotulo));
    });

    test('evento antigo sem ID/embed de localização mantém só o nome preservado (sem inventar gerência)', () {
      final ajuste = AjusteDiretoPatrimonio.fromJson(
        _json(localizacaoAnteriorNome: _local, localizacaoNovoNome: _local),
      );

      expect(ajuste.localizacaoAnteriorGerencia, isNull);
      expect(ajuste.localizacaoNovoGerencia, isNull);
      expect(ajuste.localizacaoAnteriorRotulo, _local);
      expect(ajuste.localizacaoNovoRotulo, _local);
    });

    test('embed sem setor (gerência não identificada) cai para só o nome', () {
      final ajuste = AjusteDiretoPatrimonio.fromJson(
        _json(
          localizacaoNovoId: 'l2',
          localizacaoNovoNome: _local,
          localizacaoNovo: {'setores': null},
        ),
      );

      expect(ajuste.localizacaoNovoRotulo, _local);
    });

    test('sem nome preservado o rótulo é null (nunca monta só a gerência)', () {
      final ajuste = AjusteDiretoPatrimonio.fromJson(
        _json(localizacaoNovoId: 'l2', localizacaoNovo: _embed(sigla: 'GETEC')),
      );

      expect(ajuste.localizacaoNovoRotulo, isNull);
    });
  });

  group('PatrimonioHistoricoUnificadoTimeline — ajuste direto com locais homônimos', () {
    testWidgets('mostra "NOME · GERÊNCIA → NOME · GERÊNCIA" quando as gerências são identificadas', (tester) async {
      await _timeline(
        tester,
        AjusteDiretoPatrimonio.fromJson(
          _json(
            localizacaoAnteriorId: 'l1',
            localizacaoAnteriorNome: _local,
            localizacaoAnterior: _embed(sigla: 'GELOG'),
            localizacaoNovoId: 'l2',
            localizacaoNovoNome: _local,
            localizacaoNovo: _embed(sigla: 'GETEC'),
          ),
        ),
      );

      expect(find.text('Localização: $_local · GELOG → $_local · GETEC'), findsOneWidget);
    });

    testWidgets('evento antigo sem identificação da gerência continua só com o nome', (tester) async {
      await _timeline(
        tester,
        AjusteDiretoPatrimonio.fromJson(_json(localizacaoAnteriorNome: _local, localizacaoNovoNome: _local)),
      );

      expect(find.text('Localização: $_local → $_local'), findsOneWidget);
    });

    testWidgets('lado sem localização continua "sem localização" (comportamento preservado)', (tester) async {
      await _timeline(
        tester,
        AjusteDiretoPatrimonio.fromJson(
          _json(localizacaoNovoId: 'l2', localizacaoNovoNome: _local, localizacaoNovo: _embed(sigla: 'GETEC')),
        ),
      );

      expect(find.text('Localização: sem localização → $_local · GETEC'), findsOneWidget);
    });
  });
}
