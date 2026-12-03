import 'dart:async';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/utils/uuid_v4.dart';
import '../../domain/conferencia_remoto.dart';
import '../../domain/inventario.dart';
import '../../domain/inventario_repository.dart';
import '../data/conferencia_store.dart';
import 'captura_tombamento.dart';
import 'conferencia_models.dart';

/// Política de conservação da campanha exige avaliação (ou justificativa) e a
/// leitura veio sem ela: a tela precisa coletar antes de registrar.
class ConservacaoPendenteException extends AppException {
  const ConservacaoPendenteException(super.message, {required this.exigeJustificativa});
  final bool exigeJustificativa;
}

/// Há leituras só no aparelho: nada é descartado sem decisão consciente.
class PendenciasLocaisException extends AppException {
  const PendenciasLocaisException(this.quantidade)
    : super('Há leituras que ainda não foram enviadas ao servidor.');
  final int quantidade;
}

/// A captura automática produziu um valor que não é um tombamento válido (letras, série, EAN...).
class TombamentoInvalidoException extends AppException {
  TombamentoInvalidoException(this.motivo) : super('Tombamento inválido: ${motivo.mensagem}');
  final MotivoTombamentoInvalido motivo;
}

/// O mesmo bem já tem leitura nesta sessão: uma captura automática não cria outra. Nova conferência
/// só por gesto explícito (`reconferencia: true` ou entrada manual confirmada).
class LeituraDuplicadaException extends AppException {
  LeituraDuplicadaException(this.existente)
    : super('Este patrimônio já foi registrado nesta sessão (${existente.tombamento}).');
  final LeituraLocal existente;
}

class _Retencao {
  const _Retencao(this.codigo, this.mensagem);
  final String codigo;
  final String mensagem;
}

class ResultadoSincronizacao {
  const ResultadoSincronizacao({
    this.retidas = 0,
    this.enviadas = 0,
    this.aceitas = 0,
    this.duplicadas = 0,
    this.rejeitadas = 0,
    this.evidenciasPosteriores = 0,
    this.falhaRede = false,
    this.campanhaSuspensa = false,
    this.semPermissao = false,
    this.jaEmAndamento = false,
    this.mensagem,
  });

  /// Leituras que a validação local RETEVE (tombamento inválido ou duplicada nesta sessão): não foram
  /// enviadas e aguardam a decisão do usuário (revisar, enviar mesmo assim ou remover).
  final int retidas;
  final int enviadas;
  final int aceitas;
  final int duplicadas;
  final int rejeitadas;
  final int evidenciasPosteriores;
  final bool falhaRede;
  final bool campanhaSuspensa;
  final bool semPermissao;
  final bool jaEmAndamento;
  final String? mensagem;

  bool get ok => !falhaRede && !campanhaSuspensa && !semPermissao && !jaEmAndamento;
}

/// Mensagens claras para os motivos de rejeição devolvidos pelo servidor.
String mensagemMotivoRejeicao(String? motivo) => switch (motivo) {
  'CONSERVACAO_OBRIGATORIA' => 'A campanha exige avaliação de conservação (não vale "não avaliado").',
  'CONSERVACAO_OU_JUSTIFICATIVA_OBRIGATORIA' => 'Informe a conservação ou justifique o "não avaliado".',
  'CONSERVACAO_INVALIDA' => 'Categoria de conservação inválida.',
  'ID_CONFLITANTE' => 'Conflito de identificador: o servidor já tem outra leitura com este código interno.',
  'TOMBAMENTO_AUSENTE' => 'Tombamento vazio.',
  'TOMBAMENTO_LONGO' => 'Tombamento longo demais.',
  'DATA_LEITURA_INVALIDA' => 'Data/hora da leitura inválida (relógio do aparelho?).',
  'METODO_INVALIDO' => 'Método de identificação inválido.',
  'LOCALIZACAO_OBSERVADA_INVALIDA' => 'A localização informada não pertence à gerência observada.',
  'SETOR_OBSERVADO_INVALIDO' => 'Gerência observada inválida.',
  'ERRO_INTERNO' => 'O servidor não conseguiu processar esta leitura. Tente reenviar.',
  null => 'Leitura rejeitada pelo servidor.',
  _ => 'Leitura rejeitada pelo servidor ($motivo).',
};

