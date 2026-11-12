import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../localizacoes/presentation/localizacoes_providers.dart';
import '../../ajuste_direto/domain/ajuste_lote_patrimonio.dart';
import '../../ajuste_direto/presentation/ajuste_direto_permissao.dart';
import '../../data/patrimonio_repository_supabase.dart';
import '../patrimonio_detalhe_providers.dart';
import '../patrimonio_reference_data.dart';
import '../patrimonios_controller.dart';
import 'scanner_coleta_controller.dart';

class AjusteLoteState {
  const AjusteLoteState({
    this.alterarSetor = false,
    this.setorId,
    this.alterarLocalizacao = false,
    this.localizacaoId,
    this.observacao = '',
    this.executando = false,
    this.erro,
    this.resultado,
  });

  final bool alterarSetor;
  final String? setorId;
  final bool alterarLocalizacao;

  /// `null` com [alterarLocalizacao] = "Não informada".
  final String? localizacaoId;
  final String observacao;
  final bool executando;
  final String? erro;
  final ResultadoAjusteLote? resultado;

  bool get concluido => resultado != null;

  AjusteLoteState copyWith({
    bool? alterarSetor,
    String? setorId,
    bool limparSetor = false,
    bool? alterarLocalizacao,
    String? localizacaoId,
    bool limparLocalizacao = false,
    String? observacao,
    bool? executando,
    String? erro,
    bool limparErro = true,
    ResultadoAjusteLote? resultado,
  }) => AjusteLoteState(
    alterarSetor: alterarSetor ?? this.alterarSetor,
    setorId: limparSetor ? null : (setorId ?? this.setorId),
    alterarLocalizacao: alterarLocalizacao ?? this.alterarLocalizacao,
    localizacaoId: limparLocalizacao
        ? null
        : (localizacaoId ?? this.localizacaoId),
    observacao: observacao ?? this.observacao,
    executando: executando ?? this.executando,
    erro: limparErro ? erro : (erro ?? this.erro),
    resultado: resultado ?? this.resultado,
  );
}

/// Ajuste direto EM LOTE (ADMIN) dos itens SELECIONADOS da coleta — um
/// controller por abertura do modal (autoDispose). Dupla trava (perfil ADMIN
/// + `patrimonio.ajuste_direto`) revalidada aqui, além do botão oculto na UI
/// e da RPC `ajustar_patrimonios_admin_lote` (autoridade real).
class AjusteLoteController extends Notifier<AjusteLoteState> {
  @override
  AjusteLoteState build() => const AjusteLoteState();

  bool get _bloqueado => state.executando || state.concluido;

  void definirAlterarSetor(bool valor) {
    if (_bloqueado) return;
    state = state.copyWith(
      alterarSetor: valor,
      limparSetor: !valor,
      limparLocalizacao: true,
    );
  }

  /// Trocar o setor limpa a localização escolhida (nunca envia uma
  /// localização de outra gerência).
  void selecionarSetor(String? setorId) {
    if (_bloqueado) return;
    state = state.copyWith(
      setorId: setorId,
      limparSetor: setorId == null,
      limparLocalizacao: true,
    );
  }

  void definirAlterarLocalizacao(bool valor) {
    if (_bloqueado) return;
    state = state.copyWith(alterarLocalizacao: valor, limparLocalizacao: true);
  }

  void selecionarLocalizacao(String? localizacaoId) {
    if (_bloqueado) return;
    state = state.copyWith(
      localizacaoId: localizacaoId,
      limparLocalizacao: localizacaoId == null,
    );
  }

  void definirObservacao(String valor) {
    if (_bloqueado) return;
    state = state.copyWith(observacao: valor);
  }

  /// Setor em comum de TODOS os [itens], ou `null` se divergem.
  static String? setorUnicoDosItens(List<ColetaItem> itens) {
    if (itens.isEmpty) return null;
    final primeiro = itens.first.detalhe.patrimonio.setorAtualId;
    return itens.every((i) => i.detalhe.patrimonio.setorAtualId == primeiro)
        ? primeiro
        : null;
  }

  void _falhar(AjusteLoteState base, String mensagem) {
    state = base.copyWith(executando: false, erro: mensagem, limparErro: false);
  }

