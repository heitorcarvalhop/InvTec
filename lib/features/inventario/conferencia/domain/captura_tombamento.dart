/// Captura AUTOMÁTICA de tombamentos na conferência do Inventário (câmera).
///
/// Camadas de proteção (nenhuma depende só da interface):
/// 1. [validarTombamentoScanner]: só dígitos, não só zeros, tamanho plausível — letras, séries e
///    textos do ambiente NUNCA viram tombamento (e nada é "corrigido": `O` continua `O`).
/// 2. Estabilização temporal (reaproveita [ScannerEstabilizadorLeitura] do scanner de Patrimônios):
///    um valor só é aceito depois de visto de forma consistente em quadros consecutivos; o código de
///    barras tem prioridade sobre o OCR e uma contradição entre os dois NUNCA cria duas leituras.
/// 3. Alvo bloqueado: depois de tratado, um tombamento fica bloqueado ENQUANTO continuar visível
///    (o instante é renovado a cada quadro) — não depende de um cooldown fixo.
/// 4. Deduplicação por sessão: o mesmo bem (mesmo identificador EXATO — zeros à esquerda não são
///    removidos, como no servidor) já registrado na sessão não gera outra leitura automática.
/// 5. OCR automático só com ≥ [kObservacoesOcrAutomatico] quadros estáveis, SEM nenhum código de
///    barras no quadro (qualquer um: o código de barras manda) e depois confirmado no cadastro.
/// A persistência (fila offline) tem a sua própria proteção em `ConferenciaServico`.
library;

import 'dart:ui' show Offset, Rect;

import '../../../patrimonios/domain/scanner_estabilizador_leitura.dart';
import '../../../patrimonios/domain/tombamento_normalizacao.dart';

/// Quadros de OCR consecutivos e idênticos exigidos para o registro AUTOMÁTICO pelo número impresso.
const kObservacoesOcrAutomatico = 3;

/// Quanto tempo depois de ver QUALQUER código de barras o OCR deixa de poder registrar sozinho.
const kJanelaBarrasSuprimeOcr = Duration(milliseconds: 2000);

/// Região central do quadro (fração 0..1) que desempata dois tombamentos válidos distintos no mesmo
/// quadro. Simétrica nos dois eixos: vale com a imagem girada ou espelhada.
const regiaoPrioritariaCodigos = Rect.fromLTRB(0.2, 0.2, 0.8, 0.8);

/// Código de barras de um quadro, com o centro normalizado (0..1) quando o detector informa os cantos.
class CodigoNoQuadro {
  const CodigoNoQuadro(this.valor, [this.centro]);
  final String valor;
  final Offset? centro;
}

/// Quantidade de dígitos SIGNIFICATIVOS (sem zeros à esquerda) plausíveis para um tombamento lido
/// pela câmera. No cadastro de produção (30/11/2026: 11.446 bens) todos os tombamentos são
/// numéricos com 6 ou 7 dígitos; a faixa tem folga para crescimento do cadastro e, ao mesmo tempo,
/// recusa EAN/UPC (12–13 dígitos), números de série longos e datas. Ajustar aqui, num só lugar.
const int kTombamentoDigitosMin = 4;
const int kTombamentoDigitosMax = 10;

/// Tamanho máximo do texto (inclui zeros de preenchimento da etiqueta, ex.: `03607097`).
const int kTombamentoTamanhoMax = 14;

enum MotivoTombamentoInvalido {
  vazio,
  somenteZeros,
  contemLetras,
  caracteresInvalidos,
  digitosDeMenos,
  digitosDeMais;

  String get mensagem => switch (this) {
    vazio => 'Leitura vazia.',
    somenteZeros => 'Só zeros não é um tombamento.',
    contemLetras => 'Contém letras: tombamentos do InvTec são numéricos.',
    caracteresInvalidos => 'Contém caracteres que não são dígitos.',
    digitosDeMenos => 'Curto demais para um tombamento.',
    digitosDeMais => 'Longo demais para um tombamento (série, EAN ou outro código?).',
  };
}

