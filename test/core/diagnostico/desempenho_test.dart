import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/diagnostico/desempenho.dart';

void main() {
  test('desligado (padrão): medir só executa a ação e devolve o resultado, sem acumular nada', () async {
    expect(Desempenho.ligado, isFalse, reason: 'só liga com --dart-define=PERF_LOG=true');
    var chamadas = 0;
    final r = await Desempenho.medir('x', () async {
      chamadas++;
      return 42;
    });
    expect(r, 42);
    expect(chamadas, 1);
    Desempenho.contar('y');
    Desempenho.descarregar(); // sem nada acumulado: não escreve nem lança
    Desempenho.iniciar(); // idempotente e inerte quando desligado
  });

  test('erro da ação é repassado sem ser engolido', () async {
    await expectLater(Desempenho.medir('x', () async => throw StateError('falhou')), throwsStateError);
  });
}
