import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../auth/presentation/auth_controller.dart';
import '../../ajuste_direto/domain/ajuste_lote_patrimonio.dart';
import '../../domain/patrimonio.dart';
import '../../domain/patrimonio_detalhe.dart';
import '../../domain/scanner_leitura_orquestrador.dart';
import '../../domain/tombamento_normalizacao.dart';

/// Modo do scanner: `individual` abre o detalhe do patrimônio lido;
/// `emMassa` só constrói uma lista de coleta (nunca navega, nunca altera
/// nada sozinho).
enum ScannerModoColeta { individual, emMassa }

/// Rótulo da situação da leitura exibido em cada item da lista.
extension ScannerOrigemConsultaRotulo on ScannerOrigemConsulta {
  String get rotuloColeta => switch (this) {
    ScannerOrigemConsulta.codigoBarras => 'Lido por código',
    ScannerOrigemConsulta.ocr => 'Lido por número',
    ScannerOrigemConsulta.confirmacaoVisual ||
    ScannerOrigemConsulta.entradaManual => 'Confirmado manualmente',
  };
}

/// Um patrimônio coletado em modo Em massa.
class ColetaItem {
  const ColetaItem({
    required this.detalhe,
    required this.origem,
    this.selecionado = true,
    this.chaves = const {},
  });

  final PatrimonioDetalhe detalhe;
  final ScannerOrigemConsulta origem;
  final bool selecionado;

  /// Chaves normalizadas (ver [normalizarTombamentoParaComparacao]) que já
  /// resolveram para este item — o tombamento atual e qualquer código lido
  /// (ex.: um tombamento anterior) que levou até ele.
  final Set<String> chaves;

  String get id => detalhe.patrimonio.id;

  ColetaItem copyWith({PatrimonioDetalhe? detalhe, bool? selecionado}) =>
      ColetaItem(
        detalhe: detalhe ?? this.detalhe,
        origem: origem,
        selecionado: selecionado ?? this.selecionado,
        chaves: chaves,
      );
}

class ScannerColetaState {
  const ScannerColetaState({
    this.modo = ScannerModoColeta.individual,
    this.itens = const [],
    this.ultimoAdicionadoId,
  });

  final ScannerModoColeta modo;

  /// Mais recente primeiro.
  final List<ColetaItem> itens;

  /// Último item NOVO adicionado — usado só para o destaque visual breve.
  final String? ultimoAdicionadoId;

  bool get emMassa => modo == ScannerModoColeta.emMassa;
  int get totalEscaneados => itens.length;
  List<ColetaItem> get selecionados =>
      itens.where((i) => i.selecionado).toList();
  int get totalSelecionados => itens.where((i) => i.selecionado).length;
  bool get todosSelecionados =>
      itens.isNotEmpty && itens.every((i) => i.selecionado);

  ScannerColetaState copyWith({
    ScannerModoColeta? modo,
    List<ColetaItem>? itens,
    String? ultimoAdicionadoId,
    bool limparDestaque = false,
  }) => ScannerColetaState(
    modo: modo ?? this.modo,
    itens: itens ?? this.itens,
    ultimoAdicionadoId: limparDestaque
        ? null
        : (ultimoAdicionadoId ?? this.ultimoAdicionadoId),
  );
}

enum ResultadoAdicaoColeta { adicionado, jaNaLista }

/// Relógio injetável (cooldown de leituras sem resultado) — testes
/// sobrescrevem; produção usa [DateTime.now].
final scannerColetaRelogioProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// Lista de coleta do scanner Em massa.
///
/// Decisão de ciclo de vida: o provider é `autoDispose` e mantido vivo
/// enquanto a página do scanner está montada (a página o observa). Abrir o
/// detalhe/edição de um item empilha uma rota SOBRE o scanner, que continua
/// montado — a lista é preservada ao voltar. Ao sair do scanner (a página
/// desmonta), ao fazer logout ou ao trocar de usuário, o estado é
/// descartado. Nada é persistido em disco.
///
/// Decisão de seleção: itens recém-lidos entram SELECIONADOS (o caso de uso
/// é "escaneei para alterar"; o usuário desmarca as exceções).
class ScannerColetaController extends Notifier<ScannerColetaState> {
  final Set<String> _chavesAtivas = {};
  final Map<String, DateTime> _cooldownAte = {};

