import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/presentation/evidencias_painel.dart';

/// Só `lerBytesEvidencia` importa aqui: conta quantas vezes o arquivo cifrado é lido e decifrado.
class _StoreContador implements ConferenciaStore {
  int lidas = 0;
  @override
  Future<Uint8List> lerBytesEvidencia(EvidenciaLocal e) async {
    lidas++;
    throw EvidenciaIlegivelException(e.id); // bytes irrelevantes: o que se mede é o número de leituras
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

class _ServicoNulo implements EvidenciaServico {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

void main() {
  final sessao = SessaoLocal(
    id: 's1', inventarioId: 'inv', inventarioNome: 'Campanha', userId: 'u', setorObservadoId: 'set',
    modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'AUTOMATICO', iniciadaEm: DateTime.utc(2026, 11, 1),
    estado: EstadoSessaoLocal.ativa, politicaConservacao: 'OPCIONAL', politicaFotos: 'OPCIONAIS',
  );
  final leitura = LeituraLocal(
    id: 'l1', sessaoId: 's1', inventarioId: 'inv', userId: 'u', tombamento: '3607097', metodo: 'CODIGO_BARRAS',
    lidoEm: DateTime.utc(2026, 11, 1, 9), estado: EstadoLeitura.aguardandoEnvio,
  );
  EvidenciaLocal foto(String id, {bool retida = true}) => EvidenciaLocal(
    id: id, leituraId: 'l1', sessaoId: 's1', inventarioId: 'inv', userId: 'u', tipo: 'FOTO', mime: 'image/jpeg',
    tamanhoBytes: 4, sha256: 'x', criadaEm: DateTime.utc(2026, 11, 1, 9, 1), bytesRetidos: retida,
  );

  testWidgets('reconstruir o painel várias vezes NÃO relê nem decifra de novo as miniaturas', (tester) async {
    final store = _StoreContador();
    final contador = ValueNotifier<int>(0);
    addTearDown(contador.dispose);
    final fotos = [foto('e1'), foto('e2'), foto('e3')];

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ValueListenableBuilder<int>(
              valueListenable: contador,
              builder: (_, n, _) => EvidenciasPainel(
                sessao: sessao, leitura: leitura, servico: _ServicoNulo(), store: store,
                evidencias: fotos, onMudou: () {},
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(store.lidas, 3, reason: 'uma leitura por foto na primeira exibição');

    for (var i = 0; i < 10; i++) {
      contador.value++; // qualquer atualização da tela pai
      await tester.pump();
    }
    expect(store.lidas, 3, reason: '10 reconstruções = nenhuma releitura (antes: +30 leituras/decifrações)');
  });

  testWidgets('foto nova → só ela é lida; foto cujo arquivo foi limpo deixa de ser lida', (tester) async {
    final store = _StoreContador();
    final fotos = ValueNotifier<List<EvidenciaLocal>>([foto('e1')]);
    addTearDown(fotos.dispose);
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ValueListenableBuilder<List<EvidenciaLocal>>(
              valueListenable: fotos,
              builder: (_, lista, _) => EvidenciasPainel(
                sessao: sessao, leitura: leitura, servico: _ServicoNulo(), store: store, evidencias: lista, onMudou: () {},
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(store.lidas, 1);
    fotos.value = [foto('e1'), foto('e2')];
    await tester.pump();
    expect(store.lidas, 2, reason: 'a foto já exibida (e1) não é relida; só a nova (e2)');
    fotos.value = [foto('e1', retida: false), foto('e2')];
    await tester.pump();
    expect(store.lidas, 2, reason: 'arquivo já limpo no aparelho: nada a ler');
  });
}
