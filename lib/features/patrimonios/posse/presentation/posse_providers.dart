import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/posse_repository_supabase.dart';
import '../domain/posse_historico_item.dart';

/// Histórico de posse de um patrimônio (mais recente primeiro). Invalidar
/// após salvar para a tela refletir o novo evento sem recarregar o app.
final posseHistoricoProvider = FutureProvider.autoDispose
    .family<List<PosseHistoricoItem>, String>((ref, patrimonioId) {
      return ref.watch(posseRepositoryProvider).buscarHistorico(patrimonioId);
    });