/// Orquestra sessões, leituras locais e sincronização. NÃO conhece telas.
///
/// Regras centrais:
/// * toda leitura é PERSISTIDA antes de qualquer envio;
/// * o UUID da leitura nunca muda (reenvio = mesmo UUID; o servidor é
///   idempotente e responsável pela contagem única);
/// * leitura local NÃO é conferência oficial — só o que o servidor aceitou;
/// * nada é apagado sem decisão consciente do usuário.
class ConferenciaServico {
  ConferenciaServico({
    required InventarioRepository repositorio,
    required ConferenciaStore store,
    required this.userId,
    this.userNome,
    DateTime Function()? agora,
    String Function()? novoId,
    this.tamanhoLote = limiteLeiturasPorEnvio,
    this.backoffBase = const Duration(seconds: 5),
    this.backoffMaximo = const Duration(minutes: 5),
  }) : _repo = repositorio,
       // ignore: prefer_initializing_formals
       _store = store,
       _agora = agora ?? DateTime.now,
       _novoId = novoId ?? gerarUuidV4 {
    assert(tamanhoLote >= 1 && tamanhoLote <= limiteLeiturasPorEnvio);
  }

  final InventarioRepository _repo;
  final ConferenciaStore _store;
  final String userId;
  final String? userNome;
  final DateTime Function() _agora;
  final String Function() _novoId;
  final int tamanhoLote;
  final Duration backoffBase;
  final Duration backoffMaximo;

  final _mudancas = StreamController<void>.broadcast();

  /// Emite após qualquer alteração local (a UI recarrega a partir do store).
  Stream<void> get mudancas => _mudancas.stream;
  void _notificar() {
    if (!_mudancas.isClosed) _mudancas.add(null);
  }

  void dispose() => _mudancas.close();

  final Set<String> _sincronizando = {};

  // --------------------------------------------------------------- consultas
  /// Registros ilegíveis isolados em quarentena (a UI avisa quando > 0).
  int get registrosEmQuarentena => _store.registrosEmQuarentena;

  Future<List<SessaoLocal>> sessoes() => _store.sessoes();
  Future<SessaoLocal?> sessao(String id) => _store.sessao(id);
  Future<List<LeituraLocal>> leituras(String sessaoId) => _store.leituras(sessaoId);

  Future<ContagemSessao> contagem(String sessaoId) async =>
      ContagemSessao.de(await _store.leituras(sessaoId));

  /// Ao iniciar o app/serviço: o que estava "enviando" quando o app caiu volta
  /// a aguardar envio (mesmo UUID; o servidor deduplica).
  Future<int> recuperar() async {
    var n = 0;
    for (final s in await _store.sessoes()) {
      for (final l in await _store.leituras(s.id)) {
        if (l.estado == EstadoLeitura.enviando) {
          await _store.salvarLeitura(l.copyWith(estado: EstadoLeitura.aguardandoEnvio));
          n++;
        }
      }
    }
    if (n > 0) _notificar();
    return n;
  }

