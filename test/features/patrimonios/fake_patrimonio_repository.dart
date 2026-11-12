import 'package:invtec/core/domain/ordenacao_direcao.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/patrimonios/ajuste_direto/domain/ajuste_direto_patrimonio.dart';
import 'package:invtec/features/patrimonios/ajuste_direto/domain/ajuste_lote_patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_cadastro_lote.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_ordenacao.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_repository.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_search_field.dart';
import 'package:invtec/features/patrimonios/domain/patrimonios_resultado.dart';
import 'package:invtec/features/patrimonios/domain/tombamento_historico_item.dart';
import 'package:invtec/features/patrimonios/domain/tombamento_normalizacao.dart';
import 'package:invtec/features/patrimonios/importacao/domain/comparacao_execucao.dart';
import 'package:invtec/features/patrimonios/retificacao/domain/retificacao_execucao.dart';

/// Exceção genérica (nunca [AppException]/
/// [ComparacaoExecucaoFalhouException]) usada por [FakePatrimonioRepository]
/// para simular uma falha de REDE (resultado desconhecido) em
/// [FakePatrimonioRepository.aplicarDecisaoComparacao] — o mesmo papel que
/// um `SocketException`/timeout tem contra o Supabase real: nunca uma
/// recusa síncrona do servidor.
class FalhaDeRedeSimulada implements Exception {
  const FalhaDeRedeSimulada();

  @override
  String toString() => 'FalhaDeRedeSimulada (rede — resultado desconhecido)';
}

/// `true` quando [texto] é composto só por dígitos (após `trim`) — mesma
/// regra usada em [PatrimonioRepositorySupabase] para decidir, no modo
/// "Tudo", entre identificador exato e texto livre.
bool _somenteDigitos(String texto) => RegExp(r'^\d+$').hasMatch(texto);

bool _contemIgnorandoCaixa(String? valor, String termo) =>
    valor != null && valor.toLowerCase().contains(termo.toLowerCase());

/// Mesmo teto usado em PatrimonioRepositorySupabase.
const _limiteCorrespondenciaSerie = 10;

/// Fake em memória de [PatrimonioRepository], sem nenhuma chamada de rede —
/// usado para testar a listagem/detalhe/formulário isolados do Supabase
/// real. Reproduz as mesmas mensagens amigáveis que o mapper real
/// produziria (número duplicado), para o teste validar o texto exibido.
class FakePatrimonioRepository implements PatrimonioRepository {
  FakePatrimonioRepository({
    List<PatrimonioDetalhe>? itens,
    this.erro,
    this.errosExecucaoPorPatrimonioId = const {},
    this.operacaoIdsComFalhaDeRedeSemEscrita = const {},
    this.operacaoIdsComRespostaPerdida = const {},
    this.falhaConsultaExecucao = false,
    this.aposEscritaDeExecucao,
    this.autorId = 'user-1',
    this.historicoAnterior = const {},
    this.erroHistoricoAnterior,
    this.historicoTombamentosPorId = const {},
    this.erroHistoricoTombamentosPorId,
    this.erroBuscarTombamentoAtualExato,
    this.errosRetificacaoPorPatrimonioId = const {},
    this.operacaoIdsRetificacaoComFalhaDeRedeSemEscrita = const {},
    this.operacaoIdsCadastroLoteComFalhaDeRedeSemEscrita = const {},
    this.operacaoIdsCadastroLoteComRespostaPerdida = const {},
    this.erroAjustarPatrimonioAdmin,
    this.ajustesDiretosPorPatrimonioId = const {},
    this.erroBuscarAjustesDiretos,
  }) : _itens = [...?itens];

  final List<PatrimonioDetalhe> _itens;
  final Object? erro;

  /// Simula `patrimonio_tombamentos_historico` — chave: tombamento
  /// ANTERIOR bruto (comparado por [normalizarTombamentoParaComparacao],
  /// igual à implementação real); valor: lista de
  /// `(id do patrimônio em [_itens], origem)`. Só para testar
  /// [buscarPorTombamentoAnterior] isoladamente, sem depender da migration
  /// 3A.4 estar aplicada em lugar nenhum.
  final Map<String, List<(String, String)>> historicoAnterior;

  /// Quando definido, [buscarPorTombamentoAnterior] lança em vez de
  /// consultar — simula falha de rede/consulta na tabela de histórico
  /// (nunca deve derrubar a pesquisa principal; ver uso em
  /// `patrimonios_pesquisa_test.dart`).
  final Object? erroHistoricoAnterior;

  int buscarPorTombamentoAnteriorCallCount = 0;

  /// Simula `patrimonio_tombamentos_historico` para a tela de detalhe —
  /// chave: id do patrimônio em [_itens]; valor: histórico já pronto, na
  /// ordem que [buscarHistoricoTombamentosPorId] deve devolver (o fake
  /// nunca reordena, mesma responsabilidade do chamador real/do banco).
  final Map<String, List<TombamentoHistoricoItem>> historicoTombamentosPorId;

  /// Quando definido, [buscarHistoricoTombamentosPorId] lança em vez de
  /// consultar — simula falha de leitura (nunca deve derrubar a tela de
  /// detalhe; a seção mostra "tentar novamente").
  final Object? erroHistoricoTombamentosPorId;

  /// Quando definido, [buscarPorTombamentoAtualExato] lança em vez de
  /// consultar — simula falha de rede/permissão nesta busca específica
  /// (ex.: [AcessoInsuficienteException], para provar que o leitor de
  /// câmera nunca confunde isso com "não encontrado").
  final Object? erroBuscarTombamentoAtualExato;

  int buscarPorTombamentoAtualExatoCallCount = 0;

  /// Quem "executou" cada [aplicarDecisaoComparacao] (grava
  /// como `criado_por`). Mesmo papel de `autorId` em
  /// `FakeDocumentosSeiRepository`.
  final String autorId;

  /// SÓ PARA TESTE — quando definido, [buscarExecucaoComparacaoPorOperacaoId]
  /// compara `criado_por` contra ESTE valor em vez de [autorId]: simula a
  /// sessão ATUAL (no momento da reconciliação/consulta) ser diferente de
  /// quem criou o registro originalmente — mesmo efeito que
  /// `_client.auth.currentUser` mudar entre duas chamadas na implementação
  /// real (verificar se um usuário consegue consultar indevidamente
  /// operações pertencentes a outro usuário).
  String? usuarioAtualParaTeste;

  /// patrimonioId → exceção lançada ANTES de qualquer
  /// escrita em [aplicarDecisaoComparacao] (mesma garantia de
  /// `ComparacaoExecucaoFalhouException`: recusa síncrona, nada gravado).
  final Map<String, Object> errosExecucaoPorPatrimonioId;

  /// operacaoId → simula uma falha de rede ANTES de qualquer escrita (nada
  /// é gravado; um retry com o mesmo operacaoId executa a operação pela
  /// primeira vez de verdade).
  final Set<String> operacaoIdsComFalhaDeRedeSemEscrita;

  /// operacaoId → a escrita é efetivada normalmente (e fica registrada,
  /// pronta para idempotência), mas a chamada LANÇA em vez de devolver —
  /// simula "a resposta se perdeu depois que o servidor já gravou" (seção
  /// 6/9: timeout após gravação efetiva). Um retry com o MESMO operacaoId
  /// encontra a execução já registrada e devolve `jaExecutado: true`, sem
  /// nenhuma nova escrita.
  final Set<String> operacaoIdsComRespostaPerdida;

