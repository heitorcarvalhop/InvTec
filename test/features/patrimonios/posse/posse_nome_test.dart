import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/posse/data/posse_repository_supabase.dart';
import 'package:invtec/features/patrimonios/posse/domain/posse_historico_item.dart';
import 'package:invtec/features/patrimonios/posse/domain/posse_nome.dart';
import 'package:invtec/features/patrimonios/posse/presentation/posse_section.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('normalizarNomePosse', () {
    test('trim e colapso de espaços, preservando acentos e caixa', () {
      expect(normalizarNomePosse('  João   da \t Silva '), 'João da Silva');
    });
    test('em branco ou nulo vira null', () {
      expect(normalizarNomePosse('   '), isNull);
      expect(normalizarNomePosse(''), isNull);
      expect(normalizarNomePosse(null), isNull);
    });
    test('NBSP conta como espaço', () {
      expect(normalizarNomePosse('Ana  Maria'), 'Ana Maria');
    });
  });

  group('validarNomePosse', () {
    test('aceita nomes compostos, acentos, hífen e apóstrofo', () {
      for (final n in [
        'João da Silva',
        "Maria D'Ávila-Souza",
        'Zé',
        'Ñandú Çelik',
        'José Carlos Jr.',
      ]) {
        expect(validarNomePosse(n), isNull, reason: n);
      }
    });
    test('rejeita vazio e só espaços', () {
      expect(validarNomePosse(''), isNotNull);
      expect(validarNomePosse('    '), isNotNull);
      expect(validarNomePosse(null), isNotNull);
    });
    test('rejeita só dígitos/pontuação e controle', () {
      expect(validarNomePosse('12345'), isNotNull);
      expect(validarNomePosse('---'), isNotNull);
      expect(validarNomePosse('Ana\u0001'), isNotNull);
    });
    test('limite de 150 caracteres (após normalizar)', () {
      expect(validarNomePosse('a' * 150), isNull);
      expect(validarNomePosse('a' * 151), isNotNull);
      expect(validarNomePosse('  ${'a' * 150}  '), isNull);
    });
  });

  group('modelos', () {
    final base = {
      'id': '1',
      'numero_patrimonio': '999',
      'tipo_id': 't',
      'status': 'EM_USO',
      'setor_atual_id': 's',
      'data_cadastro': '2026-01-01T00:00:00Z',
      'atualizado_em': '2026-01-01T00:00:00Z',
    };
    test('Patrimonio.fromJson lê posse_atual_nome (ausente/NULL = null)', () {
      expect(Patrimonio.fromJson(base).posseAtualNome, isNull);
      expect(
        Patrimonio.fromJson({...base, 'posse_atual_nome': 'João'}).posseAtualNome,
        'João',
      );
    });
    test('posse não se confunde com responsavel_atual', () {
      final p = Patrimonio.fromJson({
        ...base,
        'responsavel_atual': 'Gerência X',
        'posse_atual_nome': 'João',
      });
      expect(p.responsavelAtual, 'Gerência X');
      expect(p.posseAtualNome, 'João');
    });
    test('copyWith (edição de metadados) preserva a posse', () {
      final p = Patrimonio.fromJson({...base, 'posse_atual_nome': 'João'});
      expect(p.copyWith(marca: 'Dell').posseAtualNome, 'João');
    });
    test('PosseHistoricoItem.fromJson: tipos, nulos e autor opcional', () {
      final i = PosseHistoricoItem.fromJson({
        'id': 'h',
        'patrimonio_id': '1',
        'tipo_operacao': 'REMOCAO',
        'posse_anterior_nome': 'Maria',
        'posse_nova_nome': null,
        'realizado_por': 'u',
        'realizado_em': '2026-11-16T12:15:00+00:00',
      });
      expect(i.tipo, PosseTipoOperacao.remocao);
      expect(i.posseNova, isNull);
      expect(i.realizadoPorNome, isNull);
      expect(i.realizadoEm.isUtc, isTrue);
    });
    test('ResultadoAlteracaoPosse.fromJson (no-op e alteração)', () {
      expect(
        ResultadoAlteracaoPosse.fromJson({
          'alterado': false,
          'tipo_operacao': null,
          'posse_anterior': 'A',
          'posse_atual': 'A',
        }).alterado,
        isFalse,
      );
      expect(
        ResultadoAlteracaoPosse.fromJson({
          'alterado': true,
          'tipo_operacao': 'ATRIBUICAO',
          'posse_anterior': null,
          'posse_atual': 'A',
        }).tipo,
        PosseTipoOperacao.atribuicao,
      );
    });
    test('formatarDataHoraLocal usa dd/MM/aaaa — HH:mm no horário local', () {
      final t = DateTime.utc(2026, 11, 16, 12, 15);
      final l = t.toLocal();
      String p(int n) => n.toString().padLeft(2, '0');
      expect(
        formatarDataHoraLocal(t),
        '${p(l.day)}/${p(l.month)}/${l.year} — ${p(l.hour)}:${p(l.minute)}',
      );
    });
  });

  group('mapPosseErrorMessage', () {
    test('42501 vira mensagem de permissão', () {
      expect(
        mapPosseErrorMessage(const PostgrestException(message: 'x', code: '42501')),
        contains('permissão'),
      );
    });
    test('conflito otimista repassa a mensagem segura da RPC', () {
      const m =
          'A posse deste patrimônio foi alterada por outra operação. Recarregue e tente novamente.';
      expect(
        mapPosseErrorMessage(const PostgrestException(message: m, code: 'P0001')),
        m,
      );
    });
    test('erro desconhecido nunca vaza detalhes técnicos', () {
      final msg = mapPosseErrorMessage(
        const PostgrestException(message: 'relation foo does not exist', code: '42P01'),
      );
      expect(msg, isNot(contains('relation')));
    });
  });
}
