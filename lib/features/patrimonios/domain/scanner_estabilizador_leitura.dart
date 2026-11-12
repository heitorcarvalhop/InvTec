import 'tombamento_normalizacao.dart';

/// Relógio monotônico injetável (tempo decorrido desde uma origem
/// arbitrária) — testes passam um relógio falso para ficarem determinísticos.
typedef RelogioScanner = Duration Function();

RelogioScanner _relogioPadrao() {
  final sw = Stopwatch()..start();
  return () => sw.elapsed;
}

/// De onde veio um valor já considerado [ScannerVeredictoConfiavel] (ou
/// sinalizado em [ScannerVeredictoAmbiguidadeNoFrame]) — nunca indica
/// qualidade/prioridade entre as duas fontes, só proveniência.
enum ScannerOrigemLeitura {
  /// Decodificado pelo leitor de código de barras (`mobile_scanner`).
  codigoBarras,

  /// Reconhecido por OCR (ML Kit) no texto impresso da etiqueta — ver
  /// `PatrimonioOcrService`.
  ocr,
}

/// Veredito de [ScannerEstabilizadorLeitura] depois de cada registro — união
/// fechada (sealed) com exatamente 5 casos. Esta classe NUNCA decide o que
/// fazer com cada veredito (nunca consulta nada, nunca escolhe entre
/// valores concorrentes) — quem consome (ver `ScannerLeituraOrquestrador`)
/// é inteiramente responsável por essa decisão.
sealed class ScannerVeredito {
  const ScannerVeredito();
}

/// Ainda não há [ScannerEstabilizadorLeitura.observacoesParaEstabilizar]
/// observações suficientes/consistentes de nenhuma fonte — estado inicial e
/// também o estado "normal" entre leituras.
class ScannerVeredictoAguardando extends ScannerVeredito {
  const ScannerVeredictoAguardando();
}

/// Uma leitura considerada segura para [resolverCodigoEscaneado] SEM
/// nenhuma confirmação adicional do usuário — ou só uma fonte estabilizou
/// (sem a outra ter estabilizado num valor diferente), ou as duas
/// estabilizaram e são equivalentes entre si (ver [tombamentosSaoEquivalentes]).
class ScannerVeredictoConfiavel extends ScannerVeredito {
  const ScannerVeredictoConfiavel({
    required this.valorBruto,
    required this.origem,
    required this.confirmadoPelaOutraFonte,
  });

  /// Valor BRUTO (nunca a chave normalizada) — preserva zeros à esquerda
  /// exatamente como lido.
  final String valorBruto;

  /// Quando as duas fontes estabilizam no MESMO valor, [origem] é sempre
  /// [ScannerOrigemLeitura.codigoBarras] — decisão de design: a
  /// concordância do OCR só reforça a confiança, nunca muda a proveniência
  /// reportada.
  final ScannerOrigemLeitura origem;

  /// `true` quando a OUTRA fonte (OCR, já que [origem] é sempre
  /// `codigoBarras`) também já estava estável e EQUIVALENTE no momento
  /// deste veredito — `false` quando só o código de barras estabilizou (a
  /// outra fonte ainda não tinha nada estável, nem concordante nem
  /// contraditório). Existe para que quem consome (ver
  /// `ScannerLeituraOrquestrador`) possa dar à fonte ausente uma chance
  /// curta de "alcançar" antes de confiar só numa fonte isolada — nunca
  /// para mudar o que já é [ScannerVeredictoConfiavel] (a classificação em
  /// si não muda, só quando é seguro AGIR sobre ela).
  final bool confirmadoPelaOutraFonte;
}

/// SÓ o OCR estabilizou (nenhum código de barras concorrente estabilizado
/// neste período, ex.: etiqueta com código de barras danificado/ilegível)
/// — NUNCA segue para [resolverCodigoEscaneado] sem uma confirmação visual
/// EXPLÍCITA do usuário (regra do pedido original: uma leitura só de texto
/// nunca pode identificar um patrimônio "sozinha" sem o usuário confirmar
/// que está vendo o número certo).
class ScannerVeredictoDuvidoso extends ScannerVeredito {
  const ScannerVeredictoDuvidoso({required this.valorOcrBruto});