  /// Simula uma falha de LEITURA em [buscarExecucaoComparacaoPorOperacaoId]
  /// (nunca convertida em `null` — mesma garantia do repositório real).
  final bool falhaConsultaExecucao;

  /// Chamado logo APÓS uma escrita bem-sucedida (antes de devolver o
  /// resultado) — só para o teste de "troca de usuário durante
  /// processamento" provocar deterministicamente a troca no meio de um
  /// lote, sem depender de timing de `Future.wait`.
  final void Function(DecisaoItemParaExecutar decisao)? aposEscritaDeExecucao;

  int cadastrarCallCount = 0;
  int atualizarCallCount = 0;

  /// Quantas vezes [cadastrarLote] foi chamada (idempotência incluída —
  /// mesmo papel de [aplicarDecisaoComparacaoCallCount] para o recurso
  /// irmão de importação em lote).
  int cadastrarLoteCallCount = 0;

  /// Parâmetros da última chamada a [cadastrarLote] — usado para verificar
  /// o que foi enviado à "RPC" (operacaoId/loteId/origemArquivo/origemLinha
  /// inclusive).
  Map<String, Object?>? ultimoCadastroLote;

  /// operacaoId → simula uma falha de rede ANTES de qualquer escrita (nada
  /// é gravado; um retry com o mesmo operacaoId executa a operação pela
  /// primeira vez de verdade).
  final Set<String> operacaoIdsCadastroLoteComFalhaDeRedeSemEscrita;

  /// operacaoId → a escrita é efetivada normalmente (fica registrada,
  /// pronta para idempotência), mas a chamada LANÇA em vez de devolver —
  /// simula "a resposta se perdeu depois que o servidor já gravou". Um
  /// retry com o MESMO operacaoId encontra a execução já registrada e
  /// devolve `jaExecutado: true`, sem nenhuma nova escrita.
  final Set<String> operacaoIdsCadastroLoteComRespostaPerdida;

  final Map<String, Patrimonio> _cadastrosLotePorOperacaoId = {};

  /// Quantas vezes [aplicarDecisaoComparacao] foi chamada
  /// (idempotência incluída: uma chamada repetida com o mesmo operacaoId
  /// AINDA conta aqui, mas não soma a [decisoesAplicadas] nem gera uma
  /// segunda escrita — ver o corpo do método).
  int aplicarDecisaoComparacaoCallCount = 0;

  /// Uma entrada por escrita EFETIVA (nunca por retorno idempotente
  /// repetido) — usado para provar tanto "nenhuma chamada de escrita
  /// inesperada" quanto "retry não duplica movimentação/atualização".
  final List<DecisaoItemParaExecutar> decisoesAplicadas = [];

  final Map<String, ResultadoAplicacaoDecisao> _execucoesPorOperacaoId = {};
  final Map<String, String> _criadoPorPorOperacaoId = {};
  final Map<String, DecisaoItemParaExecutar> _decisaoOriginalPorOperacaoId = {};

  /// patrimonioId → exceção lançada ANTES de qualquer escrita em
  /// [retificarUnidadePatrimonio] (mesma garantia de
  /// [RetificacaoExecucaoFalhouException]: recusa síncrona, nada gravado).
  final Map<String, Object> errosRetificacaoPorPatrimonioId;

  /// operacaoId → simula falha de rede ANTES de qualquer escrita (nada é
  /// gravado; um retry com o mesmo operacaoId executa pela primeira vez).
  final Set<String> operacaoIdsRetificacaoComFalhaDeRedeSemEscrita;

  /// Quantas vezes [retificarUnidadePatrimonio] foi chamada (idempotência
  /// incluída — ver [aplicarDecisaoComparacaoCallCount] para o mesmo papel
  /// no recurso irmão "Comparar e Atualizar").
  int retificarUnidadePatrimonioCallCount = 0;

  /// Uma entrada por escrita EFETIVA (nunca por retorno idempotente
  /// repetido).
  final List<ItemRetificacaoParaExecutar> retificacoesAplicadas = [];

  final Map<String, ResultadoRetificacaoUnidade> _retificacoesPorOperacaoId = {};
  final Map<String, ItemRetificacaoParaExecutar> _retificacaoOriginalPorOperacaoId = {};

  /// Quantas vezes cada consulta em lote foi chamada — usado para provar
  /// que a comparação de tombamentos da planilha com o banco faz UMA
  /// chamada por lista, nunca uma consulta por linha/número.
  int buscarPorNumerosPatrimonioCallCount = 0;
  int buscarNumerosSerieExistentesCallCount = 0;

  /// Quantas vezes [buscarPorPrefixoNumeroPatrimonio] foi chamada e com
  /// qual [limit] — usado para provar que o diálogo "Consultar patrimônio"
  /// do Dashboard nunca consulta antes do usuário digitar, e sempre usa o
  /// LIMIT 6 no servidor (nunca busca tudo para cortar no Flutter).
  int buscarPorPrefixoNumeroPatrimonioCallCount = 0;
  int? ultimoLimitPrefixo;

  /// Parâmetros da última chamada a [cadastrar] — usado para verificar o
  /// que foi enviado à "RPC" (nunca status).
  Map<String, Object?>? ultimoCadastro;

  /// Quando definido, [ajustarPatrimonioAdmin] lança em vez de gravar —
  /// simula uma recusa do servidor (ex.: sem a permissão
  /// `patrimonio.ajuste_direto`, setor/localização inexistentes).
  final Object? erroAjustarPatrimonioAdmin;

  int ajustarPatrimonioAdminCallCount = 0;

  /// Parâmetros da última chamada a [ajustarPatrimonioAdmin] — usado para
  /// verificar o que foi enviado à "RPC" (nunca tombamento/descrição/tipo/
  /// número de série: a função real nem aceita esses parâmetros).
  Map<String, Object?>? ultimoAjustePatrimonioAdmin;

  /// Uma entrada por chamada EFETIVA a [ajustarPatrimonioAdmin] — usado para
  /// provar que nenhuma chamada de escrita inesperada ocorreu.
  final List<AjusteDiretoPatrimonio> ajustesDiretosRegistrados = [];

  /// SÓ PARA TESTE — quando [buscarAjustesDiretosPorPatrimonio] é chamado
  /// para um id presente aqui, devolve este valor fixo em vez de derivar de
  /// [ajustesDiretosRegistrados]. Usado pelo domínio de movimentações/SEI
  /// para simular histórico de ajustes diretos sem precisar chamar
  /// [ajustarPatrimonioAdmin] antes.
  final Map<String, List<AjusteDiretoPatrimonio>> ajustesDiretosPorPatrimonioId;

  /// Quando definido, [buscarAjustesDiretosPorPatrimonio] lança em vez de
  /// consultar — simula falha de leitura (nunca deve derrubar a tela que a
  /// exibe).
  final Object? erroBuscarAjustesDiretos;

  int buscarAjustesDiretosPorPatrimonioCallCount = 0;

  /// Quando definido, [ajustarPatrimoniosAdminLote] lança SEM alterar nada
  /// (tudo-ou-nada, como a RPC real).
  Object? erroAjustarLote;

  int ajustarLoteCallCount = 0;

  /// Os ids enviados em cada chamada a [ajustarPatrimoniosAdminLote] — prova
  /// de que só os selecionados foram enviados.
  final List<List<String>> lotesEnviados = [];

