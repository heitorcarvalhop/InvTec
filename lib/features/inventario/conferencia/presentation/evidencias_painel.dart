import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/status_chip.dart';
import '../../presentation/widgets/inventario_comuns.dart';
import '../data/conferencia_store.dart';
import '../domain/conferencia_models.dart';
import '../domain/evidencia_models.dart';
import '../domain/evidencia_servico.dart';
import 'conferencia_providers.dart';

AppStatusKind _tipo(EstadoEvidencia e) => switch (e) {
  EstadoEvidencia.confirmada => AppStatusKind.success,
  EstadoEvidencia.requerAtencao => AppStatusKind.error,
  EstadoEvidencia.arquivoEnviado => AppStatusKind.warning,
  _ => AppStatusKind.info,
};

/// Fotografias de UMA leitura: capturar/selecionar, miniaturas, estado de envio,
/// política da campanha e justificativa de ausência. Uma foto obrigatória só é
/// "cumprida" depois que o SERVIDOR confirma o registro.
class EvidenciasPainel extends ConsumerStatefulWidget {
  const EvidenciasPainel({
    super.key,
    required this.sessao,
    required this.leitura,
    required this.servico,
    required this.store,
    required this.evidencias,
    required this.onMudou,
  });
  final SessaoLocal sessao;
  final LeituraLocal leitura;
  final EvidenciaServico servico;
  final ConferenciaStore store;
  final List<EvidenciaLocal> evidencias;
  final VoidCallback onMudou;

  @override
  ConsumerState<EvidenciasPainel> createState() => _EvidenciasPainelState();
}

class _EvidenciasPainelState extends ConsumerState<EvidenciasPainel> {
  bool _ocupado = false;