  // ------------------------------------------------------------------ sessão
  /// Abrir uma sessão NOVA exige conexão e autorização do servidor
  /// (`abrir_sessao_inventario`). Depois de aberta, continua funcionando
  /// offline.
  Future<SessaoLocal> abrirSessao({
    required Inventario inventario,
    required String modoPesquisa,
    required String modoEnvio,
    String? localizacaoId,
    String? localizacaoNome,
    String? dispositivo,
  }) async {
    if (inventario.status != InventarioStatus.emAndamento) {
      throw AppException('A campanha está "${InventarioStatus.rotulo(inventario.status)}" e não aceita novas sessões.');
    }
    final id = _novoId();
    final inicio = _agora().toUtc();
    try {
      await _repo.abrirSessao(
        sessaoId: id,
        inventarioId: inventario.id,
        dispositivo: dispositivo,
        localizacaoId: localizacaoId,
        modoPesquisa: modoPesquisa,
        modoEnvio: modoEnvio,
        iniciadaEm: inicio,
        setorObservadoId: inventario.setorId,
      );
    } on SemConexaoException {
      throw const SemConexaoException(
        'Abrir uma sessão NOVA exige conexão com o servidor. Uma sessão já aberta continua funcionando offline.',
      );
    }
    final s = SessaoLocal(
      id: id,
      inventarioId: inventario.id,
      inventarioNome: inventario.nome,
      userId: userId,
      userNome: userNome,
      setorObservadoId: inventario.setorId,
      localizacaoId: localizacaoId,
      localizacaoNome: localizacaoNome,
      modoPesquisa: modoPesquisa,
      modoEnvio: modoEnvio,
      iniciadaEm: inicio,
      estado: EstadoSessaoLocal.ativa,
      politicaConservacao: inventario.politicaConservacao,
      politicaFotos: inventario.politicaFotos,
      versaoEscopoConhecida: inventario.versaoEscopoAtual,
      statusCampanhaConhecido: inventario.status,
    );
    await _store.salvarSessao(s);
    _notificar();
    return s;
  }

  Future<void> pausar(String sessaoId, {required bool pausada}) async {
    final s = await _exigirSessao(sessaoId);
    await _store.salvarSessao(s.copyWith(pausada: pausada));
    _notificar();
  }

  Future<SessaoLocal> _exigirSessao(String id) async {
    final s = await _store.sessao(id);
    if (s == null) throw const AppException('Sessão não encontrada neste aparelho.');
    if (s.userId != userId) throw const AppException('Esta sessão pertence a outro usuário.');
    return s;
  }

  // ----------------------------------------------------------------- leitura
  /// Registra a leitura LOCALMENTE (persistida antes de qualquer envio).
  /// Modo automático → `aguardandoEnvio`; reservado → `reservada`.
  ///
  /// [automatica] = veio da CÂMERA (código de barras/OCR): exige tombamento válido
  /// ([validarTombamentoScanner]) e NÃO cria outra leitura do mesmo bem na sessão (a checagem e a
  /// gravação são atômicas: duas chamadas simultâneas nunca gravam duas leituras). Uma nova
  /// conferência intencional passa [reconferencia] = true (gesto explícito, auditado na leitura).
  Future<LeituraLocal> registrarLeitura({
    required String sessaoId,
    required String tombamento,
    String metodo = 'CODIGO_BARRAS',
    String? observacao,
    String? estadoConservacao,
    String? justificativaConservacao,
    String? infoNome,
    String? infoGerencia,
    String? infoLocalizacao,
    bool automatica = false,
    bool reconferencia = false,
    String? verificacao,
    String? origem,
  }) => _exclusivo(() async {
    final s = await _exigirSessao(sessaoId);
    if (s.estado != EstadoSessaoLocal.ativa) {
      throw const AppException('A sessão está encerrada: não aceita novas leituras.');
    }
    final t = tombamento.trim(); // exatamente como lido: SEM remover zeros
    if (t.isEmpty) throw const AppException('Informe o tombamento.');
    if (t.length > 100) throw const AppException('Tombamento longo demais.');
    _validarConservacao(s.politicaConservacao, estadoConservacao, justificativaConservacao);
    if (automatica) {
      final v = validarTombamentoScanner(t);
      if (!v.valido) throw TombamentoInvalidoException(v.motivo!);
      if (!reconferencia) {
        final existente = _leituraDoMesmoBem(await _store.leituras(sessaoId), t);
        if (existente != null) throw LeituraDuplicadaException(existente);
      }
    }

    final l = LeituraLocal(
      id: _novoId(), // UUID próprio de CADA conferência deliberada
      sessaoId: s.id,
      inventarioId: s.inventarioId,
      userId: userId,
      tombamento: t,
      metodo: metodo,
      lidoEm: _agora().toUtc(),
      versaoEscopo: s.versaoEscopoConhecida,
      setorObservadoId: s.setorObservadoId,
      localizacaoObservadaId: s.localizacaoId,
      observacao: _vazioNulo(observacao),
      estadoConservacao: estadoConservacao,
      justificativaConservacao: _vazioNulo(justificativaConservacao),
      estado: s.automatico ? EstadoLeitura.aguardandoEnvio : EstadoLeitura.reservada,
      infoNome: infoNome,
      infoGerencia: infoGerencia,
      infoLocalizacao: infoLocalizacao,
      verificacao: verificacao,
      reconferencia: reconferencia,
      origem: origem,
    );
    await _store.salvarLeitura(l);
    _notificar();
    return l;
  });

