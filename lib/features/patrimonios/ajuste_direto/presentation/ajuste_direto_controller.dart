import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../auth/domain/profile.dart';
import '../../../auth/presentation/auth_controller.dart';
import '../../../auth/presentation/current_permissions_controller.dart';
import '../../../localizacoes/presentation/localizacoes_providers.dart';
import '../../data/patrimonio_repository_supabase.dart';
import '../../domain/patrimonio_detalhe.dart';
import '../../domain/patrimonio_scanner.dart';
import '../../presentation/patrimonio_detalhe_providers.dart';
import '../../presentation/patrimonio_reference_data.dart';
import '../../presentation/patrimonios_controller.dart';

enum AjusteDiretoFase {
  /// Nenhum patrimônio carregado ainda — mostra a busca manual por
  /// tombamento.
  buscando,

  /// Busca por tombamento em andamento.
  carregando,

  /// Patrimônio resolvido — formulário de ajuste disponível.
  carregado,
}

class AjusteDiretoState {
  const AjusteDiretoState({
    this.fase = AjusteDiretoFase.buscando,
    this.erroBusca,
    this.candidatosAmbiguos = const [],
    this.patrimonio,
    this.setorSelecionadoId,
    this.localizacaoSelecionadaId,
    this.observacao = '',
    this.executando = false,
    this.erroExecucao,
    this.sucessoRecente = false,
  });

  final AjusteDiretoFase fase;

  /// Mensagem amigável quando a busca termina sem resolver um patrimônio
  /// único (não encontrado/código inválido/acesso insuficiente/falha de
  /// consulta) — ver [ScannerResultadoTipo].
  final String? erroBusca;

  /// Mais de um patrimônio corresponde ao termo buscado — nunca escolhido
  /// automaticamente (mesma regra de [ScannerResultadoTipo.ambiguo]).
  final List<PatrimonioDetalhe> candidatosAmbiguos;

  final PatrimonioDetalhe? patrimonio;
  final String? setorSelecionadoId;

  /// `null` é um valor válido e distinto de "ainda não escolhido": tanto o
  /// estado inicial (igual à localização atual do patrimônio) quanto a
  /// opção explícita "Não informada" usam `null` — a UI nunca precisa
  /// diferenciar os dois, porque o efeito de enviar é o mesmo (limpar).
  final String? localizacaoSelecionadaId;

  final String observacao;

  /// Proteção contra duplo clique — `true` do início de
  /// [AjusteDiretoController.confirmarAjuste] até a resposta do servidor.
  final bool executando;

  final String? erroExecucao;

  /// `true` só imediatamente após [AjusteDiretoController.confirmarAjuste]
  /// concluir com sucesso — qualquer nova seleção/observação do usuário
  /// volta para `false` (ver os métodos de seleção, que nunca repassam este
  /// campo).
  final bool sucessoRecente;
}

final ajusteDiretoControllerProvider =
    NotifierProvider<AjusteDiretoController, AjusteDiretoState>(
      AjusteDiretoController.new,
    );

/// Ajuste DIRETO (ADMIN) de gerência/localização de um patrimônio — efeito
/// IMEDIATO, SEM o fluxo de movimentação/transferência/aceite/SEI e SEM
/// justificativa obrigatória (ver `ajustar_patrimonio_admin`). A auditoria
/// automática no servidor (`patrimonio_ajustes_diretos`) nunca é
/// responsabilidade deste controller. A autorização real
/// (`patrimonio.ajuste_direto`, ADMIN-only) também é sempre do servidor —
/// este controller/página só oferece a mesma checagem como primeira camada
/// de UX (ver os pontos de entrada: `patrimonio_detail_page.dart` e
/// `patrimonio_scanner_page.dart`).
class AjusteDiretoController extends Notifier<AjusteDiretoState> {
  @override
  AjusteDiretoState build() => const AjusteDiretoState();

  /// Usado quando a tela já chega com o patrimônio resolvido (botão da
  /// tela de detalhe ou opção pós-leitura do scanner) — nunca busca de novo
  /// pelo tombamento.
  void carregarPreCarregado(PatrimonioDetalhe detalhe) {
    state = AjusteDiretoState(
      fase: AjusteDiretoFase.carregado,
      patrimonio: detalhe,
      setorSelecionadoId: detalhe.patrimonio.setorAtualId,
      localizacaoSelecionadaId: detalhe.patrimonio.localizacaoAtualId,
    );
  }

