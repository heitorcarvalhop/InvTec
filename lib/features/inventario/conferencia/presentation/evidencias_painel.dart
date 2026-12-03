import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/app_exception.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_radius.dart';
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
        // Botões em grade de 2 colunas (alvo de toque de 48 dp, rótulo em até 2 linhas): nada de uma
        // pilha de botões largos nem de rótulos espremidos.
        LayoutBuilder(
          builder: (context, box) {
            final colunas = box.maxWidth < 220 ? 1 : 2;
            const gap = AppSpacing.sm;
            final largura = (box.maxWidth - gap * (colunas - 1)) / colunas;
            Widget botao(Key key, IconData icone, String rotulo, VoidCallback? onPressed) => SizedBox(
              width: largura,
              child: OutlinedButton.icon(
                key: key,
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm)),
                icon: Icon(icone, size: 20),
                label: Text(rotulo, maxLines: 2, textAlign: TextAlign.center),
                onPressed: onPressed,
              ),
            );
            return Wrap(spacing: gap, runSpacing: gap, children: [
              for (final t in tiposEvidencia.entries)
                if (camera)
                  botao(Key('foto-cam-${t.key}'), Icons.photo_camera_outlined, t.value, (_ocupado || cheio) ? null : () => _adicionar(t.key, camera: true)),
              botao(const Key('foto-arquivo'), Icons.image_outlined, 'Escolher da galeria', (_ocupado || cheio) ? null : () => _adicionar('OUTRA', camera: false)),
            ]);
          },
        ),
        if (cheio) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Limite de fotografias atingido.')),
        for (final e in minhas)
          _CartaoEvidencia(
            key: Key('evidencia-${e.id}'),
            evidencia: e,
            miniatura: _Miniatura(store: widget.store, evidencia: e),
            onRemover: (e.estado == EstadoEvidencia.pendente && e.tentativas == 0)
                ? () async {
                    try {
                      await widget.servico.remover(widget.sessao.id, e.id);
                      widget.onMudou();
                    } on AppException catch (x) {
                      _msg(x.message);
                    }
                  }
                : null,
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
        const SizedBox(height: AppSpacing.xs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.lock_outline, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                'As fotos ficam cifradas neste aparelho e não vão para a galeria. Só a foto confirmada pelo servidor vale; fotos não enviadas NÃO são evidência oficial.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ]),
    );
  }
}

/// Uma fotografia: miniatura | (tipo, tamanho/aviso, situação do envio) | excluir.
/// A situação fica na coluna de texto (nunca disputa a linha com o título), então o
/// tipo quebra só entre palavras e o botão de excluir mantém 48 dp de toque.
class _CartaoEvidencia extends StatelessWidget {
  const _CartaoEvidencia({super.key, required this.evidencia, required this.miniatura, this.onRemover});
  final EvidenciaLocal evidencia;
  final Widget miniatura;
  final VoidCallback? onRemover;

  @override
  Widget build(BuildContext context) {
    final e = evidencia;
    final tema = Theme.of(context);
    final linhaInfo = [
      '${(e.tamanhoBytes / 1024).round()} KB',
      if (e.posterior) 'recebida após o encerramento (não conta)',
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.sm),
      padding: const EdgeInsets.fromLTRB(AppSpacing.sm, AppSpacing.sm, AppSpacing.xs, AppSpacing.sm),
      decoration: BoxDecoration(
        color: tema.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tema.surfaceColors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 64, height: 64, child: ClipRRect(borderRadius: BorderRadius.circular(AppRadius.sm), child: Center(child: miniatura))),
          const SizedBox(width: AppSpacing.smd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tiposEvidencia[e.tipo] ?? e.tipo, style: tema.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(linhaInfo, style: AppTypography.auxiliary(context)),
                const SizedBox(height: AppSpacing.xs),
                StatusChip(label: e.estado.rotulo, kind: _tipo(e.estado), icon: _icone(e.estado)),
                if (e.ultimoErro != null)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(e.ultimoErro!, style: tema.textTheme.bodySmall?.copyWith(color: tema.colorScheme.error)),
                  ),
              ],
            ),
          ),
          if (onRemover != null)
            IconButton(
              key: Key('remover-foto-${e.id}'),
              tooltip: 'Remover foto (não enviada)',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.delete_outline),
              onPressed: onRemover,
            ),
        ],
      ),
    );
  }
}

/// Ícone por situação: reforça o texto (local ≠ confirmada pelo servidor), nunca só a cor.
IconData _icone(EstadoEvidencia e) => switch (e) {
  EstadoEvidencia.confirmada => Icons.cloud_done_outlined,
  EstadoEvidencia.requerAtencao => Icons.error_outline,
  EstadoEvidencia.arquivoEnviado => Icons.cloud_sync_outlined,
  EstadoEvidencia.enviando => Icons.sync,
  EstadoEvidencia.pendente => Icons.phone_android,
};

/// Miniatura da foto. A leitura+decifração dos bytes (AES-GCM em Dart, no isolate principal) acontece UMA vez por
/// foto: o `Future` fica guardado no estado. Antes ele era recriado em todo `build`, então qualquer atualização da
/// tela (ocupado, nova foto, sincronização) relia e decifrava de novo todas as miniaturas e piscava o carregando.
class _Miniatura extends StatefulWidget {
  const _Miniatura({required this.store, required this.evidencia});
  final ConferenciaStore store;
  final EvidenciaLocal evidencia;

  @override
  State<_Miniatura> createState() => _MiniaturaState();
}

class _MiniaturaState extends State<_Miniatura> {
  Future<Uint8List>? _bytes;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  @override
  void didUpdateWidget(covariant _Miniatura old) {
    super.didUpdateWidget(old);
    // Só recarrega quando a foto é OUTRA ou o arquivo deixou de/passou a existir no aparelho.
    if (old.evidencia.id != widget.evidencia.id || old.evidencia.bytesRetidos != widget.evidencia.bytesRetidos) _carregar();
  }

  void _carregar() {
    _bytes = widget.evidencia.bytesRetidos ? widget.store.lerBytesEvidencia(widget.evidencia) : null;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.evidencia.bytesRetidos) return const Icon(Icons.cloud_done_outlined);
    return FutureBuilder<Uint8List>(
      future: _bytes,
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
