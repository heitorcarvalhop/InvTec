import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/diagnostico/desempenho.dart';
import '../../../core/errors/app_exception.dart';
import '../domain/categoria_contagem.dart';
import '../domain/dashboard_distribuicoes.dart';
import '../domain/dashboard_repository.dart';
import '../domain/movimentacao_resumo.dart';
import 'leitura_paginada.dart';

/// Quantas categorias mostrar em "Patrimônios por tipo" e "Locais com mais
/// patrimônios" — os setores (hoje poucos) aparecem todos, sem corte.
const _topTipos = 8;
const _topLocalizacoes = 5;
const _tamanhoPagina = 1000;

/// Nome da função de agregação no servidor (migration
/// `20261201100000_add_dashboard_distribuicoes_rpc.sql`).
const _rpcDistribuicoes = 'dashboard_distribuicoes';

/// Códigos que significam, SOMENTE, "a função não existe neste servidor":
/// `PGRST202` (PostgREST: não achou a função no schema cache) e `42883`
/// (Postgres: `undefined_function`). Qualquer outro erro — 401/403, `42501`
/// (sem permissão/RLS), `PGRST301` (JWT), timeout, rede — NUNCA cai para a
/// leitura paginada: seria mascarar autorização/RLS ou repetir à toa uma
/// requisição pesada com o servidor fora do ar.
const _codigosFuncaoAusente = {'PGRST202', '42883'};

@visibleForTesting
bool rpcAusenteNoServidor(PostgrestException e) =>
    _codigosFuncaoAusente.contains(e.code);

/// A resposta do RPC não segue o contrato esperado. É um erro EXPLÍCITO (não
/// há fallback silencioso: um contrato quebrado precisa aparecer, não ser
/// escondido por uma leitura que talvez dê outro resultado).
class RespostaDashboardInvalida implements Exception {
  const RespostaDashboardInvalida(this.detalhe);
  final String detalhe;
  @override
  String toString() => 'RespostaDashboardInvalida: $detalhe';
}

class DashboardRepositorySupabase implements DashboardRepository {
  DashboardRepositorySupabase(this._client);

  final SupabaseClient _client;

  /// Lembra, enquanto o app estiver aberto, que ESTE servidor ainda não tem o
  /// RPC — evita pagar uma requisição que sabidamente falha a cada recarga
  /// (a cada 5 min). É propriedade do servidor, não do usuário. Reinicia
  /// quando o app reinicia, então um servidor atualizado passa a ser usado.
  bool _rpcIndisponivel = false;

  @override
  Future<int> contarPatrimonios() async {
    try {
      final response = await _client
          .from('patrimonios')
          .count(CountOption.exact);
      return response;
    } on PostgrestException catch (e) {
      throw AppException('Falha ao contar patrimônios', cause: e);
    }
  }

  @override
  Future<int> contarSetoresAtivos() async {
    try {
      final response = await _client
          .from('setores')
          .count(CountOption.exact)
          .eq('ativo', true);
      return response;
    } on PostgrestException catch (e) {
      throw AppException('Falha ao contar setores', cause: e);
    }
  }

  @override
  Future<int> contarLocalizacoesAtivas() async {
    try {
      final response = await _client
          .from('localizacoes')
          .count(CountOption.exact)
          .eq('ativo', true);
      return response;
    } on PostgrestException catch (e) {
      throw AppException('Falha ao contar localizações', cause: e);
    }
  }

  @override
  Future<int> contarTiposAtivos() async {
    try {
      final response = await _client
          .from('tipos_patrimonio')
          .count(CountOption.exact)
          .eq('ativo', true);
      return response;
    } on PostgrestException catch (e) {
      throw AppException('Falha ao contar tipos de patrimônio', cause: e);
    }
  }

  @override
  Future<int> contarMovimentacoesDesde(DateTime desde) async {
    try {
      final response = await _client
          .from('movimentacoes')
          .count(CountOption.exact)
          .gte('data_movimentacao', desde.toUtc().toIso8601String());
      return response;
    } on PostgrestException catch (e) {
      throw AppException('Falha ao contar movimentações recentes', cause: e);
    }
  }

