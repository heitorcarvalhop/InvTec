// Regressão (2026-11-19): a evolução diária mostrava 18/11 para uma leitura de 19/11 10:34 (BRT).
// O servidor agrupa em UTC ("2026-11-19 00:00+00") e o app convertia esse limite para o fuso local
// (BRT = 18/11 21:00). Agora a série é pedida por hora e agrupada por dia LOCAL.
// Os instantes são montados a partir de horários LOCAIS, então o teste vale em qualquer fuso do computador.
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/domain/evolucao_diaria.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/presentation/localizacao_rotulo.dart';
import 'package:invtec/features/inventario/presentation/widgets/inventario_comuns.dart';

PontoEvolucaoConferencia _h(DateTime localHora, {int lv = 0, int ac = 0, int lvr = 0, int nr = 0, int acr = 0}) =>
    PontoEvolucaoConferencia(
      periodo: localHora.toUtc(), // como o servidor devolve (timestamptz em UTC)
      leiturasValidasEpoca: lv, acumuladoEpoca: ac,
      leiturasValidasReprocessado: lvr, novosReprocessado: nr, acumuladoReprocessado: acr,
    );

void main() {
  group('evolução por dia LOCAL', () {
    test('a leitura de 19/11 10:34 (local) aparece em 19/11, nunca em 18/11', () {
      final pontos = agruparEvolucaoPorDiaLocal([_h(DateTime(2026, 11, 19, 10), lv: 1, ac: 1, lvr: 1, nr: 1, acr: 1)]);
      expect(pontos, hasLength(1));
      expect(formatarData(pontos.single.periodo), '19/11/2026');
      expect(pontos.single.leiturasValidasEpoca, 1);
      expect(pontos.single.acumuladoEpoca, 1);
    });

    test('o limite do dia é o do calendário local: 23h e 00h caem em dias diferentes', () {
      final pontos = agruparEvolucaoPorDiaLocal([
        _h(DateTime(2026, 11, 19, 23), lv: 1, ac: 1, lvr: 1, nr: 1, acr: 1),
        _h(DateTime(2026, 11, 20, 0), lv: 2, ac: 2, lvr: 2, nr: 1, acr: 2),
      ]);
      expect(pontos.map((p) => formatarData(p.periodo)), ['19/11/2026', '20/11/2026']);
      expect(pontos[0].leiturasValidasEpoca, 1);
      expect(pontos[1].leiturasValidasEpoca, 2);
    });

    test('várias horas do mesmo dia: leituras e novos SOMAM; acumulados ficam os do último ponto', () {
      final pontos = agruparEvolucaoPorDiaLocal([
        _h(DateTime(2026, 11, 19, 9), lv: 1, ac: 1, lvr: 1, nr: 1, acr: 1),
        _h(DateTime(2026, 11, 19, 10), lv: 0, ac: 1, lvr: 0, nr: 0, acr: 1),
        _h(DateTime(2026, 11, 19, 15), lv: 3, ac: 3, lvr: 2, nr: 2, acr: 3),
      ]);
      expect(pontos, hasLength(1));
      final p = pontos.single;
      expect(p.leiturasValidasEpoca, 4);
      expect(p.acumuladoEpoca, 3);
      expect(p.leiturasValidasReprocessado, 3);
      expect(p.novosReprocessado, 3);
      expect(p.acumuladoReprocessado, 3);
    });

    test('ordena por data, ignora ponto sem período e lista vazia continua vazia', () {
      expect(agruparEvolucaoPorDiaLocal(const []), isEmpty);
      final pontos = agruparEvolucaoPorDiaLocal([
        _h(DateTime(2026, 11, 20, 8), lv: 1, ac: 2),
        const PontoEvolucaoConferencia(periodo: null, leiturasValidasEpoca: 9, acumuladoEpoca: 9, leiturasValidasReprocessado: 9, novosReprocessado: 9, acumuladoReprocessado: 9),
        _h(DateTime(2026, 11, 19, 8), lv: 1, ac: 1),
      ]);
      expect(pontos.map((p) => formatarData(p.periodo)), ['19/11/2026', '20/11/2026']);
    });

    test('contraste com o defeito: o limite UTC do servidor convertido ao fuso local NÃO é o dia da leitura', () {
      // Em fusos a oeste de UTC (Brasília) o texto antigo dava o dia anterior; em UTC ou a leste dá o mesmo dia.
      final limiteUtc = DateTime.parse('2026-11-19T00:00:00+00:00');
      final antigo = formatarData(limiteUtc);
      if (DateTime(2026, 11, 19).timeZoneOffset.isNegative) {
        expect(antigo, '18/11/2026', reason: 'reproduz o defeito reportado');
      }
    });

    test('fallback (série longa): o dia UTC do servidor vira data de calendário, sem converter para o fuso', () {
      final pontos = rotularDiasUtcDoServidor([
        PontoEvolucaoConferencia.fromJson(const {
          'periodo': '2026-11-19T00:00:00+00:00',
          'leituras_validas_epoca': 1, 'acumulado_encontrados_epoca': 1,
          'leituras_validas_reprocessado': 1, 'novos_encontrados_reprocessado': 1, 'acumulado_encontrados_reprocessado': 1,
        }),
      ]);
      expect(formatarData(pontos.single.periodo), '19/11/2026');
      expect(pontos.single.leiturasValidasEpoca, 1);
    });
  });

  group('rótulo de localização com unidade', () {
    test('homônimas em unidades diferentes ficam distintas', () {
      expect(rotuloLocalizacao('SEMAD - UNIVERSITÁRIO', 'GETEC'), 'SEMAD - UNIVERSITÁRIO · GETEC');
      expect(rotuloLocalizacao('SEMAD - UNIVERSITÁRIO', 'GELOG'), 'SEMAD - UNIVERSITÁRIO · GELOG');
      expect(rotuloLocalizacao('SEMAD - UNIVERSITÁRIO', 'GETEC') == rotuloLocalizacao('SEMAD - UNIVERSITÁRIO', 'GELOG'), isFalse);
    });
    test('sem unidade conhecida mostra só o nome', () {
      expect(rotuloLocalizacao('SALA 1', null), 'SALA 1');
      expect(rotuloLocalizacao('SALA 1', '  '), 'SALA 1');
    });
  });
}