class ValidacaoTombamento {
  const ValidacaoTombamento.valido(this.valor) : motivo = null;
  const ValidacaoTombamento.invalido(this.valor, MotivoTombamentoInvalido this.motivo);

  /// Texto original (só `trim`), exatamente como lido: zeros à esquerda preservados.
  final String valor;
  final MotivoTombamentoInvalido? motivo;
  bool get valido => motivo == null;
}

final RegExp _soDigitos = RegExp(r'^\d+$');
final RegExp _temLetra = RegExp(r'[A-Za-zÀ-ÿ]');

/// Valida um tombamento vindo de captura automática (código de barras ou OCR). NÃO converte letras
/// em números, NÃO remove nem completa dígitos.
ValidacaoTombamento validarTombamentoScanner(String bruto) {
  final v = bruto.trim();
  if (v.isEmpty) return ValidacaoTombamento.invalido(v, MotivoTombamentoInvalido.vazio);
  if (!_soDigitos.hasMatch(v)) {
    return ValidacaoTombamento.invalido(
      v,
      _temLetra.hasMatch(v) ? MotivoTombamentoInvalido.contemLetras : MotivoTombamentoInvalido.caracteresInvalidos,
    );
  }
  final n = normalizarTombamentoParaComparacao(v);
  if (n.tipo == TombamentoTipo.somenteZeros) {
    return ValidacaoTombamento.invalido(v, MotivoTombamentoInvalido.somenteZeros);
  }
  final significativos = n.chaveComparacao!.length;
  if (significativos < kTombamentoDigitosMin) return ValidacaoTombamento.invalido(v, MotivoTombamentoInvalido.digitosDeMenos);
  if (significativos > kTombamentoDigitosMax || v.length > kTombamentoTamanhoMax) {
    return ValidacaoTombamento.invalido(v, MotivoTombamentoInvalido.digitosDeMais);
  }
  return ValidacaoTombamento.valido(v);
}

/// Identificador do bem para deduplicação: o tombamento EXATO (trim + maiúsculas), igual ao que o
/// servidor compara (`numero_patrimonio = upper(btrim(lido))`). Zeros à esquerda NÃO são removidos:
/// o cadastro oficial não os trata como equivalentes (`03607097` ≠ `3607097`). `null` se vazio.
String? chaveDoTombamento(String bruto) {
  final t = bruto.trim();
  return t.isEmpty ? null : t.toUpperCase();
}

// ------------------------------------------------------------------ eventos
sealed class EventoCaptura {
  const EventoCaptura();
}

/// Nada a fazer (sem leitura, instável, alvo já tratado ou ainda bloqueado).
class CapturaNenhuma extends EventoCaptura {
  const CapturaNenhuma();
}

/// Código lido que NÃO é um tombamento válido (avisado uma vez por alvo, não a cada quadro).
class CapturaInvalida extends EventoCaptura {
  const CapturaInvalida(this.bruto, this.motivo);
  final String bruto;
  final MotivoTombamentoInvalido motivo;
}

/// O mesmo bem já está registrado NESTA sessão: nenhuma leitura nova é criada.
class CapturaJaRegistrada extends EventoCaptura {
  const CapturaJaRegistrada(this.bruto);
  final String bruto;
}

/// Leitura estável e válida, pronta para verificação/registro. O alvo já está bloqueado.
class CapturaCandidata extends EventoCaptura {
  const CapturaCandidata(this.valor, {required this.confirmadoPorOcr, this.ocrDivergente});
  final String valor;

  /// O texto impresso (OCR) foi lido DIFERENTE do código de barras. O código de barras prevalece
  /// (é a fonte confiável), mas a leitura deve ser sinalizada para conferência visual.
  final String? ocrDivergente;

