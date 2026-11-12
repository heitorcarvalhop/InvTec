import 'app_update_manifest.dart';

/// Escolhe, entre [entradas] (tipicamente `AppUpdateManifest.abis`), a
/// PRIMEIRA cuja [AppUpdateAbiEntry.abi] bate com alguma ABI suportada pelo
/// dispositivo real — respeitando a ORDEM DE PREFERÊNCIA do dispositivo
/// ([abisSuportadasPeloDispositivo]: o primeiro elemento é a ABI primária,
/// exatamente como o Android já ordena em `Build.SUPPORTED_ABIS` /
/// `AndroidDeviceInfo.supportedAbis` do pacote `device_info_plus`), NUNCA a
/// ordem em que as entradas aparecem no manifesto.
///
/// Devolve `null` quando NENHUMA entrada do manifesto bate com NENHUMA ABI
/// suportada do aparelho — esse é o único jeito de chegar a "atualização
/// indisponível para este dispositivo" (ver
/// `AppUpdateFase.dispositivoIncompativel` em `AppUpdateController`); quem
/// chama esta função NUNCA baixa nem tenta abrir o instalador de uma
/// entrada de ABI incompatível quando ela devolve `null`.
AppUpdateAbiEntry? selecionarEntradaAbi({
  required List<String> abisSuportadasPeloDispositivo,
  required List<AppUpdateAbiEntry> entradas,
}) {
  for (final abiSuportada in abisSuportadasPeloDispositivo) {
    for (final entrada in entradas) {
      if (entrada.abi == abiSuportada) {
        return entrada;
      }
    }
  }
  return null;
}
