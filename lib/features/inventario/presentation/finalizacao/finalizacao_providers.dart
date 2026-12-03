import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/inventario_repository_supabase.dart';
import '../../domain/finalizacao.dart';
import '../../domain/tipo_documento.dart';
import '../../relatorio/domain/relatorio_servico.dart';
import '../inventario_providers.dart';

/// Versões documentais do relatório geral (todas as revisões, inclusive as
/// devolvidas e as substituídas).
final versoesDocumentaisProvider = FutureProvider.autoDispose.family<List<VersaoDocumental>, String>((ref, id) {
  ref.watch(inventarioTickProvider(id));
  return ref.watch(inventarioRepositoryProvider).versoesDocumentais(id);
});

/// Versões registradas de um tipo de documento OUTRO que o relatório geral (JSON, TXT e caderno): cada tipo
/// é consultado à parte, e a falha de um não esconde os demais. SEM retry automático: a falha aparece de
/// imediato, com "Tentar novamente", em vez de ~40 s de "carregando".
final documentosPorTipoProvider = FutureProvider.autoDispose
    .family<List<VersaoDocumental>, ({String inventarioId, TipoDocumentoInventario tipo})>((ref, p) {
      ref.watch(inventarioTickProvider(p.inventarioId));
      return ref.watch(inventarioRepositoryProvider).versoesDocumentais(p.inventarioId, tipo: p.tipo.codigo);
    }, retry: (retryCount, error) => null);

/// Exceções administrativas ao bloqueio, com a contagem de operações que as usaram.
final excecoesBloqueioProvider = FutureProvider.autoDispose.family<List<ExcecaoBloqueio>, String>((ref, id) {
  ref.watch(inventarioTickProvider(id));
  return ref.watch(inventarioRepositoryProvider).listarExcecoesBloqueio(id);
});

/// Serviço de geração do relatório (fontes Unicode e logotipo do aplicativo).
/// Sobrescrevível em testes.
final relatorioServicoProvider = FutureProvider.autoDispose<RelatorioServico>((ref) async {
  ref.keepAlive(); // lido com `ref.read` pela aba; e nenhum `ref` depois de um `await`
  final repositorio = ref.watch(inventarioRepositoryProvider);
  final regular = (await rootBundle.load('assets/fonts/roboto-regular.ttf')).buffer.asUint8List();
  final negrito = (await rootBundle.load('assets/fonts/roboto-bold.ttf')).buffer.asUint8List();
  // O logotipo é opcional: sua ausência no pacote não pode impedir a geração dos documentos.
  Uint8List? logo;
  try {
    logo = (await rootBundle.load('assets/images/invtec_logo.png')).buffer.asUint8List();
  } catch (_) {
    logo = null;
  }
  return RelatorioServico(
    repositorio,
    bytesFonteRegular: regular,
    bytesFonteNegrito: negrito,
    logo: logo,
  );
});
