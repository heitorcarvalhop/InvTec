import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/app_exception.dart';
import '../data/inventario_repository_supabase.dart';
import '../domain/evolucao_diaria.dart';
import '../domain/inventario.dart';
import '../domain/inventario_repository.dart';

/// Janela de agrupamento dos eventos Realtime (vários eventos seguidos viram
/// UMA recarga). Sobrescrevível em testes.
final inventarioDebounceProvider = Provider<Duration>((_) => const Duration(seconds: 1));

/// "Relógio" de atualização de uma campanha: emite um contador a cada rajada
/// de eventos Realtime (já agrupada) e também ao reconectar. Os providers de
/// dados observam este provider e, por isso, refazem a consulta — o app nunca
/// monta estado a partir do payload dos eventos. A recarga manual invalida
/// os providers diretamente (ver [recarregarInventario]).
final inventarioTickProvider = StreamProvider.autoDispose.family<int, String>((
  ref,
  inventarioId,
) {
  final repo = ref.watch(inventarioRepositoryProvider);
  final debounce = ref.watch(inventarioDebounceProvider);
  final controller = StreamController<int>();
  var contador = 0;
  Timer? timer;
  controller.add(contador);
  final sub = repo.observarMudancas(inventarioId).listen(
    (_) {
      timer?.cancel();
      timer = Timer(debounce, () {
        if (!controller.isClosed) controller.add(++contador);
      });
    },
    onError: (_) {}, // falha do canal: a recarga manual segue disponível
  );
  ref.onDispose(() {
    timer?.cancel();
    sub.cancel();
    controller.close();
  });
  return controller.stream;
});

/// Estado da conexão ao vivo exibido na tela (honesto: "ao vivo" só quando o
/// canal entregou ao menos o valor inicial).
bool inventarioAoVivo(AsyncValue<int> tick) => tick.hasValue && !tick.hasError;

final inventariosProvider = FutureProvider.autoDispose<List<Inventario>>(
  (ref) => ref.watch(inventarioRepositoryProvider).listarInventarios(),
);

final inventarioProvider = FutureProvider.autoDispose.family<Inventario, String>((ref, id) {
  ref.watch(inventarioTickProvider(id));
  return ref.watch(inventarioRepositoryProvider).buscarInventario(id);
});

final indicadoresProvider =
    FutureProvider.autoDispose.family<InventarioIndicadores, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).indicadores(id);
    });

/// Indicadores SEM assinar o Realtime — usados nos cards da lista de campanhas.
final indicadoresResumoProvider =
    FutureProvider.autoDispose.family<InventarioIndicadores, String>(
      (ref, id) => ref.watch(inventarioRepositoryProvider).indicadores(id),
    );

final progressoLocalizacaoProvider =
    FutureProvider.autoDispose.family<List<ProgressoLocalizacao>, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).progressoPorLocalizacao(id);
    });

final sessoesProvider =
    FutureProvider.autoDispose.family<List<SessaoResumo>, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).sessoesResumo(id);
    });

final evolucaoConferenciaProvider = FutureProvider.autoDispose
    .family<List<PontoEvolucaoConferencia>, String>((ref, id) async {
      ref.watch(inventarioTickProvider(id));
      final repo = ref.watch(inventarioRepositoryProvider);
      // O servidor agrupa em UTC; pede-se por HORA e agrupa-se por dia LOCAL (ver evolucao_diaria.dart).
      try {
        return agruparEvolucaoPorDiaLocal(await repo.evolucaoConferencia(id, intervalo: 'hora'));
      } on AppException {
        // Série longa demais por hora (limite de 1000 períodos): usa o dia do servidor, rotulado pela data UTC.
        return rotularDiasUtcDoServidor(await repo.evolucaoConferencia(id));
      }
    });

final evolucaoEscopoProvider =
    FutureProvider.autoDispose.family<List<VersaoEscopoEvolucao>, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).evolucaoEscopo(id);
    });

final equipeProvider =
    FutureProvider.autoDispose.family<List<EquipeMembro>, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).listarEquipe(id);
    });

final bloqueiosProvider =
    FutureProvider.autoDispose.family<List<BloqueioInventario>, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).listarBloqueios(id);
    });

final eventosProvider =
    FutureProvider.autoDispose.family<List<EventoInventario>, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).listarEventos(id);
    });

final prontidaoProvider =
    FutureProvider.autoDispose.family<ProntidaoFinalizacao, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).prontidao(id);
    });

final resultadoFinalProvider =
    FutureProvider.autoDispose.family<ResultadoFinal?, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).resultadoFinal(id);
    });

/// Verificação de integridade do resultado congelado. SEM retry automático: a
/// falha precisa aparecer de imediato como "verificação indisponível" (e nunca
/// como íntegro) em vez de ficar ~40 s "verificando" por causa do retry padrão.
final integridadeResultadoProvider =
    FutureProvider.autoDispose.family<VerificacaoIntegridade?, String>(
      (ref, id) {
        ref.watch(inventarioTickProvider(id));
        return ref.watch(inventarioRepositoryProvider).verificarIntegridadeResultado(id);
      },
      retry: (retryCount, error) => null,
    );

final situacaoDocumentalProvider =
    FutureProvider.autoDispose.family<SituacaoDocumental, String>((ref, id) {
      ref.watch(inventarioTickProvider(id));
      return ref.watch(inventarioRepositoryProvider).situacaoDocumental(id);
    });

final candidatosEquipeProvider = FutureProvider.autoDispose<List<CandidatoEquipe>>(
  (ref) => ref.watch(inventarioRepositoryProvider).candidatosEquipe(),
);

/// Filtro APLICADO de uma aba de listagem (Pendentes/Leituras/Divergências).
/// O `TabBarView` desmonta a aba ao trocar de aba, então o filtro não pode
/// viver no `State` dela. Um provider por campanha E por aba mantém os filtros
/// independentes entre abas e nunca os compartilha entre campanhas. É
/// `autoDispose`: a página de detalhe o mantém vivo enquanto está aberta
/// (ver `_Corpo`), e sair da campanha — ou encerrar a sessão — reinicia tudo.
class FiltroAbaNotifier<T> extends Notifier<T> {
  FiltroAbaNotifier(this._inicial);
  final T _inicial;

  @override
  T build() => _inicial;

  void definir(T filtro) => state = filtro;
}

final filtroPendentesProvider = NotifierProvider.autoDispose
    .family<FiltroAbaNotifier<FiltroPendentes>, FiltroPendentes, String>(
      (id) => FiltroAbaNotifier(const FiltroPendentes()),
    );

final filtroLeiturasProvider = NotifierProvider.autoDispose
    .family<FiltroAbaNotifier<FiltroLeituras>, FiltroLeituras, String>(
      (id) => FiltroAbaNotifier(const FiltroLeituras()),
    );

final filtroDivergenciasProvider = NotifierProvider.autoDispose
    .family<FiltroAbaNotifier<FiltroDivergencias>, FiltroDivergencias, String>(
      (id) => FiltroAbaNotifier(const FiltroDivergencias()),
    );

/// Recarga manual: recria o relógio ao vivo (reconecta o Realtime e emite um
/// novo valor), o que refaz todas as consultas da campanha — inclusive as
/// listagens paginadas, que escutam o relógio.
void recarregarInventario(WidgetRef ref, String id) {
  ref.invalidate(inventarioTickProvider(id));
  ref.invalidate(inventariosProvider);
}
