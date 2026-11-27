import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/domain/ordenacao_direcao.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/utils/postgrest_filter.dart';
import '../../../core/utils/text_normalization.dart';
import '../domain/movimentacao.dart';
import '../domain/movimentacao_historico_item.dart';
import '../domain/movimentacao_listagem_item.dart';
import '../domain/movimentacao_ordenacao.dart';
import '../domain/movimentacao_repository.dart';
import '../domain/movimentacoes_resultado.dart';
import 'movimentacao_error_mapper.dart';

/// Colunas + relacionamentos exibidos pela listagem geral — uma única
/// consulta via embed do Postgrest, nunca uma por linha. `setores`/
/// `localizacoes` têm duas FKs cada (origem/destino), então cada embed
/// precisa do alias `tabela!coluna(...)` para desambiguar.
const _colunasListagem =
    'id, tipo, data_movimentacao, responsavel_origem, responsavel_destino, motivo, observacao, '
    'numero_documento, numero_chamado, patrimonio_id, origem_id, destino_id, '
    'patrimonios(numero_patrimonio, tipos_patrimonio(nome)), '
    'setor_origem:setores!origem_id(nome, sigla), '
    'setor_destino:setores!destino_id(nome, sigla), '
    'localizacao_origem:localizacoes!localizacao_origem_id(nome, setores(nome, sigla)), '
    'localizacao_destino:localizacoes!localizacao_destino_id(nome, setores(nome, sigla)), '
    'autor:profiles!realizado_por(nome)';

/// Tamanho de página usado para PAGINAR
/// [MovimentacaoRepositorySupabase.listarPorNumeroDocumento] até o total
/// real — nunca um teto arbitrário que descarte linhas.
const _tamanhoPaginaDuplicidade = 500;

/// Início (00:00) do dia LOCAL de [data], convertido para o instante UTC
/// correspondente — mesmo critério de `PatrimonioRepositorySupabase` para
/// comparar corretamente com uma coluna `timestamptz`.
DateTime _inicioDoDiaLocalEmUtc(DateTime data) =>
    DateTime(data.year, data.month, data.day).toUtc();

/// Início do dia LOCAL seguinte a [data] — limite EXCLUSIVO superior do
/// intervalo (nunca `23:59:59.999`, que pode perder registros por
/// precisão de subsegundo).
DateTime _inicioDoDiaSeguinteLocalEmUtc(DateTime data) =>
    DateTime(data.year, data.month, data.day + 1).toUtc();

class MovimentacaoRepositorySupabase implements MovimentacaoRepository {
  MovimentacaoRepositorySupabase(this._client);

  final SupabaseClient _client;

  @override
  Future<MovimentacoesResultado> listar({
    int limit = 25,
    int offset = 0,
    String? busca,
    MovimentacaoTipo? tipo,
    String? setorId,
    DateTime? periodoDe,
    DateTime? periodoAte,
    MovimentacaoOrdenacaoCampo? ordenarPor,
    OrdenacaoDirecao ordenacaoDirecao = OrdenacaoDirecao.asc,
  }) async {
    try {
      var query = _client.from('movimentacoes').select(_colunasListagem);

      final termo = busca?.trim();
      if (termo != null && termo.isNotEmpty) {
        final valor = postgrestFilterValue('%$termo%');
        // Uma única consulta extra para resolver quais patrimônios têm o
        // número buscado (nunca uma por linha da página) — mesmo padrão de
        // `PatrimonioRepositorySupabase._idsLocalizacoesPorNome`.
        final idsPatrimonio = await _idsPatrimoniosPorNumero(termo);
        final clausulas = [
          'responsavel_origem.ilike.$valor',
          'responsavel_destino.ilike.$valor',
          'numero_documento.ilike.$valor',
          'numero_chamado.ilike.$valor',
          if (idsPatrimonio.isNotEmpty)
            'patrimonio_id.in.(${idsPatrimonio.join(',')})',
        ];
        query = query.or(clausulas.join(','));
      }

      if (tipo != null) {
        query = query.eq('tipo', tipo.value);
      }

      // "Setor" sem distinguir lado: casa se o setor foi origem OU destino
      // da movimentação.
      if (setorId != null) {
        query = query.or('origem_id.eq.$setorId,destino_id.eq.$setorId');
      }

      if (periodoDe != null) {
        query = query.gte(
          'data_movimentacao',
          _inicioDoDiaLocalEmUtc(periodoDe).toIso8601String(),
        );
      }
      if (periodoAte != null) {
        query = query.lt(
          'data_movimentacao',
          _inicioDoDiaSeguinteLocalEmUtc(periodoAte).toIso8601String(),
        );
      }

      final ordenada = _aplicarOrdenacao(query, ordenarPor, ordenacaoDirecao);
      final response = await ordenada
          .range(offset, offset + limit - 1)
          .count(CountOption.exact);

      final itens = response.data
          .map(MovimentacaoListagemItem.fromJson)
          .toList();
      return MovimentacoesResultado(itens: itens, total: response.count);
    } on PostgrestException catch (e) {
      throw AppException('Falha ao listar movimentações', cause: e);
    }
  }