  /// Aplica a alteração SOMENTE aos [itens] informados (o snapshot dos
  /// selecionados no momento da abertura do modal).
  Future<void> aplicar(List<ColetaItem> itens) async {
    if (_bloqueado) return;
    final s = state;
    if (!sessaoPodeAjusteDireto(ref)) {
      return _falhar(
        s,
        'Você não tem permissão para alterar patrimônios em lote.',
      );
    }
    if (itens.isEmpty) return _falhar(s, 'Nenhum patrimônio selecionado.');
    if (!s.alterarSetor && !s.alterarLocalizacao) {
      return _falhar(s, 'Escolha o que alterar: gerência e/ou localização.');
    }
    if (s.alterarSetor && s.setorId == null) {
      return _falhar(s, 'Selecione a nova gerência.');
    }
    final setorEfetivo = s.alterarSetor ? s.setorId : setorUnicoDosItens(itens);
    if (s.alterarLocalizacao && setorEfetivo == null) {
      return _falhar(
        s,
        'Os selecionados estão em gerências diferentes. Escolha também a '
        'nova gerência ou ajuste a seleção.',
      );
    }

    // `executando` gravado de forma síncrona, antes de qualquer await.
    state = s.copyWith(executando: true);

    try {
      if (s.alterarLocalizacao && s.localizacaoId != null) {
        final locais = await ref.read(
          localizacoesAtivasPorSetorProvider(setorEfetivo!).future,
        );
        if (!locais.any((l) => l.id == s.localizacaoId)) {
          return _falhar(
            s,
            'A localização selecionada não pertence à gerência de destino. '
            'Selecione novamente.',
          );
        }
      }

      final observacao = s.observacao.trim();
      final resultado = await ref
          .read(patrimonioRepositoryProvider)
          .ajustarPatrimoniosAdminLote(
            itens: [
              for (final i in itens)
                ItemAjusteLote(
                  patrimonioId: i.id,
                  atualizadoEmEsperado: i.detalhe.patrimonio.atualizadoEm,
                ),
            ],
            alterarSetor: s.alterarSetor,
            setorDestinoId: s.alterarSetor ? s.setorId : null,
            alterarLocalizacao: s.alterarLocalizacao,
            localizacaoDestinoId: s.alterarLocalizacao ? s.localizacaoId : null,
            observacao: observacao.isEmpty ? null : observacao,
          );

      String? setorNome;
      String? setorSigla;
      if (s.alterarSetor) {
        final setores = await ref.read(
          setoresAtivosParaPatrimonioProvider.future,
        );
        for (final setor in setores) {
          if (setor.id == s.setorId) {
            setorNome = setor.nome;
            setorSigla = setor.sigla;
          }
        }
      }
      String? localizacaoNome;
      if (s.alterarLocalizacao && s.localizacaoId != null) {
        final locais = await ref.read(
          localizacoesAtivasPorSetorProvider(setorEfetivo!).future,
        );
        for (final l in locais) {
          if (l.id == s.localizacaoId) localizacaoNome = l.nome;
        }
      }

      ref
          .read(scannerColetaControllerProvider.notifier)
          .aplicarResultadoLote(
            resultado,
            setorDestinoId: s.alterarSetor ? s.setorId : null,
            setorDestinoNome: setorNome,
            setorDestinoSigla: setorSigla,
            localizacaoDestinoId: s.alterarLocalizacao ? s.localizacaoId : null,
            localizacaoDestinoNome: localizacaoNome,
          );

      for (final id in resultado.ids) {
        ref.invalidate(patrimonioDetalheProvider(id));
      }
      ref.invalidate(patrimoniosControllerProvider);

      state = state.copyWith(executando: false, resultado: resultado);
    } catch (e) {
      _falhar(
        s,
        e is AppException
            ? e.message
            : 'Não foi possível alterar os patrimônios. Nada foi alterado. '
                  'Tente novamente.',
      );
    }
  }
}

final ajusteLoteControllerProvider =
    NotifierProvider.autoDispose<AjusteLoteController, AjusteLoteState>(
      AjusteLoteController.new,
    );
