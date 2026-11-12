import 'package:flutter/material.dart';

import '../../../../core/theme/app_radius.dart';

/// Moldura central de leitura do scanner patrimonial — só a borda
/// desenhada; quem a posiciona sobre o preview da câmera é o chamador (ver
/// `PatrimonioScannerPage`, que usa as MESMAS coordenadas relativas 0..1
/// tanto para posicionar esta moldura quanto para recortar a área de OCR
/// passada ao orquestrador, garantindo que o que o usuário vê enquadrado é
/// exatamente o que é processado).
///
/// [cor] comunica o estado atual da leitura (aguardando/ambíguo/confirmação
/// necessária/divergente/consultando/resultado) e [opacidade] (opcional,
/// padrão 1) permite atenuar a borda — o orquestrador não expõe um contador
/// de observações, só os 6 estados discretos de
/// `ScannerEstadoLeitura`; a moldura é estática (sem pulsar), só a cor muda.
class ScannerMolduraLeitura extends StatelessWidget {
  const ScannerMolduraLeitura({
    super.key,
    required this.cor,
    this.opacidade = 1,
  });

  final Color cor;
  final double opacidade;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: cor.withValues(alpha: opacidade),
            width: 2.5,
          ),
        ),
      ),
    );
  }
}
