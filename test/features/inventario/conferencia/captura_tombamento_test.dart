
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/domain/captura_tombamento.dart';
import 'package:invtec/features/inventario/conferencia/domain/debounce_leitura.dart';

/// Máquina de captura da conferência (código de barras + OCR) com relógio simulado.
/// Reproduz os defeitos vistos em campo: o MESMO `3607097` registrado duas vezes e `GF451809`
/// (letras) aceito numa etiqueta numérica.
void main() {
  var t = Duration.zero;
  final registrados = <String>{};
  late CapturaConferencia captura;

  setUp(() {
    t = Duration.zero;
    registrados.clear();
    captura = CapturaConferencia(relogio: () => t, jaRegistradoNaSessao: registrados.contains);
  });

  /// Um quadro de código de barras a cada [passo] (câmera ~5 quadros/s).
  EventoCaptura barras(List<String> v, {Duration passo = const Duration(milliseconds: 200)}) {
    t += passo;
    return captura.registrarCodigosBarras(v);
  }

  EventoCaptura ocr(List<String> v, {Duration passo = const Duration(milliseconds: 600)}) {
    t += passo;
    return captura.registrarCandidatosOcr(v);
  }

  /// Aponta [n] quadros seguidos e devolve tudo que NÃO foi "nenhuma".
  List<EventoCaptura> varios(String valor, int n, {Duration passo = const Duration(milliseconds: 200)}) =>
      [for (var i = 0; i < n; i++) barras([valor], passo: passo)].where((e) => e is! CapturaNenhuma).toList();

  group('Formato do tombamento (cadastro de produção: só dígitos, 6 ou 7)', () {
    test('numéricos válidos preservam o valor e os zeros à esquerda', () {
      for (final v in ['3607097', '451809', '03607097', '00045872', '1234567890']) {
        final r = validarTombamentoScanner(v);
        expect(r.valido, isTrue, reason: v);
        expect(r.valor, v, reason: 'valor íntegro, sem completar nem remover dígitos');
      }
    });

    test('letras e alfanuméricos NUNCA são válidos — sem converter O→0, I→1, S→5…', () {
      for (final v in ['GF451809', 'AB-12x', '36O7097', '3607O97', 'l234567', 'S607097', 'ABCDEFG']) {
        final r = validarTombamentoScanner(v);
        expect(r.valido, isFalse, reason: v);
        expect(r.motivo, anyOf(MotivoTombamentoInvalido.contemLetras, MotivoTombamentoInvalido.caracteresInvalidos), reason: v);
      }
    });

    test('fragmentos, vazios, só zeros e longos demais são recusados', () {
      expect(validarTombamentoScanner('').motivo, MotivoTombamentoInvalido.vazio);
      expect(validarTombamentoScanner('   ').motivo, MotivoTombamentoInvalido.vazio);
      expect(validarTombamentoScanner('000000').motivo, MotivoTombamentoInvalido.somenteZeros);
      expect(validarTombamentoScanner('123').motivo, MotivoTombamentoInvalido.digitosDeMenos);
      expect(validarTombamentoScanner('360').motivo, MotivoTombamentoInvalido.digitosDeMenos);
      expect(validarTombamentoScanner('12345678901').motivo, MotivoTombamentoInvalido.digitosDeMais);
    });

    test('identidade = a do SERVIDOR (comparação exata): 03607097 NÃO é 3607097; espaços nas pontas não contam', () {
      expect(chaveDoTombamento('03607097'), isNot(chaveDoTombamento('3607097')));
      expect(chaveDoTombamento(' 3607097 '), chaveDoTombamento('3607097'));
      expect(chaveDoTombamento('3607097'), isNot(chaveDoTombamento('3607079')));
      expect(chaveDoTombamento('   '), isNull);
    });
  });

  group('Caracterização do controle antigo (DebounceLeitura) — os defeitos que o campo mostrou', () {
    test('o debounce antigo só comparava texto; a nova máquina trava o alvo pelo identificador exato do servidor', () {
      final d = DebounceLeitura(relogio: () => t);
      expect(d.aceitar('3607097'), isTrue);
      expect(d.aceitar('3607097'), isFalse);
      expect(captura.registrarCodigosBarras(['3607097']), isA<CapturaNenhuma>());
      t += const Duration(milliseconds: 200);
      expect(captura.registrarCodigosBarras(['3607097']), isA<CapturaCandidata>());
      t += const Duration(milliseconds: 200);
      expect(captura.registrarCodigosBarras(['3607097']), isA<CapturaNenhuma>(), reason: 'alvo travado enquanto visível');
    });

    test('a janela de 3 s expira: etiqueta parada com falha de leitura > 3 s é registrada de novo; a nova NÃO', () {
      final d = DebounceLeitura(relogio: () => t);
      expect(d.aceitar('3607097'), isTrue);
      t += const Duration(seconds: 4); // o detector "piscou" por mais de 3 s com a etiqueta ainda na câmera
      expect(d.aceitar('3607097'), isTrue, reason: 'defeito antigo: segunda leitura do mesmo bem');
      // nova máquina: a sessão já tem o bem, então nunca vira candidato de novo
      registrados.add(chaveDoTombamento('3607097')!);
      captura = CapturaConferencia(relogio: () => t, jaRegistradoNaSessao: registrados.contains);
      final eventos = varios('3607097', 6);
      expect(eventos.whereType<CapturaCandidata>(), isEmpty);
      expect(eventos.whereType<CapturaJaRegistrada>(), hasLength(1));
    });

    test('o debounce antigo não validava nada: aceitava GF451809', () {
      expect(DebounceLeitura(relogio: () => t).aceitar('GF451809'), isTrue);
      final eventos = varios('GF451809', 10);
      expect(eventos.whereType<CapturaCandidata>(), isEmpty);
      expect(eventos.single, isA<CapturaInvalida>());
    });
  });

  group('Código de barras', () {
    test('1. numérico válido: precisa estabilizar (2 quadros) e vira UM candidato com o valor íntegro', () {
      expect(barras(['3607097']), isA<CapturaNenhuma>(), reason: 'um quadro só não basta');
      final e = barras(['3607097']);
      expect(e, isA<CapturaCandidata>());
      expect((e as CapturaCandidata).valor, '3607097');
    });

    test('3. letras no código de barras: UM aviso "inválido" por alvo (não a cada quadro) e jamais candidato', () {
      final eventos = varios('GF451809', 30);
      expect(eventos, hasLength(1));
      final inv = eventos.single as CapturaInvalida;
      expect(inv.bruto, 'GF451809');
      expect(inv.motivo, MotivoTombamentoInvalido.contemLetras);
    });

    test('5. o MESMO código por vários segundos (3607097): exatamente UMA leitura, sem repetir', () {
      final eventos = varios('3607097', 100); // 20 s de câmera parada na etiqueta
      expect(eventos.whereType<CapturaCandidata>(), hasLength(1));
      expect(eventos, hasLength(1));
    });

    test('6. vários quadros e callbacks simultâneos (mesmo instante, valor repetido no quadro): uma só', () {
      final eventos = <EventoCaptura>[];
      for (var i = 0; i < 6; i++) {
        t += const Duration(milliseconds: 100);
        // dois callbacks do detector no MESMO instante, e o mesmo valor duplicado dentro do quadro
        eventos.add(captura.registrarCodigosBarras(['3607097', '3607097']));
        eventos.add(captura.registrarCodigosBarras(['3607097']));
      }
      expect(eventos.whereType<CapturaCandidata>(), hasLength(1));
    });

    test('série/EAN ao lado do tombamento válido não vira aviso nem leitura', () {
      final eventos = <EventoCaptura>[];
      for (var i = 0; i < 6; i++) {
        eventos.add(barras(['SN-AB12CD', '3607097']));
      }
      expect(eventos.whereType<CapturaInvalida>(), isEmpty);
      expect(eventos.whereType<CapturaCandidata>(), hasLength(1));
    });

    test('9. dois patrimônios válidos em sequência: cada um vira UM candidato', () {
      final a = varios('3607097', 4);
      t += const Duration(seconds: 3); // sai de cena
      final b = varios('451809', 4);
      expect(a.whereType<CapturaCandidata>().single.valor, '3607097');
      expect(b.whereType<CapturaCandidata>().single.valor, '451809');
    });

    test('9b. A, depois B, depois A de novo na mesma sessão: A NÃO vira candidato outra vez', () {
      final a = varios('3607097', 4).whereType<CapturaCandidata>().single;
      registrados.add(chaveDoTombamento(a.valor)!); // a página registrou
      t += const Duration(seconds: 3);
      varios('451809', 4);
      t += const Duration(seconds: 3);
      final deNovo = varios('3607097', 6);
      expect(deNovo.whereType<CapturaCandidata>(), isEmpty);
      expect(deNovo.whereType<CapturaJaRegistrada>(), hasLength(1));
    });

    test('11. zeros à esquerda preservados no valor; 03607097 e 3607097 são identificadores DIFERENTES (o cadastro decide)', () {
      final e = varios('03607097', 4).whereType<CapturaCandidata>().single;
      expect(e.valor, '03607097');
      registrados.add(chaveDoTombamento(e.valor)!);
      t += const Duration(seconds: 3);
      final outro = varios('3607097', 4).whereType<CapturaCandidata>().single;
      expect(outro.valor, '3607097', reason: 'sem remover nem completar zeros');
    });

    test('10. pausar/retomar com a etiqueta ainda na câmera não gera outra leitura', () {
      varios('3607097', 4);
      captura.reiniciar(); // pausa/retomada: o estabilizador recomeça
      final depois = varios('3607097', 8);
      expect(depois.whereType<CapturaCandidata>(), isEmpty, reason: 'o alvo continua protegido enquanto estiver visível');
    });

    test('10b. pausar, o bem sai de cena e volta depois de registrado: "já registrado", nunca nova leitura', () {
      final c = varios('3607097', 4).whereType<CapturaCandidata>().single;
      registrados.add(chaveDoTombamento(c.valor)!);
      captura.reiniciar();
      t += const Duration(seconds: 10);
      final depois = varios('3607097', 6);
      expect(depois.whereType<CapturaCandidata>(), isEmpty);
      expect(depois.whereType<CapturaJaRegistrada>(), hasLength(1));
    });

    test('liberar(): depois de uma falha o usuário pode tentar de novo o mesmo alvo', () {
      final c = varios('3607097', 4).whereType<CapturaCandidata>().single;
      captura.liberar(c.valor);
      expect(varios('3607097', 4).whereType<CapturaCandidata>(), hasLength(1));
    });
  });

  group('Região central (dois códigos válidos no mesmo quadro)', () {
    const centro = Offset(0.5, 0.5);
    const borda = Offset(0.92, 0.1);

    List<EventoCaptura> quadros(List<CodigoNoQuadro> c, {int n = 4}) {
      final r = <EventoCaptura>[];
      for (var i = 0; i < n; i++) {
        t += const Duration(milliseconds: 200);
        r.add(captura.registrarCodigosNoQuadro(c));
      }
      return r.where((e) => e is! CapturaNenhuma).toList();
    }

    test('dois válidos, só um no centro: registra o central (e não o da borda)', () {
      final e = quadros(const [CodigoNoQuadro('451809', borda), CodigoNoQuadro('3607097', centro)]);
      expect(e.whereType<CapturaCandidata>().single.valor, '3607097');
    });

    test('dois válidos, nenhum no centro: ambiguidade — nada é escolhido ao acaso', () {
      final e = quadros(const [CodigoNoQuadro('451809', borda), CodigoNoQuadro('3607097', Offset(0.05, 0.9))]);
      expect(e.whereType<CapturaCandidata>(), isEmpty);
      expect(e.whereType<CapturaAmbigua>(), hasLength(1));
    });

    test('dois válidos, os dois no centro: ambiguidade', () {
      final e = quadros(const [CodigoNoQuadro('451809', Offset(0.45, 0.5)), CodigoNoQuadro('3607097', Offset(0.55, 0.5))]);
      expect(e.whereType<CapturaCandidata>(), isEmpty);
      expect(e.whereType<CapturaAmbigua>(), hasLength(1));
    });

    test('dois válidos sem posição conhecida: ambiguidade (sem chute)', () {
      final e = quadros(const [CodigoNoQuadro('451809'), CodigoNoQuadro('3607097')]);
      expect(e.whereType<CapturaCandidata>(), isEmpty);
      expect(e.whereType<CapturaAmbigua>(), hasLength(1));
    });

    test('um único válido vale em QUALQUER posição (rápido e fácil de usar) e série inválida ao lado é ignorada', () {
      final e = quadros(const [CodigoNoQuadro('3607097', borda), CodigoNoQuadro('SN-AB12', centro)]);
      expect(e.whereType<CapturaCandidata>().single.valor, '3607097');
      expect(e.whereType<CapturaInvalida>(), isEmpty);
    });
  });

  group('OCR do número impresso', () {
    test('2. numérico estável (≥ 3 quadros) SEM nenhum código de barras: UM evento automático (a página ainda confere o cadastro)', () {
      final eventos = [for (var i = 0; i < 8; i++) ocr(['3607097'])].where((e) => e is! CapturaNenhuma).toList();
      expect(eventos, hasLength(1));
      expect((eventos.single as CapturaOcrEstavel).valor, '3607097');
    });

    test('2b. poucos quadros (baixa confiança): nada acontece — nem automático nem confirmação', () {
      expect(ocr(['3607097']), isA<CapturaNenhuma>());
      expect(ocr(['3607097']), isA<CapturaNenhuma>(), reason: '2 quadros < 3');
    });

    test('2c. o mesmo número só aparece em quadros alternados com outro valor: nunca automático', () {
      final eventos = [for (final v in ['3607097', '3607079', '3607097', '3607079', '3607097', '3607079']) ocr([v])];
      expect(eventos.every((e) => e is CapturaNenhuma), isTrue);
    });

    test('2d. QUALQUER código de barras no quadro (até ilegível/inválido) tira o automático do OCR: exige confirmação', () {
      barras(['SN-AB12CD']); // série/EAN visível ao lado
      final eventos = [for (var i = 0; i < 6; i++) ocr(['3607097'], passo: const Duration(milliseconds: 200))]
          .where((e) => e is! CapturaNenhuma)
          .toList();
      expect(eventos.whereType<CapturaOcrEstavel>(), isEmpty);
      expect(eventos.whereType<CapturaConfirmacaoVisual>(), hasLength(1));
    });

    test('2e. OCR do bem JÁ registrado na sessão: "já registrado", nunca automático de novo', () {
      registrados.add(chaveDoTombamento('3607097')!);
      final eventos = [for (var i = 0; i < 8; i++) ocr(['3607097'])].where((e) => e is! CapturaNenhuma).toList();
      expect(eventos.single, isA<CapturaJaRegistrada>());
    });

    test('confirmarVisual() só acontece por gesto do usuário e bloqueia o alvo', () {
      final c = captura.confirmarVisual('3607097');
      expect(c.valor, '3607097');
      expect(captura.estaBloqueado(chaveDoTombamento('3607097')!), isTrue);
    });

    test('3b. OCR com letras (GF451809, texto do ambiente, nome de fabricante): ignorado em silêncio, sem leitura', () {
      final eventos = <EventoCaptura>[
        for (var i = 0; i < 20; i++) ocr(['GF451809']),
        for (var i = 0; i < 20; i++) ocr(['DELL', 'LATITUDE', 'PATRIMONIO']),
      ];
      expect(eventos.every((e) => e is CapturaNenhuma), isTrue);
    });

    test('4. OCR parcial/instável (dígitos mudando a cada quadro, fragmentos curtos): nada é registrado', () {
      final leituras = ['3607', '36070', '360709', '3607097', '3607', '360', '60709', '3607097', '607097', '3607'];
      final eventos = [for (final l in leituras) ocr([l])];
      expect(eventos.whereType<CapturaCandidata>(), isEmpty);
      expect(eventos.whereType<CapturaConfirmacaoVisual>(), isEmpty, reason: 'nunca estabiliza com valores diferentes');
    });

    test('7. código de barras + OCR da MESMA etiqueta: UM candidato (OCR não cria leitura separada)', () {
      final eventos = <EventoCaptura>[];
      for (var i = 0; i < 8; i++) {
        eventos.add(barras(['3607097']));
        eventos.add(ocr(['3607097'], passo: const Duration(milliseconds: 100)));
      }
      expect(eventos.whereType<CapturaCandidata>(), hasLength(1));
      expect(eventos.whereType<CapturaConfirmacaoVisual>(), isEmpty);
    });

    test('8. código de barras e OCR DIVERGEM: prevalece o código de barras (UMA leitura), a divergência é sinalizada', () {
      final eventos = <EventoCaptura>[];
      for (var i = 0; i < 10; i++) {
        eventos.add(barras(['3607097']));
        eventos.add(ocr(['3607079'], passo: const Duration(milliseconds: 100)));
      }
      final c = eventos.whereType<CapturaCandidata>();
      expect(c, hasLength(1), reason: 'nunca duas leituras para a mesma etiqueta');
      expect(c.single.valor, '3607097', reason: 'o valor do OCR jamais é registrado');
      expect(eventos.whereType<CapturaConfirmacaoVisual>(), isEmpty);
      final d = eventos.whereType<CapturaDivergente>();
      expect(d, hasLength(1));
      expect(d.single.ocr, '3607079');
    });

    test('8b. OCR já estável e divergente ANTES do código de barras: ainda UMA leitura (a do código de barras), já sinalizada', () {
      final eventos = <EventoCaptura>[];
      for (var i = 0; i < 4; i++) {
        eventos.add(ocr(['3607079'], passo: const Duration(milliseconds: 150)));
      }
      for (var i = 0; i < 6; i++) {
        eventos.add(barras(['3607097']));
        eventos.add(ocr(['3607079'], passo: const Duration(milliseconds: 100)));
      }
      final c = eventos.whereType<CapturaCandidata>();
      expect(c, hasLength(1));
      expect(c.single.valor, '3607097');
    });

    test('dois números válidos distintos no mesmo quadro: ambiguidade avisada uma vez, nada registrado', () {
      final eventos = [for (var i = 0; i < 8; i++) barras(['3607097', '451809'])];
      expect(eventos.whereType<CapturaCandidata>(), isEmpty);
      expect(eventos.whereType<CapturaAmbigua>(), hasLength(1));
    });
  });
}
