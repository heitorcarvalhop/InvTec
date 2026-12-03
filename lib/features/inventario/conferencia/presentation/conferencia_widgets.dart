import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../../../core/widgets/texto_atomico.dart';
import '../../presentation/widgets/inventario_comuns.dart';
import '../domain/conferencia_models.dart';

AppStatusKind tipoDoEstadoLeitura(EstadoLeitura e) => switch (e) {
  EstadoLeitura.confirmada || EstadoLeitura.duplicada => AppStatusKind.success,
  EstadoLeitura.requerAtencao => AppStatusKind.error,
  EstadoLeitura.aguardandoEnvio || EstadoLeitura.enviando => AppStatusKind.info,
  EstadoLeitura.reservada => AppStatusKind.warning,
  EstadoLeitura.evidenciaPosterior || EstadoLeitura.descartada => AppStatusKind.neutral,
};

/// Ícone de cada estado: cor + ícone + TEXTO, nunca só a cor.
IconData iconeDoEstadoLeitura(EstadoLeitura e) => switch (e) {
  EstadoLeitura.reservada => Icons.bookmark_border,
  EstadoLeitura.aguardandoEnvio => Icons.cloud_upload_outlined,
  EstadoLeitura.enviando => Icons.sync,
  EstadoLeitura.confirmada => Icons.cloud_done_outlined,
  EstadoLeitura.duplicada => Icons.content_copy_outlined,
  EstadoLeitura.requerAtencao => Icons.error_outline,
  EstadoLeitura.evidenciaPosterior => Icons.history_toggle_off,
  EstadoLeitura.descartada => Icons.delete_outline,
};

class EstadoLeituraChip extends StatelessWidget {
  const EstadoLeituraChip(this.estado, {super.key});
  final EstadoLeitura estado;
  @override
  Widget build(BuildContext context) =>
      StatusChip(label: estado.rotulo, kind: tipoDoEstadoLeitura(estado), icon: iconeDoEstadoLeitura(estado));
}

/// Cor/ícone do RESULTADO devolvido pelo servidor (nunca antes da aceitação).
AppStatusKind tipoDoResultado(String? r) => switch (r) {
  'ENCONTRADO' => AppStatusKind.success,
  'DIVERGENTE_LOCALIZACAO' || 'FORA_DO_ESCOPO' => AppStatusKind.warning,
  'OUTRA_GERENCIA' => AppStatusKind.info,
  'NAO_IDENTIFICADO' => AppStatusKind.error,
  _ => AppStatusKind.neutral,
};

/// Painel de contagens da sessão: separa o que é OFICIAL (aceito pelo
/// servidor) do que só existe no aparelho.
class ContagemPainel extends StatelessWidget {
  const ContagemPainel({super.key, required this.contagem, this.compacta = false});
  final ContagemSessao contagem;

  /// Faixa de "pílulas" (ícone + número + rótulo curto) em vez da grade de blocos: ocupa poucas
  /// linhas e deixa a lista de leituras aparecer já na primeira tela do celular.
  final bool compacta;

