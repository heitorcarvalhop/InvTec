import 'posse_historico_item.dart';

/// Acesso à posse operacional. Repositório PRÓPRIO (e não métodos em
/// `PatrimonioRepository`) para não acoplar a feature aos demais fluxos.
abstract class PosseRepository {
  /// Atribui/altera/retira a posse via `alterar_posse_patrimonio`.
  /// [novaPosse] `null` = retirar. [posseEsperada] é a posse que a tela
  /// mostrava (controle otimista — o servidor recusa se já mudou).
  /// Lança `AppException` com mensagem amigável em qualquer recusa.
  Future<ResultadoAlteracaoPosse> alterarPosse({
    required String patrimonioId,
    required String? novaPosse,
    required String? posseEsperada,
  });

  /// Histórico do patrimônio, mais recente primeiro.
  Future<List<PosseHistoricoItem>> buscarHistorico(String patrimonioId);
}
