/// Impede dezenas de leituras automáticas enquanto a câmera permanece
/// apontada para a MESMA etiqueta: o mesmo código só é aceito de novo depois
/// de [janela] SEM ser visto (o instante é renovado a cada quadro, então
/// apontar de forma contínua nunca repete). Códigos diferentes passam na hora.
///
/// Uma nova conferência DELIBERADA do mesmo bem não passa por aqui: é um
/// gesto explícito do usuário (botão "Registrar novamente" / digitação
/// manual confirmada), com UUID próprio.
class DebounceLeitura {
  DebounceLeitura({this.janela = const Duration(seconds: 3), Duration Function()? relogio})
    : _relogio = relogio ?? _relogioPadrao();

  final Duration janela;
  final Duration Function() _relogio;
  final Map<String, Duration> _visto = {};

  static Duration Function() _relogioPadrao() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  /// `true` se esta observação de [codigo] deve virar uma leitura.
  bool aceitar(String codigo) {
    final agora = _relogio();
    final anterior = _visto[codigo];
    _visto[codigo] = agora; // renova sempre: mira contínua = sem repetição
    return anterior == null || agora - anterior > janela;
  }

  void limpar() => _visto.clear();
}