  /// O OCR também viu o mesmo valor (reforço; a origem é sempre o código de barras).
  final bool confirmadoPorOcr;
}

/// Só o OCR estabilizou (sem código de barras): NUNCA registra sozinho — pede confirmação visual.
class CapturaConfirmacaoVisual extends EventoCaptura {
  const CapturaConfirmacaoVisual(this.valor);
  final String valor;
}

/// Código de barras e OCR contradizem-se DEPOIS que o código de barras já foi tratado: só sinaliza
/// (nunca cria uma segunda leitura com o valor do OCR).
class CapturaDivergente extends EventoCaptura {
  const CapturaDivergente({required this.codigoBarras, required this.ocr});
  final String codigoBarras;
  final String ocr;
}

/// Só o OCR leu o número, de forma estável (≥ [kObservacoesOcrAutomatico] quadros) e sem nenhum código de
/// barras à vista: pode seguir para a verificação no cadastro e, se for inequívoco, registro automático.
class CapturaOcrEstavel extends EventoCaptura {
  const CapturaOcrEstavel(this.valor);
  final String valor;
}

/// Mais de um tombamento válido distinto no mesmo quadro: reenquadrar a etiqueta.
class CapturaAmbigua extends EventoCaptura {
  const CapturaAmbigua();
}

/// Máquina de captura (pura, sem Flutter/IO; relógio injetável). Uma instância por sessão aberta.
class CapturaConferencia {
  CapturaConferencia({
    RelogioScanner? relogio,
    this.liberacaoAlvo = const Duration(milliseconds: 2500),
    int observacoesParaEstabilizar = 2,
    required this.jaRegistradoNaSessao,
  }) : _relogio = relogio ?? _relogioPadrao(),
       _estabilizador = ScannerEstabilizadorLeitura(observacoesParaEstabilizar: observacoesParaEstabilizar, relogio: relogio);

  /// Tempo SEM ver o alvo para liberá-lo (ele só é liberado depois de sair da câmera).
  final Duration liberacaoAlvo;

  /// Consulta da sessão (chave de comparação) — a deduplicação por sessão.
  final bool Function(String chave) jaRegistradoNaSessao;

  final RelogioScanner _relogio;
  final ScannerEstabilizadorLeitura _estabilizador;

  /// chave → último instante em que o alvo foi visto (tratado/aguardando decisão do usuário).
  final Map<String, Duration> _bloqueados = {};

  /// valores inválidos já avisados → último instante visto (um aviso por alvo).
  final Map<String, Duration> _invalidosAvisados = {};

  /// Último instante em que QUALQUER código de barras (válido ou não) apareceu no quadro.
  Duration? _ultimoCodigoDeBarras;

  /// Quadros de OCR por identificador (para exigir [kObservacoesOcrAutomatico] seguidos).
  final Map<String, List<Duration>> _ocrObservacoes = {};

  /// Divergência/ambiguidade já avisadas (uma vez até a leitura mudar).
  String? _divergenciaAvisada;
  bool _ambiguidadeAvisada = false;

  static RelogioScanner _relogioPadrao() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  bool estaBloqueado(String chave) => _bloqueados.containsKey(chave);

  /// Quadro com posição: se houver DOIS ou mais tombamentos válidos distintos e exatamente um deles
  /// estiver na região central ([regiaoPrioritariaCodigos]), só ele segue; com nenhum ou vários no
  /// centro, todos seguem e o estabilizador sinaliza ambiguidade (nada é escolhido ao acaso).
  /// Com um único tombamento válido a posição é ignorada: etiqueta lida em qualquer ponto vale.
  EventoCaptura registrarCodigosNoQuadro(List<CodigoNoQuadro> codigos) {
    final validos = [for (final c in codigos) if (validarTombamentoScanner(c.valor).valido) c];
    final distintos = {for (final c in validos) chaveDoTombamento(c.valor)};
    var mantidos = codigos;
    if (distintos.length >= 2) {
      final centrais = {
        for (final c in validos)
          if (c.centro != null && regiaoPrioritariaCodigos.contains(c.centro!)) chaveDoTombamento(c.valor),
      };
      if (centrais.length == 1) {
        mantidos = [
          for (final c in codigos)
            if (!validos.contains(c) || centrais.contains(chaveDoTombamento(c.valor))) c,
        ];
      }
    }
    return registrarCodigosBarras([for (final c in mantidos) c.valor]);
  }

