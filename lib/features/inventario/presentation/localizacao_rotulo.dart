import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../localizacoes/data/localizacao_repository_supabase.dart';
import '../../setores/data/setor_repository_supabase.dart';

/// "NOME · UNIDADE": o cadastro tem localizações de mesmo nome em unidades
/// (setores) diferentes — ex.: "SEMAD - UNIVERSITÁRIO" em GETEC e em GELOG.
/// Mostrar a unidade evita escolhas e leituras ambíguas. Sem unidade conhecida
/// devolve só o nome (nunca bloqueia a tela).
String rotuloLocalizacao(String nome, String? unidade) {
  final u = unidade?.trim();
  return (u == null || u.isEmpty) ? nome : '$nome · $u';
}

/// Unidade responsável (sigla, ou nome) de cada localização, por id. Consulta
/// somente leitura; em qualquer falha devolve vazio e as telas mostram só o nome.
final unidadesDasLocalizacoesProvider = FutureProvider.autoDispose<Map<String, String>>((ref) async {
  try {
    // Dependências lidas ANTES dos awaits (ref.watch após await lança se o provider foi descartado).
    final setorRepo = ref.watch(setorRepositoryProvider);
    final locRepo = ref.watch(localizacaoRepositoryProvider);
    final setores = await setorRepo.listarAtivos();
    final porSetor = {
      for (final s in setores)
        s.id: (s.sigla != null && s.sigla!.trim().isNotEmpty) ? s.sigla!.trim() : s.nome,
    };
    final locs = await locRepo.listarTodas(somenteAtivas: false);
    return {
      for (final l in locs)
        if (porSetor[l.setorId] != null) l.id: porSetor[l.setorId]!,
    };
  } catch (_) {
    return const {};
  }
});
