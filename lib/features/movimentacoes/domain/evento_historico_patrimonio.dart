import '../../patrimonios/ajuste_direto/domain/ajuste_direto_patrimonio.dart';
import 'movimentacao_historico_item.dart';

/// Evento ÚNICO da timeline de histórico de um patrimônio — ou uma
/// movimentação normal (ciclo completo de movimentação/aceite/SEI,
/// [EventoHistoricoMovimentacao]) ou um ajuste direto administrativo
/// (correção de setor/localização FORA desse ciclo,
/// [EventoHistoricoAjusteDireto]). Os dois nunca são tratados como o mesmo
/// conceito — cada caso carrega seu próprio payload intacto; só [data] é
/// usada para ordenar os dois tipos juntos numa única timeline.
sealed class EventoHistoricoPatrimonio {
  const EventoHistoricoPatrimonio();

  DateTime get data;
}

class EventoHistoricoMovimentacao extends EventoHistoricoPatrimonio {
  const EventoHistoricoMovimentacao(this.item);

  final MovimentacaoHistoricoItem item;

  @override
  DateTime get data => item.dataMovimentacao;
}

class EventoHistoricoAjusteDireto extends EventoHistoricoPatrimonio {
  const EventoHistoricoAjusteDireto(this.ajuste);

  final AjusteDiretoPatrimonio ajuste;

  @override
  DateTime get data => ajuste.realizadoEm;
}

/// Mescla movimentações e ajustes diretos de UM patrimônio numa única
/// timeline, ordenada por [EventoHistoricoPatrimonio.data] decrescente
/// (mais recente primeiro) — o mesmo critério já usado por
/// `MovimentacaoRepositorySupabase.listarHistoricoPorPatrimonio`
/// (`data_movimentacao` DESC). Função PURA (sem I/O), testável isolada de
/// Supabase/Riverpod. Lista de [ajustesDiretos] vazia nunca altera a
/// ordem/conteúdo das [movimentacoes] — só concatena e ordena.
List<EventoHistoricoPatrimonio> mesclarHistoricoPatrimonio({
  required List<MovimentacaoHistoricoItem> movimentacoes,
  required List<AjusteDiretoPatrimonio> ajustesDiretos,
}) {
  final eventos = <EventoHistoricoPatrimonio>[
    ...movimentacoes.map(EventoHistoricoMovimentacao.new),
    ...ajustesDiretos.map(EventoHistoricoAjusteDireto.new),
  ];
  eventos.sort((a, b) => b.data.compareTo(a.data));
  return eventos;
}
