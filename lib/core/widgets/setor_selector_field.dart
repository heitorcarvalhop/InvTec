import 'package:flutter/material.dart';

import '../../features/patrimonios/importacao/domain/text_similarity.dart';
import '../../features/setores/domain/setor.dart';

/// Rótulo "SIGLA — Nome completo" para confirmações/resumos. Sem sigla
/// cadastrada, devolve só o nome (nunca inventa sigla).
String setorSiglaENome(Setor setor) {
  final sigla = setor.sigla?.trim();
  if (sigla == null || sigla.isEmpty) return setor.nome;
  return '$sigla — ${setor.nome}';
}

/// Rótulo compacto do campo fechado. Se outra gerência da lista usa a mesma
/// sigla, acrescenta o nome para desambiguar.
String setorRotuloFechado(Setor setor, List<Setor> todos) {
  final base = setor.rotuloCompacto;
  final sigla = setor.sigla?.trim();
  if (sigla == null || sigla.isEmpty) return base;
  final repetida = todos.any(
    (o) =>
        o.id != setor.id &&
        normalizarTextoComparacao(o.sigla ?? '') ==
            normalizarTextoComparacao(sigla),
  );
  return repetida ? setorSiglaENome(setor) : base;
}

/// Filtra [setores] por sigla OU nome, sem diferenciar maiúsculas/acentos.
List<Setor> filtrarSetores(List<Setor> setores, String consulta) {
  final q = normalizarTextoComparacao(consulta);
  if (q.isEmpty) return setores;
  return [
    for (final s in setores)
      if (normalizarTextoComparacao('${s.sigla ?? ''} ${s.nome}').contains(q))
        s,
  ];
}

/// Seletor compartilhado de gerência: campo fechado mostra só a sigla; ao
/// tocar abre uma folha pesquisável (altura limitada, SafeArea, teclado) com
/// SIGLA + nome completo. A seleção é sempre pelo UUID do setor.
class SetorSelectorField extends StatelessWidget {
  const SetorSelectorField({
    super.key,
    required this.setores,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.label = 'Gerência',
    this.errorText,
  });

  final List<Setor> setores;
  final String? value;
  final ValueChanged<String> onChanged;
  final bool enabled;
  final String label;
  final String? errorText;

  Setor? get _selecionado {
    for (final s in setores) {
      if (s.id == value) return s;
    }
    return null;
  }

  Future<void> _abrir(BuildContext context) async {
    final escolhido = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => _SetorPickerSheet(setores: setores, atual: value),
    );
    if (escolhido != null) onChanged(escolhido);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selecionado = _selecionado;
    return InkWell(
      onTap: enabled ? () => _abrir(context) : null,
      borderRadius: BorderRadius.circular(8),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          errorText: errorText,
          enabled: enabled,
          suffixIcon: const Icon(Icons.arrow_drop_down),
        ),
        isEmpty: selecionado == null,
        child: selecionado == null
            ? null
            : Text(
                setorRotuloFechado(selecionado, setores),
                key: const Key('setor-selector-valor'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge,
              ),
      ),
    );
  }
}

class _SetorPickerSheet extends StatefulWidget {
  const _SetorPickerSheet({required this.setores, required this.atual});

  final List<Setor> setores;
  final String? atual;

  @override
  State<_SetorPickerSheet> createState() => _SetorPickerSheetState();
}

class _SetorPickerSheetState extends State<_SetorPickerSheet> {
  String _consulta = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tela = MediaQuery.of(context).size.height;
    final teclado = MediaQuery.of(context).viewInsets.bottom;
    final filtrados = filtrarSetores(widget.setores, _consulta);

    return Padding(
      padding: EdgeInsets.only(bottom: teclado),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: tela * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                key: const Key('setor-selector-busca'),
                autofocus: false,
                decoration: const InputDecoration(
                  hintText: 'Buscar por sigla ou nome',
                  prefixIcon: Icon(Icons.search),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _consulta = v),
              ),
            ),
            Flexible(
              child: filtrados.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Nenhuma gerência encontrada.',
                        key: Key('setor-selector-vazio'),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: filtrados.length,
                      itemBuilder: (context, i) {
                        final s = filtrados[i];
                        final temSigla = (s.sigla ?? '').trim().isNotEmpty;
                        return ListTile(
                          key: Key('setor-opcao-${s.id}'),
                          dense: true,
                          selected: s.id == widget.atual,
                          title: Text(
                            s.rotuloCompacto,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle: temSigla ? Text(s.nome) : null,
                          trailing: s.id == widget.atual
                              ? const Icon(Icons.check, size: 18)
                              : null,
                          onTap: () => Navigator.of(context).pop(s.id),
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