  /// Busca manual por tombamento ATUAL ou ANTERIOR — reaproveita
  /// [resolverCodigoEscaneado] (mesma função usada pelo leitor de câmera de
  /// patrimônio), nunca uma segunda implementação de busca.
  Future<void> buscarPorTombamento(String termo) async {
    final codigo = termo.trim();
    if (codigo.isEmpty || state.fase == AjusteDiretoFase.carregando) return;

    state = const AjusteDiretoState(fase: AjusteDiretoFase.carregando);
    final repositorio = ref.read(patrimonioRepositoryProvider);
    final resultado = await resolverCodigoEscaneado(repositorio, codigo);

    switch (resultado.tipo) {
      case ScannerResultadoTipo.encontradoAtual:
      case ScannerResultadoTipo.encontradoAnterior:
        carregarPreCarregado(resultado.encontrados.single);
      case ScannerResultadoTipo.ambiguo:
        state = AjusteDiretoState(
          fase: AjusteDiretoFase.buscando,
          candidatosAmbiguos: resultado.encontrados,
        );
      case ScannerResultadoTipo.naoEncontrado:
        state = AjusteDiretoState(
          fase: AjusteDiretoFase.buscando,
          erroBusca: 'Nenhum patrimônio encontrado para "$codigo".',
        );
      case ScannerResultadoTipo.codigoInvalido:
        state = const AjusteDiretoState(
          fase: AjusteDiretoFase.buscando,
          erroBusca: 'Código inválido (vazio ou só zeros).',
        );
      case ScannerResultadoTipo.acessoInsuficiente:
        state = const AjusteDiretoState(
          fase: AjusteDiretoFase.buscando,
          erroBusca: 'Você não tem permissão para consultar este patrimônio.',
        );
      case ScannerResultadoTipo.falhaConsulta:
        state = const AjusteDiretoState(
          fase: AjusteDiretoFase.buscando,
          erroBusca: 'Não foi possível consultar agora. Tente novamente.',
        );
    }
  }

  void selecionarCandidato(PatrimonioDetalhe detalhe) =>
      carregarPreCarregado(detalhe);

  /// Descarta a busca/patrimônio atual (ex.: "Buscar outro patrimônio") —
  /// volta para [AjusteDiretoFase.buscando] sem nenhum resquício do
  /// anterior. Sem efeito durante uma execução em andamento.
  void reiniciarBusca() {
    if (state.executando) return;
    state = const AjusteDiretoState();
  }

  /// Trocar o setor limpa a localização escolhida — mesma UX já usada em
  /// `patrimonio_form_page.dart`/retificação cadastral (nunca mostra/envia
  /// uma localização de outra gerência).
  void selecionarSetor(String? setorId) {
    if (state.fase != AjusteDiretoFase.carregado || state.executando) return;
    state = AjusteDiretoState(
      fase: state.fase,
      patrimonio: state.patrimonio,
      setorSelecionadoId: setorId,
      observacao: state.observacao,
    );
  }

  void selecionarLocalizacao(String? localizacaoId) {
    if (state.fase != AjusteDiretoFase.carregado || state.executando) return;
    state = AjusteDiretoState(
      fase: state.fase,
      patrimonio: state.patrimonio,
      setorSelecionadoId: state.setorSelecionadoId,
      localizacaoSelecionadaId: localizacaoId,
      observacao: state.observacao,
    );
  }

  void definirObservacao(String valor) {
    if (state.fase != AjusteDiretoFase.carregado || state.executando) return;
    state = AjusteDiretoState(
      fase: state.fase,
      patrimonio: state.patrimonio,
      setorSelecionadoId: state.setorSelecionadoId,
      localizacaoSelecionadaId: state.localizacaoSelecionadaId,
      observacao: valor,
    );
  }

