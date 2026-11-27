import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../presentation/widgets/inventario_comuns.dart';
import '../domain/conferencia_models.dart';

AppStatusKind tipoDoEstadoLeitura(EstadoLeitura e) => switch (e) {
  EstadoLeitura.confirmada || EstadoLeitura.duplicada => AppStatusKind.success,
  EstadoLeitura.requerAtencao => AppStatusKind.error,
  EstadoLeitura.aguardandoEnvio || EstadoLeitura.enviando => AppStatusKind.info,
  EstadoLeitura.reservada => AppStatusKind.warning,
  EstadoLeitura.evidenciaPosterior || EstadoLeitura.descartada => AppStatusKind.neutral,
};

class EstadoLeituraChip extends StatelessWidget {
  const EstadoLeituraChip(this.estado, {super.key});
  final EstadoLeitura estado;
  @override
  Widget build(BuildContext context) => StatusChip(label: estado.rotulo, kind: tipoDoEstadoLeitura(estado));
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
  const ContagemPainel({super.key, required this.contagem});
  final ContagemSessao contagem;

  @override
  Widget build(BuildContext context) {
    final c = contagem;
    Widget item(String rotulo, int v, {Key? key, AppStatusKind? kind}) => Padding(
      padding: const EdgeInsets.only(right: AppSpacing.md),
      child: Column(
        key: key,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$v', style: AppTypography.metric(context)),
          Text(rotulo, style: AppTypography.caption(context)),
        ],
      ),
    );
    return Wrap(
      runSpacing: AppSpacing.sm,
      children: [
        item('Leituras da sessão', c.total, key: const Key('cnt-total')),
        item('Confirmadas pelo servidor', c.confirmadas, key: const Key('cnt-confirmadas')),
        item('Reservadas', c.reservadas, key: const Key('cnt-reservadas')),
        item('Pendentes de sincronização', c.pendentesSincronizacao, key: const Key('cnt-pendentes')),
        if (c.requerAtencao > 0) item('Requer atenção', c.requerAtencao, key: const Key('cnt-atencao')),
        if (c.divergencias > 0) item('Com divergência', c.divergencias, key: const Key('cnt-divergencias')),
        if (c.evidenciasPosteriores > 0) item('Evidências posteriores', c.evidenciasPosteriores, key: const Key('cnt-evidencias')),
      ],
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