  /// Última chamada completa (flags/destinos), para asserções de semântica.
  Map<String, Object?>? ultimoAjusteLote;

  /// Reproduz, em memória, a MESMA semântica de
  /// [PatrimonioRepositorySupabase] para cada [PatrimonioSearchField] — em
  /// especial, [PatrimonioSearchField.patrimonio] busca por QUALQUER
  /// SEQUÊNCIA CONTÍGUA de dígitos (Fase 2 da pesquisa inteligente — nunca
  /// mais só prefixo), com equivalência de zeros à esquerda.
  bool _casaComBusca(
    PatrimonioDetalhe item,
    PatrimonioSearchField campo,
    String termo,
  ) {
    final p = item.patrimonio;
    switch (campo) {
      case PatrimonioSearchField.patrimonio:
        final chave = normalizarTombamentoParaComparacao(termo).chaveComparacao;
        return chave != null && (p.numeroPatrimonio?.contains(chave) ?? false);
      case PatrimonioSearchField.numeroSerie:
        return _contemIgnorandoCaixa(p.numeroSerie, termo);
      case PatrimonioSearchField.equipamentoDescricao:
        return _contemIgnorandoCaixa(p.descricao, termo);
      case PatrimonioSearchField.marcaModelo:
        return _contemIgnorandoCaixa(p.marca, termo) ||
            _contemIgnorandoCaixa(p.modelo, termo);
      case PatrimonioSearchField.responsavel:
        return _contemIgnorandoCaixa(p.responsavelAtual, termo);
      case PatrimonioSearchField.localizacao:
        return _contemIgnorandoCaixa(item.localizacaoNome, termo);
      case PatrimonioSearchField.tudo:
        // consulta só de dígitos nunca chega aqui — interceptada antes, em
        // [listar] (lógica de duas etapas, nunca mistura patrimônio com
        // série no mesmo resultado). Só sobra o ramo textual.
        return p.numeroPatrimonio == normalizarNumeroPatrimonio(termo) ||
            _contemIgnorandoCaixa(p.numeroSerie, termo) ||
            _contemIgnorandoCaixa(p.marca, termo) ||
            _contemIgnorandoCaixa(p.modelo, termo) ||
            _contemIgnorandoCaixa(p.descricao, termo) ||
            _contemIgnorandoCaixa(p.responsavelAtual, termo) ||
            _contemIgnorandoCaixa(item.localizacaoNome, termo);
    }
  }

  @override
  Future<Patrimonio?> buscarPorId(String id) async {
    for (final item in _itens) {
      if (item.patrimonio.id == id) return item.patrimonio;
    }
    return null;
  }

  @override
  Future<PatrimonioDetalhe?> buscarDetalhePorId(String id) async {
    for (final item in _itens) {
      if (item.patrimonio.id == id) return item;
    }
    return null;
  }

  /// Substitui (ou adiciona) o item de um id — só para simular, em teste,
  /// outra sessão alterando o patrimônio entre a leitura inicial e uma
  /// releitura posterior (concorrência). Nunca usado pelo app real, só
  /// pelos testes.
  void substituirDetalhe(PatrimonioDetalhe detalhe) {
    final index = _itens.indexWhere(
      (item) => item.patrimonio.id == detalhe.patrimonio.id,
    );
    if (index >= 0) {
      _itens[index] = detalhe;
    } else {
      _itens.add(detalhe);
    }
  }

  @override
  Future<Patrimonio?> buscarPorNumeroPatrimonio(String numeroPatrimonio) async {
    final numero = normalizarNumeroPatrimonio(numeroPatrimonio);
    for (final item in _itens) {
      if (item.patrimonio.numeroPatrimonio == numero) return item.patrimonio;
    }
    return null;
  }

  /// Reproduz [PatrimonioRepositorySupabase.buscarPorTombamentoAtualExato]:
  /// igualdade normalizada (zeros à esquerda equivalentes), NUNCA
  /// substring, e NUNCA sujeita a paginação — percorre todo [_itens], sem
  /// nenhum `limit`/`offset`, de propósito (é exatamente a garantia que
  /// esse método precisa dar).
  @override
  Future<List<PatrimonioDetalhe>> buscarPorTombamentoAtualExato(
    String codigo,
  ) async {
    buscarPorTombamentoAtualExatoCallCount++;
    final erroConfigurado = erroBuscarTombamentoAtualExato;
    if (erroConfigurado != null) throw erroConfigurado;

    return _itens
        .where(
          (item) =>
              tombamentosSaoEquivalentes(item.patrimonio.numeroPatrimonio, codigo),
        )
        .toList();
  }

  @override
  Future<List<PatrimonioDetalhe>> buscarPorPrefixoNumeroPatrimonio(
    String prefixo, {
    int limit = 6,
  }) async {
    buscarPorPrefixoNumeroPatrimonioCallCount++;
    ultimoLimitPrefixo = limit;
    if (erro != null) throw erro!;

    final termo = prefixo.trim().toUpperCase();
    if (termo.isEmpty) return [];

    final encontrados =
        _itens
            .where(
              (item) =>
                  item.patrimonio.numeroPatrimonio?.startsWith(termo) ?? false,
            )
            .toList()
          ..sort(_compararPorNumeroPatrimonioAsc);
    return encontrados.take(limit).toList();
  }

  Iterable<PatrimonioDetalhe> _comFiltrosComuns(
    Iterable<PatrimonioDetalhe> base, {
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
  }) {
    var resultado = base;
    if (tipoId != null) {
      resultado = resultado.where((item) => item.patrimonio.tipoId == tipoId);
    }
    if (status != null) {
      resultado = resultado.where((item) => item.patrimonio.status == status);
    }
    if (setorId != null) {
      resultado = resultado.where(
        (item) => item.patrimonio.setorAtualId == setorId,
      );
    }
    if (semLocalizacao) {
      resultado = resultado.where(
        (item) => item.patrimonio.localizacaoAtualId == null,
      );
    } else if (localizacaoId != null) {
      resultado = resultado.where(
        (item) => item.patrimonio.localizacaoAtualId == localizacaoId,
      );
    }
    final marcaTrim = marca?.trim();
    if (marcaTrim != null && marcaTrim.isNotEmpty) {
      resultado = resultado.where(
        (item) => _contemIgnorandoCaixa(item.patrimonio.marca, marcaTrim),
      );
    }
    final modeloTrim = modelo?.trim();
    if (modeloTrim != null && modeloTrim.isNotEmpty) {
      resultado = resultado.where(
        (item) => _contemIgnorandoCaixa(item.patrimonio.modelo, modeloTrim),
      );
    }
    final responsavelTrim = responsavel?.trim();
    if (responsavelTrim != null && responsavelTrim.isNotEmpty) {
      resultado = resultado.where(
        (item) => _contemIgnorandoCaixa(
          item.patrimonio.responsavelAtual,
          responsavelTrim,
        ),
      );
    }
    if (dataCadastroDe != null) {
      final inicio = DateTime(
        dataCadastroDe.year,
        dataCadastroDe.month,
        dataCadastroDe.day,
      );
      resultado = resultado.where(
        (item) => !item.patrimonio.dataCadastro.isBefore(inicio),
      );
    }
    if (dataCadastroAte != null) {
      final fimExclusivo = DateTime(
        dataCadastroAte.year,
        dataCadastroAte.month,
        dataCadastroAte.day + 1,
      );
      resultado = resultado.where(
        (item) => item.patrimonio.dataCadastro.isBefore(fimExclusivo),
      );
    }
    if (dataAquisicaoDe != null) {
      final inicio = DateTime(
        dataAquisicaoDe.year,
        dataAquisicaoDe.month,
        dataAquisicaoDe.day,
      );
      resultado = resultado.where(
        (item) =>
            item.patrimonio.dataAquisicao != null &&
            !item.patrimonio.dataAquisicao!.isBefore(inicio),
      );
    }
    if (dataAquisicaoAte != null) {
      final fim = DateTime(
        dataAquisicaoAte.year,
        dataAquisicaoAte.month,
        dataAquisicaoAte.day,
      );
      resultado = resultado.where(
        (item) =>
            item.patrimonio.dataAquisicao != null &&
            !item.patrimonio.dataAquisicao!.isAfter(fim),
      );
    }
    return resultado;
  }