  /// Mapeia [campo] (vocabulário fechado, nunca texto vindo da UI) para a
  /// coluna/relacionamento real a ordenar. `id` sempre entra como critério
  /// de desempate final, na mesma direção do campo escolhido (ou DESC,
  /// mantendo o padrão histórico, quando nenhum campo foi escolhido).
  ///
  /// [MovimentacaoOrdenacaoCampo.patrimonio] ordena pelo TEXTO de
  /// `numero_patrimonio` via o embed `patrimonios` (um nível, seguro: cada
  /// movimentação referencia um único patrimônio) — mesma limitação de
  /// texto-não-numérico documentada em
  /// `PatrimonioRepositorySupabase._aplicarOrdenacao`.
  /// [origem]/[destino] ordenam pelo `nome` dos embeds ALIASADOS
  /// `setor_origem`/`setor_destino` (ver `_colunasListagem`) — o alias usado
  /// na consulta é também o nome usado para ordenar, nunca `setores` puro
  /// (que seria ambíguo: há duas FKs de `movimentacoes` para `setores`).
  ///
  /// "Equipamento" (`patrimonios.tipos_patrimonio.nome`) foi deliberadamente
  /// deixado FORA deste mapeamento — ver [MovimentacaoOrdenacaoCampo].
  PostgrestTransformBuilder<PostgrestList> _aplicarOrdenacao(
    PostgrestFilterBuilder<PostgrestList> query,
    MovimentacaoOrdenacaoCampo? campo,
    OrdenacaoDirecao direcao,
  ) {
    if (campo == null) {
      return query
          .order('data_movimentacao', ascending: false)
          .order('id', ascending: false);
    }

    final ascending = direcao == OrdenacaoDirecao.asc;
    final PostgrestTransformBuilder<PostgrestList> ordenada;
    switch (campo) {
      case MovimentacaoOrdenacaoCampo.data:
        ordenada = query.order('data_movimentacao', ascending: ascending);
      case MovimentacaoOrdenacaoCampo.patrimonio:
        ordenada = query.order(
          'numero_patrimonio',
          ascending: ascending,
          referencedTable: 'patrimonios',
        );
      case MovimentacaoOrdenacaoCampo.tipo:
        ordenada = query.order('tipo', ascending: ascending);
      case MovimentacaoOrdenacaoCampo.origem:
        ordenada = query.order(
          'nome',
          ascending: ascending,
          referencedTable: 'setor_origem',
        );
      case MovimentacaoOrdenacaoCampo.destino:
        ordenada = query.order(
          'nome',
          ascending: ascending,
          referencedTable: 'setor_destino',
        );
    }
    return ordenada.order('id', ascending: ascending);
  }

  /// Ids de `patrimonios` cujo `numero_patrimonio` contém [termo]
  /// (case-insensitive) — uma única consulta, nunca uma por linha da
  /// página.
  Future<List<String>> _idsPatrimoniosPorNumero(String termo) async {
    final rows = await _client
        .from('patrimonios')
        .select('id')
        .ilike('numero_patrimonio', '%$termo%');
    return rows.map((row) => row['id'] as String).toList();
  }

  @override
  Future<List<Movimentacao>> listarPorPatrimonio(
    String patrimonioId, {
    int limit = 20,
    int offset = 0,
  }) async {
    try {
      final rows = await _client
          .from('movimentacoes')
          .select()
          .eq('patrimonio_id', patrimonioId)
          .order('data_movimentacao', ascending: false)
          .order('criado_em', ascending: false)
          .range(offset, offset + limit - 1);

      return rows.map(Movimentacao.fromJson).toList();
    } on PostgrestException catch (e) {
      throw AppException(
        'Falha ao listar movimentações do patrimônio',
        cause: e,
      );
    }
  }

  @override
  Future<List<MovimentacaoListagemItem>> listarPorNumeroDocumento(
    String numeroDocumento, {
    List<String>? patrimonioIds,
  }) async {
    try {
      final itens = <MovimentacaoListagemItem>[];
      var offset = 0;

      // Pagina até esgotar o total real — nunca um limite fixo que possa
      // omitir linha relevante em silêncio.
      while (true) {
        var query = _client
            .from('movimentacoes')
            .select(_colunasListagem)
            .eq('numero_documento', numeroDocumento);

        // AND, nunca OR: estreita o volume lido sem arriscar perder
        // ocorrência alguma do documento (patrimonioIds é só um filtro
        // adicional, o `eq` de numero_documento continua sendo a
        // autoridade).
        if (patrimonioIds != null && patrimonioIds.isNotEmpty) {
          query = query.inFilter('patrimonio_id', patrimonioIds);
        }

        final response = await query
            .order('data_movimentacao', ascending: false)
            .order('id', ascending: false)
            .range(offset, offset + _tamanhoPaginaDuplicidade - 1)
            .count(CountOption.exact);

        itens.addAll(response.data.map(MovimentacaoListagemItem.fromJson));

        offset += _tamanhoPaginaDuplicidade;
        if (offset >= response.count || response.data.isEmpty) break;
      }

      return itens;
    } on PostgrestException catch (e) {
      throw AppException(
        'Falha ao buscar movimentações pelo número do documento',
        cause: e,
      );
    }
  }