  Future<void> _adicionar(String tipo, {required bool camera}) async {
    final seletor = ref.read(seletorImagemProvider);
    setState(() => _ocupado = true);
    try {
      final bytes = camera ? await seletor.capturar() : await seletor.escolherArquivo();
      if (bytes == null) return;
      await widget.servico.adicionar(
        sessaoId: widget.sessao.id,
        leituraId: widget.leitura.id,
        tipo: tipo,
        original: bytes,
      );
      widget.onMudou();
    } on AppException catch (e) {
      _msg(e.message);
    } catch (_) {
      _msg('Não foi possível adicionar a foto.');
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  void _msg(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _justificar() async {
    final c = TextEditingController();
    final texto = await showDialog<String>(
      context: context,
      builder: (_) => _JustificativaFotoDialog(),
    );
    c.dispose();
    if (texto == null || !mounted) return;
    try {
      await widget.servico.justificarAusencia(widget.leitura.id, texto);
      _msg('Justificativa enviada para revisão administrativa. A foto continua pendente até a análise.');
    } on AppException catch (e) {
      _msg(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.leitura;
    final minhas = widget.evidencias.where((e) => e.leituraId == l.id).toList();
    final confirmadas = minhas.where((e) => e.estado == EstadoEvidencia.confirmada).length;
    final exige = leituraExigeFoto(widget.sessao.politicaFotos, l);
    final cheio = minhas.length >= maxEvidenciasPorLeitura;
    final camera = ref.read(seletorImagemProvider).temCamera;
    return SecaoCard(
      titulo: 'Fotografias desta leitura (${minhas.length}/$maxEvidenciasPorLeitura)',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (exige)
          AvisoBox(
            confirmadas > 0
                ? 'Foto exigida pela campanha: cumprida (confirmada pelo servidor).'
                : 'Foto EXIGIDA pela campanha: ainda não cumprida. Só vale depois que o servidor confirmar o registro.',
            kind: confirmadas > 0 ? AppStatusKind.success : AppStatusKind.warning,
            icone: confirmadas > 0 ? Icons.check_circle_outline : Icons.photo_camera_outlined,
          )
        else if (widget.sessao.politicaFotos != 'OPCIONAIS')
          const AvisoBox('Pela política da campanha, esta leitura só exige foto se houver divergência ou conservação ruim.'),
        const SizedBox(height: AppSpacing.xs),
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
          for (final t in tiposEvidencia.entries)
            if (camera)
              OutlinedButton.icon(
                key: Key('foto-cam-${t.key}'),
                icon: const Icon(Icons.photo_camera_outlined),
                label: Text(t.value),
                onPressed: (_ocupado || cheio) ? null : () => _adicionar(t.key, camera: true),
              ),
          OutlinedButton.icon(
            key: const Key('foto-arquivo'),
            icon: const Icon(Icons.image_outlined),
            label: const Text('Escolher imagem…'),
            onPressed: (_ocupado || cheio) ? null : () => _adicionar('OUTRA', camera: false),
          ),
        ]),
        if (cheio) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Limite de fotografias atingido.')),
        for (final e in minhas)
          ListTile(
            key: Key('evidencia-${e.id}'),
            contentPadding: EdgeInsets.zero,
            leading: SizedBox(width: 56, height: 56, child: _Miniatura(store: widget.store, evidencia: e)),
            title: Text(tiposEvidencia[e.tipo] ?? e.tipo),
            subtitle: Text([
              '${(e.tamanhoBytes / 1024).round()} KB',
              if (e.ultimoErro != null) e.ultimoErro!,
              if (e.posterior) 'recebida após o encerramento (não conta)',
            ].join(' · ')),
            trailing: Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              StatusChip(label: e.estado.rotulo, kind: _tipo(e.estado)),
              if (e.estado == EstadoEvidencia.pendente && e.tentativas == 0)
                IconButton(
                  key: Key('remover-foto-${e.id}'),
                  tooltip: 'Remover (não enviada)',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    try {
                      await widget.servico.remover(widget.sessao.id, e.id);
                      widget.onMudou();
                    } on AppException catch (x) {
                      _msg(x.message);
                    }
                  },
                ),
            ]),
          ),
        if (exige && confirmadas == 0 && l.estado.noServidor)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: const Key('btn-justificar-foto'),
              icon: const Icon(Icons.edit_note),
              label: const Text('Não consegui a foto: justificar'),
              onPressed: _justificar,
            ),
          ),
        Text(
          'As fotos ficam cifradas neste aparelho e não vão para a galeria. Fotos não enviadas NÃO são evidência oficial.',
          style: AppTypography.caption(context),
        ),
      ]),
    );
  }
}

class _Miniatura extends StatelessWidget {
  const _Miniatura({required this.store, required this.evidencia});
  final ConferenciaStore store;
  final EvidenciaLocal evidencia;

  @override
  Widget build(BuildContext context) {
    if (!evidencia.bytesRetidos) return const Icon(Icons.cloud_done_outlined);
    return FutureBuilder(
      future: store.lerBytesEvidencia(evidencia),
      builder: (context, snap) {
        if (snap.hasError) return const Icon(Icons.broken_image_outlined);
        if (!snap.hasData) return const Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)));
        return ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.memory(snap.data!, fit: BoxFit.cover, cacheWidth: 160, errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined)),
        );
      },
    );
  }
}

class _JustificativaFotoDialog extends StatefulWidget {
  @override
  State<_JustificativaFotoDialog> createState() => _JustificativaFotoDialogState();
}

class _JustificativaFotoDialogState extends State<_JustificativaFotoDialog> {
  final _c = TextEditingController();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Justificar ausência da foto'),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      const AvisoBox('A justificativa passa por revisão de ADMIN/GESTOR. Enquanto não for aceita, a exigência continua pendente.'),
      const SizedBox(height: AppSpacing.sm),
      TextField(key: const Key('campo-just-foto'), controller: _c, maxLines: 3, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: 'Justificativa (mín. 10 caracteres)')),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      FilledButton(key: const Key('btn-just-foto-ok'), onPressed: _c.text.trim().length >= 10 ? () => Navigator.pop(context, _c.text.trim()) : null, child: const Text('Enviar')),
    ],
  );
}