  /// Confirma o ajuste — proteção contra duplo clique
  /// ([AjusteDiretoState.executando]), dupla trava de permissão (perfil
  /// ADMIN E a permissão granular `patrimonio.ajuste_direto` — defesa em
  /// profundidade contra qualquer chamada direta ao controller que
  /// contorne a UI, mesmo de um GESTOR/CONSULTA com a permissão concedida
  /// por override individual) e revalidação, no CLIENTE, de que a
  /// localização escolhida ainda pertence ao setor escolhido (defesa em
  /// profundidade: o dropdown já só lista localizações do setor
  /// selecionado, mas a lista pode ter mudado entre a seleção e o envio).
  /// A RPC no servidor continua sendo a autoridade real.
  Future<void> confirmarAjuste() async {
    final atual = state.patrimonio;
    final setorId = state.setorSelecionadoId;
    if (state.executando || atual == null || setorId == null) return;

    // Checagem SÍNCRONA (nunca um `await` aqui) — precisa vir antes da
    // gravação de `executando: true` abaixo sem introduzir uma pausa
    // assíncrona entre o guard de duplo clique e essa gravação. Mesmo
    // efeito fail-closed de `HasPermissionX.hasPermission`: enquanto a
    // permissão ainda carrega (ou falhou), `.value` é `null` e o ajuste é
    // bloqueado.
    final perfil = ref.read(authControllerProvider).value?.profile?.perfil;
    final temPermissao =
        ref
            .read(currentPermissionsControllerProvider)
            .value
            ?.hasPermission('patrimonio.ajuste_direto') ??
        false;
    if (perfil != ProfilePerfil.admin || !temPermissao) return;

    final localizacaoId = state.localizacaoSelecionadaId;

    // `executando: true` é gravado de forma SÍNCRONA, ANTES de qualquer
    // `await` (inclusive o da validação de localização abaixo) — uma
    // segunda chamada concorrente (duplo clique) precisa ver esta trava
    // imediatamente, nunca só depois de uma pausa assíncrona.
    state = AjusteDiretoState(
      fase: state.fase,
      patrimonio: atual,
      setorSelecionadoId: setorId,
      localizacaoSelecionadaId: localizacaoId,
      observacao: state.observacao,
      executando: true,
    );

    if (localizacaoId != null) {
      final localizacoes = await ref.read(
        localizacoesAtivasPorSetorProvider(setorId).future,
      );
      if (!localizacoes.any((l) => l.id == localizacaoId)) {
        state = AjusteDiretoState(
          fase: state.fase,
          patrimonio: atual,
          setorSelecionadoId: setorId,
          observacao: state.observacao,
          erroExecucao:
              'A localização selecionada não pertence mais ao setor '
              'escolhido. Selecione novamente.',
        );
        return;
      }
    }

    try {
      final repositorio = ref.read(patrimonioRepositoryProvider);
      final observacao = state.observacao.trim();
      final atualizado = await repositorio.ajustarPatrimonioAdmin(
        patrimonioId: atual.patrimonio.id,
        setorDestinoId: setorId,
        localizacaoDestinoId: localizacaoId,
        observacao: observacao.isEmpty ? null : observacao,
      );

      String? novoSetorNome;
      String? novoSetorSigla;
      final setores = await ref.read(
        setoresAtivosParaPatrimonioProvider.future,
      );
      for (final setor in setores) {
        if (setor.id == setorId) {
          novoSetorNome = setor.nome;
          novoSetorSigla = setor.sigla;
          break;
        }
      }

      String? novaLocalizacaoNome;
      if (localizacaoId != null) {
        final localizacoes = await ref.read(
          localizacoesAtivasPorSetorProvider(setorId).future,
        );
        for (final localizacao in localizacoes) {
          if (localizacao.id == localizacaoId) {
            novaLocalizacaoNome = localizacao.nome;
            break;
          }
        }
      }

      final novoDetalhe = PatrimonioDetalhe(
        patrimonio: atualizado,
        tipoNome: atual.tipoNome,
        setorNome: novoSetorNome ?? atual.setorNome,
        setorSigla: novoSetorSigla,
        localizacaoNome: localizacaoId == null ? null : novaLocalizacaoNome,
        criadoPorNome: atual.criadoPorNome,
      );

      state = AjusteDiretoState(
        fase: AjusteDiretoFase.carregado,
        patrimonio: novoDetalhe,
        setorSelecionadoId: setorId,
        localizacaoSelecionadaId: localizacaoId,
        sucessoRecente: true,
      );

      // Mesmo padrão de `confirmarImportacao()`/outros fluxos de escrita:
      // invalida o detalhe (quem voltar para a tela de detalhe vê os dados
      // novos) e a listagem (nunca deixa a página de Patrimônios com o
      // setor/localização antigo em cache).
      ref.invalidate(patrimonioDetalheProvider(atualizado.id));
      ref.invalidate(patrimoniosControllerProvider);
    } catch (e) {
      state = AjusteDiretoState(
        fase: AjusteDiretoFase.carregado,
        patrimonio: atual,
        setorSelecionadoId: setorId,
        localizacaoSelecionadaId: localizacaoId,
        observacao: state.observacao,
        erroExecucao: e is AppException
            ? e.message
            : 'Não foi possível ajustar o patrimônio. Tente novamente.',
      );
    }
  }
}