  @override
  Future<List<MovimentacaoHistoricoItem>> listarHistoricoPorPatrimonio(
    String patrimonioId, {
    int limit = 20,
    int offset = 0,
  }) async {
    try {
      final rows = await _client
          .from('movimentacoes')
          .select(
            'id, tipo, data_movimentacao, responsavel_origem, responsavel_destino, motivo, observacao, '
            'setor_origem:setores!origem_id(nome, sigla), '
            'setor_destino:setores!destino_id(nome, sigla), '
            'localizacao_origem:localizacoes!localizacao_origem_id(nome, setores(nome, sigla)), '
            'localizacao_destino:localizacoes!localizacao_destino_id(nome, setores(nome, sigla))',
          )
          .eq('patrimonio_id', patrimonioId)
          .order('data_movimentacao', ascending: false)
          .order('criado_em', ascending: false)
          .range(offset, offset + limit - 1);

      return rows.map(MovimentacaoHistoricoItem.fromJson).toList();
    } on PostgrestException catch (e) {
      throw AppException(
        'Falha ao carregar o histórico de movimentações do patrimônio',
        cause: e,
      );
    }
  }

  @override
  Future<MovimentacaoListagemItem?> buscarPorId(String id) async {
    try {
      final row = await _client
          .from('movimentacoes')
          .select(_colunasListagem)
          .eq('id', id)
          .maybeSingle();
      if (row == null) return null;
      return MovimentacaoListagemItem.fromJson(row);
    } on PostgrestException catch (e) {
      throw AppException('Falha ao carregar a movimentação', cause: e);
    }
  }

  @override
  Future<Movimentacao> registrarMovimentacao({
    required String patrimonioId,
    required MovimentacaoTipo tipo,
    String? destinoId,
    String? localizacaoDestinoId,
    bool limparLocalizacao = false,
    String? responsavelDestino,
    String? motivo,
    String? observacao,
    String? numeroDocumento,
    String? numeroChamado,
    DateTime? dataMovimentacao,
  }) async {
    try {
      final row = await _client.rpc(
        'registrar_movimentacao',
        params: buildRegistrarMovimentacaoParams(
          patrimonioId: patrimonioId,
          tipo: tipo,
          destinoId: destinoId,
          localizacaoDestinoId: localizacaoDestinoId,
          limparLocalizacao: limparLocalizacao,
          responsavelDestino: responsavelDestino,
          motivo: motivo,
          observacao: observacao,
          numeroDocumento: numeroDocumento,
          numeroChamado: numeroChamado,
          dataMovimentacao: dataMovimentacao,
        ),
      );
      return Movimentacao.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      throw AppException(mapMovimentacaoErrorMessage(e), cause: e);
    }
  }
}

/// Monta o mapa de parâmetros enviado a `registrar_movimentacao` — função
/// pura (sem `SupabaseClient`, sem I/O), para poder testar a normalização
/// isolada de produção. Os cinco campos textuais opcionais nunca são
/// enviados como `""` — um `TextEditingController` vazio sempre produz
/// string vazia, nunca `null`, e a RPC só normaliza `p_responsavel_destino`
/// sozinha; os demais vão direto para o INSERT sem tratamento. Por isso
/// normalizamos os cinco aqui, no único lugar por onde toda chamada real
/// passa. `destinoId`/`localizacaoDestinoId` nunca passam por aqui: já são
/// ids resolvidos pela UI (nunca texto livre digitado), e `null` já é a
/// representação correta de "não informado" para os dois.
Map<String, Object?> buildRegistrarMovimentacaoParams({
  required String patrimonioId,
  required MovimentacaoTipo tipo,
  String? destinoId,
  String? localizacaoDestinoId,
  bool limparLocalizacao = false,
  String? responsavelDestino,
  String? motivo,
  String? observacao,
  String? numeroDocumento,
  String? numeroChamado,
  DateTime? dataMovimentacao,
}) {
  return {
    'p_patrimonio_id': patrimonioId,
    'p_tipo': tipo.value,
    'p_destino_id': destinoId,
    'p_responsavel_destino': nullIfBlank(responsavelDestino),
    'p_motivo': nullIfBlank(motivo),
    'p_observacao': nullIfBlank(observacao),
    'p_numero_documento': nullIfBlank(numeroDocumento),
    'p_numero_chamado': nullIfBlank(numeroChamado),
    if (dataMovimentacao != null)
      'p_data_movimentacao': dataMovimentacao.toIso8601String(),
    'p_localizacao_destino_id': localizacaoDestinoId,
    'p_limpar_localizacao': limparLocalizacao,
  };
}

final movimentacaoRepositoryProvider = Provider<MovimentacaoRepository>((ref) {
  return MovimentacaoRepositorySupabase(Supabase.instance.client);
});