  final String valorOcrBruto;
}

/// Código de barras E OCR estabilizaram, cada um no seu próprio valor, mas
/// os dois valores NÃO são equivalentes (ver [tombamentosSaoEquivalentes])
/// — nunca escolhido automaticamente; quem consome decide (nova leitura ou
/// confirmação manual de qual valor usar).
class ScannerVeredictoDivergente extends ScannerVeredito {
  const ScannerVeredictoDivergente({
    required this.codigoBarraBruto,
    required this.ocrBruto,
  });

  final String codigoBarraBruto;
  final String ocrBruto;
}

/// Uma das fontes (ou as duas) apresentou mais de um candidato plausível
/// e DISTINTO no mesmo registro (dois códigos de barras decodificados
/// simultaneamente, ou dois textos de OCR plausíveis e não-equivalentes
/// dentro da área de leitura), por
/// [ScannerEstabilizadorLeitura.observacoesParaEstabilizar] quadros dentro da
/// janela temporal da fonte — nunca escolhido automaticamente; a UI deve orientar o
/// usuário a reenquadrar a etiqueta (iluminação, ângulo, outra etiqueta
/// visível no mesmo quadro), nunca travar silenciosamente em "aguardando".
class ScannerVeredictoAmbiguidadeNoFrame extends ScannerVeredito {
  const ScannerVeredictoAmbiguidadeNoFrame({required this.origens});

  final Set<ScannerOrigemLeitura> origens;
}

/// Uma observação (quadro com exatamente UM tombamento plausível) de uma
/// fonte, com o instante em que foi registrada.
class _Observacao {
  _Observacao(this.instante, this.chave, this.bruto);

  final Duration instante;
  final String chave;
  final String bruto;
}

/// Janela temporal de UMA fonte (código de barras OU OCR) — estado interno
/// de [ScannerEstabilizadorLeitura], nunca exposto fora deste arquivo.
///
/// Cada registro com exatamente uma chave normalizada vira uma observação;
/// registros SEM candidato válido são simplesmente ignorados (um quadro
/// ausente/vazio nunca derruba uma leitura que continua aparecendo nos
/// quadros vizinhos); registros com 2+ chaves DISTINTAS no mesmo quadro
/// viram uma marca de ambiguidade. Tudo que sai da janela é descartado.
class _JanelaFonte {
  _JanelaFonte(this.janela);

  final Duration janela;
  final List<_Observacao> _observacoes = [];
  final List<Duration> _ambiguos = [];

  /// Agrupa candidatos pela MESMA chave de equivalência usada em todo o
  /// projeto (ver [normalizarTombamentoParaComparacao]) — candidatos que só
  /// diferem por zeros à esquerda contam como UM só.
  void registrar(Duration agora, List<String> candidatosBrutos) {
    final porChave = <String, String>{};
    for (final candidato in candidatosBrutos) {
      final bruto = candidato.trim();
      if (bruto.isEmpty) continue;
      final chave = normalizarTombamentoParaComparacao(bruto).chaveComparacao;
      if (chave == null) continue;
      porChave.putIfAbsent(chave, () => bruto);
    }
    if (porChave.length > 1) {
      _ambiguos.add(agora);
    } else if (porChave.length == 1) {
      _observacoes.add(
        _Observacao(agora, porChave.keys.single, porChave.values.single),
      );
    }
  }

  void podar(Duration agora) {
    final limite = agora - janela;
    _observacoes.removeWhere((o) => o.instante < limite);
    _ambiguos.removeWhere((t) => t < limite);
  }

  bool get temObservacao => _observacoes.isNotEmpty || _ambiguos.isNotEmpty;

  /// Estável: pelo menos [minimo] observações, TODAS da mesma chave, e
  /// nenhum quadro ambíguo dentro da janela — valores diferentes
  /// alternando nunca estabilizam.
  bool estavel(int minimo) {
    if (_ambiguos.isNotEmpty || _observacoes.length < minimo) return false;
    final chave = _observacoes.first.chave;
    return _observacoes.every((o) => o.chave == chave);
  }

