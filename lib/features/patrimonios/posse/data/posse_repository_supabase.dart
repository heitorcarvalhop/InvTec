import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/errors/app_exception.dart';
import '../domain/posse_historico_item.dart';
import '../domain/posse_nome.dart';
import '../domain/posse_repository.dart';

/// Mensagem segura (PT-BR) para um erro de `alterar_posse_patrimonio`.
/// As mensagens de validação da RPC já são em português e seguras; o resto
/// cai em texto genérico. Nunca repassa SQLSTATE/stack trace.
String mapPosseErrorMessage(Object error) {
  if (error is PostgrestException) {
    if (error.code == '42501') {
      return 'Você não possui permissão para alterar a posse deste patrimônio.';
    }
    if (error.code == 'P0001') {
      final m = error.message;
      if (m.contains('outra operação') ||
          m.contains('nome do possuidor') ||
          m.contains('Informe o nome') ||
          m.contains('baixado')) {
        return m;
      }
    }
    if (error.code == 'P0002') return 'Patrimônio não encontrado.';
  }
  return 'Não foi possível alterar a posse. Tente novamente.';
}

class PosseRepositorySupabase implements PosseRepository {
  PosseRepositorySupabase(this._client);

  final SupabaseClient _client;

  @override
  Future<ResultadoAlteracaoPosse> alterarPosse({
    required String patrimonioId,
    required String? novaPosse,
    required String? posseEsperada,
  }) async {
    try {
      final row = await _client.rpc(
        'alterar_posse_patrimonio',
        params: {
          'p_patrimonio_id': patrimonioId,
          // null = retirar; o servidor revalida tudo (cliente nunca é autoridade).
          'p_nova_posse': novaPosse == null ? null : normalizarNomePosse(novaPosse),
          'p_posse_esperada': posseEsperada,
        },
      );
      return ResultadoAlteracaoPosse.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      throw AppException(mapPosseErrorMessage(e), cause: e);
    }
  }

  @override
  Future<List<PosseHistoricoItem>> buscarHistorico(String patrimonioId) async {
    try {
      // RLS: mesma permissão que lê o patrimônio. O nome do autor só vem
      // quando `profiles` permite (ADMIN/GESTOR); senão o embed volta nulo.
      final rows = await _client
          .from('patrimonio_historico_posse')
          .select('*, realizado_por_profile:profiles!realizado_por(nome)')
          .eq('patrimonio_id', patrimonioId)
          .order('realizado_em', ascending: false);
      return rows.map(PosseHistoricoItem.fromJson).toList();
    } on PostgrestException catch (e) {
      throw AppException(mapPosseErrorMessage(e), cause: e);
    }
  }
}

final posseRepositoryProvider = Provider<PosseRepository>((ref) {
  return PosseRepositorySupabase(Supabase.instance.client);
});
