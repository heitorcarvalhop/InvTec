import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/patrimonio_ocr_service_mlkit.dart';
import '../domain/patrimonio_ocr_service.dart';
import '../domain/scanner_estabilizador_leitura.dart';

/// Fábrica do serviço de OCR usado por `PatrimonioScannerPage` — devolve
/// uma função (nunca uma instância cacheada/compartilhada): cada visita à
/// tela do scanner cria sua PRÓPRIA instância, e a própria página a fecha
/// (`dispose`) ao sair (ver `ScannerLeituraOrquestrador.dispose`) — um
/// `Provider` comum (sem fábrica) reutilizaria para sempre a MESMA
/// instância já fechada na segunda visita à tela, travando o OCR
/// permanentemente depois da primeira vez que o usuário saísse da tela.
///
/// Em produção, sempre `PatrimonioOcrServiceMlkit.new` (o construtor real,
/// que aciona o plugin nativo do ML Kit). Testes de widget da página
/// SEMPRE sobrescrevem este provider para devolver um fake (nunca o
/// plugin real: o comportamento de um `MethodChannel` sem handler sob
/// `flutter test` é indefinido — alguns plugins lançam
/// `MissingPluginException`, outros deixam o `Future` pendente para
/// sempre, ver `test/flutter_test_config.dart` — nenhum dos dois é algo
/// que um teste deveria depender).
final patrimonioOcrServiceFactoryProvider =
    Provider<PatrimonioOcrService Function()>(
      (ref) => PatrimonioOcrServiceMlkit.new,
    );

/// Intervalo entre "tiques" da fonte padrão de [scannerFonteTiquesOcrProvider]
/// (`Stream.periodic`) — `600ms` em produção. Só É USADO pela fonte
/// PADRÃO; testes de widget nunca precisam deste provider, porque
/// sobrescrevem [scannerFonteTiquesOcrProvider] diretamente (ver o
/// dartdoc completo lá: um `Timer`/`Stream.periodic` criado durante
/// `initState`, na zona "fake" que o `flutter_test` usa para o corpo
/// normal de um teste, NUNCA dispara de verdade — nem sob
/// `tester.runAsync` — confirmado empiricamente; só um `Timer` criado
/// DENTRO do callback do próprio `runAsync` dispara).
final scannerIntervaloCapturaOcrProvider = Provider<Duration>(
  (ref) => const Duration(milliseconds: 600),
);

/// Fábrica da fonte de "tiques" que disparam uma tentativa de captura de
/// quadro para OCR (ver `PatrimonioScannerPage._atualizarTimerOcr`) —
/// devolve uma FUNÇÃO que cria um `Stream<void>` novo a cada chamada
/// (nunca o `Stream` já instanciado, pelo mesmo motivo da fábrica de OCR
/// acima: cada visita à tela deve começar do zero).
///
/// Em produção, sempre `Stream.periodic(scannerIntervaloCapturaOcrProvider)`
/// — cada evento do stream dispara uma captura real do preview.
///
/// Testes de widget SEMPRE sobrescrevem este provider para devolver o
/// `.stream` de um `StreamController<void>` que o PRÓPRIO TESTE aciona
/// manualmente (`controller.add(null)`) — a única forma 100%
/// determinística de simular "N tiques de OCR" sem esperar nenhum tempo
/// de parede real: um evento de `Stream` chega por microtask (processado
/// normalmente por `tester.pump()`), bem diferente de um `Timer` real
/// (que exige tempo de parede de verdade e por isso nunca dispara numa
/// zona "fake" de teste).
final scannerFonteTiquesOcrProvider = Provider<Stream<void> Function()>(
  (ref) =>
      () => Stream.periodic(ref.read(scannerIntervaloCapturaOcrProvider)),
);

/// Relógio usado pelo estabilizador de leitura (janelas temporais) — `null`
/// em produção (relógio monotônico real); testes de widget sobrescrevem
/// para um relógio determinístico.
final scannerRelogioProvider = Provider<RelogioScanner?>((ref) => null);

/// Um quadro do preview da câmera já capturado — bytes PNG + dimensões,
/// exatamente o que `PatrimonioOcrService.reconhecerCandidatosTombamento`
/// espera receber.
typedef ScannerQuadroPreview = ({Uint8List bytes, int largura, int altura});

/// Substitui COMPLETAMENTE a captura real do preview
/// (`RepaintBoundary.toImage()`/`toByteData()`, ver
/// `PatrimonioScannerPage._obterQuadroPreview`) — `null` em produção
/// (sempre a captura real). Testes de widget sobrescrevem para uma
/// função sintética/instantânea (nunca dependem da pipeline de
/// renderização real do Flutter, que não é o que um teste de
/// comportamento do scanner deveria verificar — a captura real em si é
/// responsabilidade de validação física em aparelho, ver
/// `docs/android-release-validacao-manual.md`).
final scannerCapturaQuadroPreviewProvider =
    Provider<Future<ScannerQuadroPreview?> Function()?>((ref) => null);
