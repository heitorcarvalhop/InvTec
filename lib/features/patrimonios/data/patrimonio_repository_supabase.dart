import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/domain/ordenacao_direcao.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/utils/postgrest_filter.dart';
import '../ajuste_direto/domain/ajuste_direto_patrimonio.dart';
import '../ajuste_direto/domain/ajuste_lote_patrimonio.dart';
import '../domain/patrimonio.dart';
import '../domain/patrimonio_cadastro_lote.dart';
import '../domain/patrimonio_detalhe.dart';
import '../domain/patrimonio_ordenacao.dart';
import '../domain/patrimonio_repository.dart';
import '../domain/patrimonio_search_field.dart';
import '../domain/patrimonios_resultado.dart';
import '../domain/tombamento_historico_item.dart';
import '../domain/tombamento_normalizacao.dart';
import '../importacao/domain/comparacao_execucao.dart';
import '../retificacao/domain/retificacao_execucao.dart';
import 'patrimonio_error_mapper.dart';

/// `true` quando [texto] é composto só por dígitos (após `trim`) — usado
/// pelo modo [PatrimonioSearchField.tudo] para decidir entre tratar a
/// busca como identificador exato (`numero_patrimonio`/`numero_serie`) ou
/// como texto livre. Nunca confundir com "parece um número" de forma
/// aproximada — é uma checagem estrita de dígitos.
bool _somenteDigitos(String texto) => RegExp(r'^\d+$').hasMatch(texto);

/// Teto de itens em [PatrimoniosResultado.correspondenciasPorNumeroSerie]
/// — é só um aviso auxiliar na UI (nunca a listagem principal), não
/// precisa de paginação própria.
const _limiteCorrespondenciaSerie = 10;

/// Colunas de `patrimonios` + os relacionamentos exibidos na interface, sem
/// consulta adicional por linha (uma única viagem ao Postgrest via embed).
/// Só há uma FK de `patrimonios` para `tipos_patrimonio`/`setores`, então
/// não há ambiguidade a desambiguar (diferente de `movimentacoes`, que tem
/// duas FKs para `setores`).
const _colunasComRelacionamentos =
    '*, tipos_patrimonio(nome), setores(nome, sigla), localizacoes(nome)';

/// Agrupa os filtros combináveis por AND de [PatrimonioRepositorySupabase.listar]
/// — só para não repetir a mesma lista de parâmetros nas duas etapas de
/// [PatrimonioRepositorySupabase._listarTudoNumerico] e no caminho normal.
class _FiltrosComuns {
  const _FiltrosComuns({
    this.tipoId,
    this.status,
    this.setorId,
    this.localizacaoId,
    this.semLocalizacao = false,
    this.marca,
    this.modelo,
    this.responsavel,
    this.dataCadastroDe,
    this.dataCadastroAte,
    this.dataAquisicaoDe,
    this.dataAquisicaoAte,
  });

  final String? tipoId;
  final PatrimonioStatus? status;
  final String? setorId;
  final String? localizacaoId;
  final bool semLocalizacao;
  final String? marca;
  final String? modelo;
  final String? responsavel;
  final DateTime? dataCadastroDe;
  final DateTime? dataCadastroAte;
  final DateTime? dataAquisicaoDe;
  final DateTime? dataAquisicaoAte;
}

/// Início (00:00) do dia LOCAL de [data], convertido para o instante UTC
/// correspondente — para comparar corretamente com `data_cadastro`
/// (timestamptz) independente do fuso horário configurado no dispositivo.
DateTime _inicioDoDiaLocalEmUtc(DateTime data) =>
    DateTime(data.year, data.month, data.day).toUtc();

/// Início do dia LOCAL seguinte a [data] — usado como limite EXCLUSIVO do
/// intervalo (`< início do dia seguinte`, nunca `<= 23:59:59.999`, que
/// poderia perder registros por causa da precisão de subsegundo).
DateTime _inicioDoDiaSeguinteLocalEmUtc(DateTime data) =>
    DateTime(data.year, data.month, data.day + 1).toUtc();

/// `yyyy-MM-dd` de [data] — formato aceito por uma coluna `date` do
/// Postgres, sem nenhuma conversão de fuso (é só uma data, não um
/// instante).
String _formatarData(DateTime data) {
  final ano = data.year.toString().padLeft(4, '0');
  final mes = data.month.toString().padLeft(2, '0');
  final dia = data.day.toString().padLeft(2, '0');
  return '$ano-$mes-$dia';
}

class PatrimonioRepositorySupabase implements PatrimonioRepository {
  PatrimonioRepositorySupabase(this._client);

  final SupabaseClient _client;