  static const cooldownNaoEncontrado = Duration(seconds: 10);
  static const cooldownFalha = Duration(seconds: 3);

  @override
  ScannerColetaState build() {
    // Reinicia a lista quando o usuário muda (logout/troca de sessão).
    ref.watch(authControllerProvider.select((a) => a.value?.profile?.id));
    return const ScannerColetaState();
  }

  void definirModo(ScannerModoColeta modo) {
    if (modo == state.modo) return;
    state = state.copyWith(modo: modo);
  }

  static String? chaveDe(String? numero) =>
      normalizarTombamentoParaComparacao(numero).chaveComparacao;

  /// `true` quando uma leitura confiável de [valorBruto] deve ser descartada
  /// em silêncio: o patrimônio já está na lista, ou a mesma etiqueta acabou
  /// de resultar em "não encontrado/falha" (cooldown).
  bool deveIgnorarLeitura(String valorBruto) {
    final chave = chaveDe(valorBruto);
    if (chave == null) return false;
    if (_chavesAtivas.contains(chave)) return true;
    final ate = _cooldownAte[chave];
    return ate != null &&
        ref.read(scannerColetaRelogioProvider)().isBefore(ate);
  }

  /// Registra que [valorBruto] não rendeu patrimônio (não encontrado/sem
  /// acesso/falha) — evita repetir o aviso enquanto a etiqueta continua na
  /// frente da câmera.
  void registrarSemResultado(String valorBruto, {Duration? cooldown}) {
    final chave = chaveDe(valorBruto);
    if (chave == null) return;
    _cooldownAte[chave] = ref
        .read(scannerColetaRelogioProvider)()
        .add(cooldown ?? cooldownNaoEncontrado);
  }

  /// Adiciona [detalhe] (selecionado) se ainda não está na lista — dedupe
  /// por id E pelo tombamento normalizado (`03637097` == `3637097`).
  ResultadoAdicaoColeta adicionar(
    PatrimonioDetalhe detalhe,
    ScannerOrigemConsulta origem, {
    String? codigoLido,
  }) {
    final chaveNumero = chaveDe(detalhe.patrimonio.numeroPatrimonio);
    final chaveLida = chaveDe(codigoLido);
    final chaves = <String>{?chaveNumero, ?chaveLida};

    final jaExiste = state.itens.any(
      (i) =>
          i.id == detalhe.patrimonio.id ||
          (chaveNumero != null && i.chaves.contains(chaveNumero)),
    );
    _chavesAtivas.addAll(chaves);
    if (jaExiste) return ResultadoAdicaoColeta.jaNaLista;

    state = state.copyWith(
      itens: [
        ColetaItem(detalhe: detalhe, origem: origem, chaves: chaves),
        ...state.itens,
      ],
      ultimoAdicionadoId: detalhe.patrimonio.id,
    );
    return ResultadoAdicaoColeta.adicionado;
  }

  void alternarSelecao(String id) {
    state = state.copyWith(
      itens: [
        for (final i in state.itens)
          i.id == id ? i.copyWith(selecionado: !i.selecionado) : i,
      ],
    );
  }

  void selecionarTodos() => _definirSelecaoDeTodos(true);

  void desmarcarTodos() => _definirSelecaoDeTodos(false);

  void _definirSelecaoDeTodos(bool valor) {
    state = state.copyWith(
      itens: [for (final i in state.itens) i.copyWith(selecionado: valor)],
    );
  }

