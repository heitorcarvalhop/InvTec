import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../patrimonios/ajuste_direto/domain/ajuste_direto_patrimonio.dart';
import '../../patrimonios/data/patrimonio_repository_supabase.dart';
import '../data/movimentacao_repository_supabase.dart';
import '../domain/evento_historico_patrimonio.dart';
import '../domain/movimentacao_historico_item.dart';

/// Histórico (timeline) de um patrimônio por id. `family` + `autoDispose`:
/// cada tela de detalhe busca só o seu id, e o cache é descartado ao sair
/// da tela — mesmo padrão de [patrimonioDetalheProvider].
///
/// Só movimentações normais (ciclo de movimentação/aceite/SEI) — nunca
/// inclui ajustes diretos administrativos (ver
/// [patrimonioHistoricoUnificadoProvider]). Mantido com a MESMA assinatura
/// de antes da feature "Ajuste Direto de Patrimônio" para não quebrar
/// nenhum consumidor existente (ex.: a tela de detalhe do patrimônio).
final patrimonioHistoricoProvider = FutureProvider.autoDispose
    .family<List<MovimentacaoHistoricoItem>, String>((ref, patrimonioId) async {
      final repository = ref.watch(movimentacaoRepositoryProvider);
      return repository.listarHistoricoPorPatrimonio(patrimonioId);
    });

/// Ajustes diretos administrativos (correção de setor/localização SEM
/// movimentação/aceite/SEI) de um patrimônio por id — lidos de
/// `public.patrimonio_ajustes_diretos` (tabela de AUDITORIA, nunca
/// `movimentacoes`) via
/// `PatrimonioRepository.buscarAjustesDiretosPorPatrimonio`.
final ajustesDiretosPatrimonioProvider = FutureProvider.autoDispose
    .family<List<AjusteDiretoPatrimonio>, String>((ref, patrimonioId) async {
      final repository = ref.watch(patrimonioRepositoryProvider);
      return repository.buscarAjustesDiretosPorPatrimonio(patrimonioId);
    });

/// Timeline UNIFICADA (movimentações + ajustes diretos administrativos) de
/// um patrimônio por id, ordenada por data decrescente — ver
/// [mesclarHistoricoPatrimonio]. Reusa [patrimonioHistoricoProvider] (nunca
/// duplica a busca de movimentações) e combina com
/// [ajustesDiretosPatrimonioProvider]. Só LEITURA: nunca grava em
/// `movimentacoes` nem aciona qualquer fluxo de movimentação/aceite/SEI.
final patrimonioHistoricoUnificadoProvider = FutureProvider.autoDispose
    .family<List<EventoHistoricoPatrimonio>, String>((
      ref,
      patrimonioId,
    ) async {
      final movimentacoes = await ref.watch(
        patrimonioHistoricoProvider(patrimonioId).future,
      );
      final ajustesDiretos = await ref.watch(
        ajustesDiretosPatrimonioProvider(patrimonioId).future,
      );
      return mesclarHistoricoPatrimonio(
        movimentacoes: movimentacoes,
        ajustesDiretos: ajustesDiretos,
      );
    });
