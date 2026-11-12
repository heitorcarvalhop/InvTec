import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/localizacoes/data/localizacao_repository_supabase.dart';
import 'package:invtec/features/localizacoes/domain/localizacao.dart';
import 'package:invtec/features/patrimonios/presentation/coleta/scanner_coleta_controller.dart';
import 'package:invtec/features/patrimonios/domain/scanner_leitura_orquestrador.dart';
import 'package:invtec/features/patrimonios/presentation/widgets/coleta_lista_panel.dart';
import 'package:invtec/features/setores/data/setor_repository_supabase.dart';
import 'package:invtec/features/setores/domain/setor.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/patrimonios/data/patrimonio_repository_supabase.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart';
import 'package:invtec/features/patrimonios/presentation/patrimonio_scanner_page.dart';
import 'package:invtec/features/patrimonios/presentation/patrimonio_scanner_providers.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../auth/fake_auth_repository.dart';
import '../auth/fake_permissions_repository.dart';
import '../localizacoes/fake_localizacao_repository.dart';
import '../setores/fake_setor_repository.dart';
import 'fake_mobile_scanner_platform.dart';
import 'fake_patrimonio_ocr_service.dart';
import 'fake_patrimonio_repository.dart';

Profile _profile(ProfilePerfil perfil) => Profile(
  id: 'fake-user-id',
  nome: 'Usuário de Teste',
  email: 'teste@example.com',
  perfil: perfil,
  ativo: true,
  criadoEm: DateTime.utc(2026, 1, 1),
  atualizadoEm: DateTime.utc(2026, 1, 1),
  accessStatus: ProfileAccessStatus.active,
  rejectionCount: 0,
);

PatrimonioDetalhe _patrimonio({required String id, String? numero}) {
  return PatrimonioDetalhe(
    patrimonio: Patrimonio(
      id: id,
      numeroPatrimonio: numero,
      tipoId: 'tipo-1',
      status: PatrimonioStatus.disponivel,
      setorAtualId: 'setor-1',
      dataCadastro: DateTime(2026, 1, 1),
      atualizadoEm: DateTime(2026, 1, 1),
    ),
    tipoNome: 'Notebook',
    setorNome: 'GETEC',
  );
}

/// Mesmo truque de `_RepositorioComPortoesListar` em
/// `patrimonios_controller_test.dart`: estende o fake de verdade (em vez
/// de reimplementar toda a interface) só para represar a chamada a
/// [buscarPorTombamentoAtualExato] — usado para provar o debounce ("uma
/// leitura repetida nunca dispara uma segunda consulta").
class _RepositorioComPortaNaBuscaAtual extends FakePatrimonioRepository {
  _RepositorioComPortaNaBuscaAtual({super.itens});

  Completer<void>? liberarProximaChamada;

  /// Incrementado ANTES do portão (ao contrário do
  /// `buscarPorTombamentoAtualExatoCallCount` da classe-base, que só
  /// soma depois que a chamada represada é liberada) — é o que prova que
  /// uma segunda leitura da mesma etiqueta NUNCA chega a iniciar uma nova
  /// chamada enquanto a primeira ainda está represada.
  int chamadasIniciadas = 0;

  @override
  Future<List<PatrimonioDetalhe>> buscarPorTombamentoAtualExato(
    String codigo,
  ) async {
    chamadasIniciadas++;
    final porta = liberarProximaChamada;
    if (porta != null) await porta.future;
    return super.buscarPorTombamentoAtualExato(codigo);
  }
}

/// A PRIMEIRA chamada a [buscarPorTombamentoAtualExato] lança (simula uma
/// falha de rede passageira); as demais funcionam normalmente — usado
/// para provar que "Tentar novamente" (ver
/// [ScannerResultadoTipo.falhaConsulta]) realmente permite reler a mesma
/// etiqueta com sucesso depois.
class _RepositorioComFalhaNaPrimeiraBuscaAtual extends FakePatrimonioRepository {
  _RepositorioComFalhaNaPrimeiraBuscaAtual({super.itens});

  bool _primeiraChamada = true;

  @override
  Future<List<PatrimonioDetalhe>> buscarPorTombamentoAtualExato(
    String codigo,
  ) async {
    if (_primeiraChamada) {
      _primeiraChamada = false;
      throw const AppException('Falha simulada de rede.');
    }
    return super.buscarPorTombamentoAtualExato(codigo);
  }
}

class _Ambiente {
  _Ambiente(this.router, this.fakePlatform, this.fakeOcr, this.ocrTicks);
  final GoRouter router;
  final FakeMobileScannerPlatform fakePlatform;

  /// Serviço de OCR injetado nesta sessão de teste (ver
  /// `patrimonioOcrServiceFactoryProvider` sobrescrito em
  /// `_pumpScannerPage`) — nunca o plugin real do ML Kit. Mutável depois
  /// de montar a tela (`respostaPadrao`/`programarResposta`): a PRÓXIMA
  /// vez que [ocrTicks] disparar (ver [_tiqueOcr]), a página usa o valor
  /// atual.
  final FakePatrimonioOcrService fakeOcr;

  /// Fonte de "tiques" de captura de OCR desta sessão de teste (ver
  /// `scannerFonteTiquesOcrProvider` sobrescrito em `_pumpScannerPage`) —
  /// 100% controlada pelo teste, nunca por um `Timer` real (que NUNCA
  /// dispara numa zona "fake" de teste, nem sob `tester.runAsync` —
  /// confirmado empiricamente). Use [_tiqueOcr], nunca `.add` direto, para
  /// também dar tempo do `Future` da página processar o tique.
  final StreamController<void> ocrTicks;
}