  @override
  Widget build(BuildContext context) {
    final c = contagem;
    if (compacta) {
      final pilulas = <(String, String, int, Key, AppStatusKind, IconData)>[
        ('Leituras da sessão', 'Leituras', c.total, const Key('cnt-total'), AppStatusKind.neutral, Icons.qr_code_2),
        ('Confirmadas pelo servidor', 'Confirmadas', c.confirmadas, const Key('cnt-confirmadas'), AppStatusKind.success, Icons.cloud_done_outlined),
        ('Reservadas', 'Reservadas', c.reservadas, const Key('cnt-reservadas'), AppStatusKind.warning, Icons.bookmark_border),
        ('Pendentes de sincronização', 'Pendentes', c.pendentesSincronizacao, const Key('cnt-pendentes'), AppStatusKind.info, Icons.cloud_upload_outlined),
        if (c.requerAtencao > 0) ('Requer atenção', 'Atenção', c.requerAtencao, const Key('cnt-atencao'), AppStatusKind.error, Icons.error_outline),
        if (c.divergencias > 0) ('Com divergência', 'Divergências', c.divergencias, const Key('cnt-divergencias'), AppStatusKind.warning, Icons.warning_amber_outlined),
        if (c.evidenciasPosteriores > 0) ('Evidências posteriores', 'Evid. posteriores', c.evidenciasPosteriores, const Key('cnt-evidencias'), AppStatusKind.neutral, Icons.history_toggle_off),
      ];
      return Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: [
          for (final (completo, curto, valor, chave, kind, icone) in pilulas)
            _PilulaContagem(key: chave, rotuloCompleto: completo, rotulo: curto, valor: valor, kind: kind, icone: icone),
        ],
      );
    }
    final itens = <(String, int, Key, AppStatusKind, IconData)>[
      ('Leituras da sessão', c.total, const Key('cnt-total'), AppStatusKind.neutral, Icons.qr_code_2),
      ('Confirmadas pelo servidor', c.confirmadas, const Key('cnt-confirmadas'), AppStatusKind.success, Icons.cloud_done_outlined),
      ('Reservadas', c.reservadas, const Key('cnt-reservadas'), AppStatusKind.warning, Icons.bookmark_border),
      ('Pendentes de sincronização', c.pendentesSincronizacao, const Key('cnt-pendentes'), AppStatusKind.info, Icons.cloud_upload_outlined),
      if (c.requerAtencao > 0) ('Requer atenção', c.requerAtencao, const Key('cnt-atencao'), AppStatusKind.error, Icons.error_outline),
      if (c.divergencias > 0) ('Com divergência', c.divergencias, const Key('cnt-divergencias'), AppStatusKind.warning, Icons.warning_amber_outlined),
      if (c.evidenciasPosteriores > 0) ('Evidências posteriores', c.evidenciasPosteriores, const Key('cnt-evidencias'), AppStatusKind.neutral, Icons.history_toggle_off),
    ];
    // Grade de blocos de largura igual (2 colunas no celular, 1 com fonte muito
    // ampliada): número à esquerda do rótulo, sem rótulos soltos e sem
    // "buracos" de larguras diferentes. Cada bloco leva ícone, número e texto.
    return LayoutBuilder(
      builder: (context, box) {
        final escala = MediaQuery.textScalerOf(context).scale(1);
        final colunas = (box.maxWidth < 240 || (escala >= 1.4 && box.maxWidth < 420)) ? 1 : (box.maxWidth < 560 ? 2 : 4);
        const gap = AppSpacing.sm;
        final largura = (box.maxWidth - gap * (colunas - 1)) / colunas;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (rotulo, valor, chave, kind, icone) in itens)
              SizedBox(
                width: largura,
                child: _BlocoContagem(key: chave, rotulo: rotulo, valor: valor, kind: kind, icone: icone),
              ),
          ],
        );
      },
    );
  }
}

/// Contagem em formato de pílula: `[ícone] 12 Reservadas`, numa linha só (o número nunca quebra).
class _PilulaContagem extends StatelessWidget {
  const _PilulaContagem({super.key, required this.rotuloCompleto, required this.rotulo, required this.valor, required this.kind, required this.icone});
  final String rotuloCompleto;
  final String rotulo;
  final int valor;
  final AppStatusKind kind;
  final IconData icone;

  @override
  Widget build(BuildContext context) {
    final cores = Theme.of(context).statusColors;
    final tema = Theme.of(context);
    final (bg, fg) = switch (kind) {
      AppStatusKind.success => (cores.successBackground, cores.successForeground),
      AppStatusKind.warning => (cores.warningBackground, cores.warningForeground),
      AppStatusKind.error => (cores.errorBackground, cores.errorForeground),
      AppStatusKind.info => (cores.infoBackground, cores.infoForeground),
      AppStatusKind.neutral => (cores.neutralBackground, cores.neutralForeground),
    };
    return Semantics(
      container: true,
      label: '$rotuloCompleto: $valor',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.smd, vertical: AppSpacing.xs + 2),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(AppRadius.lg)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icone, size: 16, color: fg),
            const SizedBox(width: AppSpacing.xs),
            Text('$valor', style: tema.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: fg), maxLines: 1, softWrap: false),
            const SizedBox(width: AppSpacing.xs),
            Text(rotulo, style: tema.textTheme.bodySmall?.copyWith(color: fg), maxLines: 1, softWrap: false),
          ],
        ),
      ),
    );
  }
}