  PatrimoniosResultado _paginar(
    Iterable<PatrimonioDetalhe> itens, {
    required int limit,
    required int offset,
    PatrimonioOrdenacaoCampo? ordenarPor,
    OrdenacaoDirecao ordenacaoDirecao = OrdenacaoDirecao.asc,
  }) {
    final lista = itens.toList()
      ..sort(_comparadorDe(ordenarPor, ordenacaoDirecao));
    final pagina = lista.skip(offset).take(limit).toList();
    return PatrimoniosResultado(itens: pagina, total: lista.length);
  }

  /// Mesma semântica de [PatrimonioRepositorySupabase._aplicarOrdenacao]:
  /// `null` mantém o padrão (`data_cadastro` mais recente primeiro, `id`
  /// como desempate); qualquer campo escolhido usa `id` como desempate final
  /// na MESMA direção. `numeroPatrimonio` compara como TEXTO (nunca
  /// numericamente) — de propósito, para o fake nunca fingir uma ordenação
  /// que o Postgrest real não faz.
  int Function(PatrimonioDetalhe, PatrimonioDetalhe) _comparadorDe(
    PatrimonioOrdenacaoCampo? campo,
    OrdenacaoDirecao direcao,
  ) {
    if (campo == null) {
      return (a, b) {
        final porData = b.patrimonio.dataCadastro.compareTo(
          a.patrimonio.dataCadastro,
        );
        return porData != 0
            ? porData
            : b.patrimonio.id.compareTo(a.patrimonio.id);
      };
    }

    final sinal = direcao == OrdenacaoDirecao.asc ? 1 : -1;
    int porCampo(PatrimonioDetalhe a, PatrimonioDetalhe b) {
      switch (campo) {
        case PatrimonioOrdenacaoCampo.numeroPatrimonio:
          return _compararNulosPorUltimo(
            a.patrimonio.numeroPatrimonio,
            b.patrimonio.numeroPatrimonio,
            sinal,
          );
        case PatrimonioOrdenacaoCampo.equipamento:
          return _compararNulosPorUltimo(a.tipoNome, b.tipoNome, sinal);
        case PatrimonioOrdenacaoCampo.marca:
          return _compararNulosPorUltimo(
            a.patrimonio.marca,
            b.patrimonio.marca,
            sinal,
          );
        case PatrimonioOrdenacaoCampo.setor:
          return _compararNulosPorUltimo(a.setorNome, b.setorNome, sinal);
        case PatrimonioOrdenacaoCampo.localizacao:
          return _compararNulosPorUltimo(
            a.localizacaoNome,
            b.localizacaoNome,
            sinal,
          );
        case PatrimonioOrdenacaoCampo.status:
          return _compararNulosPorUltimo(
            a.patrimonio.status.value,
            b.patrimonio.status.value,
            sinal,
          );
        case PatrimonioOrdenacaoCampo.criadoEm:
          return sinal *
              a.patrimonio.dataCadastro.compareTo(b.patrimonio.dataCadastro);
      }
    }

    return (a, b) {
      final cmp = porCampo(a, b);
      return cmp != 0
          ? cmp
          : sinal * a.patrimonio.id.compareTo(b.patrimonio.id);
    };
  }

  /// Mesma ordenação do servidor em [PatrimonioRepositorySupabase.
  /// buscarPorPrefixoNumeroPatrimonio]: `numero_patrimonio` ASC como TEXTO
  /// (nunca convertido para número só para ordenar).
  int _compararPorNumeroPatrimonioAsc(
    PatrimonioDetalhe a,
    PatrimonioDetalhe b,
  ) => _compararNulosPorUltimo(
    a.patrimonio.numeroPatrimonio,
    b.patrimonio.numeroPatrimonio,
    1,
  );

  /// `null` sempre por último, nas duas direções — mesma convenção do
  /// Postgrest real (`nullsFirst` nunca é usado por este repositório).
  int _compararNulosPorUltimo(String? a, String? b, int sinal) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return sinal * a.compareTo(b);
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
    if (erro != null) throw erro!;

    final termo = busca?.trim();