/// Sequencia de pumps com duracoes EXPLICITAS, nunca `tester.pumpAndSettle()`
/// -- a moldura central (`ScannerMolduraLeitura`) pulsa infinitamente
/// (`AnimationController.repeat(reverse: true)`) enquanto o orquestrador
/// esta em `ScannerEstadoAguardandoEstabilidade` (o estado "normal" entre
/// leituras, incluindo logo apos montar a tela), o que faz `pumpAndSettle`
/// nunca convergir (nenhum teste desta tela pode usa-lo). `vezes * passo`
/// e tempo de sobra para qualquer consulta assincrona ao repositorio fake
/// e qualquer transicao de rota do GoRouter terminarem.
Future<void> _settle(
  WidgetTester tester, {
  int vezes = 20,
  Duration passo = const Duration(milliseconds: 50),
}) async {
  for (var i = 0; i < vezes; i++) {
    await tester.pump(passo);
  }
}

/// Simula [vezes] detecções do MESMO [codigo] -- o orquestrador considera
/// o código de barras confiável com 2 observações iguais na janela
/// temporal (relógio do teste parado, então tudo cai dentro da janela) e
/// consulta NA HORA, sem esperar nenhum quadro de OCR.
Future<void> _detectarEstavel(
  WidgetTester tester,
  FakeMobileScannerPlatform fake,
  String codigo, {
  int vezes = 2,
}) async {
  for (var i = 0; i < vezes; i++) {
    fake.detectar(codigo);
    await tester.pump();
  }
}

/// Dispara [vezes] "tiques" de captura de OCR desta sessão de teste (ver
/// [_Ambiente.ocrTicks]) -- cada tique faz a página chamar
/// `ScannerLeituraOrquestrador.registrarQuadroParaOcr` com o que
/// `ambiente.fakeOcr` estiver programado para devolver NESTE instante
/// (`respostaPadrao`/`programarResposta`), 100% deterministico (nenhum
/// tempo de parede real envolvido -- um evento de `Stream` é entregue por
/// microtask, processado normalmente por `tester.pump()`).
/// Usado para simular o OCR concordando/divergindo do código de barras
/// (ver [_detectarParcial]); quando o OCR "não vê nada" (padrão do fake),
/// o teste simplesmente não precisa disparar nenhum tique.
Future<void> _tiqueOcr(
  WidgetTester tester,
  _Ambiente ambiente, {
  int vezes = 1,
}) async {
  for (var i = 0; i < vezes; i++) {
    ambiente.ocrTicks.add(null);
    await tester.pump();
  }
}

/// Uma detecção de código de barras (ainda não estável), [ocr] visto em 2
/// quadros de OCR e então uma segunda detecção do mesmo código: o código
/// estabiliza JÁ COM a evidência do OCR (concordante ou contraditória).
Future<void> _detectarParcial(
  WidgetTester tester,
  _Ambiente ambiente,
  String codigo, {
  required List<String> ocr,
}) async {
  ambiente.fakePlatform.detectar(codigo);
  await tester.pump();
  ambiente.fakeOcr.respostaPadrao = ocr;
  await _tiqueOcr(tester, ambiente, vezes: 2);
  ambiente.fakePlatform.detectar(codigo);
  await tester.pump();
}

