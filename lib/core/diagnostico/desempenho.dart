import 'dart:async';
import 'dart:developer' as developer;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Medição de desempenho para rodar NO APARELHO (modo profile/release), desligada por padrão.
///
/// Liga com `--dart-define=PERF_LOG=true` (ex.: `flutter run --profile --dart-define=PERF_LOG=true` ou
/// `flutter build apk --profile --dart-define=PERF_LOG=true`). Desligada, [medir] só chama a função
/// (sem cronômetro, sem timer, sem log): custo zero para o usuário final.
///
/// Ligada, a cada [intervalo] escreve no logcat (`adb logcat -s flutter`) linhas `[InvTec/perf]` com:
///  * quadros: total, lentos de interface (build > 16 ms), lentos de raster, pior quadro, % lentos;
///  * cada operação medida com [medir]: quantidade, média e máximo em ms.
/// Nunca registra texto lido, tombamentos nem dados de patrimônio — só nomes de operação e tempos.
class Desempenho {
  Desempenho._();

  static const bool ligado = bool.fromEnvironment('PERF_LOG');
  static const Duration intervalo = Duration(seconds: 15);
  static const int _limiteQuadroUs = 16667;

  static final Map<String, _Estat> _ops = {};
  static int _quadros = 0, _lentosUi = 0, _lentosRaster = 0, _piorUs = 0;
  static bool _iniciado = false;

  /// Chamar uma vez em `main()`. Não faz nada quando [ligado] é falso.
  static void iniciar() {
    if (!ligado || _iniciado) return;
    _iniciado = true;
    SchedulerBinding.instance.addTimingsCallback(_aoReceberQuadros);
    Timer.periodic(intervalo, (_) => descarregar());
    debugPrint('[InvTec/perf] medição ligada (a cada ${intervalo.inSeconds}s)');
  }

  static void _aoReceberQuadros(List<FrameTiming> quadros) {
    for (final q in quadros) {
      _quadros++;
      final ui = q.buildDuration.inMicroseconds;
      final raster = q.rasterDuration.inMicroseconds;
      if (ui > _limiteQuadroUs) _lentosUi++;
      if (raster > _limiteQuadroUs) _lentosRaster++;
      final total = q.totalSpan.inMicroseconds;
      if (total > _piorUs) _piorUs = total;
    }
  }

  /// Mede [acao] sob o nome [nome] (também aparece na linha do tempo do DevTools como evento).
  static Future<T> medir<T>(String nome, Future<T> Function() acao) async {
    if (!ligado) return acao();
    final tarefa = developer.TimelineTask()..start(nome);
    final sw = Stopwatch()..start();
    try {
      return await acao();
    } finally {
      sw.stop();
      tarefa.finish();
      (_ops[nome] ??= _Estat()).somar(sw.elapsedMicroseconds);
    }
  }

  /// Conta uma ocorrência sem duração (ex.: quadro enviado ao OCR).
  static void contar(String nome) {
    if (!ligado) return;
    (_ops[nome] ??= _Estat()).somar(0);
  }

  /// Escreve o resumo acumulado desde a última chamada e zera os contadores.
  @visibleForTesting
  static void descarregar() {
    if (_quadros > 0) {
      final pct = (100 * (_lentosUi + _lentosRaster) / _quadros).toStringAsFixed(1);
      debugPrint(
        '[InvTec/perf] quadros=$_quadros lentosUI=$_lentosUi lentosRaster=$_lentosRaster '
        'pior=${(_piorUs / 1000).toStringAsFixed(1)}ms lentos=$pct%',
      );
    }
    for (final e in _ops.entries) {
      final s = e.value;
      if (s.n == 0) continue;
      debugPrint('[InvTec/perf] ${e.key}: n=${s.n} média=${(s.totalUs / s.n / 1000).toStringAsFixed(1)}ms máx=${(s.maxUs / 1000).toStringAsFixed(1)}ms');
    }
    _ops.clear();
    _quadros = _lentosUi = _lentosRaster = _piorUs = 0;
  }
}

class _Estat {
  int n = 0, totalUs = 0, maxUs = 0;
  void somar(int us) {
    n++;
    totalUs += us;
    if (us > maxUs) maxUs = us;
  }
}