    // Mesma lógica em duas etapas do repositório real — ver
    // PatrimonioRepositorySupabase._listarTudoNumerico. Etapa 1 agora é
    // QUALQUER SEQUÊNCIA CONTÍGUA (Fase 2), nunca mais só prefixo.
    if (termo != null &&
        termo.isNotEmpty &&
        campoBusca == PatrimonioSearchField.tudo &&
        _somenteDigitos(termo)) {
      // "somente zeros" (ex.: "0000") nunca é uma chave válida — só a
      // etapa de série (exata) ainda pode casar, igual ao real.
      final chave = normalizarTombamentoParaComparacao(termo).chaveComparacao;
      final matchPatrimonio = chave == null
          ? const Iterable<PatrimonioDetalhe>.empty()
          : _comFiltrosComuns(
        _itens.where(
          (item) => item.patrimonio.numeroPatrimonio?.contains(chave) ?? false,
        ),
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
      final resultadoPatrimonio = _paginar(
        matchPatrimonio,
        limit: limit,
        offset: offset,
        ordenarPor: ordenarPor,
        ordenacaoDirecao: ordenacaoDirecao,
      );

      final anteriores = await _buscarAnteriorSemDuplicarFake(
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

      final matchSerie = _comFiltrosComuns(
        _itens.where((item) => item.patrimonio.numeroSerie == termo),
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
      final resultadoSerie = _paginar(
        matchSerie,
        limit: _limiteCorrespondenciaSerie,
        offset: 0,
      );
      return PatrimoniosResultado(
        itens: const [],
        total: 0,
        correspondenciasPorNumeroSerie: resultadoSerie.itens,
        correspondenciasPorTombamentoAnterior: anteriores,
      );
    }

    Iterable<PatrimonioDetalhe> resultado = _itens;
    if (termo != null && termo.isNotEmpty) {
      resultado = resultado.where(
        (item) => _casaComBusca(item, campoBusca, termo),
      );
    }
    resultado = _comFiltrosComuns(
      resultado,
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
    final pagina = _paginar(
      resultado,
      limit: limit,
      offset: offset,
      ordenarPor: ordenarPor,
      ordenacaoDirecao: ordenacaoDirecao,
    );

    if (termo != null &&
        termo.isNotEmpty &&
        campoBusca == PatrimonioSearchField.patrimonio) {
      final anteriores = await _buscarAnteriorSemDuplicarFake(
        termo: termo,
        jaPresentes: pagina.itens,
      );
      if (anteriores.isNotEmpty) {
        return PatrimoniosResultado(
          itens: pagina.itens,
          total: pagina.total,
          correspondenciasPorTombamentoAnterior: anteriores,
        );
      }
    }
    return pagina;
  }

  /// Mesma regra do repositório real (ver `_buscarAnteriorSemDuplicar` em
  /// `PatrimonioRepositorySupabase`): nunca repete, em
  /// [PatrimoniosResultado.correspondenciasPorTombamentoAnterior], um
  /// patrimônio já presente em [jaPresentes].
  Future<List<PatrimonioEncontradoPorAnterior>> _buscarAnteriorSemDuplicarFake({
    required String termo,
    required List<PatrimonioDetalhe> jaPresentes,
  }) async {
    final anteriores = await buscarPorTombamentoAnterior(termo);
    if (anteriores.isEmpty) return anteriores;
    final idsJaPresentes = jaPresentes.map((d) => d.patrimonio.id).toSet();
    return anteriores.where((a) => !idsJaPresentes.contains(a.patrimonio.patrimonio.id)).toList();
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
    cadastrarCallCount++;
    ultimoCadastro = {
      'tipoId': tipoId,
      'destinoId': destinoId,
      'numeroPatrimonio': numeroPatrimonio,
      'numeroSerie': numeroSerie,
      'marca': marca,
      'modelo': modelo,
      'descricao': descricao,
      'observacao': observacao,
      'dataAquisicao': dataAquisicao,
      'origemId': origemId,
      'localizacaoOrigemId': localizacaoOrigemId,
      'localizacaoDestinoId': localizacaoDestinoId,
      'responsavelOrigem': responsavelOrigem,
      'responsavelDestino': responsavelDestino,
      'motivo': motivo,
      'observacaoMovimentacao': observacaoMovimentacao,
      'dataMovimentacao': dataMovimentacao,
    };

    if (erro != null) throw erro!;

    final numero = normalizarNumeroPatrimonio(numeroPatrimonio);
    if (numero != null &&
        _itens.any((item) => item.patrimonio.numeroPatrimonio == numero)) {
      throw const AppException('Já existe um patrimônio com este número.');
    }

    final responsavel =
        (responsavelDestino == null || responsavelDestino.trim().isEmpty)
        ? null
        : responsavelDestino.trim();

    final novo = Patrimonio(
      id: 'novo-${_itens.length + 1}',
      numeroPatrimonio: numero,
      numeroSerie: numeroSerie,
      tipoId: tipoId,
      marca: marca,
      modelo: modelo,
      descricao: descricao,
      observacao: observacao,
      status: responsavel == null
          ? PatrimonioStatus.disponivel
          : PatrimonioStatus.emUso,
      setorAtualId: destinoId,
      responsavelAtual: responsavel,
      dataAquisicao: dataAquisicao,
      dataCadastro: DateTime.now(),
      criadoPor: 'fake-user-id',
      atualizadoEm: DateTime.now(),
    );
    _itens.add(
      PatrimonioDetalhe(
        patrimonio: novo,
        tipoNome: 'Tipo Fake',
        setorNome: 'Setor Fake',
      ),
    );
    return novo;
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
    cadastrarLoteCallCount++;
    ultimoCadastroLote = {
      'tipoId': tipoId,
      'destinoId': destinoId,
      'operacaoId': operacaoId,
      'loteId': loteId,
      'numeroPatrimonio': numeroPatrimonio,
      'numeroSerie': numeroSerie,
      'marca': marca,
      'modelo': modelo,
      'descricao': descricao,
      'observacao': observacao,
      'dataAquisicao': dataAquisicao,
      'origemId': origemId,
      'localizacaoOrigemId': localizacaoOrigemId,
      'localizacaoDestinoId': localizacaoDestinoId,
      'responsavelOrigem': responsavelOrigem,
      'responsavelDestino': responsavelDestino,
      'motivo': motivo,
      'observacaoMovimentacao': observacaoMovimentacao,
      'dataMovimentacao': dataMovimentacao,
      'origemArquivo': origemArquivo,
      'origemLinha': origemLinha,
    };

    // Idempotência: um `operacaoId` já processado nunca gera uma nova
    // escrita — devolve o MESMO patrimônio já criado, com `jaExecutado:
    // true` (nunca tratado como erro por quem chama).
    final jaCriado = _cadastrosLotePorOperacaoId[operacaoId];
    if (jaCriado != null) {
      return ResultadoCadastroLote(patrimonio: jaCriado, jaExecutado: true);
    }

    if (operacaoIdsCadastroLoteComFalhaDeRedeSemEscrita.contains(operacaoId)) {
      throw const FalhaDeRedeSimulada();
    }

    if (erro != null) throw erro!;

    final numero = normalizarNumeroPatrimonio(numeroPatrimonio);
    if (numero != null &&
        _itens.any((item) => item.patrimonio.numeroPatrimonio == numero)) {
      throw const AppException('Já existe um patrimônio com este número.');
    }

    final responsavel =
        (responsavelDestino == null || responsavelDestino.trim().isEmpty)
        ? null
        : responsavelDestino.trim();

    final novo = Patrimonio(
      id: 'novo-lote-${_itens.length + 1}',
      numeroPatrimonio: numero,
      numeroSerie: numeroSerie,
      tipoId: tipoId,
      marca: marca,
      modelo: modelo,
      descricao: descricao,
      observacao: observacao,
      status: responsavel == null
          ? PatrimonioStatus.disponivel
          : PatrimonioStatus.emUso,
      setorAtualId: destinoId,
      responsavelAtual: responsavel,
      dataAquisicao: dataAquisicao,
      dataCadastro: DateTime.now(),
      criadoPor: 'fake-user-id',
      atualizadoEm: DateTime.now(),
    );
    _itens.add(
      PatrimonioDetalhe(
        patrimonio: novo,
        tipoNome: 'Tipo Fake',
        setorNome: 'Setor Fake',
      ),
    );
    _cadastrosLotePorOperacaoId[operacaoId] = novo;

    if (operacaoIdsCadastroLoteComRespostaPerdida.contains(operacaoId)) {
      throw const FalhaDeRedeSimulada();
    }

    return ResultadoCadastroLote(patrimonio: novo, jaExecutado: false);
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
    atualizarCallCount++;
    if (erro != null) throw erro!;

    final index = _itens.indexWhere((item) => item.patrimonio.id == id);
    final atual = _itens[index];
    final atualizado = Patrimonio(
      id: atual.patrimonio.id,
      numeroPatrimonio: normalizarNumeroPatrimonio(numeroPatrimonio),
      numeroSerie: numeroSerie,
      tipoId: tipoId,
      marca: marca,
      modelo: modelo,
      descricao: descricao,
      observacao: observacao,
      status: atual.patrimonio.status,
      setorAtualId: atual.patrimonio.setorAtualId,
      responsavelAtual: atual.patrimonio.responsavelAtual,
      dataAquisicao: dataAquisicao,
      dataCadastro: atual.patrimonio.dataCadastro,
      criadoPor: atual.patrimonio.criadoPor,
      atualizadoEm: DateTime.now(),
    );
    _itens[index] = PatrimonioDetalhe(
      patrimonio: atualizado,
      tipoNome: atual.tipoNome,
      setorNome: atual.setorNome,
      criadoPorNome: atual.criadoPorNome,
    );
    return atualizado;
  }

  @override
  Future<List<PatrimonioDetalhe>> buscarPorNumerosPatrimonio(
    List<String> numeros,
  ) async {
    buscarPorNumerosPatrimonioCallCount++;
    if (erro != null) throw erro!;
    final normalizados = numeros.toSet();
    return _itens
        .where(
          (item) => normalizados.contains(item.patrimonio.numeroPatrimonio),
        )
        .toList();
  }

  @override
  Future<Set<String>> buscarNumerosSerieExistentes(
    List<String> numerosSerie,
  ) async {
    buscarNumerosSerieExistentesCallCount++;
    if (erro != null) throw erro!;
    final procurados = numerosSerie.toSet();
    return _itens
        .map((item) => item.patrimonio.numeroSerie)
        .whereType<String>()
        .where(procurados.contains)
        .toSet();
  }

  @override
  Future<ResultadoAplicacaoDecisao> aplicarDecisaoComparacao(
    DecisaoItemParaExecutar decisao,
  ) async {
    aplicarDecisaoComparacaoCallCount++;

    // Idempotência (mesma disciplina da RPC real):
    // um operacaoId já processado nunca gera uma nova escrita QUANDO os
    // parâmetros batem com os da primeira vez — quando algum parâmetro
    // relevante (patrimônio, campos, justificativa, versão) diverge, é
    // conflito (`P0041`), nunca reaproveitado silenciosamente.
    final jaExecutado = _execucoesPorOperacaoId[decisao.operacaoId];
    if (jaExecutado != null) {
      final original = _decisaoOriginalPorOperacaoId[decisao.operacaoId]!;
      final identico =
          original.patrimonioId == decisao.patrimonioId &&
          original.versaoEsperada == decisao.versaoEsperada &&
          original.numeroSerie == decisao.numeroSerie &&
          original.marca == decisao.marca &&
          original.modelo == decisao.modelo &&
          original.descricao == decisao.descricao &&
          original.observacao == decisao.observacao &&
          original.novoSetorId == decisao.novoSetorId &&
          original.novaLocalizacaoId == decisao.novaLocalizacaoId &&
          original.justificativa == decisao.justificativa;
      if (!identico) {
        throw falhaDeExecucaoComparacao(
          codigo: 'P0041',
          mensagemDoServidor:
              'operacao_id já foi utilizado com parâmetros ou usuário diferentes',
        );
      }
      return ResultadoAplicacaoDecisao(
        patrimonioId: jaExecutado.patrimonioId,
        metadadosAtualizados: jaExecutado.metadadosAtualizados,
        movimentacaoRegistrada: jaExecutado.movimentacaoRegistrada,
        jaExecutado: true,
        movimentacaoId: jaExecutado.movimentacaoId,
        concluidoEm: jaExecutado.concluidoEm,
      );
    }

    if (operacaoIdsComFalhaDeRedeSemEscrita.contains(decisao.operacaoId)) {
      throw const FalhaDeRedeSimulada();
    }

    final erroDeclarado = errosExecucaoPorPatrimonioId[decisao.patrimonioId];
    if (erroDeclarado != null) throw erroDeclarado;

    final index = _itens.indexWhere(
      (item) => item.patrimonio.id == decisao.patrimonioId,
    );
    if (index < 0) {
      throw falhaDeExecucaoComparacao(
        codigo: 'P0002',
        mensagemDoServidor: 'Patrimônio não encontrado',
      );
    }
    final atual = _itens[index];
    if (atual.patrimonio.atualizadoEm != decisao.versaoEsperada) {
      throw falhaDeExecucaoComparacao(
        codigo: 'P0040',
        mensagemDoServidor:
            'O patrimônio foi alterado por outra operação desde a comparação',
      );
    }

    decisoesAplicadas.add(decisao);

    final metadadosAplicados = atual.patrimonio.copyWith(
      numeroSerie: decisao.numeroSerie,
      marca: decisao.marca,
      modelo: decisao.modelo,
      descricao: decisao.descricao,
      observacao: decisao.observacao,
    );
    // Setor/localização NUNCA passam por `copyWith` (proibido por design —
    // ver o comentário do método real): simula aqui o mesmo efeito que
    // `registrar_movimentacao` teria, incluindo limpar a localização
    // quando o setor muda sem uma localização nova explícita (mesma regra
    // já homologada dentro da RPC real para AJUSTE_INVENTARIO).
    final houveTrocaDeSetor =
        decisao.novoSetorId != null &&
        decisao.novoSetorId != atual.patrimonio.setorAtualId;
    final novaLocalizacao =
        decisao.novaLocalizacaoId ??
        (houveTrocaDeSetor ? null : atual.patrimonio.localizacaoAtualId);
    final patrimonioAtualizado = Patrimonio(
      id: metadadosAplicados.id,
      numeroPatrimonio: metadadosAplicados.numeroPatrimonio,
      numeroSerie: metadadosAplicados.numeroSerie,
      tipoId: metadadosAplicados.tipoId,
      marca: metadadosAplicados.marca,
      modelo: metadadosAplicados.modelo,
      descricao: metadadosAplicados.descricao,
      observacao: metadadosAplicados.observacao,
      status: metadadosAplicados.status,
      setorAtualId: decisao.novoSetorId ?? metadadosAplicados.setorAtualId,
      localizacaoAtualId: novaLocalizacao,
      responsavelAtual: metadadosAplicados.responsavelAtual,
      dataAquisicao: metadadosAplicados.dataAquisicao,
      dataCadastro: metadadosAplicados.dataCadastro,
      criadoPor: metadadosAplicados.criadoPor,
      atualizadoEm: DateTime.now(),
    );

    _itens[index] = PatrimonioDetalhe(
      patrimonio: patrimonioAtualizado,
      tipoNome: atual.tipoNome,
      setorNome: atual.setorNome,
      setorSigla: atual.setorSigla,
      localizacaoNome: decisao.novaLocalizacaoId != null
          ? 'Localização fake'
          : atual.localizacaoNome,
      criadoPorNome: atual.criadoPorNome,
    );

    final resultado = ResultadoAplicacaoDecisao(
      patrimonioId: decisao.patrimonioId,
      metadadosAtualizados: decisao.temMetadado,
      movimentacaoRegistrada: decisao.temMovimentacao,
      jaExecutado: false,
      movimentacaoId: decisao.temMovimentacao
          ? 'movimentacao-fake-${decisao.operacaoId}'
          : null,
      concluidoEm: DateTime.now(),
    );
    _execucoesPorOperacaoId[decisao.operacaoId] = resultado;
    _criadoPorPorOperacaoId[decisao.operacaoId] = autorId;
    _decisaoOriginalPorOperacaoId[decisao.operacaoId] = decisao;
    aposEscritaDeExecucao?.call(decisao);

    if (operacaoIdsComRespostaPerdida.contains(decisao.operacaoId)) {
      throw const FalhaDeRedeSimulada();
    }

    return resultado;
  }

  @override
  Future<ResultadoRetificacaoUnidade> retificarUnidadePatrimonio(
    ItemRetificacaoParaExecutar item,
  ) async {
    retificarUnidadePatrimonioCallCount++;

    final jaExecutado = _retificacoesPorOperacaoId[item.operacaoId];
    if (jaExecutado != null) {
      final original = _retificacaoOriginalPorOperacaoId[item.operacaoId]!;
      final identico =
          original.patrimonioId == item.patrimonioId &&
          original.tombamentoEsperado == item.tombamentoEsperado &&
          original.versaoEsperada == item.versaoEsperada &&
          original.setorOrigemEsperadoId == item.setorOrigemEsperadoId &&
          original.setorDestinoId == item.setorDestinoId &&
          original.localizacaoDestinoId == item.localizacaoDestinoId &&
          original.justificativa == item.justificativa;
      if (!identico) {
        throw falhaDeExecucaoRetificacao(
          codigo: 'P0041',
          mensagemDoServidor: 'operacao_id já foi utilizado com parâmetros ou usuário diferentes',
        );
      }
      return ResultadoRetificacaoUnidade(
        patrimonioId: jaExecutado.patrimonioId,
        setorOrigemId: jaExecutado.setorOrigemId,
        setorDestinoId: jaExecutado.setorDestinoId,
        jaExecutado: true,
        movimentacaoId: jaExecutado.movimentacaoId,
        concluidoEm: jaExecutado.concluidoEm,
      );
    }

    if (operacaoIdsRetificacaoComFalhaDeRedeSemEscrita.contains(item.operacaoId)) {
      throw const FalhaDeRedeSimulada();
    }

    final erroDeclarado = errosRetificacaoPorPatrimonioId[item.patrimonioId];
    if (erroDeclarado != null) throw erroDeclarado;

    final index = _itens.indexWhere((linha) => linha.patrimonio.id == item.patrimonioId);
    if (index < 0) {
      throw falhaDeExecucaoRetificacao(codigo: 'P0002', mensagemDoServidor: 'Patrimônio não encontrado');
    }
    final atual = _itens[index];

    if (atual.patrimonio.atualizadoEm != item.versaoEsperada) {
      throw falhaDeExecucaoRetificacao(
        codigo: 'P0040',
        mensagemDoServidor: 'O patrimônio foi alterado por outra operação desde a exportação do plano',
      );
    }
    if (!tombamentosSaoEquivalentes(atual.patrimonio.numeroPatrimonio, item.tombamentoEsperado)) {
      throw falhaDeExecucaoRetificacao(
        codigo: 'P0044',
        mensagemDoServidor: 'Tombamento divergente do plano exportado',
      );
    }
    if (atual.patrimonio.setorAtualId != item.setorOrigemEsperadoId) {
      throw falhaDeExecucaoRetificacao(
        codigo: 'P0046',
        mensagemDoServidor: 'Unidade atual divergente do plano exportado',
      );
    }
    if (item.setorDestinoId == atual.patrimonio.setorAtualId) {
      throw falhaDeExecucaoRetificacao(
        codigo: 'P0045',
        mensagemDoServidor: 'Patrimônio já pertence à unidade de destino informada',
      );
    }

    retificacoesAplicadas.add(item);

    // Mesma regra já homologada dentro de RETIFICACAO_CADASTRAL/
    // registrar_movimentacao: responsável e status NUNCA mudam; a
    // localização é sempre limpa (nunca deixada presa à unidade anterior),
    // já que esta campanha nunca resolve uma localização de destino.
    final setorOrigemId = atual.patrimonio.setorAtualId;
    final patrimonioAtualizado = Patrimonio(
      id: atual.patrimonio.id,
      numeroPatrimonio: atual.patrimonio.numeroPatrimonio,
      numeroSerie: atual.patrimonio.numeroSerie,
      tipoId: atual.patrimonio.tipoId,
      marca: atual.patrimonio.marca,
      modelo: atual.patrimonio.modelo,
      descricao: atual.patrimonio.descricao,
      observacao: atual.patrimonio.observacao,
      status: atual.patrimonio.status,
      setorAtualId: item.setorDestinoId,
      localizacaoAtualId: item.localizacaoDestinoId,
      responsavelAtual: atual.patrimonio.responsavelAtual,
      dataAquisicao: atual.patrimonio.dataAquisicao,
      dataCadastro: atual.patrimonio.dataCadastro,
      criadoPor: atual.patrimonio.criadoPor,
      atualizadoEm: DateTime.now(),
    );

    _itens[index] = PatrimonioDetalhe(
      patrimonio: patrimonioAtualizado,
      tipoNome: atual.tipoNome,
      setorNome: item.setorDestinoNomeExibicao ?? atual.setorNome,
      setorSigla: null,
      localizacaoNome: item.localizacaoDestinoId != null ? 'Localização fake' : null,
      criadoPorNome: atual.criadoPorNome,
    );

    final resultado = ResultadoRetificacaoUnidade(
      patrimonioId: item.patrimonioId,
      setorOrigemId: setorOrigemId,
      setorDestinoId: item.setorDestinoId,
      jaExecutado: false,
      movimentacaoId: 'movimentacao-fake-${item.operacaoId}',
      concluidoEm: DateTime.now(),
    );
    _retificacoesPorOperacaoId[item.operacaoId] = resultado;
    _retificacaoOriginalPorOperacaoId[item.operacaoId] = item;

    return resultado;
  }

  @override
  Future<ResultadoAplicacaoDecisao?> buscarExecucaoComparacaoPorOperacaoId(
    String operacaoId,
  ) async {
    if (falhaConsultaExecucao) {
      throw const AppException('Falha ao consultar o resultado da operação');
    }
    final resultado = _execucoesPorOperacaoId[operacaoId];
    if (resultado == null) return null;
    // Mesma defesa da implementação real: uma leitura NUNCA é aceita como
    // "a resposta da minha tentativa" quando o `criado_por` gravado não
    // bate com a sessão atual.
    final usuarioAtual = usuarioAtualParaTeste ?? autorId;
    if (_criadoPorPorOperacaoId[operacaoId] != usuarioAtual) {
      throw const AppException('A operação não pertence à sessão atual.');
    }
    return resultado;
  }

  @override
  Future<List<PatrimonioEncontradoPorAnterior>> buscarPorTombamentoAnterior(
    String termo,
  ) async {
    buscarPorTombamentoAnteriorCallCount++;
    final erroConfigurado = erroHistoricoAnterior;
    if (erroConfigurado != null) throw erroConfigurado;

    final chave = normalizarTombamentoParaComparacao(termo).chaveComparacao;
    if (chave == null) return const [];

    final resultado = <PatrimonioEncontradoPorAnterior>[];
    for (final entry in historicoAnterior.entries) {
      if (normalizarTombamentoParaComparacao(entry.key).chaveComparacao != chave) {
        continue;
      }
      for (final (patrimonioId, origem) in entry.value) {
        final detalhe = _itens.firstWhere(
          (item) => item.patrimonio.id == patrimonioId,
          orElse: () => throw StateError(
            'historicoAnterior referencia o id "$patrimonioId", que não está em itens',
          ),
        );
        resultado.add(
          PatrimonioEncontradoPorAnterior(
            patrimonio: detalhe,
            numeroAnteriorEncontrado: entry.key,
            origem: origem,
          ),
        );
      }
    }
    return resultado;
  }

  @override
  Future<List<TombamentoHistoricoItem>> buscarHistoricoTombamentosPorId(
    String patrimonioId,
  ) async {
    final erroConfigurado = erroHistoricoTombamentosPorId;
    if (erroConfigurado != null) throw erroConfigurado;
    return historicoTombamentosPorId[patrimonioId] ?? const [];
  }

  /// Reproduz `ajustar_patrimonio_admin`: UPDATE direto de setor/
  /// localização (NUNCA via `copyWith` — mesma proibição de design do
  /// [Patrimonio] real) + uma linha nova em [ajustesDiretosRegistrados],
  /// nunca uma movimentação.
  @override
  Future<Patrimonio> ajustarPatrimonioAdmin({
    required String patrimonioId,
    required String setorDestinoId,
    String? localizacaoDestinoId,
    String? observacao,
  }) async {
    ajustarPatrimonioAdminCallCount++;
    ultimoAjustePatrimonioAdmin = {
      'patrimonioId': patrimonioId,
      'setorDestinoId': setorDestinoId,
      'localizacaoDestinoId': localizacaoDestinoId,
      'observacao': observacao,
    };
    if (erroAjustarPatrimonioAdmin != null) throw erroAjustarPatrimonioAdmin!;

    final index = _itens.indexWhere((item) => item.patrimonio.id == patrimonioId);
    if (index < 0) {
      throw const AppException('Patrimônio não encontrado.');
    }
    final atual = _itens[index];

    final atualizado = Patrimonio(
      id: atual.patrimonio.id,
      numeroPatrimonio: atual.patrimonio.numeroPatrimonio,
      numeroSerie: atual.patrimonio.numeroSerie,
      tipoId: atual.patrimonio.tipoId,
      marca: atual.patrimonio.marca,
      modelo: atual.patrimonio.modelo,
      descricao: atual.patrimonio.descricao,
      observacao: atual.patrimonio.observacao,
      status: atual.patrimonio.status,
      setorAtualId: setorDestinoId,
      localizacaoAtualId: localizacaoDestinoId,
      responsavelAtual: atual.patrimonio.responsavelAtual,
      dataAquisicao: atual.patrimonio.dataAquisicao,
      dataCadastro: atual.patrimonio.dataCadastro,
      criadoPor: atual.patrimonio.criadoPor,
      atualizadoEm: DateTime.now(),
    );

    _itens[index] = PatrimonioDetalhe(
      patrimonio: atualizado,
      tipoNome: atual.tipoNome,
      setorNome: atual.setorNome,
      setorSigla: atual.setorSigla,
      localizacaoNome: localizacaoDestinoId != null ? atual.localizacaoNome : null,
      criadoPorNome: atual.criadoPorNome,
    );

    ajustesDiretosRegistrados.add(
      AjusteDiretoPatrimonio(
        patrimonioId: patrimonioId,
        numeroPatrimonioSnapshot: atual.patrimonio.numeroPatrimonio,
        realizadoPor: autorId,
        realizadoEm: DateTime.now(),
        setorAnteriorId: atual.patrimonio.setorAtualId,
        setorAnteriorNome: atual.setorNome,
        setorNovoId: setorDestinoId,
        setorNovoNome: atual.setorNome,
        localizacaoAnteriorId: atual.patrimonio.localizacaoAtualId,
        localizacaoAnteriorNome: atual.localizacaoNome,
        localizacaoNovoId: localizacaoDestinoId,
        localizacaoNovoNome: localizacaoDestinoId != null ? atual.localizacaoNome : null,
        observacao: observacao,
      ),
    );

    return atualizado;
  }

  @override
  Future<List<AjusteDiretoPatrimonio>> buscarAjustesDiretosPorPatrimonio(
    String patrimonioId,
  ) async {
    buscarAjustesDiretosPorPatrimonioCallCount++;
    if (erroBuscarAjustesDiretos != null) throw erroBuscarAjustesDiretos!;

    final configurado = ajustesDiretosPorPatrimonioId[patrimonioId];
    if (configurado != null) return configurado;

    return ajustesDiretosRegistrados.where((a) => a.patrimonioId == patrimonioId).toList()
      ..sort((a, b) => b.realizadoEm.compareTo(a.realizadoEm));
  }

  /// Reproduz `ajustar_patrimonios_admin_lote`: tudo-ou-nada (valida ids
  /// antes de gravar), só nos ids enviados, itens já iguais não contam como
  /// alterados. Com só a gerência alterada, a localização é limpa (o fake
  /// não conhece a gerência de cada localização).
  @override
  Future<ResultadoAjusteLote> ajustarPatrimoniosAdminLote({
    required List<ItemAjusteLote> itens,
    required bool alterarSetor,
    String? setorDestinoId,
    required bool alterarLocalizacao,
    String? localizacaoDestinoId,
    String? observacao,
  }) async {
    ajustarLoteCallCount++;
    final ids = itens.map((i) => i.patrimonioId).toList();
    lotesEnviados.add(ids);
    ultimoAjusteLote = {
      'ids': ids,
      'alterarSetor': alterarSetor,
      'setorDestinoId': setorDestinoId,
      'alterarLocalizacao': alterarLocalizacao,
      'localizacaoDestinoId': localizacaoDestinoId,
      'observacao': observacao,
    };
    if (erroAjustarLote != null) throw erroAjustarLote!;
    if (ids.toSet().length != ids.length) {
      throw const AppException('O lote contém patrimônios duplicados');
    }
    final indices = <int>[];
    for (final id in ids) {
      final index = _itens.indexWhere((item) => item.patrimonio.id == id);
      if (index < 0) {
        throw const AppException('Um ou mais patrimônios do lote não foram encontrados');
      }
      indices.add(index);
    }

    final aplicados = <ItemAjusteLoteAplicado>[];
    for (final index in indices) {
      final atual = _itens[index];
      final p = atual.patrimonio;
      final novoSetor = alterarSetor ? setorDestinoId! : p.setorAtualId;
      final novaLocalizacao = alterarLocalizacao
          ? localizacaoDestinoId
          : (alterarSetor && novoSetor != p.setorAtualId ? null : p.localizacaoAtualId);
      if (novoSetor == p.setorAtualId && novaLocalizacao == p.localizacaoAtualId) {
        continue;
      }
      final atualizado = Patrimonio(
        id: p.id,
        numeroPatrimonio: p.numeroPatrimonio,
        numeroSerie: p.numeroSerie,
        tipoId: p.tipoId,
        marca: p.marca,
        modelo: p.modelo,
        descricao: p.descricao,
        observacao: p.observacao,
        status: p.status,
        setorAtualId: novoSetor,
        localizacaoAtualId: novaLocalizacao,
        responsavelAtual: p.responsavelAtual,
        dataAquisicao: p.dataAquisicao,
        dataCadastro: p.dataCadastro,
        criadoPor: p.criadoPor,
        atualizadoEm: DateTime.now(),
      );
      _itens[index] = PatrimonioDetalhe(
        patrimonio: atualizado,
        tipoNome: atual.tipoNome,
        setorNome: atual.setorNome,
        setorSigla: atual.setorSigla,
        localizacaoNome: novaLocalizacao == null ? null : atual.localizacaoNome,
        criadoPorNome: atual.criadoPorNome,
      );
      aplicados.add(
        ItemAjusteLoteAplicado(
          patrimonioId: p.id,
          setorAtualId: novoSetor,
          localizacaoAtualId: novaLocalizacao,
          atualizadoEm: atualizado.atualizadoEm,
        ),
      );
    }
    return ResultadoAjusteLote(
      total: ids.length,
      alterados: aplicados.length,
      ignoradosJaIguais: ids.length - aplicados.length,
      ids: aplicados.map((a) => a.patrimonioId).toList(),
      itens: aplicados,
    );
  }
}