Future<_Ambiente> _pumpScannerPage(
  WidgetTester tester, {
  required ProfilePerfil perfil,
  required FakePatrimonioRepository patrimonioRepo,
  MobileScannerException? erroAoIniciar,
  Set<String>? permissoesExtras,
  FakePatrimonioOcrService? ocrService,
  List<Override> overridesExtras = const [],
}) async {
  final fakePlatform = FakeMobileScannerPlatform(erroAoIniciar: erroAoIniciar);
  MobileScannerPlatform.instance = fakePlatform;
  final fakeOcr = ocrService ?? FakePatrimonioOcrService();
  final ocrTicks = StreamController<void>.broadcast();
  addTearDown(ocrTicks.close);

  final fakeAuth = FakeAuthRepository(
    initialUserId: 'fake-user-id',
    profileResolver: (_) => _profile(perfil),
  );
  addTearDown(fakeAuth.dispose);

  final router = GoRouter(
    initialLocation: '/escanear',
    routes: [
      GoRoute(
        path: '/escanear',
        builder: (context, state) => const PatrimonioScannerPage(),
      ),
      GoRoute(
        path: '/patrimonios/novo',
        builder: (context, state) =>
            Text('cadastro:${state.uri.queryParameters['tombamento']}'),
      ),
      GoRoute(
        path: '/patrimonios/ajuste-direto',
        builder: (context, state) {
          final detalhe = state.extra as PatrimonioDetalhe?;
          return Text('ajuste-direto:${detalhe?.patrimonio.id}');
        },
      ),
      GoRoute(
        path: '/patrimonios/:id',
        builder: (context, state) =>
            Text('detalhe:${state.pathParameters['id']}'),
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        permissionsRepositoryProvider.overrideWithValue(
          permissoesExtras == null
              ? FakePermissionsRepository.paraPerfil(perfil)
              : FakePermissionsRepository(chaves: permissoesExtras),
        ),
        patrimonioRepositoryProvider.overrideWithValue(patrimonioRepo),
        // NUNCA o plugin real do ML Kit em teste de widget (ver dartdoc de
        // `patrimonioOcrServiceFactoryProvider`) -- o mesmo `fakeOcr` é
        // devolvido em TODA chamada da fábrica (a página só chama a
        // fábrica uma vez, em `initState`, então isso é equivalente a uma
        // instância única por teste).
        patrimonioOcrServiceFactoryProvider.overrideWithValue(() => fakeOcr),
        // Fonte de tiques 100% controlada por este teste (ver
        // `_tiqueOcr`/`_Ambiente.ocrTicks`) -- NUNCA `Stream.periodic` real
        // (que dependeria de um `Timer` real, que nunca dispara numa zona
        // "fake" de teste).
        scannerFonteTiquesOcrProvider.overrideWithValue(() => ocrTicks.stream),
        // Nunca depende da pipeline de renderização real do Flutter --
        // ver dartdoc completo em `scannerCapturaQuadroPreviewProvider`.
        // Relógio parado: todas as observações do teste caem dentro da
        // janela temporal do estabilizador (determinístico).
        scannerRelogioProvider.overrideWithValue(() => Duration.zero),
        ...overridesExtras,
        scannerCapturaQuadroPreviewProvider.overrideWithValue(
          () async => (bytes: Uint8List(0), largura: 1, altura: 1),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await _settle(tester);

  return _Ambiente(router, fakePlatform, fakeOcr, ocrTicks);
}

void main() {
  group('leitura pela câmera', () {
    testWidgets(
      'detecta o tombamento atual (com zero à esquerda na etiqueta) e '
      'abre o detalhe do patrimônio existente (perfil sem '
      'patrimonio.ajuste_direto nunca vê a opção de escolha)',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '3583777')],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '03583777');
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
      },
    );

    // Reescrito: antes, o ADMIN via um cartão "Abrir detalhe / Ajustar
    // gerência/localização" a cada leitura. Agora o Individual abre DIRETO o
    // detalhe para qualquer perfil (o Ajuste Direto só existe dentro do
    // detalhe), então o teste antigo, que exigia o cartão, não descreve mais
    // o comportamento esperado.
    testWidgets(
      'ADMIN (com patrimonio.ajuste_direto) abre o detalhe DIRETO, sem '
      'cartão intermediário "Abrir detalhe"/"Ajustar gerência/localização"',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '3583777')],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '03583777');
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
        expect(find.text('Abrir detalhe'), findsNothing);
        expect(find.text('Ajustar gerência/localização'), findsNothing);
      },
    );

    testWidgets(
      'ao voltar do detalhe, o scanner está pronto para uma nova leitura '
      '(câmera religada, não fica preta)',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [
            _patrimonio(id: 'abc', numero: '3583777'),
            _patrimonio(id: 'def', numero: '42'),
          ],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '3583777');
        await _settle(tester);
        expect(find.text('detalhe:abc'), findsOneWidget);
        final startsAntes = ambiente.fakePlatform.startCallCount;

        ambiente.router.pop();
        await _settle(tester);
        expect(ambiente.fakePlatform.startCallCount, greaterThan(startsAntes));

        await _detectarEstavel(tester, ambiente.fakePlatform, '42');
        await _settle(tester);
        expect(find.text('detalhe:def'), findsOneWidget);
      },
    );

    testWidgets(
      'GESTOR com patrimonio.ajuste_direto concedida via override individual: '
      'AINDA abre o detalhe direto, nunca oferece a opção de ajuste direto '
      '(dupla trava: só ADMIN, mesmo com a permissão granular concedida)',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '3583777')],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.gestor,
          patrimonioRepo: repo,
          permissoesExtras: {'patrimonio.ajuste_direto'},
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '03583777');
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
        expect(
          find.widgetWithText(OutlinedButton, 'Ajustar gerência/localização'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'não encontrado + permissão de cadastro: oferece "Cadastrar '
      'patrimônio" e pré-preenche o tombamento lido no formulário',
      (tester) async {
        final repo = FakePatrimonioRepository();
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '555555');
        await _settle(tester);

        expect(
          find.textContaining('Nenhum patrimônio encontrado para "555555"'),
          findsOneWidget,
        );

        await tester.tap(find.widgetWithText(FilledButton, 'Cadastrar patrimônio'));
        await _settle(tester);

        expect(find.text('cadastro:555555'), findsOneWidget);
      },
    );

    testWidgets(
      'não encontrado SEM permissão de cadastro nunca oferece "Cadastrar '
      'patrimônio"',
      (tester) async {
        final repo = FakePatrimonioRepository();
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.consulta,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '555555');
        await _settle(tester);

        expect(
          find.textContaining('Nenhum patrimônio encontrado'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(FilledButton, 'Cadastrar patrimônio'),
          findsNothing,
        );
        expect(
          find.textContaining('não tem permissão para cadastrar'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'nunca dispara uma segunda consulta para a MESMA leitura enquanto a '
      'primeira ainda está em voo -- novas detecções da mesma etiqueta são '
      'ignoradas até a resposta chegar (trava do orquestrador)',
      (tester) async {
        final repo = _RepositorioComPortaNaBuscaAtual(
          itens: [_patrimonio(id: 'abc', numero: '777')],
        )..liberarProximaChamada = Completer<void>();
        // Perfil sem `patrimonio.ajuste_direto` (irrelevante para este
        // teste de debounce): a navegação para o detalhe continua
        // automática, sem precisar de um tap extra.
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
        );

        // 2 detecções estabilizam a leitura e disparam a única consulta
        // esperada, sem esperar nenhum quadro de OCR (fica represada no
        // portão).
        await _detectarEstavel(tester, ambiente.fakePlatform, '777');
        expect(repo.chamadasIniciadas, 1);

        // a mesma etiqueta ainda enquadrada continua gerando onDetect,
        // mas o orquestrador está em "Consultando" (não aceita novos
        // registros) -- nenhuma chamada extra é iniciada.
        ambiente.fakePlatform.detectar('777');
        await tester.pump();
        ambiente.fakePlatform.detectar('777');
        await tester.pump();
        expect(repo.chamadasIniciadas, 1);

        repo.liberarProximaChamada!.complete();
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
      },
    );

    testWidgets(
      'mais de um patrimônio com o mesmo tombamento (ambíguo) deixa a '
      'escolha para o usuário, nunca abre um sozinho',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [
            _patrimonio(id: 'p1', numero: '42'),
            _patrimonio(id: 'p2', numero: '042'),
          ],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '42');
        await _settle(tester);

        expect(find.textContaining('Mais de um patrimônio corresponde'), findsOneWidget);
        expect(find.text('detalhe:p1'), findsNothing);
        expect(find.text('detalhe:p2'), findsNothing);

        await tester.tap(find.text('Nº 42'));
        await _settle(tester);

        expect(find.text('detalhe:p1'), findsOneWidget);
      },
    );
  });

  group('acesso insuficiente / falha de consulta nunca oferecem cadastro', () {
    testWidgets(
      'acesso insuficiente mostra aviso próprio e NUNCA o botão '
      '"Cadastrar patrimônio", mesmo com permissão de patrimonio.create',
      (tester) async {
        final repo = FakePatrimonioRepository(
          erroBuscarTombamentoAtualExato: const AcessoInsuficienteException(
            'Você não possui permissão para realizar esta operação.',
          ),
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '42');
        await _settle(tester);

        expect(
          find.textContaining('não tem permissão para confirmar'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(FilledButton, 'Cadastrar patrimônio'),
          findsNothing,
        );
        expect(
          find.textContaining('Nenhum patrimônio encontrado'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'falha de consulta (rede) mostra aviso próprio, nunca "não '
      'encontrado" nem o botão "Cadastrar patrimônio", e "tentar de novo" '
      'permite reler a MESMA etiqueta',
      (tester) async {
        final repo = _RepositorioComFalhaNaPrimeiraBuscaAtual(
          itens: [_patrimonio(id: 'abc', numero: '42')],
        );
        // Perfil sem `patrimonio.ajuste_direto` (irrelevante aqui): a
        // navegação para o detalhe continua automática.
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '42');
        await _settle(tester);

        expect(
          find.textContaining('Não foi possível consultar o patrimônio'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(FilledButton, 'Cadastrar patrimônio'),
          findsNothing,
        );
        expect(
          find.textContaining('Nenhum patrimônio encontrado'),
          findsNothing,
        );

        // "Tentar novamente" (ver [ScannerResultadoTipo.falhaConsulta])
        // reseta o orquestrador (religa a câmera) — a MESMA etiqueta "42"
        // pode ser relida (desta vez sem falha simulada).
        await tester.tap(find.widgetWithText(OutlinedButton, 'Tentar novamente'));
        await _settle(tester);

        await _detectarEstavel(tester, ambiente.fakePlatform, '42');
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
      },
    );
  });

  group('encerramento/reabertura da câmera (ciclo de vida do app)', () {
    testWidgets(
      'app indo para segundo plano para a câmera; voltar ao primeiro '
      'plano religa, enquanto nenhum resultado está sendo exibido',
      (tester) async {
        final repo = FakePatrimonioRepository();
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        expect(ambiente.fakePlatform.startCallCount, 1);
        expect(ambiente.fakePlatform.stopCallCount, 0);

        // Sequência real do Android ao perder o foco: sempre passa por
        // `inactive` ANTES de `paused` — mesma transição que o próprio
        // `mobile_scanner` usa para decidir quando parar (ver comentário
        // de `didChangeAppLifecycleState`).
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump();
        expect(ambiente.fakePlatform.stopCallCount, 1);

        // E sempre passa de novo por `inactive` ANTES de `resumed` ao
        // voltar — só `resumed` religa.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(ambiente.fakePlatform.startCallCount, 2);
      },
    );

    testWidgets(
      'voltar do segundo plano religa a câmera mesmo com um resultado ainda '
      'exibido (a câmera nunca é parada só por causa do resultado)',
      (tester) async {
        final repo = FakePatrimonioRepository();
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '555555');
        await _settle(tester);
        expect(find.textContaining('Nenhum patrimônio encontrado'), findsOneWidget);

        final startsAntesDoBackground = ambiente.fakePlatform.startCallCount;

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();

        // A câmera NÃO fica parada por baixo de um resultado exibido (evita
        // preview preto): voltar do segundo plano religa normalmente.
        expect(ambiente.fakePlatform.startCallCount, startsAntesDoBackground + 1);
        expect(find.textContaining('Nenhum patrimônio encontrado'), findsOneWidget);
      },
    );
  });

  group('confirmação cruzada código x OCR (sem espera fixa)', () {
    testWidgets(
      'código de barras estável + OCR concordando DENTRO da janela -> '
      'resolve rápido, sem nenhum painel de divergência/confirmação',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '3583777')],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
        );

        await _detectarParcial(tester, ambiente, "3583777", ocr: ["3583777"]);
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
        expect(find.textContaining('Código de barras:'), findsNothing);
      },
    );

    testWidgets(
      'código de barras estável + OCR divergindo DENTRO da janela -> '
      'painel de divergência, NUNCA abre o detalhe automaticamente',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [
            _patrimonio(id: 'abc', numero: '3583777'),
            _patrimonio(id: 'xyz', numero: '3583778'),
          ],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
        );

        await _detectarParcial(tester, ambiente, "3583777", ocr: ["3583778"]);
        await _settle(tester);

        // NUNCA escolhe um dos dois automaticamente -- nenhum detalhe é
        // aberto, nenhuma consulta ao repositório é feita.
        expect(find.text('detalhe:abc'), findsNothing);
        expect(find.text('detalhe:xyz'), findsNothing);
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
        expect(find.text('Código de barras: 3583777'), findsOneWidget);
        expect(find.text('Número impresso: 3583778'), findsOneWidget);

        // "Tentar novamente" reseta e permite uma nova leitura, sem nunca
        // ter aberto nada automaticamente.
        await tester.tap(find.widgetWithText(OutlinedButton, 'Tentar novamente'));
        await _settle(tester);
        await _detectarEstavel(tester, ambiente.fakePlatform, "3583777");
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
      },
    );

    testWidgets(
      '"Usar código de barras" no painel de divergência só pré-preenche a '
      'entrada manual, nunca busca sozinho',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '3583777')],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
        );

        await _detectarParcial(tester, ambiente, "3583777", ocr: ["9999999"]);
        await _settle(tester);

        expect(find.text('Código de barras: 3583777'), findsOneWidget);

        await tester.tap(find.widgetWithText(OutlinedButton, 'Usar código de barras'));
        await _settle(tester);

        // só pré-preencheu o campo -- nenhuma navegação/consulta
        // automática a partir do tap.
        expect(find.text('detalhe:abc'), findsNothing);
        expect(
          find.widgetWithText(TextField, '3583777'),
          findsOneWidget,
        );

        await tester.tap(find.widgetWithText(FilledButton, 'Buscar'));
        await _settle(tester);
        expect(find.text('detalhe:abc'), findsOneWidget);
      },
    );

    testWidgets(
      'OCR sozinho estável (código de barras nunca aparece) ainda exige '
      'confirmação visual explícita',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '3583777')],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
        );
        ambiente.fakeOcr.respostaPadrao = ['3583777'];

        // 2 observações do mesmo número estabilizam o OCR; como o código de
        // barras nunca aparece (etiqueta só com número legível), a página
        // pede a confirmação visual explícita.
        await _tiqueOcr(tester, ambiente, vezes: 2);
        await _settle(tester);

        expect(find.text('3583777'), findsWidgets);
        expect(find.text('É este o número do patrimônio?'), findsOneWidget);
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);

        await tester.tap(find.widgetWithText(FilledButton, 'Sim, é esse número'));
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
      },
    );
  });

  group('Scanner 2.1: velocidade, modos e câmera sempre visível', () {
    testWidgets(
      'código de barras estável consulta e mostra o resultado sem nenhum '
      'quadro de OCR, e a câmera NÃO é parada durante o resultado '
      '(reescrito: o cartão "Abrir detalhe" não existe mais; usa um código '
      'sem correspondência, que continua exibindo o painel de resultado)',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '3637097')],
        );
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: repo,
        );

        await _detectarEstavel(tester, ambiente.fakePlatform, '0999999');
        await _settle(tester);

        expect(
          find.textContaining('Nenhum patrimônio encontrado para "0999999"'),
          findsOneWidget,
        );
        expect(ambiente.fakeOcr.chamadasCount, 0);
        expect(ambiente.fakePlatform.stopCallCount, 0);
      },
    );

    testWidgets(
      'modo Código de barras nunca captura nem chama o OCR',
      (tester) async {
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: FakePatrimonioRepository(),
        );
        expect(ambiente.ocrTicks.hasListener, isTrue);

        await tester.tap(find.text('Código de barras'));
        await tester.pump();
        expect(ambiente.ocrTicks.hasListener, isFalse);

        await _tiqueOcr(tester, ambiente, vezes: 3);
        expect(ambiente.fakeOcr.chamadasCount, 0);

        await tester.tap(find.text('Automático'));
        await tester.pump();
        expect(ambiente.ocrTicks.hasListener, isTrue);
      },
    );

    testWidgets(
      'aviso de ambiguidade só aparece depois de persistir (sem piscar '
      'a cada quadro) e permanece estável enquanto a ambiguidade dura',
      (tester) async {
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.admin,
          patrimonioRepo: FakePatrimonioRepository(),
        );

        ambiente.fakeOcr.respostaPadrao = ['111', '222'];
        await _tiqueOcr(tester, ambiente, vezes: 3);
        expect(find.textContaining('Mais de um código'), findsNothing);
        await tester.pump(const Duration(milliseconds: 1300));
        expect(find.textContaining('Mais de um código'), findsOneWidget);

        // Some só depois da histerese de saída.
        ambiente.fakeOcr.respostaPadrao = const [];
        await _tiqueOcr(tester, ambiente, vezes: 1);
        await tester.pump(const Duration(milliseconds: 1600));
        // (ainda ambíguo na janela temporal do estabilizador: relógio
        // parado) -- o aviso permanece visível, sem piscar.
        expect(find.textContaining('Mais de um código'), findsOneWidget);
      },
    );
  });

  group('permissão de câmera negada / entrada manual', () {
    testWidgets(
      'mostra o aviso de permissão negada mas a entrada manual continua '
      'funcionando normalmente',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [_patrimonio(id: 'abc', numero: '42')],
        );
        // Perfil sem `patrimonio.ajuste_direto` (irrelevante aqui): a
        // navegação para o detalhe continua automática.
        final ambiente = await _pumpScannerPage(
          tester,
          perfil: ProfilePerfil.operador,
          patrimonioRepo: repo,
          erroAoIniciar: const MobileScannerException(
            errorCode: MobileScannerErrorCode.permissionDenied,
          ),
        );
        expect(find.textContaining('Permissão de câmera negada'), findsOneWidget);
        expect(ambiente.fakePlatform.startCallCount, 1);

        await tester.enterText(find.byType(TextField), '42');
        await tester.tap(find.widgetWithText(FilledButton, 'Buscar'));
        await _settle(tester);

        expect(find.text('detalhe:abc'), findsOneWidget);
      },
    );
  });

  group('Scanner em massa', () {
    final setorA = Setor(
      id: 'setor-1',
      nome: 'Gerência de Tecnologia',
      sigla: 'GETEC',
      ativo: true,
      criadoEm: DateTime(2026, 1, 1),
    );
    final setorB = Setor(
      id: 'setor-2',
      nome: 'Gerência de Vigilância',
      sigla: 'GEVEV',
      ativo: true,
      criadoEm: DateTime(2026, 1, 1),
    );
    final localB = Localizacao(
      id: 'loc-b1',
      setorId: 'setor-2',
      nome: 'Sala 5',
      ativo: true,
      criadoEm: DateTime(2026, 1, 1),
    );
    final overridesLote = <Override>[
      setorRepositoryProvider.overrideWithValue(
        FakeSetorRepository(setores: [setorA, setorB]),
      ),
      localizacaoRepositoryProvider.overrideWithValue(
        FakeLocalizacaoRepository(localizacoes: [localB]),
      ),
    ];

    Future<_Ambiente> pumpMassa(
      WidgetTester tester, {
      required FakePatrimonioRepository repo,
      ProfilePerfil perfil = ProfilePerfil.admin,
      Set<String>? permissoesExtras,
    }) async {
      final ambiente = await _pumpScannerPage(
        tester,
        perfil: perfil,
        patrimonioRepo: repo,
        permissoesExtras: permissoesExtras,
        overridesExtras: overridesLote,
      );
      await tester.tap(find.text('Em massa'));
      await _settle(tester);
      return ambiente;
    }

    FakePatrimonioRepository repoCom(List<String> numeros) =>
        FakePatrimonioRepository(
          itens: [
            for (final n in numeros) _patrimonio(id: 'id-$n', numero: n),
          ],
        );

    testWidgets(
      'adiciona vários patrimônios sem fechar a câmera nem navegar, e o '
      'mesmo patrimônio na frente da câmera não é re-adicionado nem '
      're-consultado (03637097 == 3637097)',
      (tester) async {
        var haptics = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'HapticFeedback.vibrate') haptics++;
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final repo = repoCom(['3637097', '222', '333']);
        final ambiente = await pumpMassa(tester, repo: repo);

        await _detectarEstavel(tester, ambiente.fakePlatform, '03637097');
        await _settle(tester);
        expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);
        expect(haptics, 1);

        // Mesma etiqueta continua na frente da câmera (com e sem zeros).
        await _detectarEstavel(tester, ambiente.fakePlatform, '03637097', vezes: 6);
        await _detectarEstavel(tester, ambiente.fakePlatform, '3637097', vezes: 6);
        await _settle(tester);
        expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        expect(haptics, 1, reason: 'sem feedback repetido para a mesma etiqueta');

        await _detectarEstavel(tester, ambiente.fakePlatform, '222');
        await _settle(tester);
        await _detectarEstavel(tester, ambiente.fakePlatform, '333');
        await _settle(tester);

        expect(find.text('3 escaneados · 3 selecionados'), findsOneWidget);
        expect(haptics, 3);
        expect(find.textContaining('detalhe:'), findsNothing);
        expect(ambiente.fakePlatform.stopCallCount, 0);
        expect(find.text('Lido por código'), findsNWidgets(3));
      },
    );

    testWidgets(
      'entrada manual adiciona à lista; já na lista avisa; não encontrado '
      'mostra aviso discreto e NÃO entra na lista',
      (tester) async {
        final repo = repoCom(['42']);
        await pumpMassa(tester, repo: repo);

        await tester.enterText(find.byType(TextField), '42');
        await tester.tap(find.widgetWithText(FilledButton, 'Buscar'));
        await _settle(tester);
        expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);
        expect(find.text('Confirmado manualmente'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '0042');
        await tester.tap(find.widgetWithText(FilledButton, 'Buscar'));
        await _settle(tester);
        expect(find.textContaining('já está na lista'), findsOneWidget);
        expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '999');
        await tester.tap(find.widgetWithText(FilledButton, 'Buscar'));
        await _settle(tester);
        expect(find.textContaining('não encontrado'), findsOneWidget);
        expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);
        expect(find.text('Cadastrar patrimônio'), findsNothing);
      },
    );

    testWidgets(
      'etiqueta não encontrada na câmera: aviso discreto uma vez só '
      '(cooldown), nunca entra na lista e a câmera segue ligada',
      (tester) async {
        final repo = repoCom(['42']);
        final ambiente = await pumpMassa(tester, repo: repo);

        await _detectarEstavel(tester, ambiente.fakePlatform, '777');
        await _settle(tester);
        expect(find.textContaining('não encontrado'), findsOneWidget);
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);

        await _detectarEstavel(tester, ambiente.fakePlatform, '777', vezes: 6);
        await _settle(tester);
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 1);
        expect(find.text('0 escaneados · 0 selecionados'), findsOneWidget);
        expect(ambiente.fakePlatform.stopCallCount, 0);
      },
    );

    testWidgets(
      'ambíguo em massa exige escolha manual e adiciona só o escolhido',
      (tester) async {
        final repo = FakePatrimonioRepository(
          itens: [
            _patrimonio(id: 'p1', numero: '42'),
            _patrimonio(id: 'p2', numero: '042'),
          ],
        );
        final ambiente = await pumpMassa(tester, repo: repo);

        await _detectarEstavel(tester, ambiente.fakePlatform, '42');
        await _settle(tester);
        expect(find.textContaining('selecione qual adicionar'), findsOneWidget);
        expect(find.text('0 escaneados · 0 selecionados'), findsOneWidget);

        await tester.tap(find.text('Nº 042'));
        await _settle(tester);
        expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);
        expect(find.byKey(const ValueKey('coleta-item-p2')), findsOneWidget);
        expect(find.byKey(const ValueKey('coleta-item-p1')), findsNothing);
      },
    );

    testWidgets(
      'divergência código x OCR continua exigindo confirmação e nada é '
      'adicionado sozinho',
      (tester) async {
        final repo = repoCom(['3583777', '3583778']);
        final ambiente = await pumpMassa(tester, repo: repo);

        await _detectarParcial(tester, ambiente, '3583777', ocr: ['3583778']);
        await _settle(tester);

        expect(find.text('Código de barras: 3583777'), findsOneWidget);
        expect(find.text('0 escaneados · 0 selecionados'), findsOneWidget);
        expect(repo.buscarPorTombamentoAtualExatoCallCount, 0);
      },
    );

    testWidgets(
      'OCR sozinho: confirmação visual (com opção de corrigir) antes de '
      'entrar na lista; confirmado entra como "Confirmado manualmente"',
      (tester) async {
        final repo = repoCom(['4455']);
        final ambiente = await pumpMassa(tester, repo: repo);

        ambiente.fakeOcr.respostaPadrao = ['4455'];
        await _tiqueOcr(tester, ambiente, vezes: 3);
        await _settle(tester);
        expect(find.text('Sim, é esse número'), findsOneWidget);
        expect(find.text('Corrigir número'), findsOneWidget);
        expect(find.text('0 escaneados · 0 selecionados'), findsOneWidget);

        await tester.tap(find.text('Sim, é esse número'));
        await _settle(tester);
        expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);
        expect(find.text('Confirmado manualmente'), findsOneWidget);
      },
    );

    testWidgets(
      'seleção: marcar/desmarcar individual, selecionar/desmarcar todos, '
      'remover item e limpar só com confirmação',
      (tester) async {
        final repo = repoCom(['1', '2', '3']);
        final ambiente = await pumpMassa(tester, repo: repo);
        for (final n in ['1', '2', '3']) {
          await _detectarEstavel(tester, ambiente.fakePlatform, n);
          await _settle(tester);
        }
        expect(find.text('3 escaneados · 3 selecionados'), findsOneWidget);

        await tester.tap(find.byKey(const Key('coleta-check-id-2')));
        await tester.pump();
        expect(find.text('3 escaneados · 2 selecionados'), findsOneWidget);

        await tester.tap(find.byKey(const Key('coleta-menu')));
        await _settle(tester);
        await tester.tap(find.text('Desmarcar todos'));
        await _settle(tester);
        expect(find.text('3 escaneados · 0 selecionados'), findsOneWidget);

        await tester.tap(find.byKey(const Key('coleta-menu')));
        await _settle(tester);
        await tester.tap(find.text('Selecionar todos'));
        await _settle(tester);
        expect(find.text('3 escaneados · 3 selecionados'), findsOneWidget);

        await tester.tap(find.byKey(const Key('coleta-remover-id-3')));
        await tester.pump();
        expect(find.text('2 escaneados · 2 selecionados'), findsOneWidget);
        expect(find.byKey(const ValueKey('coleta-item-id-3')), findsNothing);

        // Limpar: cancelar mantém; confirmar esvazia.
        await tester.tap(find.byKey(const Key('coleta-menu')));
        await _settle(tester);
        await tester.tap(find.text('Limpar lista'));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('coleta-limpar-cancelar')));
        await _settle(tester);
        expect(find.text('2 escaneados · 2 selecionados'), findsOneWidget);

        await tester.tap(find.byKey(const Key('coleta-menu')));
        await _settle(tester);
        await tester.tap(find.text('Limpar lista'));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('coleta-limpar-confirmar')));
        await _settle(tester);
        expect(find.text('0 escaneados · 0 selecionados'), findsOneWidget);
      },
    );

    for (final (perfil, extras) in [
      (ProfilePerfil.gestor, null),
      (ProfilePerfil.operador, null),
      (ProfilePerfil.consulta, null),
      // Override individual da permissão NÃO contorna a trava de perfil.
      (ProfilePerfil.gestor, {'patrimonio.view', 'patrimonio.ajuste_direto'}),
      (ProfilePerfil.consulta, {'patrimonio.view', 'patrimonio.ajuste_direto'}),
    ]) {
      final sufixo = extras == null ? 'sem override' : 'com override de ajuste_direto';
      testWidgets(
        '$perfil ($sufixo) escaneia e coleta, mas NÃO vê o botão de alteração coletiva',
        (tester) async {
          final repo = repoCom(['1']);
          final ambiente = await pumpMassa(
            tester,
            repo: repo,
            perfil: perfil,
            permissoesExtras: extras,
          );
          await _detectarEstavel(tester, ambiente.fakePlatform, '1');
          await _settle(tester);

          expect(find.text('1 escaneado · 1 selecionado'), findsOneWidget);
          expect(find.byKey(const Key('coleta-alterar-lote')), findsNothing);
          expect(find.text('Alterar localização dos selecionados'), findsNothing);
          expect(repo.ajustarLoteCallCount, 0);
        },
      );
    }

    testWidgets(
      'ADMIN altera SÓ os selecionados (ids enviados ao repositório), vê o '
      'resultado, a lista é atualizada sem ser apagada e o scanner continua',
      (tester) async {
        final repo = repoCom(['1', '2', '3', '4']);
        final ambiente = await pumpMassa(tester, repo: repo);
        for (final n in ['1', '2', '3']) {
          await _detectarEstavel(tester, ambiente.fakePlatform, n);
          await _settle(tester);
        }
        await tester.tap(find.byKey(const Key('coleta-check-id-3')));
        await tester.pump();
        expect(find.text('3 escaneados · 2 selecionados'), findsOneWidget);

        await tester.tap(find.byKey(const Key('coleta-alterar-lote')));
        await _settle(tester);
        expect(find.text('2 patrimônios selecionados'), findsOneWidget);

        await tester.tap(find.byKey(const Key('lote-alterar-setor')));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('lote-setor-dropdown')));
        await _settle(tester);
        await tester.tap(find.text('Gerência de Vigilância').last);
        await _settle(tester);
        expect(find.textContaining('alterar para GEVEV — Gerência de Vigilância'), findsOneWidget);

        await tester.tap(find.byKey(const Key('lote-aplicar')));
        await _settle(tester);

        expect(repo.ajustarLoteCallCount, 1);
        expect(repo.lotesEnviados.single.toSet(), {'id-1', 'id-2'});
        expect(repo.ultimoAjusteLote!['alterarSetor'], isTrue);
        expect(repo.ultimoAjusteLote!['alterarLocalizacao'], isFalse);
        expect(find.textContaining('Atualizados: 2'), findsOneWidget);

        await tester.tap(find.byKey(const Key('lote-fechar')));
        await _settle(tester);

        // Lista preservada e atualizada; o não selecionado ficou intocado.
        expect(find.text('3 escaneados · 2 selecionados'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('coleta-item-id-1')),
            matching: find.textContaining('GEVEV'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('coleta-item-id-3')),
            matching: find.textContaining('GETEC'),
          ),
          findsOneWidget,
        );

        // O scanner continua lendo depois do lote.
        await _detectarEstavel(tester, ambiente.fakePlatform, '4');
        await _settle(tester);
        expect(find.text('4 escaneados · 3 selecionados'), findsOneWidget);
      },
    );

    testWidgets(
      'falha no lote: explica o erro, nada muda na lista e permite tentar '
      'de novo',
      (tester) async {
        final repo = repoCom(['1']);
        repo.erroAjustarLote = const AppException(
          '1 patrimônio(s) do lote foram alterados por outra operação.',
        );
        final ambiente = await pumpMassa(tester, repo: repo);
        await _detectarEstavel(tester, ambiente.fakePlatform, '1');
        await _settle(tester);

        await tester.tap(find.byKey(const Key('coleta-alterar-lote')));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('lote-alterar-setor')));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('lote-setor-dropdown')));
        await _settle(tester);
        await tester.tap(find.text('Gerência de Vigilância').last);
        await _settle(tester);
        await tester.tap(find.byKey(const Key('lote-aplicar')));
        await _settle(tester);

        expect(find.byKey(const Key('lote-erro')), findsOneWidget);
        expect(find.textContaining('alterados por outra operação'), findsOneWidget);
        expect(find.byKey(const Key('lote-aplicar')), findsOneWidget);

        repo.erroAjustarLote = null;
        await tester.tap(find.byKey(const Key('lote-aplicar')));
        await _settle(tester);
        expect(find.textContaining('Atualizados: 1'), findsOneWidget);
        expect(repo.ajustarLoteCallCount, 2);
      },
    );

    testWidgets(
      'lista grande (500 itens) é virtualizada e leituras consecutivas '
      'seguem funcionando sem exceções',
      (tester) async {
        final repo = repoCom(['9001', '9002', '9003']);
        final ambiente = await pumpMassa(tester, repo: repo);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(PatrimonioScannerPage)),
        );
        final coleta = container.read(scannerColetaControllerProvider.notifier);
        for (var i = 0; i < 500; i++) {
          coleta.adicionar(
            _patrimonio(id: 'bulk-$i', numero: '${100000 + i}'),
            ScannerOrigemConsulta.codigoBarras,
          );
        }
        await _settle(tester, vezes: 2);
        expect(find.text('500 escaneados · 500 selecionados'), findsOneWidget);
        expect(find.byType(ColetaItemTile).evaluate().length, lessThan(40));

        for (final n in ['9001', '9002', '9003']) {
          await _detectarEstavel(tester, ambiente.fakePlatform, n);
          await _settle(tester, vezes: 4);
        }
        expect(find.text('503 escaneados · 503 selecionados'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(ambiente.fakePlatform.stopCallCount, 0);
      },
    );
  });
}