  /// Um quadro do detector de código de barras ([valoresBrutos] = TODOS os `rawValue` do quadro).
  EventoCaptura registrarCodigosBarras(List<String> valoresBrutos) {
    final agora = _relogio();
    _expirar(agora);
    if (valoresBrutos.any((v) => v.trim().isNotEmpty)) _ultimoCodigoDeBarras = agora;
    final validos = <String>[];
    ValidacaoTombamento? primeiroInvalido;
    for (final bruto in valoresBrutos) {
      final r = validarTombamentoScanner(bruto);
      if (r.valido) {
        validos.add(r.valor);
        _renovar(r.valor, agora);
      } else if (r.valor.isNotEmpty) {
        primeiroInvalido ??= r;
        if (_invalidosAvisados.containsKey(r.valor)) _invalidosAvisados[r.valor] = agora;
      }
    }
    if (validos.isEmpty) {
      _estabilizador.registrarCodigoBarra(const []);
      // Só avisa "código inválido" quando NENHUM valor válido está no quadro (séries/EAN ao lado de
      // um tombamento válido são ignorados em silêncio) e uma vez por alvo.
      if (primeiroInvalido != null && !_invalidosAvisados.containsKey(primeiroInvalido.valor)) {
        _invalidosAvisados[primeiroInvalido.valor] = agora;
        return CapturaInvalida(primeiroInvalido.valor, primeiroInvalido.motivo!);
      }
      return const CapturaNenhuma();
    }
    return _interpretar(_estabilizador.registrarCodigoBarra(validos), agora);
  }

  /// Candidatos de OCR de um quadro (já filtrados de texto institucional). Valores não numéricos são
  /// descartados em silêncio: texto do ambiente não é "código inválido".
  EventoCaptura registrarCandidatosOcr(List<String> candidatosBrutos) {
    final agora = _relogio();
    _expirar(agora);
    final validos = <String>[];
    for (final bruto in candidatosBrutos) {
      final r = validarTombamentoScanner(bruto);
      if (r.valido) {
        validos.add(r.valor);
        _renovar(r.valor, agora);
      }
    }
    // contagem de quadros seguidos do MESMO identificador (um quadro com outro valor zera as demais)
    final chavesNoQuadro = {for (final v in validos) chaveDoTombamento(v)!};
    _ocrObservacoes.removeWhere((k, _) => !chavesNoQuadro.contains(k));
    if (chavesNoQuadro.length == 1) {
      final lista = _ocrObservacoes.putIfAbsent(chavesNoQuadro.single, () => []);
      lista.add(agora);
      lista.removeWhere((t) => agora - t > _janelaOcr);
    }
    return _interpretar(_estabilizador.registrarOcr(validos), agora);
  }

