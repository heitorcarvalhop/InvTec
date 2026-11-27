import 'inventario.dart';

/// Agrupa pontos da evolução por DIA DO CALENDÁRIO LOCAL do aparelho.
///
/// O servidor agrupa em UTC (`date_trunc` na sessão UTC do Supabase): um dia
/// "2026-11-19 00:00Z" é, em Brasília, 18/11 às 21:00. Mostrar esse limite
/// convertido rotulava a leitura de 19/11 10:34 (BRT) como 18/11. Por isso o
/// app pede a série por HORA (limites de hora coincidem com o fuso inteiro) e
/// soma por dia local: leituras e novos são somados; os acumulados são os do
/// último ponto de cada dia (são valores cumulativos).
///
/// Nada disto altera leituras: é só apresentação de uma consulta de leitura.
List<PontoEvolucaoConferencia> agruparEvolucaoPorDiaLocal(List<PontoEvolucaoConferencia> pontos) {
  final ordenados = [...pontos.where((p) => p.periodo != null)]
    ..sort((a, b) => a.periodo!.compareTo(b.periodo!));
  final dias = <DateTime, List<PontoEvolucaoConferencia>>{};
  for (final p in ordenados) {
    final l = p.periodo!.toLocal();
    dias.putIfAbsent(DateTime(l.year, l.month, l.day), () => []).add(p);
  }
  return [
    for (final e in dias.entries)
      PontoEvolucaoConferencia(
        periodo: e.key,
        leiturasValidasEpoca: e.value.fold(0, (s, p) => s + p.leiturasValidasEpoca),
        acumuladoEpoca: e.value.last.acumuladoEpoca,
        leiturasValidasReprocessado: e.value.fold(0, (s, p) => s + p.leiturasValidasReprocessado),
        novosReprocessado: e.value.fold(0, (s, p) => s + p.novosReprocessado),
        acumuladoReprocessado: e.value.last.acumuladoReprocessado,
      ),
  ];
}

/// Quando a consulta por hora não cabe (o servidor limita a 1000 períodos),
/// usa-se a série por dia do servidor, cujo limite é um dia UTC: o rótulo é a
/// data UTC do período, como data de calendário (sem converter para o fuso).
List<PontoEvolucaoConferencia> rotularDiasUtcDoServidor(List<PontoEvolucaoConferencia> pontos) => [
  for (final p in pontos)
    PontoEvolucaoConferencia(
      periodo: p.periodo == null ? null : DateTime(p.periodo!.toUtc().year, p.periodo!.toUtc().month, p.periodo!.toUtc().day),
      leiturasValidasEpoca: p.leiturasValidasEpoca,
      acumuladoEpoca: p.acumuladoEpoca,
      leiturasValidasReprocessado: p.leiturasValidasReprocessado,
      novosReprocessado: p.novosReprocessado,
      acumuladoReprocessado: p.acumuladoReprocessado,
    ),
];