  @override
  Future<DashboardDistribuicoes> carregarDistribuicoes() async {
    try {
      // 1) Preferência: UMA chamada RPC que agrega no servidor (poucas
      //    centenas de bytes) em vez de baixar todas as linhas de patrimônios.
      if (!_rpcIndisponivel) {
        try {
          final resposta = await Desempenho.medir<Object?>(
            'dashboard.distribuicoes(rpc)',
            () => _client.rpc(_rpcDistribuicoes),
          );
          return distribuicoesDeJson(resposta);
        } on PostgrestException catch (e) {
          // Só "função inexistente" cai para a leitura paginada. 401/403,
          // 42501 (RLS/permissão) e demais erros sobem abaixo, intactos.
          if (!rpcAusenteNoServidor(e)) rethrow;
          _rpcIndisponivel = true;
        }
      }

      // 2) Servidor sem o RPC: leitura paginada + agregação em memória.
      final rows = await Desempenho.medir(
        'dashboard.distribuicoes(todas as paginas)',
        _lerLinhasDePatrimonios,
      );
      return agregarDistribuicoes(rows);
    } on PostgrestException catch (e) {
      if (e.code == '42501') {
        throw AcessoInsuficienteException(
          'Sem permissão para ver a distribuição de patrimônios',
          cause: e,
        );
      }
      throw AppException(
        'Falha ao carregar a distribuição de patrimônios',
        cause: e,
      );
    } on RespostaDashboardInvalida catch (e) {
      throw AppException(
        'O servidor devolveu a distribuição de patrimônios em formato '
        'inesperado',
        cause: e,
      );
    }
  }

  Future<List<Map<String, dynamic>>> _lerLinhasDePatrimonios() {
    // Só as colunas de agrupamento + o nome embutido de cada categoria
    // (nunca `select('*')`).
    //
    // IMPORTANTE: o Supabase corta qualquer resposta em `max_rows`
    // (1000 por padrão). Sem paginar, com milhares de patrimônios só as
    // primeiras 1000 linhas (sem ordem definida) eram contadas e os
    // setores/percentuais saíam errados. Por isso lemos em páginas, com
    // ordem estável por `id`, até esgotar a tabela. As páginas são pedidas
    // em paralelo (total conhecido via `contarPatrimonios`) em vez de uma
    // após a outra — ver [lerTodasAsPaginas].
    return lerTodasAsPaginas<Map<String, dynamic>>(
      tamanhoPagina: _tamanhoPagina,
      contarTotal: contarPatrimonios,
      lerPagina: (inicio, fim) => _client
          .from('patrimonios')
          .select(
            'setor_atual_id, setores(nome, sigla), '
            'tipo_id, tipos_patrimonio(nome), '
            'localizacao_atual_id, localizacoes(nome, setores(nome, sigla))',
          )
          .order('id')
          .range(inicio, fim),
    );
  }

  @override
  Future<List<MovimentacaoResumo>> listarMovimentacoesRecentes({
    int limit = 8,
  }) async {
    try {
      final rows = await _client
          .from('movimentacoes')
          .select(
            'id, tipo, data_movimentacao, '
            'patrimonios(numero_patrimonio, descricao), '
            'origem:setores!origem_id(nome, sigla), '
            'destino:setores!destino_id(nome, sigla), '
            'autor:profiles!realizado_por(nome)',
          )
          .order('data_movimentacao', ascending: false)
          .order('criado_em', ascending: false)
          .limit(limit);

      return rows.map(MovimentacaoResumo.fromJson).toList();
    } on PostgrestException catch (e) {
      throw AppException('Falha ao carregar movimentações recentes', cause: e);
    }
  }
}

/// Agrega as linhas lidas de `patrimonios` em setor/tipo/localização.
///
/// O agrupamento é sempre por **id** (nunca por nome): o banco só garante
/// unicidade de `(setor_id, nome)` em `localizacoes`, então o mesmo nome pode
/// existir em dois setores e são locais distintos. Para o usuário conseguir
/// distingui-los, cada localização leva a sigla do setor-pai (ou o nome, se
/// não houver sigla) em [CategoriaContagem.subtitulo].
@visibleForTesting
DashboardDistribuicoes agregarDistribuicoes(List<Map<String, dynamic>> rows) {
  final porSetor = <String, _Contagem>{};
  final porTipo = <String, _Contagem>{};
  final porLocalizacao = <String, _Contagem>{};

  for (final row in rows) {
    final setorId = row['setor_atual_id'] as String?;
    final setor = row['setores'] as Map<String, dynamic>?;
    if (setorId != null && setor != null) {
      final nome = (setor['sigla'] as String?) ?? (setor['nome'] as String);
      porSetor.update(
        setorId,
        (c) => c.incrementado(),
        ifAbsent: () => _Contagem(nome: nome, quantidade: 1),
      );
    }

    final tipoId = row['tipo_id'] as String?;
    final tipo = row['tipos_patrimonio'] as Map<String, dynamic>?;
    if (tipoId != null && tipo != null) {
      porTipo.update(
        tipoId,
        (c) => c.incrementado(),
        ifAbsent: () => _Contagem(nome: tipo['nome'] as String, quantidade: 1),
      );
    }

    final localizacaoId = row['localizacao_atual_id'] as String?;
    final localizacao = row['localizacoes'] as Map<String, dynamic>?;
    if (localizacaoId != null && localizacao != null) {
      final setorPai = localizacao['setores'] as Map<String, dynamic>?;
      final subtitulo =
          (setorPai?['sigla'] as String?) ?? (setorPai?['nome'] as String?);
      porLocalizacao.update(
        localizacaoId,
        (c) => c.incrementado(),
        ifAbsent: () => _Contagem(
          nome: localizacao['nome'] as String,
          quantidade: 1,
          subtitulo: subtitulo,
        ),
      );
    }
  }

  final totalConsiderado = porSetor.values.fold(
    0,
    (soma, c) => soma + c.quantidade,
  );

  return DashboardDistribuicoes(
    porSetor: _ordenado(porSetor),
    porTipo: _ordenado(porTipo).take(_topTipos).toList(),
    topLocalizacoes: _ordenado(porLocalizacao).take(_topLocalizacoes).toList(),
    totalConsiderado: totalConsiderado,
  );
}