  bool ambiguidadePersistente(int minimo) => _ambiguos.length >= minimo;

  String? get valorBruto =>
      _observacoes.isEmpty ? null : _observacoes.last.bruto;

  bool viuChave(String chave) => _observacoes.any((o) => o.chave == chave);

  /// Bruto de uma chave vista pelo menos [minimo] vezes na janela e
  /// diferente de [chaveExcluida] — `null` se nenhuma.
  String? chaveRepetidaDiferenteDe(String chaveExcluida, int minimo) {
    final contagem = <String, int>{};
    final brutos = <String, String>{};
    for (final o in _observacoes) {
      if (o.chave == chaveExcluida) continue;
      contagem[o.chave] = (contagem[o.chave] ?? 0) + 1;
      brutos[o.chave] = o.bruto;
    }
    for (final e in contagem.entries) {
      if (e.value >= minimo) return brutos[e.key];
    }
    return null;
  }

  void reiniciar() {
    _observacoes.clear();
    _ambiguos.clear();
  }
}

/// Estabilizador de leitura do scanner patrimonial — puro, sem Flutter, sem
/// I/O, 100% testável sem mocks de câmera/plugin.
///
/// Validação TEMPORAL curta: uma fonte só é estável quando o MESMO valor
/// normalizado (ver [tombamentosSaoEquivalentes]) foi visto pelo menos
/// [observacoesParaEstabilizar] vezes dentro da janela da fonte
/// ([janelaCodigoBarras]/[janelaOcr]), sem nenhum valor diferente nem quadro
/// ambíguo na mesma janela. Quadros ausentes/vazios são tolerados (apenas
/// não contam). As duas fontes são independentes: [registrarCodigoBarra] e
/// [registrarOcr] nunca afetam a janela da outra.
///
/// NUNCA aplica correção de confusões de leitura (O/0, I/1, S/5, B/8): a
/// comparação é sempre pela igualdade exata da chave normalizada.
///
/// Prioridade do veredito:
/// 1. Ambiguidade persistente do código de barras (2+ chaves distintas no
///    mesmo quadro, em [observacoesParaEstabilizar] quadros da janela) ->
///    [ScannerVeredictoAmbiguidadeNoFrame].
/// 2. Código de barras estável: NUNCA espera o OCR. Se o OCR JÁ viu, de
///    forma repetida ([observacoesOcrParaContradicao]) dentro da sua janela,
///    um tombamento diferente e nunca o do código de barras ->
///    [ScannerVeredictoDivergente]; caso contrário [ScannerVeredictoConfiavel]
///    (`confirmadoPelaOutraFonte` indica se o OCR também viu o mesmo valor).
/// 3. Sem código de barras estável: ambiguidade persistente do OCR ->
///    [ScannerVeredictoAmbiguidadeNoFrame]; OCR estável E nenhum código de
///    barras visto na janela do código (o código, quando existe, tem
///    prioridade) -> [ScannerVeredictoDuvidoso]; senão
///    [ScannerVeredictoAguardando].
class ScannerEstabilizadorLeitura {
  ScannerEstabilizadorLeitura({
    this.observacoesParaEstabilizar = 2,
    this.janelaCodigoBarras = const Duration(milliseconds: 700),
    this.janelaOcr = const Duration(milliseconds: 2500),
    this.observacoesOcrParaContradicao = 2,
    RelogioScanner? relogio,
  }) : assert(observacoesParaEstabilizar >= 1),
       assert(observacoesOcrParaContradicao >= 1),
       _relogio = relogio ?? _relogioPadrao(),
       _codigoBarra = _JanelaFonte(janelaCodigoBarras),
       _ocr = _JanelaFonte(janelaOcr);

  /// Observações do MESMO valor, dentro da janela da fonte, exigidas para
  /// considerá-la estável (e para considerar uma ambiguidade persistente).
  final int observacoesParaEstabilizar;