  EventoCaptura _interpretar(ScannerVeredito veredito, Duration agora) {
    switch (veredito) {
      case ScannerVeredictoAguardando():
        _divergenciaAvisada = null;
        _ambiguidadeAvisada = false;
        return const CapturaNenhuma();
      case ScannerVeredictoAmbiguidadeNoFrame():
        if (_ambiguidadeAvisada) return const CapturaNenhuma();
        _ambiguidadeAvisada = true;
        return const CapturaAmbigua();
      case ScannerVeredictoDivergente(codigoBarraBruto: final cb, ocrBruto: final ocr):
        final id = '$cb|$ocr';
        final chaveCb = chaveDoTombamento(cb);
        if (chaveCb != null && !_bloqueados.containsKey(chaveCb)) {
          // O código de barras (fonte confiável) prevalece; o OCR divergente só sinaliza.
          _bloqueados[chaveCb] = agora;
          _divergenciaAvisada = id;
          if (jaRegistradoNaSessao(chaveCb)) return CapturaJaRegistrada(cb);
          return CapturaCandidata(cb, confirmadoPorOcr: false, ocrDivergente: ocr);
        }
        if (_divergenciaAvisada == id) return const CapturaNenhuma();
        _divergenciaAvisada = id;
        return CapturaDivergente(codigoBarras: cb, ocr: ocr);
      case ScannerVeredictoDuvidoso(valorOcrBruto: final ocr):
        final chave = chaveDoTombamento(ocr);
        if (chave == null || _bloqueados.containsKey(chave)) return const CapturaNenhuma();
        final vistos = (_ocrObservacoes[chave] ?? const <Duration>[]).length;
        final comBarras = _ultimoCodigoDeBarras != null && agora - _ultimoCodigoDeBarras! <= kJanelaBarrasSuprimeOcr;
        if (comBarras) {
          // há código de barras no quadro (mesmo ilegível/instável): o OCR NUNCA decide sozinho
          _bloqueados[chave] = agora;
          if (jaRegistradoNaSessao(chave)) return CapturaJaRegistrada(ocr);
          return CapturaConfirmacaoVisual(ocr);
        }
        if (vistos < kObservacoesOcrAutomatico) return const CapturaNenhuma(); // ainda sem confiança: espera
        _bloqueados[chave] = agora; // trata uma única vez enquanto estiver visível
        if (jaRegistradoNaSessao(chave)) return CapturaJaRegistrada(ocr);
        return CapturaOcrEstavel(ocr);
      case ScannerVeredictoConfiavel(valorBruto: final v, confirmadoPelaOutraFonte: final conf):
        final chave = chaveDoTombamento(v);
        if (chave == null || _bloqueados.containsKey(chave)) return const CapturaNenhuma();
        _bloqueados[chave] = agora;
        if (jaRegistradoNaSessao(chave)) return CapturaJaRegistrada(v);
        return CapturaCandidata(v, confirmadoPorOcr: conf);
    }
  }

  void _renovar(String bruto, Duration agora) {
    final chave = chaveDoTombamento(bruto);
    if (chave != null && _bloqueados.containsKey(chave)) _bloqueados[chave] = agora;
  }

  static const _janelaOcr = Duration(milliseconds: 2500);

  void _expirar(Duration agora) {
    _bloqueados.removeWhere((_, visto) => agora - visto > liberacaoAlvo);
    _invalidosAvisados.removeWhere((_, visto) => agora - visto > liberacaoAlvo);
  }

  /// O usuário confirmou visualmente um valor do OCR: devolve o candidato (alvo já bloqueado).
  CapturaCandidata confirmarVisual(String valor) {
    final chave = chaveDoTombamento(valor);
    if (chave != null) _bloqueados[chave] = _relogio();
    return CapturaCandidata(valor, confirmadoPorOcr: true);
  }

  /// Libera um alvo (ex.: o registro falhou e o usuário quer tentar de novo).
  void liberar(String bruto) {
    final chave = chaveDoTombamento(bruto);
    if (chave != null) _bloqueados.remove(chave);
  }

  /// Pausa/retomada/reentrada: o estabilizador recomeça do zero, mas os alvos já tratados continuam
  /// bloqueados enquanto estiverem visíveis (e a deduplicação por sessão vale para sempre).
  void reiniciar() {
    _estabilizador.reiniciar();
    _ocrObservacoes.clear();
    _divergenciaAvisada = null;
    _ambiguidadeAvisada = false;
    _invalidosAvisados.clear();
  }
}