/// Interpreta a resposta de `public.dashboard_distribuicoes()`:
/// `{porSetor, porTipo, topLocalizacoes, totalConsiderado}`, onde cada item é
/// `{id, nome, quantidade[, subtitulo]}`. Mantém a ORDEM do servidor (já por
/// quantidade desc). Qualquer desvio do contrato lança
/// [RespostaDashboardInvalida] — nunca devolve dados parciais ou vazios no
/// lugar de uma resposta quebrada.
@visibleForTesting
DashboardDistribuicoes distribuicoesDeJson(Object? json) {
  if (json is! Map) {
    throw RespostaDashboardInvalida(
      'esperava um objeto, veio ${json.runtimeType}',
    );
  }

  List<CategoriaContagem> lista(String chave) {
    final bruto = json[chave];
    if (bruto is! List) {
      throw RespostaDashboardInvalida('"$chave" ausente ou não é uma lista');
    }
    final ids = <String>{};
    return [
      for (final item in bruto)
        () {
          if (item is! Map) {
            throw RespostaDashboardInvalida('"$chave": item não é um objeto');
          }
          final id = item['id'];
          final nome = item['nome'];
          final qtd = item['quantidade'];
          final sub = item['subtitulo'];
          if (id is! String || id.isEmpty) {
            throw RespostaDashboardInvalida('"$chave": id ausente');
          }
          if (nome is! String) {
            throw RespostaDashboardInvalida('"$chave": nome ausente ($id)');
          }
          if (qtd is! int || qtd < 0) {
            throw RespostaDashboardInvalida(
              '"$chave": quantidade inválida ($id)',
            );
          }
          if (sub != null && sub is! String) {
            throw RespostaDashboardInvalida('"$chave": subtítulo inválido');
          }
          if (!ids.add(id)) {
            throw RespostaDashboardInvalida('"$chave": id repetido ($id)');
          }
          return CategoriaContagem(
            id: id,
            nome: nome,
            quantidade: qtd,
            subtitulo: sub as String?,
          );
        }(),
    ];
  }

  final porSetor = lista('porSetor');
  final porTipo = lista('porTipo');
  final topLocalizacoes = lista('topLocalizacoes');
  final total = json['totalConsiderado'];
  if (total is! int || total < 0) {
    throw const RespostaDashboardInvalida(
      '"totalConsiderado" ausente ou inválido',
    );
  }
  final somaSetores = porSetor.fold<int>(0, (s, c) => s + c.quantidade);
  if (total != somaSetores) {
    throw RespostaDashboardInvalida(
      '"totalConsiderado" ($total) difere da soma de "porSetor" ($somaSetores)',
    );
  }
  if (porTipo.length > _topTipos || topLocalizacoes.length > _topLocalizacoes) {
    throw const RespostaDashboardInvalida('listas "Top N" acima do limite');
  }

  return DashboardDistribuicoes(
    porSetor: porSetor,
    porTipo: porTipo,
    topLocalizacoes: topLocalizacoes,
    totalConsiderado: total,
  );
}

class _Contagem {
  const _Contagem({
    required this.nome,
    required this.quantidade,
    this.subtitulo,
  });

  final String nome;
  final int quantidade;
  final String? subtitulo;

  _Contagem incrementado() =>
      _Contagem(nome: nome, quantidade: quantidade + 1, subtitulo: subtitulo);
}

List<CategoriaContagem> _ordenado(Map<String, _Contagem> contagens) {
  final itens =
      contagens.entries
          .map(
            (e) => CategoriaContagem(
              id: e.key,
              nome: e.value.nome,
              quantidade: e.value.quantidade,
              subtitulo: e.value.subtitulo,
            ),
          )
          .toList()
        ..sort((a, b) => b.quantidade.compareTo(a.quantidade));
  return itens;
}

final dashboardRepositoryProvider = Provider<DashboardRepository>((ref) {
  return DashboardRepositorySupabase(Supabase.instance.client);
});
