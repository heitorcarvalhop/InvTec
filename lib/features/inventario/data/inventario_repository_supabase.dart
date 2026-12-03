import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_exception.dart';
import '../conferencia/domain/evidencia_models.dart';
import '../domain/conferencia_remoto.dart';
import '../domain/finalizacao.dart';
import '../domain/inventario.dart';
import '../domain/inventario_repository.dart';
import 'inventario_error_mapper.dart';

String _data(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Map<String, dynamic> _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

List<Map<String, dynamic>> _rows(Object? v) =>
    v is List ? v.map(_map).toList() : <Map<String, dynamic>>[];

/// Implementação sobre o cliente Supabase do app (usuário autenticado —
/// NUNCA service_role). Só chama os contratos reais das migrations do
/// inventário; nenhuma operação é simulada.
class InventarioRepositorySupabase implements InventarioRepository {
  InventarioRepositorySupabase(this._client);

  final SupabaseClient _client;

  Future<T> _executar<T>(Future<T> Function() acao) async {
    try {
      return await acao();
    } on AppException {
      rethrow;
    } on PostgrestException catch (e) {
      final msg = mapInventarioErrorMessage(e);
      if (e.hint == 'INVENTARIO_SUSPENSO') throw InventarioSuspensoException(msg, cause: e);
      if (e.code == '42501') throw AcessoInsuficienteException(msg, cause: e);
      if (msg == mensagemSemConexaoInventario) throw SemConexaoException(msg, cause: e);
      throw AppException(msg, cause: e);
    } on SocketException catch (e) {
      throw SemConexaoException(mensagemSemConexaoInventario, cause: e);
    } catch (e) {
      final msg = mapInventarioErrorMessage(e);
      if (msg == mensagemSemConexaoInventario) throw SemConexaoException(msg, cause: e);
      throw AppException(msg, cause: e);
    }
  }

  Future<dynamic> _rpc(String fn, [Map<String, dynamic>? params]) =>
      _executar(() => _client.rpc(fn, params: params));

  /// Remove chaves nulas: o servidor usa os DEFAULTs das funções.
  Map<String, dynamic> _p(Map<String, dynamic> m) =>
      Map.fromEntries(m.entries.where((e) => e.value != null));

  // ---------------------------------------------------------------- campanhas
  @override
  Future<List<Inventario>> listarInventarios() => _executar(() async {
    final rows = await _client
        .from('inventarios')
        .select()
        .order('criado_em', ascending: false)
        .limit(200);
    return rows.map(Inventario.fromJson).toList();
  });

  @override
  Future<Inventario> buscarInventario(String id) => _executar(() async {
    final row = await _client.from('inventarios').select().eq('id', id).maybeSingle();
    if (row == null) throw const AppException('Inventário não encontrado.');
    return Inventario.fromJson(row);
  });

  // ------------------------------------------------------------ acompanhamento
  @override
  Future<InventarioIndicadores> indicadores(String id) async =>
      InventarioIndicadores.fromJson(
        _map(await _rpc('inventario_indicadores', {'p_inventario_id': id})),
      );

  @override
  Future<List<ProgressoLocalizacao>> progressoPorLocalizacao(String id) async =>
      _rows(
        await _rpc('inventario_progresso_por_localizacao', {'p_inventario_id': id}),
      ).map(ProgressoLocalizacao.fromJson).toList();

  @override
  Future<List<SessaoResumo>> sessoesResumo(String id, {String? status}) async =>
      _rows(
        await _rpc(
          'inventario_sessoes_resumo',
          _p({'p_inventario_id': id, 'p_status': status, 'p_limite': 100}),
        ),
      ).map(SessaoResumo.fromJson).toList();

  @override
  Future<List<PontoEvolucaoConferencia>> evolucaoConferencia(
    String id, {
    String intervalo = 'dia',
  }) async => _rows(
    await _rpc('inventario_evolucao_conferencia', {
      'p_inventario_id': id,
      'p_intervalo': intervalo,
    }),
  ).map(PontoEvolucaoConferencia.fromJson).toList();

  @override
  Future<List<VersaoEscopoEvolucao>> evolucaoEscopo(String id) async => _rows(
    await _rpc('inventario_evolucao_escopo', {'p_inventario_id': id}),
  ).map(VersaoEscopoEvolucao.fromJson).toList();

  @override
  Future<Pagina<LeituraItem>> listarLeituras(
    String id, {
    FiltroLeituras filtro = const FiltroLeituras(),
    String? cursorRecebidoEm,
    String? cursorId,
    int limite = 50,
  }) async {
    final rows = _rows(
      await _rpc(
        'inventario_listar_leituras',
        _p({
          'p_inventario_id': id,
          'p_tombamento_prefixo': _vazioNulo(filtro.tombamentoPrefixo),
          'p_user_id': filtro.userId,
          'p_resultado': filtro.resultado,
          'p_aceite': filtro.aceite,
          'p_incluir_anuladas': filtro.incluirAnuladas,
          'p_limite': limite,
          // Texto EXATO do servidor: microssegundos preservados.
          'p_cursor_recebido_em': cursorRecebidoEm,
          'p_cursor_id': cursorId,
        }),
      ),
    );
    return Pagina(rows.map(LeituraItem.fromJson).toList(), temMais: rows.length >= limite);
  }

  @override
  Future<Pagina<PendenteItem>> listarPendentes(
    String id, {
    FiltroPendentes filtro = const FiltroPendentes(),
    String? cursorNumero,
    String? cursorPatrimonioId,
    int limite = 50,
  }) async {
    final rows = _rows(
      await _rpc(
        'inventario_listar_pendentes',
        _p({
          'p_inventario_id': id,
          'p_localizacao_id': filtro.localizacaoId,
          'p_status': filtro.status,
          'p_tombamento_prefixo': _vazioNulo(filtro.tombamentoPrefixo),
          'p_limite': limite,
          'p_cursor_numero': cursorNumero,
          'p_cursor_patrimonio_id': cursorPatrimonioId,
        }),
      ),
    );
    return Pagina(rows.map(PendenteItem.fromJson).toList(), temMais: rows.length >= limite);
  }

  @override
  Future<Pagina<DivergenciaItem>> listarDivergencias(
    String id, {
    FiltroDivergencias filtro = const FiltroDivergencias(),
    String? cursorCriadoEm,
    String? cursorId,
    int limite = 50,
  }) async {
    final rows = _rows(
      await _rpc(
        'inventario_listar_divergencias',
        _p({
          'p_inventario_id': id,
          'p_tipo': filtro.tipo,
          'p_status': filtro.status,
          'p_limite': limite,
          'p_cursor_criado_em': cursorCriadoEm,
          'p_cursor_id': cursorId,
        }),
      ),
    );
    return Pagina(rows.map(DivergenciaItem.fromJson).toList(), temMais: rows.length >= limite);
  }

  String? _vazioNulo(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();

  // ------------------------------------------------------ administração/fechamento
  @override
  Future<List<EquipeMembro>> listarEquipe(String id) async => _rows(
    await _rpc('inventario_listar_equipe', {'p_inventario_id': id}),
  ).map(EquipeMembro.fromJson).toList();

  @override
  Future<List<CandidatoEquipe>> candidatosEquipe() async =>
      _rows(await _rpc('inventario_candidatos_equipe')).map(CandidatoEquipe.fromJson).toList();

  @override
  Future<List<BloqueioInventario>> listarBloqueios(String id) => _executar(() async {
    final rows = await _client
        .from('inventario_bloqueios')
        .select()
        .eq('inventario_id', id)
        .order('ativado_em', ascending: false);
    return rows.map(BloqueioInventario.fromJson).toList();
  });

  @override
  Future<List<EventoInventario>> listarEventos(String id, {int limite = 100}) =>
      _executar(() async {
        final rows = await _client
            .from('inventario_eventos')
            .select()
            .eq('inventario_id', id)
            .order('realizado_em', ascending: false)
            .limit(limite);
        return rows.map(EventoInventario.fromJson).toList();
      });

  @override
  Future<ProntidaoFinalizacao> prontidao(String id) async =>
      ProntidaoFinalizacao.fromJson(
        _map(await _rpc('inventario_prontidao_finalizacao', {'p_inventario_id': id})),
      );

  @override
  Future<ResultadoFinal?> resultadoFinal(String id) async {
    try {
      final j = await _client.rpc('inventario_resultado_final', params: {'p_inventario_id': id});
      return ResultadoFinal.fromJson(_map(j));
    } on PostgrestException catch (e) {
      if (e.code == 'P0002') return null; // ainda não finalizado
      throw AppException(mapInventarioErrorMessage(e), cause: e);
    } on SocketException catch (e) {
      throw AppException(mensagemSemConexaoInventario, cause: e);
    }
  }

  @override
  Future<VerificacaoIntegridade?> verificarIntegridadeResultado(String id) async {
    try {
      final j = await _client.rpc('inventario_verificar_integridade_resultado', params: {'p_inventario_id': id});
      return VerificacaoIntegridade.fromJson(_map(j));
    } on PostgrestException catch (e) {
      if (e.code == 'P0002') return null; // campanha ainda sem resultado congelado
      throw AppException(mapInventarioErrorMessage(e), cause: e);
    } on SocketException catch (e) {
      throw AppException(mensagemSemConexaoInventario, cause: e);
    } on FormatException catch (e) {
      // resposta fora do contrato: NÃO é "íntegro" nem "comprometido", é verificação indisponível
      throw AppException('A verificação de integridade devolveu uma resposta inesperada.', cause: e);
    }
  }

  @override
  Future<SituacaoDocumental> situacaoDocumental(String id) async =>
      SituacaoDocumental.fromJson(
        _map(await _rpc('inventario_situacao_documental', {'p_inventario_id': id})),
      );

  // ----------------------------------------------------------------- operações
  @override
  Future<PreviaEscopo> previaEscopo({
    required String setorId,
    required List<String> criterios,
  }) async => PreviaEscopo.fromJson(
    _map(await _rpc('inventario_previa_escopo', {
      'p_setor_id': setorId,
      'p_criterios_status': criterios,
    })),
  );

  @override
  Future<ResultadoAberturaInventario> abrirInventario(NovoInventarioInput i) async {
    final r = _map(await _rpc('abrir_inventario', {
      'p_nome': i.nome,
      'p_exercicio': i.exercicio,
      'p_identificacao': i.identificacao,
      'p_descricao': i.descricao,
      'p_setor_id': i.setorId,
      'p_periodo_inicio': _data(i.periodoInicio),
      'p_periodo_fim': _data(i.periodoFim),
      'p_data_referencia': _data(i.dataReferencia),
      'p_criterios_status': i.criteriosStatus,
      'p_politica_fotos': i.politicaFotos,
      'p_politica_conservacao': i.politicaConservacao,
      'p_politica_aprovacao': i.politicaAprovacao,
      'p_equipe': i.equipe.map((e) => e.toJson()).toList(),
    }));
    final id = _s(r['inventario_id']);
    String? aviso;
    if (i.bloqueio != 'NENHUM') {
      try {
        await ativarBloqueio(
          inventarioId: id,
          escopo: i.bloqueio,
          justificativa: 'Bloqueio solicitado na abertura da campanha',
        );
      } on AppException catch (e) {
        // A campanha JÁ existe: não esconder, não repetir a abertura.
        aviso = e.message;
      }
    }
    return ResultadoAberturaInventario(
      inventarioId: id,
      qtdPrevistos: r['qtd_previstos'] is num ? (r['qtd_previstos'] as num).toInt() : 0,
      avisoBloqueio: aviso,
    );
  }

  String _s(Object? v) => v?.toString() ?? '';

  @override
  Future<void> definirEquipe({
    required String inventarioId,
    required String userId,
    required String funcao,
    required bool ativo,
  }) async {
    await _rpc('definir_equipe_inventario', {
      'p_inventario_id': inventarioId,
      'p_user_id': userId,
      'p_funcao': funcao,
      'p_ativo': ativo,
    });
  }

  @override
  Future<PreviaRevisaoEscopo> previaRevisaoEscopo({
    required String inventarioId,
    required List<String> criterios,
  }) async => PreviaRevisaoEscopo.fromJson(
    _map(await _rpc('revisar_escopo_inventario', {
      'p_inventario_id': inventarioId,
      'p_criterios_status': criterios,
      'p_justificativa': null,
      'p_confirmar': false,
    })),
  );

  @override
  Future<void> revisarEscopo({
    required String inventarioId,
    required List<String> criterios,
    required String justificativa,
  }) async {
    await _rpc('revisar_escopo_inventario', {
      'p_inventario_id': inventarioId,
      'p_criterios_status': criterios,
      'p_justificativa': justificativa,
      'p_confirmar': true,
    });
  }

  @override
  Future<void> ativarBloqueio({
    required String inventarioId,
    required String escopo,
    String? justificativa,
  }) async {
    await _rpc('ativar_bloqueio_inventario', _p({
      'p_inventario_id': inventarioId,
      'p_escopo': escopo,
      'p_justificativa': justificativa,
    }));
  }

  @override
  Future<void> suspenderBloqueio({
    required String bloqueioId,
    required String motivo,
  }) async {
    await _rpc('suspender_bloqueio_inventario', {
      'p_bloqueio_id': bloqueioId,
      'p_motivo': motivo,
    });
  }

  @override
  Future<void> alterarStatus({
    required String inventarioId,
    required String acao,
    required String justificativa,
  }) async {
    await _rpc('alterar_status_inventario', {
      'p_inventario_id': inventarioId,
      'p_acao': acao,
      'p_justificativa': justificativa,
    });
  }

  @override
  Future<void> revisarDivergencia({
    required String divergenciaId,
    required String decisao,
    required String observacao,
  }) async {
    await _rpc('revisar_divergencia_inventario', {
      'p_divergencia_id': divergenciaId,
      'p_decisao': decisao,
      'p_observacao': observacao,
    });
  }

  // ------------------------------------------------------------------ conferência
  @override
  Future<SessaoRemota> abrirSessao({
    required String sessaoId,
    required String inventarioId,
    String? dispositivo,
    String? localizacaoId,
    required String modoPesquisa,
    required String modoEnvio,
    DateTime? iniciadaEm,
    String? setorObservadoId,
  }) async => SessaoRemota.fromJson(
    _map(await _rpc('abrir_sessao_inventario', {
      'p_sessao_id': sessaoId,
      'p_inventario_id': inventarioId,
      'p_dispositivo': dispositivo,
      'p_localizacao_id': localizacaoId,
      'p_modo_pesquisa': modoPesquisa,
      'p_modo_envio': modoEnvio,
      'p_iniciada_em': iniciadaEm?.toUtc().toIso8601String(),
      'p_setor_observado_id': setorObservadoId,
    })),
  );

  @override
  Future<void> encerrarSessao({required String sessaoId, String? observacao}) async {
    await _rpc('encerrar_sessao_inventario', _p({'p_sessao_id': sessaoId, 'p_observacao': observacao}));
  }

  @override
  Future<ResultadoEnvioLote> enviarLeituras(String sessaoId, List<LeituraParaEnvio> leituras) async {
    if (leituras.length > limiteLeiturasPorEnvio) {
      throw const AppException('Máximo de 500 leituras por envio.');
    }
    return ResultadoEnvioLote.fromJson(
      _map(await _rpc('enviar_leituras_inventario', {
        'p_sessao_id': sessaoId,
        'p_leituras': leituras.map((l) => l.toJson()).toList(),
      })),
    );
  }

  @override
  Future<void> declararPendencias({required String sessaoId, required int quantidade}) async {
    await _rpc('declarar_pendencias_sessao', {'p_sessao_id': sessaoId, 'p_qtd': quantidade});
  }

  // ------------------------------------------------------------------ evidências
  static const _bucketEvidencias = 'inventario-evidencias';

  @override
  Future<void> enviarArquivoEvidencia({required String caminho, required Uint8List bytes, required String mime}) async {
    try {
      await _client.storage.from(_bucketEvidencias).uploadBinary(
        caminho,
        bytes,
        fileOptions: FileOptions(contentType: mime, upsert: false),
      );
    } on StorageException catch (e) {
      final codigo = e.statusCode ?? '';
      if (codigo == '409' || (e.message.toLowerCase().contains('already exists')) || e.error == 'Duplicate') {
        return; // idempotente: o mesmo caminho só existe se for a mesma evidência (UUID)
      }
      if (codigo == '401' || codigo == '403') {
        throw AcessoInsuficienteException('Sem autorização para enviar esta foto.', cause: e);
      }
      throw AppException('Não foi possível enviar a foto agora.', cause: e);
    } on SocketException catch (e) {
      throw SemConexaoException(mensagemSemConexaoInventario, cause: e);
    } on AppException {
      rethrow;
    } catch (e) {
      final msg = mapInventarioErrorMessage(e);
      if (msg == mensagemSemConexaoInventario) throw SemConexaoException(msg, cause: e);
      throw AppException('Não foi possível enviar a foto agora.', cause: e);
    }
  }

  @override
  Future<ResultadoRegistroEvidencia> registrarEvidencia({
    required String id,
    required String leituraId,
    required String tipo,
    required String mime,
    required int tamanhoBytes,
    required String sha256,
    String? observacao,
  }) async => ResultadoRegistroEvidencia.fromJson(
    _map(await _rpc('registrar_evidencia_inventario', {
      'p_id': id,
      'p_leitura_id': leituraId,
      'p_tipo': tipo,
      'p_mime': mime,
      'p_tamanho_bytes': tamanhoBytes,
      'p_sha256': sha256,
      'p_observacao': observacao,
    })),
  );

  @override
  Future<void> justificarAusenciaEvidencia({required String leituraId, required String justificativa}) async {
    await _rpc('justificar_ausencia_evidencia', {'p_leitura_id': leituraId, 'p_justificativa': justificativa});
  }

  @override
  Future<void> revisarExcecaoEvidencia({required String excecaoId, required String decisao, required String observacao}) async {
    await _rpc('revisar_excecao_evidencia', {'p_excecao_id': excecaoId, 'p_decisao': decisao, 'p_observacao': observacao});
  }

  @override
  Future<List<EvidenciaRemota>> listarEvidencias(String inventarioId, {String? leituraId}) async => _rows(
    await _rpc('inventario_listar_evidencias', _p({'p_inventario_id': inventarioId, 'p_leitura_id': leituraId})),
  ).map(EvidenciaRemota.fromJson).toList();

  @override
  Future<List<ExigenciaEvidencia>> listarExigenciasEvidencia(String inventarioId, {bool apenasPendentes = true}) async => _rows(
    await _rpc('inventario_listar_exigencias_evidencia', {'p_inventario_id': inventarioId, 'p_apenas_pendentes': apenasPendentes}),
  ).map(ExigenciaEvidencia.fromJson).toList();

  @override
  Future<Uint8List> baixarEvidencia(String caminho) => _executar(() => _client.storage.from(_bucketEvidencias).download(caminho));

  // ------------------------------------------------- finalização / documentos
  @override
  Future<void> iniciarConsolidacao(String inventarioId, {String? observacao}) async {
    await _rpc('iniciar_consolidacao_inventario', _p({'p_inventario_id': inventarioId, 'p_observacao': observacao}));
  }

  @override
  Future<void> reverterConsolidacao(String inventarioId, String justificativa) async {
    await _rpc('reverter_consolidacao_inventario', {'p_inventario_id': inventarioId, 'p_justificativa': justificativa});
  }

  @override
  Future<Map<String, dynamic>> finalizar(String inventarioId, {bool excepcional = false, String? justificativa, String? ressalvas}) async =>
      _map(await _rpc('finalizar_inventario', _p({'p_inventario_id': inventarioId, 'p_excepcional': excepcional, 'p_justificativa': justificativa, 'p_ressalvas': ressalvas})));

  @override
  Future<List<VersaoDocumental>> versoesDocumentais(String inventarioId, {String tipo = 'RELATORIO_GERAL'}) async =>
      // A RPC filtra por tipo mas não o devolve: o tipo consultado identifica o documento (JSON/TXT/PDF/caderno).
      _rows(await _rpc('inventario_versoes_documentais', {'p_inventario_id': inventarioId, 'p_tipo': tipo}))
          .map((r) => VersaoDocumental.fromJson({...r, 'tipo': tipo}))
          .toList();

  @override
  Future<DocumentoRegistrado> registrarDocumentoOficial({required String inventarioId, required String tipo}) =>
      _invocarRegistroDocumento(inventarioId, tipo, Uint8List(0));

  @override
  Future<DocumentoRegistrado> registrarDocumento({required String inventarioId, required String tipo, required Uint8List bytes}) =>
      _invocarRegistroDocumento(inventarioId, tipo, bytes);

  Future<DocumentoRegistrado> _invocarRegistroDocumento(String inventarioId, String tipo, Uint8List bytes) => _executar(() async {
    try {
      final r = await _client.functions.invoke(
        'inventario-registrar-documento',
        headers: {'x-inventario-id': inventarioId, 'x-tipo': tipo, 'content-type': 'application/octet-stream'},
        body: bytes,
      );
      final d = r.data;
      return DocumentoRegistrado.fromJson(d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{});
    } on FunctionException catch (e) {
      final d = e.details;
      // O servidor recusa o registro sobre resultado comprometido/não verificável: mensagem dedicada, sem códigos internos.
      final dedicada = d is Map ? mensagemInventarioPorHint(d['codigo']) : null;
      final msg = dedicada ?? (d is Map && d['erro'] != null ? '${d['erro']}' : 'Falha ao registrar o documento (HTTP ${e.status}).');
      if (e.status == 403) throw AcessoInsuficienteException(msg, cause: e);
      throw AppException(msg, cause: e);
    }
  });

  @override
  Future<Uint8List> baixarDocumento(String documentoId) async {
    final info = _map(await _rpc('inventario_documento_caminho', {'p_documento_id': documentoId}));
    final bytes = await _executar(() => _client.storage.from('inventario-documentos').download('${info['path']}'));
    final calculado = sha256.convert(bytes).toString();
    if (calculado != '${info['sha256']}') {
      throw const AppException('O arquivo baixado NÃO confere com o hash registrado (possível corrupção). Não utilize este arquivo.');
    }
    return bytes;
  }

  @override
  Future<void> aprovar({required String inventarioId, required String documentoId, String? observacao}) async {
    await _rpc('aprovar_inventario', _p({'p_inventario_id': inventarioId, 'p_documento_id': documentoId, 'p_observacao': observacao}));
  }

  @override
  Future<void> devolver({required String inventarioId, required String documentoId, required String observacao}) async {
    await _rpc('devolver_inventario', {'p_inventario_id': inventarioId, 'p_documento_id': documentoId, 'p_observacao': observacao});
  }

  @override
  Future<void> submeterRevisao(String inventarioId) async {
    await _rpc('submeter_revisao_inventario', {'p_inventario_id': inventarioId});
  }

  @override
  Future<void> registrarExcecaoBloqueio({required String inventarioId, required String justificativa, int minutos = 30}) async {
    await _rpc('registrar_excecao_bloqueio', {'p_inventario_id': inventarioId, 'p_justificativa': justificativa, 'p_minutos': minutos});
  }

  @override
  Future<List<ExcecaoBloqueio>> listarExcecoesBloqueio(String inventarioId) => _executar(() async {
    final rows = await _client
        .from('inventario_excecoes_bloqueio')
        .select('id, admin_id, justificativa, criado_em, valido_ate, inventario_excecoes_uso(count)')
        .eq('inventario_id', inventarioId)
        .order('criado_em', ascending: false)
        .limit(100);
    return rows.map(ExcecaoBloqueio.fromJson).toList();
  });

  // ------------------------------------------------------------------ relatório
  @override
  Future<Map<String, dynamic>> relatorioCabecalho(String inventarioId) async =>
      _map(await _rpc('inventario_relatorio_cabecalho', {'p_inventario_id': inventarioId}));

  @override
  Future<List<Map<String, dynamic>>> relatorioPagina(
    String inventarioId,
    String tipo, {
    Map<String, dynamic>? cursor,
    int limite = 500,
  }) async {
    final params = <String, dynamic>{'p_inventario_id': inventarioId, 'p_limite': limite};
    // Cursor = valores EXATOS devolvidos pelo servidor (texto/UUID), sem conversão.
    switch (tipo) {
      case 'itens':
        if (cursor != null) {
          params['p_cursor_numero'] = cursor['numero_patrimonio'] ?? '';
          params['p_cursor_id'] = cursor['patrimonio_id'];
        }
      case 'leituras':
        if (cursor != null) {
          params['p_cursor_recebido_em'] = cursor['recebido_em'];
          params['p_cursor_id'] = cursor['id'];
        }
      case 'divergencias':
        if (cursor != null) {
          params['p_cursor_criado_em'] = cursor['criado_em'];
          params['p_cursor_id'] = cursor['id'];
        }
      case 'movimentacoes':
        if (cursor != null) {
          params['p_cursor_data'] = cursor['data_movimentacao'];
          params['p_cursor_id'] = cursor['id'];
        }
      case 'posse':
        if (cursor != null) {
          params['p_cursor_em'] = cursor['realizado_em'];
          params['p_cursor_id'] = cursor['id'];
        }
      default:
        throw AppException('Tipo de dado de relatório desconhecido: $tipo');
    }
    return _rows(await _rpc('inventario_relatorio_$tipo', params));
  }

  // ------------------------------------------------------------------ realtime
  /// Tabelas de baixo volume publicadas no Realtime (Fase 4). `inventario_leituras`
  /// NÃO é publicada. O Realtime aplica a RLS (`inventario.view`) por assinante.
  static const _tabelasPorInventario = [
    'inventario_encontrados',
    'inventario_sessoes',
    'inventario_divergencias',
    'inventario_bloqueios',
  ];

  @override
  Stream<void> observarMudancas(String inventarioId) {
    late final StreamController<void> controller;
    RealtimeChannel? channel;
    var jaConectou = false;

    void emitir() {
      if (!controller.isClosed) controller.add(null);
    }

    controller = StreamController<void>.broadcast(
      onListen: () {
        var ch = _client.channel('inventario:$inventarioId');
        for (final tabela in _tabelasPorInventario) {
          ch = ch.onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: tabela,
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'inventario_id',
              value: inventarioId,
            ),
            callback: (_) => emitir(),
          );
        }
        ch = ch.onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'inventarios',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: inventarioId,
          ),
          callback: (_) => emitir(),
        );
        channel = ch.subscribe((status, error) {
          if (status == RealtimeSubscribeStatus.subscribed) {
            // Reconexão: eventos podem ter sido perdidos — força recarga.
            if (jaConectou) emitir();
            jaConectou = true;
          }
        });
      },
      onCancel: () {
        final ch = channel;
        if (ch != null) unawaited(_client.removeChannel(ch));
      },
    );
    return controller.stream;
  }
}

final inventarioRepositoryProvider = Provider<InventarioRepository>((ref) {
  return InventarioRepositorySupabase(Supabase.instance.client);
});