  @override
  Future<Patrimonio?> buscarPorId(String id) async {
    try {
      final row = await _client
          .from('patrimonios')
          .select()
          .eq('id', id)
          .maybeSingle();
      return row == null ? null : Patrimonio.fromJson(row);
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<PatrimonioDetalhe?> buscarDetalhePorId(String id) async {
    try {
      final row = await _client
          .from('patrimonios')
          // profiles só é embutido aqui (detalhe): a policy de profiles só
          // deixa ADMIN/GESTOR verem o nome de quem não é o próprio usuário
          // — para outros perfis o embed volta nulo, e a UI só omite
          // "Criado por" (ver PatrimonioDetalhe).
          .select(
            '$_colunasComRelacionamentos, criado_por_profile:profiles(nome)',
          )
          .eq('id', id)
          .maybeSingle();
      return row == null ? null : PatrimonioDetalhe.fromJson(row);
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<Patrimonio?> buscarPorNumeroPatrimonio(String numeroPatrimonio) async {
    final numero = normalizarNumeroPatrimonio(numeroPatrimonio);
    if (numero == null) return null;

    try {
      final row = await _client
          .from('patrimonios')
          .select()
          .eq('numero_patrimonio', numero)
          .maybeSingle();
      return row == null ? null : Patrimonio.fromJson(row);
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<List<PatrimonioDetalhe>> buscarPorTombamentoAtualExato(
    String codigo,
  ) async {
    final normalizado = normalizarTombamentoParaComparacao(codigo);
    final chave = normalizado.chaveComparacao;
    if (chave == null) return const [];

    try {
      final query = _client
          .from('patrimonios')
          .select(_colunasComRelacionamentos);
      // Zeros à esquerda equivalentes (regra do projeto), mas NUNCA
      // substring: `match` é regex (Postgres `~`), ancorada em `^0*` +
      // fim de string (`$`) — ao contrário de [listar] (ILIKE '%...%',
      // pensado para o humano revisar uma lista de candidatos e, por
      // isso, sujeito a paginação), este método decide IDENTIDADE
      // automaticamente (leitor de câmera), então não pode depender de
      // nenhuma página: a chamada devolve TODAS as linhas que batem,
      // sem limit/order algum. Chave só numérica é garantida por
      // [TombamentoTipo.numerico] (nunca contém caractere de regex).
      final filtrada = normalizado.tipo == TombamentoTipo.numerico
          ? query.filter('numero_patrimonio', 'match', '^0*$chave\$')
          : query.eq('numero_patrimonio', chave);
      final rows = await filtrada;
      return rows.map(PatrimonioDetalhe.fromJson).toList();
    } on PostgrestException catch (e) {
      if (e.code == '42501') {
        throw AcessoInsuficienteException(
          mapPatrimonioErrorMessage(e),
          cause: e,
        );
      }
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<List<PatrimonioDetalhe>> buscarPorPrefixoNumeroPatrimonio(
    String prefixo, {
    int limit = 6,
  }) async {
    final termo = prefixo.trim();
    if (termo.isEmpty) return [];

    try {
      final rows = await _client
          .from('patrimonios')
          .select(_colunasComRelacionamentos)
          .ilike('numero_patrimonio', '$termo%')
          .order('numero_patrimonio', ascending: true)
          .limit(limit);
      return rows.map(PatrimonioDetalhe.fromJson).toList();
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<PatrimoniosResultado> listar({
    int limit = 25,
    int offset = 0,
    String? busca,
    PatrimonioSearchField campoBusca = PatrimonioSearchField.tudo,
    String? tipoId,
    PatrimonioStatus? status,
    String? setorId,
    String? localizacaoId,
    bool semLocalizacao = false,
    String? marca,
    String? modelo,
    String? responsavel,
    DateTime? dataCadastroDe,
    DateTime? dataCadastroAte,
    DateTime? dataAquisicaoDe,
    DateTime? dataAquisicaoAte,
    PatrimonioOrdenacaoCampo? ordenarPor,
    OrdenacaoDirecao ordenacaoDirecao = OrdenacaoDirecao.asc,
  }) async {
    try {
      final termo = busca?.trim();
      final filtrosComuns = _FiltrosComuns(
        tipoId: tipoId,
        status: status,
        setorId: setorId,
        localizacaoId: localizacaoId,
        semLocalizacao: semLocalizacao,
        marca: marca,
        modelo: modelo,
        responsavel: responsavel,
        dataCadastroDe: dataCadastroDe,
        dataCadastroAte: dataCadastroAte,
        dataAquisicaoDe: dataAquisicaoDe,
        dataAquisicaoAte: dataAquisicaoAte,
      );

      // Modo "Tudo" com consulta só de dígitos tem uma lógica própria em
      // duas etapas (nunca mistura patrimônio com série no mesmo
      // resultado) — ver [_listarTudoNumerico].
      if (termo != null &&
          termo.isNotEmpty &&
          campoBusca == PatrimonioSearchField.tudo &&
          _somenteDigitos(termo)) {
        return await _listarTudoNumerico(
          termo: termo,
          limit: limit,
          offset: offset,
          filtros: filtrosComuns,
          ordenarPor: ordenarPor,
          ordenacaoDirecao: ordenacaoDirecao,
        );
      }

      var query = _client
          .from('patrimonios')
          .select(_colunasComRelacionamentos);

      if (termo != null && termo.isNotEmpty) {
        final resultado = await _aplicarFiltroBusca(query, campoBusca, termo);
        if (resultado == null) {
          // Ex.: modo "Localização" sem nenhuma localização cujo nome
          // corresponda ao termo — zero patrimônios podem casar, e ir ao
          // banco de qualquer forma só devolveria uma lista vazia do mesmo
          // jeito.
          return const PatrimoniosResultado(itens: [], total: 0);
        }
        query = resultado;
      }
      query = _aplicarFiltrosComuns(query, filtrosComuns);
      final resultado = await _executarConsulta(
        query,
        limit: limit,
        offset: offset,
        ordenarPor: ordenarPor,
        ordenacaoDirecao: ordenacaoDirecao,
      );

      // Busca por tombamento ANTERIOR (Fase 3) só faz sentido quando o
      // campo selecionado é especificamente "Patrimônio" — modos de texto
      // livre (marca, descrição, responsável, localização) nunca cruzam
      // com tombamento. O modo "Tudo" numérico já é tratado em
      // [_listarTudoNumerico], que tem sua própria chamada equivalente.
      if (termo != null &&
          termo.isNotEmpty &&
          campoBusca == PatrimonioSearchField.patrimonio) {
        final anteriores = await _buscarAnteriorSemDuplicar(
          termo: termo,
          jaPresentes: resultado.itens,
        );
        if (anteriores.isNotEmpty) {
          return PatrimoniosResultado(
            itens: resultado.itens,
            total: resultado.total,
            correspondenciasPorTombamentoAnterior: anteriores,
          );
        }
      }
      return resultado;
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  /// Chama [buscarPorTombamentoAnterior] e remove (por `id`) qualquer
  /// patrimônio que já apareça em [jaPresentes] — "evitar retornar o mesmo
  /// patrimônio várias vezes quando ele corresponder por critérios
  /// diferentes" (Fase 4). Nunca lança: [buscarPorTombamentoAnterior] já
  /// devolve lista vazia em vez de erro quando o histórico não está
  /// disponível.
  Future<List<PatrimonioEncontradoPorAnterior>> _buscarAnteriorSemDuplicar({
    required String termo,
    required List<PatrimonioDetalhe> jaPresentes,
  }) async {
    final anteriores = await buscarPorTombamentoAnterior(termo);
    if (anteriores.isEmpty) return anteriores;
    final idsJaPresentes = jaPresentes.map((d) => d.patrimonio.id).toSet();
    return anteriores
        .where((a) => !idsJaPresentes.contains(a.patrimonio.patrimonio.id))
        .toList();
  }

  /// Busca em duas etapas LÓGICAS para o modo "Tudo" quando a consulta é só
  /// dígitos — nunca uma única `OR` misturando patrimônio e série (o que
  /// fazia "2703522" devolver visualmente o patrimônio 2703532, só porque é
  /// o número de série dele).
  ///
  /// Etapa 1: `numero_patrimonio` por QUALQUER SEQUÊNCIA CONTÍGUA de
  /// dígitos (`ILIKE '%termo%'`, Fase 2 da pesquisa inteligente) — "234"
  /// encontra "123456" (meio), "3636" encontra "3636001"/"3636127"
  /// (início), "456" encontra "123456" (fim). Isso inclui a correspondência
  /// EXATA e por PREFIXO como casos particulares, então todo comportamento
  /// anterior continua funcionando, só ampliado. [termo] é normalizado pela
  /// mesma regra de equivalência de zeros à esquerda do resto do projeto
  /// (`normalizarTombamentoParaComparacao` — zeros à esquerda nunca fazem
  /// parte da identidade de um tombamento puramente numérico) ANTES de
  /// virar o padrão `ILIKE`: isso também corrige um comportamento
  /// pré-existente em que buscar com zeros à esquerda (ex. "00123456")
  /// nunca encontrava o patrimônio armazenado sem eles ("123456") — ver
  /// relatório da Fase 1 desta tarefa.
  ///
  /// Uma busca por substring (`%termo%`) não pode usar o índice B-tree de
  /// `numero_patrimonio` da mesma forma que um prefixo (`termo%`) — vira
  /// sequential scan. Com os ~1.468 patrimônios atuais isso é
  /// imperceptível; documentado aqui para quem for investigar desempenho
  /// se a base crescer muito (um índice trigram — `pg_trgm` + GIN — seria a
  /// forma correta de acelerar isso, mas é uma mudança de schema, fora do
  /// escopo desta tarefa que não aplica migrations).
  ///
  /// Etapa 2: só executa uma SEGUNDA consulta (nunca N+1: uma única query
  /// extra, e só quando a etapa 1 não achou nada) por `numero_serie =
  /// termo` (exato) — o retorno vai em
  /// [PatrimoniosResultado.correspondenciasPorNumeroSerie], NUNCA em
  /// [PatrimoniosResultado.itens], para a UI nunca apresentar isso como se
  /// fosse o patrimônio pesquisado.
  ///
  /// Em QUALQUER saída (etapa 1 com resultado, ou etapa 2), também busca
  /// correspondências por TOMBAMENTO ANTERIOR (Fase 3) e as anexa — nunca
  /// oculta esse resultado só porque a etapa 1 já achou algo pelo
  /// tombamento atual (Fase 4: "não ocultar outros resultados válidos").
  Future<PatrimoniosResultado> _listarTudoNumerico({
    required String termo,
    required int limit,
    required int offset,
    required _FiltrosComuns filtros,
    required PatrimonioOrdenacaoCampo? ordenarPor,
    required OrdenacaoDirecao ordenacaoDirecao,
  }) async {
    final chave = normalizarTombamentoParaComparacao(termo).chaveComparacao;
    // somenteZeros ou (impossível aqui, já que _somenteDigitos garantiu
    // dígitos) não-numérico: sem chave válida, não há o que buscar por
    // tombamento — mas o termo BRUTO ainda pode bater uma série exata.
    if (chave == null) {
      return _buscarSoPorSerie(termo: termo, filtros: filtros);
    }

    var queryPatrimonio = _client
        .from('patrimonios')
        .select(_colunasComRelacionamentos)
        .ilike('numero_patrimonio', '%$chave%');
    queryPatrimonio = _aplicarFiltrosComuns(queryPatrimonio, filtros);
    final resultadoPatrimonio = await _executarConsulta(
      queryPatrimonio,
      limit: limit,
      offset: offset,
      ordenarPor: ordenarPor,
      ordenacaoDirecao: ordenacaoDirecao,
    );

    final anteriores = await _buscarAnteriorSemDuplicar(
      termo: termo,
      jaPresentes: resultadoPatrimonio.itens,
    );

    if (resultadoPatrimonio.total > 0) {
      return anteriores.isEmpty
          ? resultadoPatrimonio
          : PatrimoniosResultado(
              itens: resultadoPatrimonio.itens,
              total: resultadoPatrimonio.total,
              correspondenciasPorTombamentoAnterior: anteriores,
            );
    }

    final resultadoSerie = await _buscarSoPorSerie(
      termo: termo,
      filtros: filtros,
    );
    return PatrimoniosResultado(
      itens: const [],
      total: 0,
      correspondenciasPorNumeroSerie:
          resultadoSerie.correspondenciasPorNumeroSerie,
      correspondenciasPorTombamentoAnterior: anteriores,
    );
  }

  /// Etapa 2 isolada (ver [_listarTudoNumerico]) — `numero_serie = termo`
  /// (exato, nunca substring: série pode conter letras/hífens e um
  /// `ILIKE '%...%'` geraria falsos positivos demais para ser útil aqui).
  Future<PatrimoniosResultado> _buscarSoPorSerie({
    required String termo,
    required _FiltrosComuns filtros,
  }) async {
    var querySerie = _client
        .from('patrimonios')
        .select(_colunasComRelacionamentos)
        .eq('numero_serie', termo);
    querySerie = _aplicarFiltrosComuns(querySerie, filtros);
    final resultadoSerie = await _executarConsulta(
      querySerie,
      limit: _limiteCorrespondenciaSerie,
      offset: 0,
    );
    return PatrimoniosResultado(
      itens: const [],
      total: 0,
      correspondenciasPorNumeroSerie: resultadoSerie.itens,
    );
  }

  /// Aplica tipo/status/setor/localização/marca/modelo/responsável/datas —
  /// todos opcionais, combinados por AND. Usado pelo caminho normal e pelas
  /// duas etapas de [_listarTudoNumerico], sempre com a mesma lógica (nunca
  /// duplicada).
  PostgrestFilterBuilder<PostgrestList> _aplicarFiltrosComuns(
    PostgrestFilterBuilder<PostgrestList> query,
    _FiltrosComuns filtros,
  ) {
    var resultado = query;
    if (filtros.tipoId != null) {
      resultado = resultado.eq('tipo_id', filtros.tipoId!);
    }
    if (filtros.status != null) {
      resultado = resultado.eq('status', filtros.status!.value);
    }
    if (filtros.setorId != null) {
      resultado = resultado.eq('setor_atual_id', filtros.setorId!);
    }

    // Por id exato, nunca por texto — e "Sem localização" é mutuamente
    // exclusivo com um id específico (a UI garante isso).
    if (filtros.semLocalizacao) {
      resultado = resultado.isFilter('localizacao_atual_id', null);
    } else if (filtros.localizacaoId != null) {
      resultado = resultado.eq('localizacao_atual_id', filtros.localizacaoId!);
    }

    final marca = filtros.marca?.trim();
    if (marca != null && marca.isNotEmpty) {
      resultado = resultado.ilike('marca', '%$marca%');
    }
    final modelo = filtros.modelo?.trim();
    if (modelo != null && modelo.isNotEmpty) {
      resultado = resultado.ilike('modelo', '%$modelo%');
    }
    final responsavel = filtros.responsavel?.trim();
    if (responsavel != null && responsavel.isNotEmpty) {
      resultado = resultado.ilike('responsavel_atual', '%$responsavel%');
    }

    // `data_cadastro` é timestamptz — usar `>= início do dia` e `< início
    // do dia seguinte` (nunca `23:59:59.999`), convertendo o dia local do
    // dispositivo para o instante UTC correspondente.
    if (filtros.dataCadastroDe != null) {
      resultado = resultado.gte(
        'data_cadastro',
        _inicioDoDiaLocalEmUtc(filtros.dataCadastroDe!).toIso8601String(),
      );
    }
    if (filtros.dataCadastroAte != null) {
      resultado = resultado.lt(
        'data_cadastro',
        _inicioDoDiaSeguinteLocalEmUtc(
          filtros.dataCadastroAte!,
        ).toIso8601String(),
      );
    }

    // `data_aquisicao` é `date` (sem hora) — comparação direta, sem
    // conversão de fuso, ambos os limites inclusivos.
    if (filtros.dataAquisicaoDe != null) {
      resultado = resultado.gte(
        'data_aquisicao',
        _formatarData(filtros.dataAquisicaoDe!),
      );
    }
    if (filtros.dataAquisicaoAte != null) {
      resultado = resultado.lte(
        'data_aquisicao',
        _formatarData(filtros.dataAquisicaoAte!),
      );
    }

    return resultado;
  }

  /// Executa a consulta paginada e conta o total — registros mais recentes
  /// primeiro: é o que mais importa logo após o cadastro (validar o que
  /// acabou de ser criado) e não exige nenhuma convenção sobre número
  /// patrimonial (que é opcional e texto livre). `id` como critério de
  /// desempate: `data_cadastro` sozinho não é único (a carga inicial da
  /// GETEC tem várias linhas com o mesmo instante), e sem uma ordem
  /// totalmente determinística um registro pode "pular" de página ou
  /// repetir entre duas páginas consecutivas.
  Future<PatrimoniosResultado> _executarConsulta(
    PostgrestFilterBuilder<PostgrestList> query, {
    required int limit,
    required int offset,
    PatrimonioOrdenacaoCampo? ordenarPor,
    OrdenacaoDirecao ordenacaoDirecao = OrdenacaoDirecao.asc,
  }) async {
    final ordenada = _aplicarOrdenacao(query, ordenarPor, ordenacaoDirecao);
    final response = await ordenada
        .range(offset, offset + limit - 1)
        .count(CountOption.exact);

    final itens = response.data.map(PatrimonioDetalhe.fromJson).toList();
    return PatrimoniosResultado(itens: itens, total: response.count);
  }

  /// Mapeia [campo] (vocabulário fechado, nunca texto vindo da UI — ver
  /// seção de segurança do pedido original) para a coluna/relacionamento
  /// real a ordenar. `id` sempre entra como critério de desempate final, na
  /// MESMA direção do campo escolhido (ou DESC, mantendo o padrão histórico,
  /// quando nenhum campo foi escolhido) — sem ele, `data_cadastro` sozinho
  /// (e qualquer um dos novos campos) pode repetir valor entre linhas, e sem
  /// uma ordem totalmente determinística um registro pode "pular" de página.
  ///
  /// [PatrimonioOrdenacaoCampo.numeroPatrimonio] ordena por TEXTO
  /// (`numero_patrimonio` é `text`, pode conter valores não-numéricos
  /// legados — ver docs/database.md): "10" vem antes de "2". Uma ordenação
  /// numérica de verdade exigiria uma coluna/índice calculado novo (fora do
  /// escopo desta tarefa, que não altera schema/migrations) — ver relatório.
  ///
  /// [PatrimonioOrdenacaoCampo.equipamento]/[setor]/[localizacao] ordenam
  /// pelo NOME do relacionamento embutido (`referencedTable`) — seguro aqui
  /// porque `patrimonios` tem só uma FK para cada uma dessas tabelas (nunca
  /// ambíguo, ao contrário de `movimentacoes`, que tem duas FKs para
  /// `setores`/`localizacoes`).
  PostgrestTransformBuilder<PostgrestList> _aplicarOrdenacao(
    PostgrestFilterBuilder<PostgrestList> query,
    PatrimonioOrdenacaoCampo? campo,
    OrdenacaoDirecao direcao,
  ) {
    if (campo == null) {
      return query
          .order('data_cadastro', ascending: false)
          .order('id', ascending: false);
    }

    final ascending = direcao == OrdenacaoDirecao.asc;
    final PostgrestTransformBuilder<PostgrestList> ordenada;
    switch (campo) {
      case PatrimonioOrdenacaoCampo.numeroPatrimonio:
        ordenada = query.order('numero_patrimonio', ascending: ascending);
      case PatrimonioOrdenacaoCampo.equipamento:
        ordenada = query.order(
          'nome',
          ascending: ascending,
          referencedTable: 'tipos_patrimonio',
        );
      case PatrimonioOrdenacaoCampo.marca:
        ordenada = query.order('marca', ascending: ascending);
      case PatrimonioOrdenacaoCampo.setor:
        ordenada = query.order(
          'nome',
          ascending: ascending,
          referencedTable: 'setores',
        );
      case PatrimonioOrdenacaoCampo.localizacao:
        ordenada = query.order(
          'nome',
          ascending: ascending,
          referencedTable: 'localizacoes',
        );
      case PatrimonioOrdenacaoCampo.status:
        ordenada = query.order('status', ascending: ascending);
      case PatrimonioOrdenacaoCampo.criadoEm:
        ordenada = query.order('data_cadastro', ascending: ascending);
    }
    return ordenada.order('id', ascending: ascending);
  }

  /// Aplica o filtro de busca sobre [query], de acordo com [campo] —
  /// [PatrimonioSearchField.patrimonio] busca por QUALQUER SEQUÊNCIA
  /// CONTÍGUA de dígitos de `numero_patrimonio` (`ILIKE '%termo%'`, em
  /// qualquer posição): "3636" encontra "3636001"/"3636127" E "1236360". A
  /// correspondência exata continua funcionando como caso particular.
  ///
  /// Retorna `null` quando já se sabe, sem consultar `patrimonios`, que
  /// NENHUM registro pode corresponder (hoje só o modo "Localização" sem
  /// nenhum nome correspondente) — o chamador então nem executa a consulta
  /// principal.
  ///
  /// Nunca chamado para o modo [PatrimonioSearchField.tudo] com consulta só
  /// de dígitos — esse caso é interceptado antes, em [listar], e vai para
  /// [_listarTudoNumerico].
  Future<PostgrestFilterBuilder<PostgrestList>?> _aplicarFiltroBusca(
    PostgrestFilterBuilder<PostgrestList> query,
    PatrimonioSearchField campo,
    String termo,
  ) async {
    switch (campo) {
      case PatrimonioSearchField.patrimonio:
        // Mesma correção da Fase 2/1 do modo "Tudo" (ver
        // [_listarTudoNumerico]): sequência contígua em qualquer posição
        // (nunca só prefixo) + equivalência de zeros à esquerda.
        final chave =
            normalizarTombamentoParaComparacao(termo).chaveComparacao ??
            normalizarNumeroPatrimonio(termo)!;
        return query.ilike('numero_patrimonio', '%$chave%');

      case PatrimonioSearchField.numeroSerie:
        // `.ilike()` é uma chamada direta do builder (não um `.or()`
        // montado à mão) — o padrão vai cru, sem `postgrestFilterValue`
        // (essa função só serve para escapar `,`/`(`/`)` dentro de uma
        // string `or=` construída manualmente; usá-la aqui enviaria aspas
        // literais como parte do padrão e nunca casaria com nada real).
        return query.ilike('numero_serie', '%$termo%');

      case PatrimonioSearchField.equipamentoDescricao:
        return query.ilike('descricao', '%$termo%');

      case PatrimonioSearchField.marcaModelo:
        // aqui sim: dentro de um `.or(...)` montado à mão, então precisa
        // do escape de `postgrestFilterValue`.
        final valor = postgrestFilterValue('%$termo%');
        return query.or('marca.ilike.$valor,modelo.ilike.$valor');

      case PatrimonioSearchField.responsavel:
        return query.ilike('responsavel_atual', '%$termo%');

      case PatrimonioSearchField.localizacao:
        final ids = await _idsLocalizacoesPorNome(termo);
        if (ids.isEmpty) return null;
        return query.inFilter('localizacao_atual_id', ids);

      case PatrimonioSearchField.tudo:
        // consulta só de dígitos nunca chega aqui (ver acima); só sobra o
        // ramo textual — mantém `numero_patrimonio` exato quando
        // aplicável, nunca substring nele.
        final valor = postgrestFilterValue('%$termo%');
        final numero = normalizarNumeroPatrimonio(termo)!;
        final ids = await _idsLocalizacoesPorNome(termo);
        final clausulas = [
          'numero_patrimonio.eq.${postgrestFilterValue(numero)}',
          'numero_serie.ilike.$valor',
          'marca.ilike.$valor',
          'modelo.ilike.$valor',
          'descricao.ilike.$valor',
          'responsavel_atual.ilike.$valor',
          if (ids.isNotEmpty) 'localizacao_atual_id.in.(${ids.join(',')})',
        ];
        return query.or(clausulas.join(','));
    }
  }

  /// Ids de `localizacoes` cujo `nome` contém [termo] (case-insensitive) —
  /// uma única consulta, nunca uma por patrimônio (proibido N+1). Usado
  /// tanto pelo modo dedicado "Localização" quanto pelo modo "Tudo"
  /// textual. Chamada direta de `.ilike()` — padrão cru, sem
  /// `postgrestFilterValue` (ver comentário em [_aplicarFiltroBusca]).
  Future<List<String>> _idsLocalizacoesPorNome(String termo) async {
    final rows = await _client
        .from('localizacoes')
        .select('id')
        .ilike('nome', '%$termo%');
    return rows.map((row) => row['id'] as String).toList();
  }

  @override
  Future<Patrimonio> cadastrar({
    required String tipoId,
    required String destinoId,
    String? numeroPatrimonio,
    String? numeroSerie,
    String? marca,
    String? modelo,
    String? descricao,
    String? observacao,
    DateTime? dataAquisicao,
    String? origemId,
    String? localizacaoOrigemId,
    String? localizacaoDestinoId,
    String? responsavelOrigem,
    String? responsavelDestino,
    String? motivo,
    String? observacaoMovimentacao,
    DateTime? dataMovimentacao,
  }) async {
    try {
      final row = await _client.rpc(
        'cadastrar_patrimonio',
        params: {
          'p_tipo_id': tipoId,
          'p_destino_id': destinoId,
          'p_numero_patrimonio': numeroPatrimonio,
          'p_numero_serie': numeroSerie,
          'p_marca': _semEspacosOuNulo(marca),
          'p_modelo': _semEspacosOuNulo(modelo),
          'p_descricao': _semEspacosOuNulo(descricao),
          'p_observacao': _semEspacosOuNulo(observacao),
          if (dataAquisicao != null)
            'p_data_aquisicao': dataAquisicao.toIso8601String().substring(
              0,
              10,
            ),
          'p_origem_id': origemId,
          'p_responsavel_origem': responsavelOrigem,
          'p_responsavel_destino': responsavelDestino,
          'p_motivo': _semEspacosOuNulo(motivo),
          'p_observacao_movimentacao': _semEspacosOuNulo(
            observacaoMovimentacao,
          ),
          if (dataMovimentacao != null)
            'p_data_movimentacao': dataMovimentacao.toIso8601String(),
          'p_localizacao_destino_id': localizacaoDestinoId,
          'p_localizacao_origem_id': localizacaoOrigemId,
        },
      );
      return Patrimonio.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<ResultadoCadastroLote> cadastrarLote({
    required String tipoId,
    required String destinoId,
    required String operacaoId,
    required String loteId,
    String? numeroPatrimonio,
    String? numeroSerie,
    String? marca,
    String? modelo,
    String? descricao,
    String? observacao,
    DateTime? dataAquisicao,
    String? origemId,
    String? localizacaoOrigemId,
    String? localizacaoDestinoId,
    String? responsavelOrigem,
    String? responsavelDestino,
    String? motivo,
    String? observacaoMovimentacao,
    DateTime? dataMovimentacao,
    String? origemArquivo,
    int? origemLinha,
  }) async {
    try {
      // ÚNICA chamada: `cadastrar_patrimonio_lote` faz o mesmo que
      // `cadastrar_patrimonio` (cadastro + movimentação inicial ENTRADA,
      // atomicamente), mais a idempotência por `p_operacao_id`/`p_lote_id`
      // e a rastreabilidade de origem — mesma disciplina já usada por
      // `aplicar_decisao_comparacao_patrimonio`/`retificar_unidade_patrimonio`.
      final row = await _client.rpc(
        operacaoCadastrarPatrimonioLote,
        params: {
          'p_tipo_id': tipoId,
          'p_destino_id': destinoId,
          'p_numero_patrimonio': numeroPatrimonio,
          'p_numero_serie': numeroSerie,
          'p_marca': _semEspacosOuNulo(marca),
          'p_modelo': _semEspacosOuNulo(modelo),
          'p_descricao': _semEspacosOuNulo(descricao),
          'p_observacao': _semEspacosOuNulo(observacao),
          if (dataAquisicao != null)
            'p_data_aquisicao': dataAquisicao.toIso8601String().substring(
              0,
              10,
            ),
          'p_origem_id': origemId,
          'p_responsavel_origem': responsavelOrigem,
          'p_responsavel_destino': responsavelDestino,
          'p_motivo': _semEspacosOuNulo(motivo),
          'p_observacao_movimentacao': _semEspacosOuNulo(
            observacaoMovimentacao,
          ),
          if (dataMovimentacao != null)
            'p_data_movimentacao': dataMovimentacao.toIso8601String(),
          'p_localizacao_destino_id': localizacaoDestinoId,
          'p_localizacao_origem_id': localizacaoOrigemId,
          'p_operacao_id': operacaoId,
          'p_lote_id': loteId,
          'p_origem_arquivo': origemArquivo,
          'p_origem_linha': origemLinha,
        },
      );
      return ResultadoCadastroLote.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<Patrimonio> atualizar({
    required String id,
    String? numeroPatrimonio,
    String? numeroSerie,
    required String tipoId,
    String? marca,
    String? modelo,
    String? descricao,
    String? observacao,
    DateTime? dataAquisicao,
  }) async {
    try {
      final row = await _client
          .from('patrimonios')
          .update({
            'numero_patrimonio': numeroPatrimonio,
            'numero_serie': numeroSerie,
            'tipo_id': tipoId,
            'marca': _semEspacosOuNulo(marca),
            'modelo': _semEspacosOuNulo(modelo),
            'descricao': _semEspacosOuNulo(descricao),
            'observacao': _semEspacosOuNulo(observacao),
            'data_aquisicao': dataAquisicao?.toIso8601String().substring(0, 10),
          })
          .eq('id', id)
          .select()
          .single();
      return Patrimonio.fromJson(row);
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<List<PatrimonioDetalhe>> buscarPorNumerosPatrimonio(
    List<String> numeros,
  ) async {
    if (numeros.isEmpty) return [];
    try {
      final resultado = <PatrimonioDetalhe>[];
      // Consulta em lotes: evita tanto o N+1 (uma requisição por número)
      // quanto uma URL excessivamente longa quando a planilha tem milhares
      // de linhas.
      for (final lote in _emLotes(numeros, _tamanhoLoteConsulta)) {
        final rows = await _client
            .from('patrimonios')
            .select(_colunasComRelacionamentos)
            .inFilter('numero_patrimonio', lote);
        resultado.addAll(rows.map(PatrimonioDetalhe.fromJson));
      }
      return resultado;
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<Set<String>> buscarNumerosSerieExistentes(
    List<String> numerosSerie,
  ) async {
    if (numerosSerie.isEmpty) return {};
    try {
      final resultado = <String>{};
      for (final lote in _emLotes(numerosSerie, _tamanhoLoteConsulta)) {
        final rows = await _client
            .from('patrimonios')
            .select('numero_serie')
            .inFilter('numero_serie', lote);
        resultado.addAll(rows.map((row) => row['numero_serie'] as String));
      }
      return resultado;
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<ResultadoRetificacaoUnidade> retificarUnidadePatrimonio(
    ItemRetificacaoParaExecutar item,
  ) async {
    try {
      // ÚNICA chamada: `retificar_unidade_patrimonio` trava o patrimônio,
      // revalida tombamento/versão esperados e chama `registrar_movimentacao`
      // (`RETIFICACAO_CADASTRAL`) por dentro, tudo na MESMA transação no
      // servidor — ver migration `20261022140000_add_retificacao_cadastral_
      // unidade.sql`.
      final row = await _client.rpc(
        operacaoRetificarUnidade,
        params: {
          'p_operacao_id': item.operacaoId,
          'p_lote_id': item.loteId,
          'p_patrimonio_id': item.patrimonioId,
          'p_tombamento_esperado': item.tombamentoEsperado,
          'p_versao_esperada': item.versaoEsperada.toIso8601String(),
          'p_setor_origem_esperado': item.setorOrigemEsperadoId,
          'p_setor_destino_id': item.setorDestinoId,
          'p_justificativa': item.justificativa,
          'p_localizacao_destino_id': item.localizacaoDestinoId,
        },
      );
      return ResultadoRetificacaoUnidade.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      // Mesma distinção de `aplicarDecisaoComparacao`: uma falha de
      // transporte (proxy/gateway) nunca vira
      // [RetificacaoExecucaoFalhouException] — passa adiante sem
      // tratamento, para quem chama tratar como resultado DESCONHECIDO
      // (preserva `item`, nunca gera um novo operacaoId).
      if (ehFalhaDeTransporteRetificacao(e.code)) rethrow;
      throw falhaDeExecucaoRetificacao(
        codigo: e.code,
        mensagemDoServidor: e.message,
        detalhes: e.details?.toString(),
        dica: e.hint,
        cause: e,
      );
    }
  }

  @override
  Future<ResultadoAplicacaoDecisao> aplicarDecisaoComparacao(
    DecisaoItemParaExecutar decisao,
  ) async {
    try {
      // ÚNICA chamada: `aplicar_decisao_comparacao_patrimonio` trava o
      // patrimônio, revalida a versão e — quando há alteração de setor/
      // localização — chama `registrar_movimentacao` por dentro, tudo na
      // MESMA transação no servidor. O cliente nunca decompõe isso em duas
      // chamadas separadas.
      final row = await _client.rpc(
        operacaoAplicarDecisaoComparacao,
        params: {
          'p_operacao_id': decisao.operacaoId,
          'p_lote_id': decisao.loteId,
          'p_patrimonio_id': decisao.patrimonioId,
          'p_versao_esperada': decisao.versaoEsperada.toIso8601String(),
          'p_justificativa': decisao.justificativa,
          'p_numero_serie': decisao.numeroSerie,
          'p_marca': decisao.marca,
          'p_modelo': decisao.modelo,
          'p_descricao': decisao.descricao,
          'p_observacao': decisao.observacao,
          'p_novo_setor_id': decisao.novoSetorId,
          'p_nova_localizacao_id': decisao.novaLocalizacaoId,
        },
      );
      return ResultadoAplicacaoDecisao.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      // Nem toda `PostgrestException` é uma recusa DEFINITIVA do servidor:
      // uma falha de transporte (proxy/gateway 502/503/504, 500, timeout
      // 408) chega aqui também como `PostgrestException`, mas com `code`
      // sendo o status HTTP cru, nunca um SQLSTATE real — ver
      // [ehFalhaDeTransporte]. Só uma recusa SQL de verdade (transação
      // desfeita, nada escrito) vira [ComparacaoExecucaoFalhouException];
      // uma falha de transporte passa adiante sem tratamento, para
      // [ComparacaoExecucaoController] tratar como resultado DESCONHECIDO
      // (preserva `decisao`, nunca gera um novo operacaoId).
      if (ehFalhaDeTransporte(e.code)) rethrow;
      throw falhaDeExecucaoComparacao(
        codigo: e.code,
        mensagemDoServidor: e.message,
        detalhes: e.details?.toString(),
        dica: e.hint,
        cause: e,
      );
    }
  }

  @override
  Future<ResultadoAplicacaoDecisao?> buscarExecucaoComparacaoPorOperacaoId(
    String operacaoId,
  ) async {
    try {
      // SELECT direto — nunca uma RPC: a tabela só é ESCRITA pela função
      // SECURITY DEFINER; esta leitura respeita a RLS já instalada
      // (`patrimonio_comparacao_execucoes_select`, restrita a ADMIN — que
      // deliberadamente deixa QUALQUER ADMIN ler QUALQUER linha). Por isso
      // uma leitura nunca pode ser confundida com "esta é a MINHA tentativa
      // pendente": só aceitamos o resultado se `criado_por` bater com a
      // sessão ATUAL.
      final row = await _client
          .from('patrimonio_comparacao_execucoes')
          .select('resultado, criado_por')
          .eq('operacao_id', operacaoId)
          .maybeSingle();
      if (row == null) return null;
      final usuarioAtualId = _client.auth.currentUser?.id;
      if (row['criado_por'] != usuarioAtualId) {
        throw AppException(
          'A operação $operacaoId não pertence à sessão atual.',
        );
      }
      return ResultadoAplicacaoDecisao.fromJson(
        row['resultado'] as Map<String, dynamic>,
      );
    } on PostgrestException catch (e) {
      // Falha de LEITURA (rede/permissão) — NUNCA convertida em `null`: o
      // chamador não pode confundir "não consegui perguntar" com "perguntei
      // e não achei nada" (mesma garantia de `buscarLotePorId` do SEI).
      throw AppException(
        'Falha ao consultar o resultado da operação $operacaoId',
        cause: e,
      );
    }
  }

  @override
  Future<List<PatrimonioEncontradoPorAnterior>> buscarPorTombamentoAnterior(
    String termo,
  ) async {
    // Protegido ENQUANTO a migration 3A.4 não estiver aplicada — ver o
    // comentário de [historicoTombamentosDisponivel]. Nunca consulta a
    // tabela quando a flag estiver `false` (o caminho comum hoje).
    if (!historicoTombamentosDisponivel) return const [];

    final chave = normalizarTombamentoParaComparacao(termo).chaveComparacao;
    if (chave == null) return const [];

    try {
      // Embed de `patrimonios` a partir de `patrimonio_tombamentos_
      // historico` (FK `patrimonio_id` — única FK dessa tabela para
      // `patrimonios`, sem ambiguidade a desambiguar). `sequencia desc`
      // (nunca `registrado_em`, que pode empatar dentro da mesma
      // transação — ver migration 3A.2) garante que, se o MESMO
      // patrimônio tiver mais de uma linha de histórico com a mesma chave
      // normalizada (ex.: uma troca e volta), ficamos com a mais recente
      // ao desduplicar abaixo.
      final rows = await _client
          .from('patrimonio_tombamentos_historico')
          .select(
            'numero_anterior, origem, sequencia, patrimonios!inner($_colunasComRelacionamentos)',
          )
          .eq('numero_anterior_normalizado', chave)
          .order('sequencia', ascending: false);

      final porPatrimonioId = <String, PatrimonioEncontradoPorAnterior>{};
      for (final row in rows) {
        final patrimonioJson = row['patrimonios'] as Map<String, dynamic>;
        final detalhe = PatrimonioDetalhe.fromJson(patrimonioJson);
        // `sequencia desc` + "primeira vez que vejo este id ganha" = a
        // linha de histórico mais recente para cada patrimônio — nunca
        // duplica o mesmo bem só porque ele trocou de/para esta chave mais
        // de uma vez.
        porPatrimonioId.putIfAbsent(
          detalhe.patrimonio.id,
          () => PatrimonioEncontradoPorAnterior(
            patrimonio: detalhe,
            numeroAnteriorEncontrado:
                (row['numero_anterior'] as String?) ?? termo,
            origem: row['origem'] as String,
          ),
        );
      }
      return porPatrimonioId.values.toList();
    } on PostgrestException catch (e) {
      // 42P01 = undefined_table (Postgres) — a migration 3A.4 ainda não
      // foi aplicada. Segunda camada de proteção, redundante com a flag
      // [historicoTombamentosDisponivel] acima: nunca deixa a pesquisa
      // principal quebrar por causa da tabela de histórico não existir,
      // mesmo que a flag seja ligada por engano antes da hora.
      if (e.code == '42P01') return const [];
      // Mesma distinção de [buscarPorTombamentoAtualExato]: falta de
      // permissão nunca pode ser confundida com "não encontrado" nem com
      // uma falha de rede comum por quem chama (ex.: o leitor de câmera).
      if (e.code == '42501') {
        throw AcessoInsuficienteException(
          mapPatrimonioErrorMessage(e),
          cause: e,
        );
      }
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<List<TombamentoHistoricoItem>> buscarHistoricoTombamentosPorId(
    String patrimonioId,
  ) async {
    try {
      final rows = await _client
          .from('patrimonio_tombamentos_historico')
          .select(
            'sequencia, numero_anterior, numero_novo, origem, registrado_em, '
            'data_efetiva_alteracao, observacao',
          )
          .eq('patrimonio_id', patrimonioId)
          // Mais recente primeiro — mesma convenção de
          // MovimentacaoRepositorySupabase.listarHistoricoPorPatrimonio.
          // Nunca `registrado_em` isolado (pode empatar na mesma transação).
          .order('sequencia', ascending: false);

      return rows.map(TombamentoHistoricoItem.fromJson).toList();
    } on PostgrestException catch (e) {
      // 42P01 = undefined_table — mesma defesa de buscarPorTombamentoAnterior:
      // esta seção da tela de detalhe nunca quebra por a tabela ainda não
      // existir (ex.: ambiente sem a migration 3A.4 aplicada).
      if (e.code == '42P01') return const [];
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<Patrimonio> ajustarPatrimonioAdmin({
    required String patrimonioId,
    required String setorDestinoId,
    String? localizacaoDestinoId,
    String? observacao,
  }) async {
    try {
      // ÚNICA chamada: `ajustar_patrimonio_admin` grava o novo setor/
      // localização por UPDATE direto (nunca `registrar_movimentacao` — este
      // ajuste é deliberadamente SEM o fluxo de movimentação) e a linha de
      // auditoria em `patrimonio_ajustes_diretos`, tudo na MESMA transação
      // no servidor. A autorização (`patrimonio.ajuste_direto`, ADMIN-only)
      // é sempre revalidada ali — o cliente nunca é a autoridade real.
      final row = await _client.rpc(
        'ajustar_patrimonio_admin',
        params: {
          'p_patrimonio_id': patrimonioId,
          'p_setor_destino_id': setorDestinoId,
          'p_localizacao_destino_id': localizacaoDestinoId,
          'p_observacao': _semEspacosOuNulo(observacao),
        },
      );
      return Patrimonio.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<List<AjusteDiretoPatrimonio>> buscarAjustesDiretosPorPatrimonio(
    String patrimonioId,
  ) async {
    try {
      // SELECT direto — a tabela só é ESCRITA pela função SECURITY DEFINER;
      // esta leitura respeita a RLS já instalada (mesma permissão que lê
      // `movimentacoes`, nunca ADMIN-only — só a escrita via RPC é).
      final rows = await _client
          .from('patrimonio_ajustes_diretos')
          .select(
            '*, '
            'localizacao_anterior:localizacoes!localizacao_anterior_id(setores(nome, sigla)), '
            'localizacao_novo:localizacoes!localizacao_novo_id(setores(nome, sigla))',
          )
          .eq('patrimonio_id', patrimonioId)
          .order('realizado_em', ascending: false);
      return rows.map(AjusteDiretoPatrimonio.fromJson).toList();
    } on PostgrestException catch (e) {
      throw AppException(mapPatrimonioErrorMessage(e), cause: e);
    }
  }

  @override
  Future<ResultadoAjusteLote> ajustarPatrimoniosAdminLote({
    required List<ItemAjusteLote> itens,
    required bool alterarSetor,
    String? setorDestinoId,
    required bool alterarLocalizacao,
    String? localizacaoDestinoId,
    String? observacao,
  }) async {
    try {
      final row = await _client.rpc(
        'ajustar_patrimonios_admin_lote',
        params: {
          'p_itens': itens.map((i) => i.toJson()).toList(),
          'p_alterar_setor': alterarSetor,
          'p_setor_destino_id': alterarSetor ? setorDestinoId : null,
          'p_alterar_localizacao': alterarLocalizacao,
          'p_localizacao_destino_id': alterarLocalizacao
              ? localizacaoDestinoId
              : null,
          'p_observacao': _semEspacosOuNulo(observacao),
        },
      );
      return ResultadoAjusteLote.fromJson(row as Map<String, dynamic>);
    } on PostgrestException catch (e) {
      throw AppException(mapAjusteLoteErrorMessage(e), cause: e);
    }
  }
}

const _tamanhoLoteConsulta = 200;

Iterable<List<String>> _emLotes(List<String> valores, int tamanho) sync* {
  for (var i = 0; i < valores.length; i += tamanho) {
    yield valores.sublist(
      i,
      i + tamanho > valores.length ? valores.length : i + tamanho,
    );
  }
}

String? _semEspacosOuNulo(String? valor) {
  final normalizado = valor?.trim();
  return (normalizado == null || normalizado.isEmpty) ? null : normalizado;
}

final patrimonioRepositoryProvider = Provider<PatrimonioRepository>((ref) {
  return PatrimonioRepositorySupabase(Supabase.instance.client);
});