  void remover(String id) {
    state = state.copyWith(
      itens: state.itens.where((i) => i.id != id).toList(),
      limparDestaque: state.ultimoAdicionadoId == id,
    );
    _chavesAtivas
      ..clear()
      ..addAll(state.itens.expand((i) => i.chaves));
  }

  /// Limpa a lista inteira (a confirmação é responsabilidade da UI).
  void limpar() {
    state = state.copyWith(itens: const [], limparDestaque: true);
    _chavesAtivas.clear();
    _cooldownAte.clear();
  }

  /// Substitui os dados de um item já na lista (ex.: depois de editar no
  /// detalhe) mantendo seleção/origem.
  void atualizarDetalhe(PatrimonioDetalhe novo) {
    state = state.copyWith(
      itens: [
        for (final i in state.itens)
          i.id == novo.patrimonio.id ? i.copyWith(detalhe: novo) : i,
      ],
    );
  }

  /// Reflete na lista o resultado de um ajuste em lote: só os itens
  /// EFETIVAMENTE alterados mudam; a lista nunca é apagada.
  void aplicarResultadoLote(
    ResultadoAjusteLote resultado, {
    String? setorDestinoId,
    String? setorDestinoNome,
    String? setorDestinoSigla,
    String? localizacaoDestinoId,
    String? localizacaoDestinoNome,
  }) {
    final porId = {for (final a in resultado.itens) a.patrimonioId: a};
    state = state.copyWith(
      itens: [
        for (final i in state.itens)
          if (porId[i.id] case final aplicado?)
            i.copyWith(
              detalhe: _detalheAtualizado(
                i.detalhe,
                aplicado,
                setorDestinoId: setorDestinoId,
                setorDestinoNome: setorDestinoNome,
                setorDestinoSigla: setorDestinoSigla,
                localizacaoDestinoId: localizacaoDestinoId,
                localizacaoDestinoNome: localizacaoDestinoNome,
              ),
            )
          else
            i,
      ],
    );
  }

  PatrimonioDetalhe _detalheAtualizado(
    PatrimonioDetalhe atual,
    ItemAjusteLoteAplicado aplicado, {
    String? setorDestinoId,
    String? setorDestinoNome,
    String? setorDestinoSigla,
    String? localizacaoDestinoId,
    String? localizacaoDestinoNome,
  }) {
    final p = atual.patrimonio;
    final mudouParaDestino =
        aplicado.setorAtualId != p.setorAtualId &&
        aplicado.setorAtualId == setorDestinoId;
    final novaLocalizacaoId = aplicado.localizacaoAtualId;
    final String? novaLocalizacaoNome;
    if (novaLocalizacaoId == null) {
      novaLocalizacaoNome = null;
    } else if (novaLocalizacaoId == localizacaoDestinoId) {
      novaLocalizacaoNome = localizacaoDestinoNome;
    } else if (novaLocalizacaoId == p.localizacaoAtualId) {
      novaLocalizacaoNome = atual.localizacaoNome;
    } else {
      novaLocalizacaoNome = null;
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
      setorAtualId: aplicado.setorAtualId,
      localizacaoAtualId: novaLocalizacaoId,
      responsavelAtual: p.responsavelAtual,
      dataAquisicao: p.dataAquisicao,
      dataCadastro: p.dataCadastro,
      criadoPor: p.criadoPor,
      atualizadoEm: aplicado.atualizadoEm ?? p.atualizadoEm,
    );
    return PatrimonioDetalhe(
      patrimonio: atualizado,
      tipoNome: atual.tipoNome,
      setorNome: mudouParaDestino
          ? (setorDestinoNome ?? atual.setorNome)
          : atual.setorNome,
      setorSigla: mudouParaDestino ? setorDestinoSigla : atual.setorSigla,
      localizacaoNome: novaLocalizacaoNome,
      criadoPorNome: atual.criadoPorNome,
    );
  }
}

final scannerColetaControllerProvider =
    NotifierProvider.autoDispose<ScannerColetaController, ScannerColetaState>(
      ScannerColetaController.new,
    );