  /// Serializa as gravações de leitura deste serviço (read-check-write atômico).
  Future<void> _filaGravacao = Future.value();
  Future<T> _exclusivo<T>(Future<T> Function() acao) {
    final c = Completer<T>();
    final anterior = _filaGravacao;
    _filaGravacao = c.future.then<void>((_) {}, onError: (_) {});
    anterior.then((_) async {
      try {
        c.complete(await acao());
      } catch (e, st) {
        c.completeError(e, st);
      }
    });
    return c.future;
  }

  /// Leitura (não descartada) do MESMO bem — comparação pela chave do tombamento (zeros à esquerda
  /// não distinguem bens). `null` se não houver.
  LeituraLocal? _leituraDoMesmoBem(List<LeituraLocal> leituras, String tombamento, {String? exceto}) {
    final chave = chaveDoTombamento(tombamento);
    if (chave == null) return null;
    for (final o in leituras) {
      if (o.id == exceto || o.estado == EstadoLeitura.descartada) continue;
      if (chaveDoTombamento(o.tombamento) == chave) return o;
    }
    return null;
  }

  String? _vazioNulo(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();

  void _validarConservacao(String politica, String? estado, String? justificativa) {
    if (estado != null && !rotulosConservacao.containsKey(estado)) {
      throw const AppException('Categoria de conservação inválida.');
    }
    final naoAvaliado = estado == null || estado == 'NAO_AVALIADO';
    if (politica == 'OBRIGATORIA' && naoAvaliado) {
      throw const ConservacaoPendenteException(
        'A campanha exige a avaliação do estado de conservação.',
        exigeJustificativa: false,
      );
    }
    if (politica == 'NAO_AVALIADO_COM_JUSTIFICATIVA') {
      if (estado == null) {
        throw const ConservacaoPendenteException(
          'Informe a conservação ou marque "não avaliado" com justificativa.',
          exigeJustificativa: true,
        );
      }
      if (estado == 'NAO_AVALIADO' && (justificativa ?? '').trim().length < 5) {
        throw const ConservacaoPendenteException(
          '"Não avaliado" exige justificativa (mín. 5 caracteres).',
          exigeJustificativa: true,
        );
      }
    }
  }

  /// Edita observação/conservação de uma leitura que o servidor com certeza NÃO
  /// tem (nunca tentada, ou rejeitada).
  Future<LeituraLocal> editarLeitura(
    String leituraId, {
    required String sessaoId,
    String? observacao,
    String? estadoConservacao,
    String? justificativaConservacao,
    bool limparConservacao = false,
  }) async {
    final s = await _exigirSessao(sessaoId);
    final l = (await _store.leituras(sessaoId)).where((x) => x.id == leituraId).firstOrNull;
    if (l == null) throw const AppException('Leitura não encontrada.');
    if (!l.editavelOuRemovivel) {
      throw const AppException(
        'Esta leitura já foi enviada (ou pode ter sido recebida). Ela não pode mais ser alterada neste aparelho.',
      );
    }
    final novoEstado = limparConservacao ? null : (estadoConservacao ?? l.estadoConservacao);
    final novaJust = limparConservacao ? null : (justificativaConservacao ?? l.justificativaConservacao);
    if (estadoConservacao != null || limparConservacao) {
      _validarConservacao(s.politicaConservacao, novoEstado, novaJust);
    }
    final novo = l.copyWith(
      observacao: observacao,
      estadoConservacao: estadoConservacao,
      justificativaConservacao: justificativaConservacao,
      limparConservacao: limparConservacao,
      // correção após rejeição: volta a ser reenviável — mas uma leitura RETIDA para revisão só
      // sai dessa condição por decisão explícita (confirmarEnvioRevisado), nunca por edição
      estado: l.estado == EstadoLeitura.requerAtencao && !l.retidaParaRevisao ? EstadoLeitura.aguardandoEnvio : null,
      limparErro: l.estado == EstadoLeitura.requerAtencao && !l.retidaParaRevisao,
    );
    await _store.salvarLeitura(novo);
    _notificar();
    return novo;
  }

  /// REMOÇÃO LOCAL de uma leitura equivocada ainda não enviada. Não é a
  /// anulação administrativa de uma leitura aceita (essa é só do servidor).
  Future<void> removerLeitura(String sessaoId, String leituraId) async {
    await _exigirSessao(sessaoId);
    final l = (await _store.leituras(sessaoId)).where((x) => x.id == leituraId).firstOrNull;
    if (l == null) return;
    if (!l.editavelOuRemovivel) {
      throw AppException(
        l.estado.noServidor
            ? 'Esta leitura já foi aceita pelo servidor e não pode ser removida aqui (apenas ADMIN/GESTOR podem anulá-la, no painel).'
            : 'Esta leitura já foi enviada e pode ter chegado ao servidor. Sincronize antes de decidir.',
      );
    }
    await _store.removerLeitura(sessaoId, leituraId);
    _notificar();
  }

  // ----------------------------------------------------------- sincronização
  /// Envia leituras ao servidor, em lotes de até [tamanhoLote] (≤ 500).
  ///
  /// * [apenasIds] (modo reservado/envio parcial): só esses itens; quando
  ///   `null`, tudo que estiver `aguardandoEnvio` e já puder ser tentado.
  /// * [forcar] ignora o intervalo de retentativa.
  /// Uma leitura inválida NÃO impede as demais. Proteção contra execuções
  /// simultâneas na mesma sessão.
  Future<ResultadoSincronizacao> sincronizar(
    String sessaoId, {
    Set<String>? apenasIds,
    bool forcar = false,
  }) async {
    if (!_sincronizando.add(sessaoId)) {
      return const ResultadoSincronizacao(jaEmAndamento: true);
    }
    try {
      return await _sincronizar(sessaoId, apenasIds, forcar);
    } finally {
      _sincronizando.remove(sessaoId);
      _notificar();
    }
  }

  Future<ResultadoSincronizacao> _sincronizar(String sessaoId, Set<String>? apenasIds, bool forcar) async {
    var sessao = await _exigirSessao(sessaoId);
    final agora = _agora();
    final todas = await _store.leituras(sessaoId);

    bool elegivel(LeituraLocal l) {
      if (apenasIds != null) {
        return apenasIds.contains(l.id) &&
            (l.estado == EstadoLeitura.reservada ||
                l.estado == EstadoLeitura.aguardandoEnvio ||
                l.estado == EstadoLeitura.requerAtencao);
      }
      if (l.estado != EstadoLeitura.aguardandoEnvio) return false;
      return forcar || l.proximaTentativaEm == null || !l.proximaTentativaEm!.isAfter(agora);
    }

    // PORTÃO DE ENVIO: as mesmas regras do scanner valem para o que já está na fila (inclusive o
    // que uma versão anterior do app gravou). Nada inválido/duplicado sai sem confirmação humana.
    final retencoes = _retencoes(todas);
    var retidas = 0;
    final fila = <LeituraLocal>[];
    for (final l in todas.where(elegivel)) {
      final motivo = retencoes[l.id];
      if (motivo == null) {
        fila.add(l);
        continue;
      }
      retidas++;
      await _store.salvarLeitura(l.copyWith(
        estado: EstadoLeitura.requerAtencao,
        retidaMotivo: motivo.codigo,
        ultimoErro: motivo.mensagem,
        limparProxima: true,
      ));
    }
    if (retidas > 0) _notificar();
    if (fila.isEmpty) {
      await _finalizarSeQuitada(sessaoId);
      return ResultadoSincronizacao(retidas: retidas);
    }

    var enviadas = 0, aceitas = 0, dup = 0, rej = 0, evid = 0;
    for (var i = 0; i < fila.length; i += tamanhoLote) {
      final fatia = fila.sublist(i, (i + tamanhoLote).clamp(0, fila.length));
      // 1) persiste "enviando" ANTES da chamada (sobrevive a queda do app)
      final emTransito = <LeituraLocal>[];
      for (final l in fatia) {
        final t = l.copyWith(estado: EstadoLeitura.enviando, tentativas: l.tentativas + 1, limparErro: true, limparProxima: true);
        await _store.salvarLeitura(t);
        emTransito.add(t);
      }
      _notificar();

      try {
        final r = await _repo.enviarLeituras(sessaoId, [for (final l in emTransito) l.paraEnvio()]);
        enviadas += emTransito.length;
        final porId = {for (final x in r.resultados) x.id: x};
        for (final l in emTransito) {
          final x = porId[l.id];
          if (x == null) {
            // o servidor não respondeu sobre este item: reenviar depois (mesmo UUID)
            await _store.salvarLeitura(l.copyWith(estado: EstadoLeitura.aguardandoEnvio));
            continue;
          }
          if (x.rejeitada) {
            rej++;
            await _store.salvarLeitura(l.copyWith(
              estado: EstadoLeitura.requerAtencao,
              ultimoErro: mensagemMotivoRejeicao(x.motivo),
            ));
            continue;
          }
          final posterior = x.aceite == 'EVIDENCIA_POSTERIOR';
          if (x.duplicada) {
            dup++;
          } else if (posterior) {
            evid++;
          } else {
            aceitas++;
          }
          await _store.salvarLeitura(l.copyWith(
            estado: posterior ? EstadoLeitura.evidenciaPosterior : (x.duplicada ? EstadoLeitura.duplicada : EstadoLeitura.confirmada),
            resultado: x.resultado,
            aceite: x.aceite,
            patrimonioId: x.patrimonioId,
            versaoDefasada: x.versaoDefasada,
            conflito: x.conflito,
            enviadaEm: _agora().toUtc(),
            limparErro: true,
          ));
        }
        sessao = sessao.copyWith(
          versaoEscopoConhecida: r.versaoEscopo,
          statusCampanhaConhecido: r.statusInventario,
        );
        await _store.salvarSessao(sessao);
      } on InventarioSuspensoException catch (e) {
        // nada foi gravado: volta tudo e adia (dados locais preservados)
        await _reverter(emTransito, devolverTentativa: true, erro: 'Campanha suspensa: envio adiado.', adiarPor: const Duration(minutes: 5));
        await _store.salvarSessao(sessao.copyWith(statusCampanhaConhecido: InventarioStatus.suspenso));
        return ResultadoSincronizacao(enviadas: enviadas, aceitas: aceitas, duplicadas: dup, rejeitadas: rej, evidenciasPosteriores: evid, retidas: retidas, campanhaSuspensa: true, mensagem: e.message);
      } on AcessoInsuficienteException catch (e) {
        await _reverter(emTransito, devolverTentativa: true, erro: e.message);
        await _store.salvarSessao(sessao.copyWith(bloqueioEnvio: e.message));
        return ResultadoSincronizacao(enviadas: enviadas, aceitas: aceitas, duplicadas: dup, rejeitadas: rej, evidenciasPosteriores: evid, retidas: retidas, semPermissao: true, mensagem: e.message);
      } on AppException catch (e) {
        // rede/erro genérico: pode ter chegado (resposta perdida) → mantém a
        // tentativa contada e reenvia com o MESMO UUID
        await _reverter(emTransito, devolverTentativa: false, erro: e.message, adiarPor: null);
        return ResultadoSincronizacao(enviadas: enviadas, aceitas: aceitas, duplicadas: dup, rejeitadas: rej, evidenciasPosteriores: evid, retidas: retidas, falhaRede: true, mensagem: e.message);
      }
    }

    await _finalizarSeQuitada(sessaoId);
    return ResultadoSincronizacao(enviadas: enviadas, aceitas: aceitas, duplicadas: dup, rejeitadas: rej, evidenciasPosteriores: evid, retidas: retidas);
  }

  /// Leituras que o portão de envio deve RETER (id → motivo). Só olha o que ainda NÃO foi tentado
  /// no servidor (`tentativas == 0`), veio da câmera (método ≠ MANUAL), não é uma reconferência
  /// deliberada e não foi liberada por uma pessoa. Duplicata = outra leitura não descartada do
  /// mesmo bem, MAIS ANTIGA (a primeira vale; as posteriores são retidas).
  Map<String, _Retencao> _retencoes(List<LeituraLocal> todas) {
    final vivas = todas.where((l) => l.estado != EstadoLeitura.descartada).toList()
      ..sort((a, b) {
        final c = a.lidoEm.compareTo(b.lidoEm);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    final primeiraPorChave = <String, String>{}; // chave → id da leitura mais antiga
    for (final l in vivas) {
      final v = validarTombamentoScanner(l.tombamento);
      final k = v.valido ? chaveDoTombamento(l.tombamento) : null;
      if (k != null) primeiraPorChave.putIfAbsent(k, () => l.id);
    }
    final r = <String, _Retencao>{};
    for (final l in vivas) {
      // digitação manual é decisão humana e fica isenta; leitura de ORIGEM OCR segue as regras do scanner
      if ((l.metodo == 'MANUAL' && l.origem != 'OCR') || l.revisaoConfirmada || l.tentativas > 0) continue;
      if (l.estado != EstadoLeitura.reservada &&
          l.estado != EstadoLeitura.aguardandoEnvio &&
          l.estado != EstadoLeitura.requerAtencao) {
        continue;
      }
      final v = validarTombamentoScanner(l.tombamento);
      if (!v.valido) {
        r[l.id] = _Retencao('TOMBAMENTO_INVALIDO', 'Retida para revisão: ${v.motivo!.mensagem}');
        continue;
      }
      if (l.reconferencia) continue;
      final k = chaveDoTombamento(l.tombamento);
      if (k != null && primeiraPorChave[k] != l.id) {
        r[l.id] = const _Retencao(
          'DUPLICADA_NA_SESSAO',
          'Retida para revisão: este patrimônio já tem outra leitura nesta sessão.',
        );
      }
    }
    return r;
  }

  /// Decisão HUMANA de enviar uma leitura retida mesmo assim (ex.: o bem foi mesmo reconferido).
  /// Fica registrado na própria leitura (`revisaoConfirmada` + observação de auditoria).
  Future<LeituraLocal> confirmarEnvioRevisado(String sessaoId, String leituraId) => _exclusivo(() async {
    await _exigirSessao(sessaoId);
    final l = (await _store.leituras(sessaoId)).where((x) => x.id == leituraId).firstOrNull;
    if (l == null) throw const AppException('Leitura não encontrada.');
    if (!l.retidaParaRevisao) throw const AppException('Esta leitura não está retida para revisão.');
    final v = validarTombamentoScanner(l.tombamento);
    if (!v.valido) {
      // identificador inválido nunca é enviado como patrimônio; só dá para remover/corrigir
      throw TombamentoInvalidoException(v.motivo!);
    }
    final nota = 'Envio confirmado manualmente após revisão (${l.retidaMotivo}).';
    final obs = (l.observacao ?? '').trim();
    final novo = l.copyWith(
      estado: EstadoLeitura.aguardandoEnvio,
      revisaoConfirmada: true,
      observacao: obs.isEmpty ? nota : '$obs\n$nota',
      limparErro: true,
      limparProxima: true,
    );
    await _store.salvarLeitura(novo);
    _notificar();
    return novo;
  });

  Future<void> _reverter(
    List<LeituraLocal> itens, {
    required bool devolverTentativa,
    required String erro,
    Duration? adiarPor,
  }) async {
    for (final l in itens) {
      final tent = devolverTentativa ? l.tentativas - 1 : l.tentativas;
      final espera = adiarPor ?? _backoff(tent);
      await _store.salvarLeitura(l.copyWith(
        estado: EstadoLeitura.aguardandoEnvio,
        tentativas: tent < 0 ? 0 : tent,
        ultimoErro: erro,
        proximaTentativaEm: _agora().add(espera),
      ));
    }
  }

  Duration _backoff(int tentativas) {
    final fator = 1 << (tentativas.clamp(0, 10));
    final d = backoffBase * fator;
    return d > backoffMaximo ? backoffMaximo : d;
  }

  /// Sessão já encerrada no servidor e sem pendências locais → "encerrada" e
  /// informa ao servidor que não restam leituras no aparelho.
  Future<void> _finalizarSeQuitada(String sessaoId) async {
    final s = await _store.sessao(sessaoId);
    if (s == null || s.estado != EstadoSessaoLocal.encerradaComPendencias) return;
    final pend = ContagemSessao.de(await _store.leituras(sessaoId)).soNoAparelho;
    if (pend > 0) return;
    await _store.salvarSessao(s.copyWith(estado: EstadoSessaoLocal.encerrada));
    try {
      await _repo.declararPendencias(sessaoId: sessaoId, quantidade: 0);
    } on AppException {
      // melhor esforço: a declaração não é requisito para a leitura estar certa
    }
  }

  /// Quando é seguro tentar de novo (menor `proximaTentativaEm` entre os itens
  /// aguardando envio), ou `null` se não há nada a reenviar.
  Future<DateTime?> proximaTentativa(String sessaoId) async {
    DateTime? menor;
    for (final l in await _store.leituras(sessaoId)) {
      if (l.estado != EstadoLeitura.aguardandoEnvio) continue;
      final t = l.proximaTentativaEm ?? _agora();
      if (menor == null || t.isBefore(menor)) menor = t;
    }
    return menor;
  }

  // ------------------------------------------------------------- encerramento
  /// Encerra a sessão NO SERVIDOR (exige conexão). Com leituras ainda só no
  /// aparelho, exige [aceitarPendencias] (decisão consciente): a sessão fica
  /// "encerrada com pendências", as leituras são MANTIDAS e o servidor é
  /// informado da quantidade (a sessão encerrada continua aceitando o envio).
  Future<SessaoLocal> encerrarSessao(String sessaoId, {bool aceitarPendencias = false, String? observacao}) async {
    final s = await _exigirSessao(sessaoId);
    if (_sincronizando.contains(sessaoId)) {
      throw const AppException('Há um envio em andamento. Aguarde terminar para encerrar.');
    }
    final leituras = await _store.leituras(sessaoId);
    if (leituras.any((l) => l.estado == EstadoLeitura.enviando)) {
      throw const AppException('Há leituras em envio. Aguarde terminar para encerrar.');
    }
    final pend = ContagemSessao.de(leituras).soNoAparelho;
    if (pend > 0 && !aceitarPendencias) throw PendenciasLocaisException(pend);

    try {
      await _repo.encerrarSessao(sessaoId: sessaoId, observacao: observacao);
    } on SemConexaoException {
      throw const SemConexaoException('Encerrar a sessão no servidor exige conexão. A conferência continua salva neste aparelho.');
    }
    final novo = s.copyWith(
      estado: pend > 0 ? EstadoSessaoLocal.encerradaComPendencias : EstadoSessaoLocal.encerrada,
      encerradaEm: _agora().toUtc(),
    );
    await _store.salvarSessao(novo);
    if (pend > 0) {
      try {
        await _repo.declararPendencias(sessaoId: sessaoId, quantidade: pend);
      } on AppException {
        // melhor esforço
      }
    }
    _notificar();
    return novo;
  }

  /// DESCARTE CONSCIENTE das leituras que o servidor com certeza não tem.
  /// Itens já tentados (podem estar no servidor) NÃO são descartados.
  /// Devolve (descartadas, mantidasPorSeguranca).
  Future<(int, int)> descartarPendentes(String sessaoId) async {
    await _exigirSessao(sessaoId);
    var d = 0, m = 0;
    for (final l in await _store.leituras(sessaoId)) {
      if (!l.estado.pendente) continue;
      if (l.editavelOuRemovivel) {
        await _store.salvarLeitura(l.copyWith(estado: EstadoLeitura.descartada));
        d++;
      } else {
        m++;
      }
    }
    final s = await _store.sessao(sessaoId);
    if (s != null) await _finalizarSeQuitada(sessaoId);
    _notificar();
    return (d, m);
  }
}
