import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/patrimonios/posse/domain/posse_historico_item.dart';
import 'package:invtec/features/patrimonios/posse/domain/posse_nome.dart';
import 'package:invtec/features/patrimonios/posse/domain/posse_repository.dart';

/// Chamada registrada, para asserções de "o que foi enviado ao backend".
class ChamadaAlterarPosse {
  const ChamadaAlterarPosse(this.patrimonioId, this.novaPosse, this.posseEsperada);
  final String patrimonioId;
  final String? novaPosse;
  final String? posseEsperada;
}

/// Fake em memória que reproduz as regras da RPC `alterar_posse_patrimonio`
/// (no-op sem histórico, tipo da operação, controle otimista) — só para
/// testes de UI/controlador; a RPC real é testada em Postgres isolado
/// (supabase/manual/posse_functional_harness).
class FakePosseRepository implements PosseRepository {
  FakePosseRepository({
    String? posseInicial,
    this.erro,
    this.aoAlterar,
  }) : posseAtual = posseInicial;

  String? posseAtual;
  Object? erro;

  /// Gancho para refletir a mudança no repositório de patrimônios do teste.
  final void Function(String? novaPosse)? aoAlterar;

  final chamadas = <ChamadaAlterarPosse>[];
  final historico = <PosseHistoricoItem>[];

  @override
  Future<ResultadoAlteracaoPosse> alterarPosse({
    required String patrimonioId,
    required String? novaPosse,
    required String? posseEsperada,
  }) async {
    chamadas.add(ChamadaAlterarPosse(patrimonioId, novaPosse, posseEsperada));
    if (erro != null) throw erro!;
    final nova = normalizarNomePosse(novaPosse);
    if (nova == posseAtual) {
      return ResultadoAlteracaoPosse(
        alterado: false,
        posseAnterior: posseAtual,
        posseAtual: posseAtual,
      );
    }
    if (normalizarNomePosse(posseEsperada) != posseAtual) {
      throw const AppException(
        'A posse deste patrimônio foi alterada por outra operação. Recarregue e tente novamente.',
      );
    }
    final anterior = posseAtual;
    final tipo = anterior == null
        ? PosseTipoOperacao.atribuicao
        : nova == null
        ? PosseTipoOperacao.remocao
        : PosseTipoOperacao.alteracao;
    posseAtual = nova;
    historico.insert(
      0,
      PosseHistoricoItem(
        id: 'h${historico.length}',
        patrimonioId: patrimonioId,
        tipo: tipo,
        posseAnterior: anterior,
        posseNova: nova,
        realizadoPor: 'fake-user-id',
        realizadoPorNome: 'Usuário de Teste',
        realizadoEm: DateTime.utc(2026, 11, 16, 12, 15),
      ),
    );
    aoAlterar?.call(nova);
    return ResultadoAlteracaoPosse(
      alterado: true,
      tipo: tipo,
      posseAnterior: anterior,
      posseAtual: nova,
    );
  }

  @override
  Future<List<PosseHistoricoItem>> buscarHistorico(String patrimonioId) async =>
      List.of(historico);
}