class _BlocoContagem extends StatelessWidget {
  const _BlocoContagem({super.key, required this.rotulo, required this.valor, required this.kind, required this.icone});
  final String rotulo;
  final int valor;
  final AppStatusKind kind;
  final IconData icone;

  @override
  Widget build(BuildContext context) {
    final cores = Theme.of(context).statusColors;
    final (bg, fg) = switch (kind) {
      AppStatusKind.success => (cores.successBackground, cores.successForeground),
      AppStatusKind.warning => (cores.warningBackground, cores.warningForeground),
      AppStatusKind.error => (cores.errorBackground, cores.errorForeground),
      AppStatusKind.info => (cores.infoBackground, cores.infoForeground),
      AppStatusKind.neutral => (cores.neutralBackground, cores.neutralForeground),
    };
    return Semantics(
      container: true,
      label: '$rotulo: $valor',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: AppSpacing.sm),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: Theme.of(context).surfaceColors.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(AppRadius.sm)),
              alignment: Alignment.center,
              child: Icon(icone, size: 16, color: fg),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextoAtomico('$valor', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                  Text(rotulo, style: Theme.of(context).textTheme.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Como a leitura foi conferida contra o CADASTRO no aparelho (`null` = não informado).
String? rotuloVerificacao(String? v) => switch (v) {
  'VERIFICADA' => 'Cadastro: patrimônio localizado',
  'PENDENTE_VERIFICACAO' => 'Pendente de verificação (sem conexão ao ler)',
  'NAO_LOCALIZADA' => 'Não localizada no cadastro (registrada por decisão do usuário)',
  _ => null,
};

/// Cartão de UMA leitura da lista da conferência. Hierarquia:
/// 1) tombamento (linha própria, íntegro) + estado; 2) data/hora (linha
/// própria, íntegra); 3) detalhes; 4) ações com alvos de toque de 48 dp.
/// Em largura estreita (ou fonte ampliada) o estado desce para uma linha
/// própria em vez de disputar espaço com o tombamento.
class LeituraTile extends StatelessWidget {
  const LeituraTile({
    super.key,
    required this.leitura,
    required this.selecionada,
    this.onSelecionar,
    this.onEditar,
    this.onRemover,
    this.onConfirmarEnvio,
  });

  final LeituraLocal leitura;
  final bool selecionada;

  /// Só para leitura RETIDA para revisão e com tombamento válido: decisão humana de enviar mesmo assim.
  final VoidCallback? onConfirmarEnvio;

  /// `null` quando a leitura não é selecionável (já no servidor).
  final ValueChanged<bool>? onSelecionar;
  final VoidCallback? onEditar;
  final VoidCallback? onRemover;

  @override
  Widget build(BuildContext context) {
    final l = leitura;
    final tema = Theme.of(context);
    final detalhes = <String>[
      if (l.retidaParaRevisao) 'REQUER REVISÃO: ${l.retidaMotivo == 'DUPLICADA_NA_SESSAO' ? 'repetida nesta sessão' : 'tombamento inválido'} — não será enviada sem sua decisão.',
      if (rotuloVerificacao(l.verificacao) != null) rotuloVerificacao(l.verificacao)!,
      if (l.reconferencia) 'Reconferência deliberada',
      if (l.origem == 'OCR') 'Origem: número impresso (OCR)',
      if (l.resultado != null) rotulosResultadoServidor[l.resultado] ?? l.resultado!,
      if (l.estadoConservacao != null) 'Conservação: ${rotulosConservacao[l.estadoConservacao]}',
      if (l.observacao != null) 'Obs.: ${l.observacao}',
      if (l.versaoDefasada) 'Escopo defasado',
      if (l.conflito) 'CONFLITO entre conferências',
      if (l.tentativas > 0 && !l.estado.noServidor) 'Tentativas: ${l.tentativas}',
    ];
    final acoes = <Widget>[
      if (onConfirmarEnvio != null)
        TextButton.icon(
          key: Key('enviar-mesmo-assim-${l.id}'),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          icon: const Icon(Icons.send_outlined),
          label: const Text('Enviar mesmo assim'),
          onPressed: onConfirmarEnvio,
        ),
      if (onEditar != null)
        IconButton(
          key: Key('editar-${l.id}'),
          tooltip: 'Editar observação',
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const Icon(Icons.edit_outlined),
          onPressed: onEditar,
        ),
      if (onRemover != null)
        IconButton(
          key: Key('remover-${l.id}'),
          tooltip: 'Remover (não enviada)',
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const Icon(Icons.delete_outline),
          onPressed: onRemover,
        ),
    ];

    return Card(
      key: Key('leitura-${l.id}'),
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      color: selecionada ? tema.colorScheme.primaryContainer.withValues(alpha: 0.35) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.xs, AppSpacing.xs, AppSpacing.smd, AppSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 48,
              height: 48,
              child: onSelecionar != null
                  ? Checkbox(
                      key: Key('sel-${l.id}'),
                      value: selecionada,
                      semanticLabel: 'Selecionar leitura ${l.tombamento}',
                      onChanged: (v) => onSelecionar!(v == true),
                    )
                  : Icon(Icons.check_circle_outline, semanticLabel: 'Leitura já no servidor', color: tema.colorScheme.onSurfaceVariant),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final escala = MediaQuery.textScalerOf(context).scale(1);
                  final empilhar = box.maxWidth < 250 || (escala >= 1.3 && box.maxWidth < 330);
                  final tombamento = TextoAtomico(
                    l.tombamento,
                    style: tema.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    semanticsLabel: 'Tombamento ${l.tombamento}',
                  );
                  return Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.sm),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (empilhar) ...[
                          tombamento,
                          const SizedBox(height: AppSpacing.xs),
                          Align(alignment: Alignment.centerLeft, child: EstadoLeituraChip(l.estado)),
                        ] else
                          Row(
                            children: [
                              Expanded(child: tombamento),
                              const SizedBox(width: AppSpacing.sm),
                              Flexible(flex: 0, child: EstadoLeituraChip(l.estado)),
                            ],
                          ),
                        const SizedBox(height: AppSpacing.xs),
                        TextoAtomico(formatarDataHora(l.lidoEm), style: AppTypography.auxiliary(context)),
                        for (final d in detalhes)
                          Padding(padding: const EdgeInsets.only(top: 2), child: Text(d, style: tema.textTheme.bodySmall)),
                        if (l.ultimoErro != null)
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.xs),
                            child: Text(l.ultimoErro!, style: tema.textTheme.bodySmall?.copyWith(color: tema.colorScheme.error)),
                          ),
                        if (acoes.isNotEmpty)
                          Align(alignment: Alignment.centerRight, child: Row(mainAxisSize: MainAxisSize.min, children: acoes))
                        else
                          const SizedBox(height: AppSpacing.sm),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Cartão do ÚLTIMO patrimônio identificado.
class UltimaLeituraCard extends StatelessWidget {
  const UltimaLeituraCard({super.key, required this.leitura, required this.localSessao, this.onRegistrarNovamente});
  final LeituraLocal leitura;
  final String? localSessao;
  final VoidCallback? onRegistrarNovamente;

  @override
  Widget build(BuildContext context) {
    final l = leitura;
    final avisos = <String>[
      if (l.conflito) 'Conflito entre conferências: observações diferentes do mesmo bem. Revisão necessária.',
      if (l.versaoDefasada) 'O escopo da campanha foi revisado depois que você começou. A leitura foi validada pela versão atual.',
      if (l.resultado == 'DIVERGENTE_LOCALIZACAO') 'Contado como encontrado, com divergência pendente de revisão (nada foi alterado no cadastro).',
      if (l.resultado == 'OUTRA_GERENCIA') 'Bem de outra gerência: registrado como ocorrência, não conta no escopo.',
      if (l.resultado == 'FORA_DO_ESCOPO') 'Bem da gerência fora dos critérios da campanha: registrado como ocorrência.',
      if (l.resultado == 'NAO_IDENTIFICADO') 'Tombamento não identificado: registrado para tratamento posterior.',
      if (l.estado == EstadoLeitura.evidenciaPosterior) 'Campanha já encerrada: preservada como evidência posterior, sem alterar o resultado.',
      if (l.estado == EstadoLeitura.requerAtencao && l.ultimoErro != null) l.ultimoErro!,
    ];
    return Card(
      key: const Key('ultima-leitura'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(child: Text(l.tombamento, style: AppTypography.cardTitle(context))),
              EstadoLeituraChip(l.estado),
            ]),
            const SizedBox(height: AppSpacing.xs),
            if (l.infoNome != null) Dado('Equipamento', l.infoNome!),
            if (l.infoGerencia != null) Dado('Gerência cadastrada', l.infoGerencia!),
            if (l.infoLocalizacao != null) Dado('Localização cadastrada', l.infoLocalizacao!),
            if (l.infoNome == null) const Text('Informações cadastrais indisponíveis neste momento (o servidor decide o resultado).'),
            Dado('Localização informada na sessão', localSessao ?? 'não informada'),
            if (l.resultado != null) ...[
              const SizedBox(height: AppSpacing.xs),
              StatusChip(label: rotulosResultadoServidor[l.resultado] ?? l.resultado!, kind: tipoDoResultado(l.resultado)),
            ] else
              const Padding(
                padding: EdgeInsets.only(top: AppSpacing.xs),
                child: Text('Resultado oficial: ainda não confirmado pelo servidor.'),
              ),
            for (final a in avisos)
              Padding(padding: const EdgeInsets.only(top: AppSpacing.xs), child: AvisoBox(a, kind: AppStatusKind.warning, icone: Icons.warning_amber_outlined)),
            if (onRegistrarNovamente != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const Key('btn-registrar-novamente'),
                  icon: const Icon(Icons.replay),
                  label: const Text('Registrar nova conferência deste bem'),
                  onPressed: onRegistrarNovamente,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Coleta a avaliação de conservação (política da campanha). Devolve
/// (estado, justificativa) ou `null` se cancelado.
Future<(String, String?)?> pedirConservacao(
  BuildContext context, {
  required String politica,
  String? estadoInicial,
}) {
  return showDialog<(String, String?)>(
    context: context,
    builder: (_) => _ConservacaoDialog(politica: politica, estadoInicial: estadoInicial),
  );
}

class _ConservacaoDialog extends StatefulWidget {
  const _ConservacaoDialog({required this.politica, this.estadoInicial});
  final String politica;
  final String? estadoInicial;
  @override
  State<_ConservacaoDialog> createState() => _ConservacaoDialogState();
}

class _ConservacaoDialogState extends State<_ConservacaoDialog> {
  late String? _estado = widget.estadoInicial;
  final _just = TextEditingController();
  @override
  void dispose() {
    _just.dispose();
    super.dispose();
  }

  bool get _ok {
    if (_estado == null) return false;
    if (_estado == 'NAO_AVALIADO') {
      if (widget.politica == 'OBRIGATORIA') return false;
      if (widget.politica == 'NAO_AVALIADO_COM_JUSTIFICATIVA') return _just.text.trim().length >= 5;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final permiteNaoAvaliado = widget.politica != 'OBRIGATORIA';
    return AlertDialog(
      title: const Text('Estado de conservação'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            AvisoBox(
              widget.politica == 'OBRIGATORIA'
                  ? 'A campanha exige a avaliação. A classificação é só uma observação: não altera o cadastro nem gera baixa.'
                  : 'Avaliação da campanha. A classificação é só uma observação: não altera o cadastro nem gera baixa.',
            ),
            RadioGroup<String>(
              groupValue: _estado,
              onChanged: (v) => setState(() => _estado = v),
              child: Column(children: [
                for (final e in rotulosConservacao.entries)
                  if (e.key != 'NAO_AVALIADO' || permiteNaoAvaliado)
                    RadioListTile<String>(key: Key('cons-${e.key}'), dense: true, value: e.key, title: Text(e.value)),
              ]),
            ),
            if (_estado == 'NAO_AVALIADO' && widget.politica == 'NAO_AVALIADO_COM_JUSTIFICATIVA')
              TextField(
                key: const Key('cons-justificativa'),
                controller: _just,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Justificativa (mín. 5 caracteres)'),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          key: const Key('btn-cons-ok'),
          onPressed: _ok ? () => Navigator.pop(context, (_estado!, _just.text.trim().isEmpty ? null : _just.text.trim())) : null,
          child: const Text('Confirmar'),
        ),
      ],
    );
  }
}