  /// Janela temporal do código de barras (~600–800 ms).
  final Duration janelaCodigoBarras;

  /// Janela temporal do OCR — maior porque o OCR chega em cadência bem mais
  /// lenta que o `onDetect` do código de barras. Também é a janela "recente"
  /// usada para detectar contradição do OCR contra o código de barras.
  final Duration janelaOcr;

  /// Quantas vezes o OCR precisa ter visto o MESMO valor contraditório (na
  /// [janelaOcr]) para bloquear um código de barras estável — evita que um
  /// único quadro ruidoso trave uma leitura boa.
  final int observacoesOcrParaContradicao;

  final RelogioScanner _relogio;
  final _JanelaFonte _codigoBarra;
  final _JanelaFonte _ocr;

  ScannerVeredito _veredito = const ScannerVeredictoAguardando();

  /// Último veredito calculado.
  ScannerVeredito get veredito => _veredito;

  /// Registra os candidatos BRUTOS de código de barras de UM `onDetect`
  /// (`rawValue` de TODOS os códigos do quadro). Lista vazia = nenhum
  /// código decodificado (tolerado, ver a classe).
  ScannerVeredito registrarCodigoBarra(List<String> valoresBrutos) {
    _codigoBarra.registrar(_relogio(), valoresBrutos);
    return _recalcularVeredito();
  }

  /// Registra os candidatos BRUTOS de OCR de UM quadro analisado (lista já
  /// filtrada de texto institucional/ruído, ver
  /// `ocrExtrairCandidatosTombamentoDaLinha`). Lista vazia = nenhum
  /// candidato plausível neste quadro.
  ScannerVeredito registrarOcr(List<String> valoresBrutos) {
    _ocr.registrar(_relogio(), valoresBrutos);
    return _recalcularVeredito();
  }

  ScannerVeredito _recalcularVeredito() {
    final agora = _relogio();
    _codigoBarra.podar(agora);
    _ocr.podar(agora);

    final ocrAmbiguo = _ocr.ambiguidadePersistente(observacoesParaEstabilizar);

    if (_codigoBarra.ambiguidadePersistente(observacoesParaEstabilizar)) {
      return _veredito = ScannerVeredictoAmbiguidadeNoFrame(
        origens: {
          ScannerOrigemLeitura.codigoBarras,
          if (ocrAmbiguo) ScannerOrigemLeitura.ocr,
        },
      );
    }

    if (_codigoBarra.estavel(observacoesParaEstabilizar)) {
      final bruto = _codigoBarra.valorBruto!;
      final chave = normalizarTombamentoParaComparacao(bruto).chaveComparacao!;
      final ocrConfirma = _ocr.viuChave(chave);
      if (!ocrConfirma) {
        final contraditorio = _ocr.chaveRepetidaDiferenteDe(
          chave,
          observacoesOcrParaContradicao,
        );
        if (contraditorio != null) {
          return _veredito = ScannerVeredictoDivergente(
            codigoBarraBruto: bruto,
            ocrBruto: contraditorio,
          );
        }
      }
      return _veredito = ScannerVeredictoConfiavel(
        valorBruto: bruto,
        origem: ScannerOrigemLeitura.codigoBarras,
        confirmadoPelaOutraFonte: ocrConfirma,
      );
    }

    if (ocrAmbiguo) {
      return _veredito = const ScannerVeredictoAmbiguidadeNoFrame(
        origens: {ScannerOrigemLeitura.ocr},
      );
    }

    if (_ocr.estavel(observacoesParaEstabilizar) &&
        !_codigoBarra.temObservacao) {
      return _veredito = ScannerVeredictoDuvidoso(
        valorOcrBruto: _ocr.valorBruto!,
      );
    }
    return _veredito = const ScannerVeredictoAguardando();
  }

  /// Reseta todo o estado das duas fontes — volta para
  /// [ScannerVeredictoAguardando].
  void reiniciar() {
    _codigoBarra.reiniciar();
    _ocr.reiniciar();
    _veredito = const ScannerVeredictoAguardando();
  }
}
