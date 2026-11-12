import 'dart:io';

/// Token de cancelamento cooperativo para `AppUpdateService.baixarApk` —
/// nunca cancela uma requisição HTTP "à força" (a API `http` não oferece
/// isso de forma simples); em vez disso, o download verifica [cancelado] a
/// cada pedaço recebido e interrompe de forma limpa (apaga o arquivo
/// parcial) assim que ele virar `true`. Uma instância nova por tentativa de
/// download — nunca reaproveitada entre downloads diferentes.
class AppUpdateCancelToken {
  bool _cancelado = false;

  bool get cancelado => _cancelado;

  void cancelar() => _cancelado = true;
}

/// Evento emitido por `AppUpdateService.baixarApk`: ou um progresso
/// (pode chegar várias vezes), ou a conclusão (sempre o último evento,
/// emitido só depois do SHA-256 já ter sido validado com sucesso). Qualquer
/// falha (rede, hash, cancelamento) chega como erro do `Stream`, nunca como
/// um destes eventos.
sealed class AppUpdateDownloadEvent {
  const AppUpdateDownloadEvent();
}

class AppUpdateDownloadProgress extends AppUpdateDownloadEvent {
  const AppUpdateDownloadProgress({required this.bytesRecebidos, this.bytesTotais});

  final int bytesRecebidos;

  /// `null` quando nem o `Content-Length` da resposta nem
  /// `AppUpdateManifest.sizeBytes` estavam disponíveis — a UI cai para uma
  /// barra de progresso indeterminada nesse caso.
  final int? bytesTotais;

  /// `null` quando [bytesTotais] é desconhecido ou zero — nunca uma divisão
  /// por zero.
  double? get fracao {
    final total = bytesTotais;
    if (total == null || total <= 0) return null;
    return (bytesRecebidos / total).clamp(0, 1);
  }
}

class AppUpdateDownloadConcluido extends AppUpdateDownloadEvent {
  const AppUpdateDownloadConcluido(this.arquivo);

  /// Arquivo local já com o SHA-256 validado contra o manifesto — o único
  /// jeito de obter um [AppUpdateDownloadConcluido] é com essa validação já
  /// feita (ver `AppUpdateService.baixarApk`).
  final File arquivo;
}
