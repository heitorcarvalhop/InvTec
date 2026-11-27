import '../../domain/inventario_repository.dart';

/// Dados do Relatório Técnico, lidos EXCLUSIVAMENTE das RPCs de resultado
/// congelado (`inventario_relatorio_*`). Estruturas `Map` simples (JSON) de
/// propósito: são enviadas a outro isolate para a geração e serializadas
/// como estão no JSON exportado — o mesmo dado alimenta PDF, CSV e JSON, e por
/// isso os totais são reconciliáveis.
class DadosRelatorio {
  const DadosRelatorio({
    required this.cabecalho,
    required this.itens,
    required this.leituras,
    required this.divergencias,
    required this.movimentacoes,
    required this.posse,
    required this.evidencias,
    required this.geradoEm,
    this.avisos = const [],
  });

  final Map<String, dynamic> cabecalho;
  final List<Map<String, dynamic>> itens;
  final List<Map<String, dynamic>> leituras;
  final List<Map<String, dynamic>> divergencias;
  final List<Map<String, dynamic>> movimentacoes;
  final List<Map<String, dynamic>> posse;
  final List<Map<String, dynamic>> evidencias;
  final DateTime geradoEm;

  /// Seções que NÃO puderam ser carregadas (ex.: sem permissão de movimentação)
  /// — o relatório informa a lacuna em vez de omitir ou inventar.
  final List<String> avisos;

  Map<String, dynamic> get campanha => Map<String, dynamic>.from(cabecalho['campanha'] as Map? ?? const {});
  Map<String, dynamic> get resultado => Map<String, dynamic>.from(cabecalho['resultado'] as Map? ?? const {});
  Map<String, dynamic> get indicadores => Map<String, dynamic>.from(resultado['indicadores'] as Map? ?? const {});
  String get hashResultado => '${resultado['hash_resultado'] ?? ''}';
}

/// Cursor da PRÓXIMA página a partir do último registro (texto exato do servidor).
Map<String, dynamic> cursorRelatorio(String tipo, Map<String, dynamic> ultimo) => switch (tipo) {
  'itens' => {'numero_patrimonio': ultimo['numero_patrimonio'], 'patrimonio_id': ultimo['patrimonio_id']},
  'leituras' => {'recebido_em': ultimo['recebido_em'], 'id': ultimo['id']},
  'divergencias' => {'criado_em': ultimo['criado_em'], 'id': ultimo['id']},
  'movimentacoes' => {'data_movimentacao': ultimo['data_movimentacao'], 'id': ultimo['id']},
  'posse' => {'realizado_em': ultimo['realizado_em'], 'id': ultimo['id']},
  _ => throw ArgumentError('tipo $tipo'),
};

typedef ProgressoRelatorio = void Function(String etapa, int linhasCarregadas);

/// Carrega tudo por páginas (≤ 500 linhas), nunca o inventário inteiro numa
/// consulta só. Seções opcionais negadas por permissão viram avisos.
class CarregadorRelatorio {
  CarregadorRelatorio(this._repo, {this.tamanhoPagina = 500});
  final InventarioRepository _repo;
  final int tamanhoPagina;

  Future<List<Map<String, dynamic>>> _todas(String id, String tipo, ProgressoRelatorio? p) async {
    final out = <Map<String, dynamic>>[];
    Map<String, dynamic>? cursor;
    while (true) {
      final pagina = await _repo.relatorioPagina(id, tipo, cursor: cursor, limite: tamanhoPagina);
      out.addAll(pagina);
      p?.call(tipo, out.length);
      if (pagina.length < tamanhoPagina) break;
      cursor = cursorRelatorio(tipo, pagina.last);
    }
    return out;
  }

  Future<DadosRelatorio> carregar(String inventarioId, {ProgressoRelatorio? progresso}) async {
    final cab = await _repo.relatorioCabecalho(inventarioId);
    final itens = await _todas(inventarioId, 'itens', progresso);
    final leituras = await _todas(inventarioId, 'leituras', progresso);
    final divergencias = await _todas(inventarioId, 'divergencias', progresso);
    final avisos = <String>[];
    var movimentacoes = <Map<String, dynamic>>[];
    var posse = <Map<String, dynamic>>[];
    try {
      movimentacoes = await _todas(inventarioId, 'movimentacoes', progresso);
    } catch (e) {
      avisos.add('Movimentações patrimoniais NÃO incluídas: ${_msg(e)}');
    }
    try {
      posse = await _todas(inventarioId, 'posse', progresso);
    } catch (e) {
      avisos.add('Histórico de posse NÃO incluído: ${_msg(e)}');
    }
    final ev = await _repo.listarEvidencias(inventarioId);
    progresso?.call('evidencias', ev.length);
    return DadosRelatorio(
      cabecalho: cab,
      itens: itens,
      leituras: leituras,
      divergencias: divergencias,
      movimentacoes: movimentacoes,
      posse: posse,
      evidencias: [
        for (final e in ev)
          {
            'id': e.id,
            'leitura_id': e.leituraId,
            'tipo': e.tipo,
            'storage_path': e.storagePath,
            'mime': e.mime,
            'tamanho_bytes': e.tamanhoBytes,
            'observacao': e.observacao,
            'posterior': e.posterior,
            'leitura_anulada': e.leituraAnulada,
            'tombamento_lido': e.tombamentoLido,
            'registrada_em': e.registradaEm?.toUtc().toIso8601String(),
          },
      ],
      geradoEm: DateTime.now().toUtc(),
      avisos: avisos,
    );
  }

  String _msg(Object e) => e.toString().replaceFirst('AppException: ', '');
}
