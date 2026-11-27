import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/presentation/finalizacao/finalizacao_textos.dart';
import 'package:invtec/features/inventario/presentation/widgets/campanha_textos.dart';

void main() {
  group('Textos da conferência por estado', () {
    test('EM_ANDAMENTO oferece abrir/retomar sessão', () {
      expect(textoCartaoConferencia(InventarioStatus.emAndamento), contains('Abra uma sessão'));
      expect(rotuloBotaoConferencia(InventarioStatus.emAndamento), 'Conferir / retomar sessão');
      expect(avisoCampanhaSemNovaSessao(InventarioStatus.emAndamento), contains('não aceita novas sessões'));
    });

    test('SUSPENSO: não abre sessão, preserva leituras locais, envio bloqueado até a retomada', () {
      final t = textoCartaoConferencia(InventarioStatus.suspenso);
      expect(t, contains('não é possível abrir novas sessões'));
      expect(t, contains('preservadas'));
      expect(t, contains('envio ao servidor fica bloqueado até a retomada'));
      expect(t, contains('sincronização é restabelecida'));
      expect(t, isNot(contains('ainda podem enviar')));
      expect(rotuloBotaoConferencia(InventarioStatus.suspenso), 'Consultar leituras locais');
      final a = avisoCampanhaSemNovaSessao(InventarioStatus.suspenso);
      expect(a, contains('não aceita novas sessões'));
      expect(a, contains('envio ao servidor fica bloqueado'));
      expect(a, isNot(contains('continuam disponíveis para envio')));
      expect(mensagemEnvioBloqueadoPorSuspensao, contains('bloqueado até a retomada'));
      expect(consequenciasSuspensao, contains('NÃO suspende o bloqueio de movimentações'));
      expect(consequenciasRetomada, contains('sincronizar'));
    });

    test('EM_CONSOLIDACAO mantém o texto de envio por sessões já abertas', () {
      expect(textoCartaoConferencia(InventarioStatus.emConsolidacao), contains('ainda podem enviar leituras'));
      expect(rotuloBotaoConferencia(InventarioStatus.emConsolidacao), 'Conferir / retomar sessão');
      expect(avisoCampanhaSemNovaSessao(InventarioStatus.emConsolidacao), contains('continuam disponíveis para envio'));
    });
  });

  group('Aviso de finalização com bens não conferidos', () {
    test('plural e singular', () {
      const tres = CoberturaConferencia(previstos: 4, encontrados: 1, naoConferidos: 3);
      expect(tres.completa, isFalse);
      final p = avisoNaoConferidos(tres);
      expect(p, contains('3 bens de 4 previstos permanecem sem conferência'));
      expect(p, contains('eles serão registrados como NAO_ENCONTRADO'));
      expect(p, contains('não significa automaticamente extravio'));
      expect(p, contains('A finalização é irreversível.'));

      const um = CoberturaConferencia(previstos: 4, encontrados: 3, naoConferidos: 1);
      final s = avisoNaoConferidos(um);
      expect(s, contains('1 bem de 4 previstos permanece sem conferência'));
      expect(s, contains('ele será registrado como NAO_ENCONTRADO'));
    });

    test('consequências do diálogo: com pendentes, sem pendentes e sem indicadores', () {
      const com = CoberturaConferencia(previstos: 4, encontrados: 1, naoConferidos: 3);
      const sem = CoberturaConferencia(previstos: 4, encontrados: 4, naoConferidos: 0);
      final c = consequenciasFinalizacao(excepcional: false, cobertura: com);
      expect(c, startsWith('IRREVERSÍVEL: o resultado do inventário é CONGELADO'));
      expect(c, contains('3 bens de 4 previstos permanecem sem conferência'));
      expect(consequenciasFinalizacao(excepcional: false, cobertura: sem), contains('todos os 4 bens previstos foram conferidos'));
      expect(consequenciasFinalizacao(excepcional: false, cobertura: sem), isNot(contains('NAO_ENCONTRADO')));
      expect(consequenciasFinalizacao(excepcional: true, cobertura: com), startsWith('EXCEÇÃO (somente ADMIN)'));
      expect(consequenciasFinalizacao(excepcional: false), contains('Não foi possível confirmar a cobertura'));
    });

    test('texto da ciência explícita', () {
      expect(
        confirmacaoFinalizacao(const CoberturaConferencia(previstos: 4, encontrados: 1, naoConferidos: 3)),
        'Entendo que 3 bens não conferidos serão registrados como NAO_ENCONTRADO no resultado congelado '
        '(o que não significa extravio) e que a finalização é irreversível.',
      );
      expect(
        confirmacaoFinalizacao(const CoberturaConferencia(previstos: 4, encontrados: 3, naoConferidos: 1)),
        contains('1 bem não conferido será registrado como NAO_ENCONTRADO'),
      );
      expect(
        confirmacaoFinalizacao(const CoberturaConferencia(previstos: 4, encontrados: 4, naoConferidos: 0)),
        'Entendo que a finalização é irreversível e congela o resultado desta campanha.',
      );
      expect(confirmacaoFinalizacao(null), contains('irreversível'));
    });
  });
}
