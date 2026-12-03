import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:invtec/core/config/platform_info.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/core/routing/nav_location.dart';
import 'package:invtec/core/theme/app_theme.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/patrimonios/presentation/patrimonio_scanner_providers.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_inicio_page.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_lista_page.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_providers.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_sessao_page.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_widgets.dart' show LeituraTile;
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';
import 'package:invtec/features/inventario/domain/conferencia_remoto.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/presentation/inventario_providers.dart';
import 'package:invtec/features/localizacoes/data/localizacao_repository_supabase.dart';
import 'package:invtec/features/localizacoes/domain/localizacao.dart';
import 'package:invtec/features/localizacoes/domain/localizacao_repository.dart';

import '../../auth/fake_auth_repository.dart';
import '../../patrimonios/fake_patrimonio_ocr_service.dart';
import '../../auth/fake_permissions_repository.dart';
import '../fake_inventario_repository.dart';

/// Armazenamento em memória SÓ para testes de widget (arquivos reais não
/// funcionam no relógio simulado do `testWidgets`). A durabilidade em disco é
/// coberta por `conferencia_store_test.dart`.
class MemoriaConferenciaStore implements ConferenciaStore {
  @override
  int get registrosEmQuarentena => 0;
  final Map<String, Map<String, EvidenciaLocal>> _e = {};
  final Map<String, Uint8List> _b = {};
  @override
  Future<List<EvidenciaLocal>> evidencias(String sessaoId) async => (_e[sessaoId]?.values.toList() ?? [])..sort((a, b) => a.criadaEm.compareTo(b.criadaEm));
  @override
  Future<void> salvarEvidencia(EvidenciaLocal e, {Uint8List? bytes}) async {
    if (bytes != null) _b[e.id] = bytes;
    (_e[e.sessaoId] ??= {})[e.id] = e;
  }
  @override
  Future<Uint8List> lerBytesEvidencia(EvidenciaLocal e) async => _b[e.id] ?? (throw EvidenciaIlegivelException(e.id));
  @override
  Future<void> apagarBytesEvidencia(EvidenciaLocal e) async {
    _b.remove(e.id);
    (_e[e.sessaoId] ??= {})[e.id] = e.copyWith(bytesRetidos: false);
  }
  @override
  Future<void> removerEvidencia(EvidenciaLocal e) async {
    _e[e.sessaoId]?.remove(e.id);
    _b.remove(e.id);
  }
  final Map<String, SessaoLocal> _s = {};
  final Map<String, Map<String, LeituraLocal>> _l = {};
  @override
  Future<List<SessaoLocal>> sessoes() async => _s.values.toList();
  @override
  Future<SessaoLocal?> sessao(String id) async => _s[id];
  @override
  Future<void> salvarSessao(SessaoLocal s) async => _s[s.id] = s;
  @override
  Future<List<LeituraLocal>> leituras(String sessaoId) async =>
      (_l[sessaoId]?.values.toList() ?? [])..sort((a, b) => a.lidoEm.compareTo(b.lidoEm));
  @override
  Future<void> salvarLeitura(LeituraLocal l) async => (_l[l.sessaoId] ??= {})[l.id] = l;
  /// Só teste: simula falha de gravação local (disco cheio/arquivo travado) na PRÓXIMA remoção.
  bool falharProximaRemocao = false;
  @override
  Future<void> removerLeitura(String sessaoId, String leituraId) async {
    if (falharProximaRemocao) {
      falharProximaRemocao = false;
      throw const FileSystemException('falha simulada de gravação');
    }
    _l[sessaoId]?.remove(leituraId);
  }
}

class _FakeLocalizacoes implements LocalizacaoRepository {
  @override
  Future<List<Localizacao>> listarPorSetor(String setorId, {bool somenteAtivas = true}) async => [
    Localizacao(id: 'loc-1', setorId: setorId, nome: 'SALA 1', ativo: true, criadoEm: DateTime(2026)),
    Localizacao(id: 'loc-2', setorId: setorId, nome: 'SALA 2', ativo: true, criadoEm: DateTime(2026)),
  ];
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

Profile _perfil(ProfilePerfil p) => Profile(
  id: 'user-a', nome: 'Maria Operadora', perfil: p, ativo: true, criadoEm: DateTime.utc(2026), atualizadoEm: DateTime.utc(2026),
  accessStatus: ProfileAccessStatus.active, rejectionCount: 0,
);

class _ProcessadorFalso implements ProcessadorImagem {
  const _ProcessadorFalso();
  @override
  Future<ImagemProcessada> processar(Uint8List original) async => ImagemProcessada(bytes: original, mime: 'image/jpeg');
}

class _SeletorFalso implements SeletorImagem {
  @override
  bool get temCamera => false;
  @override
  Future<Uint8List?> capturar() async => null;
  @override
  Future<Uint8List?> escolherArquivo() async => _proximaFoto;
}

Uint8List? _proximaFoto;

class _Ctx {
  _Ctx(this.repo, this.store, this.servico, this.salvos);
  final FakeInventarioRepository repo;
  final MemoriaConferenciaStore store;
  final ConferenciaServico servico;
  final List<(String, Uint8List, String)> salvos;
}

var _seq = 0;

Future<_Ctx> _pump(
  WidgetTester tester, {
  ProfilePerfil perfil = ProfilePerfil.operador,
  Set<String>? permissoes,
  FakeInventarioRepository? repo,
  Inventario? campanha,
  String envio = 'RESERVADO',
  bool abrirSessao = true,
  bool android = false,
  Size tamanho = const Size(1400, 2000),
  String rota = '/inventario/inv-1/conferir/sessao-1',
  bool sessaoPausada = false,
  // Como no app real: as telas ficam dentro de um ShellRoute (Navigator ANINHADO). Sem isso, o Navigator
  // mais próximo da página e o raiz (onde o showDialog abre) são o mesmo e certos erros de contexto não aparecem.
  bool comShell = false,
  // Cabeçalho do shell do celular (AppBar + ShellHeaderScope + SafeArea), como no AppShell real: o InvTecPageHeader
  // omite o título repetido. Usado nos testes de layout Android.
  bool shellMobile = false,
  // false: câmera ativa (MobileScanner) tem animação contínua e nunca "assenta"; usa pumps curtos.
  bool assentar = true,
  // Overrides extras (ex.: gancho de detecções da câmera) e consulta de cadastro própria do teste.
  List<Override> extras = const [],
  ConsultaPatrimonio? consulta,
}) async {
  tester.view.physicalSize = tamanho;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fake = repo ?? FakeInventarioRepository(campanhas: [campanha ?? campanhaExemplo()], indicadoresDados: indicadoresExemplo());
  addTearDown(fake.dispose);
  final store = MemoriaConferenciaStore();
  final servico = ConferenciaServico(
    repositorio: fake, store: store, userId: 'user-a', userNome: 'Maria Operadora',
    novoId: () => '00000000-0000-4000-8000-${(++_seq).toString().padLeft(12, '0')}',
  );
  addTearDown(servico.dispose);
  final evidenciaSvc = EvidenciaServico(repositorio: fake, store: store, userId: 'user-a', processador: const _ProcessadorFalso());
  addTearDown(evidenciaSvc.dispose);
  if (abrirSessao) {
    final c = campanha ?? campanhaExemplo();
    final s = SessaoLocal(
      id: 'sessao-1', inventarioId: c.id, inventarioNome: c.nome, userId: 'user-a', userNome: 'Maria Operadora',
      setorObservadoId: c.setorId, localizacaoId: 'loc-1', localizacaoNome: 'SALA 1', modoPesquisa: 'SOMENTE_GERENCIA',
      modoEnvio: envio, iniciadaEm: DateTime.utc(2026, 11, 20, 9), estado: EstadoSessaoLocal.ativa,
      politicaConservacao: c.politicaConservacao, politicaFotos: c.politicaFotos, versaoEscopoConhecida: 1, pausada: sessaoPausada,
    );
    await store.salvarSessao(s);
  }
  final salvos = <(String, Uint8List, String)>[];
  final auth = FakeAuthRepository(initialUserId: 'user-a', profileResolver: (_) => _perfil(perfil));
  addTearDown(auth.dispose);

  final rotas = <RouteBase>[
    GoRoute(path: '/inventario/:id', builder: (_, s) => Scaffold(body: Text('detalhe ${s.pathParameters['id']}')), routes: [
      GoRoute(path: 'conferir', builder: (_, s) => Scaffold(body: ConferenciaInicioPage(inventarioId: s.pathParameters['id']!)), routes: [
        GoRoute(path: ':sessaoId', builder: (_, s) => Scaffold(body: ConferenciaSessaoPage(inventarioId: s.pathParameters['id']!, sessaoId: s.pathParameters['sessaoId']!)), routes: [
          GoRoute(path: 'lista', builder: (_, s) => Scaffold(body: ConferenciaListaPage(inventarioId: s.pathParameters['id']!, sessaoId: s.pathParameters['sessaoId']!))),
        ]),
      ]),
    ]),
  ];
  final router = GoRouter(
    initialLocation: rota,
    routes: shellMobile
        ? [
            ShellRoute(
              builder: (_, state, child) {
                final titulo = NavLocation.tituloDe(state.uri.path);
                return ShellHeaderScope(
                  titulo: titulo,
                  child: Scaffold(appBar: AppBar(title: Text(titulo)), body: SafeArea(top: false, child: child)),
                );
              },
              routes: rotas,
            ),
          ]
        : comShell
        ? [ShellRoute(builder: (_, _, child) => Scaffold(body: child), routes: rotas)]
        : rotas,
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(ProviderScope(
    overrides: [
      authRepositoryProvider.overrideWithValue(auth),
      permissionsRepositoryProvider.overrideWithValue(permissoes == null ? FakePermissionsRepository.paraPerfil(perfil) : FakePermissionsRepository(chaves: permissoes)),
      inventarioRepositoryProvider.overrideWithValue(fake),
      inventarioDebounceProvider.overrideWithValue(const Duration(milliseconds: 50)),
      conferenciaServicoProvider.overrideWith((ref) async => servico),
      conferenciaStoreProvider.overrideWith((ref) async => store),
      evidenciaServicoProvider.overrideWith((ref) async => evidenciaSvc),
      seletorImagemProvider.overrideWithValue(_SeletorFalso()),
      pendenciasOutrosUsuariosProvider.overrideWith((ref) async => 0),
      consultaPatrimonioProvider.overrideWithValue(consulta ?? (t) async => t == '00045872'
          ? const ResultadoConsultaPatrimonio(
              VerificacaoCadastro.encontrado,
              InfoPatrimonioExibicao(nome: 'Notebook Dell', gerencia: 'GETEC', localizacao: 'SALA 2'),
            )
          : const ResultadoConsultaPatrimonio(VerificacaoCadastro.indisponivel)),
      ...extras,
      salvarArquivoProvider.overrideWithValue((n, b, m) async { salvos.add((n, b, m)); return true; }),
      localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoes()),
      isAndroidProvider.overrideWithValue(android),
    ],
    child: MaterialApp.router(theme: AppTheme.light, routerConfig: router),
  ));
  if (assentar) {
    await tester.pumpAndSettle();
  } else {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
  return _Ctx(fake, store, servico, salvos);
}

Future<void> _digitar(WidgetTester tester, String codigo) async {
  await tester.enterText(find.byKey(const Key('campo-tombamento')), codigo);
  await tester.tap(find.byKey(const Key('btn-registrar-manual')));
  await tester.pumpAndSettle();
}

String _cnt(WidgetTester tester, String chave) {
  // O número é o primeiro Text do bloco (o rótulo vem depois).
  final numero = find.descendant(of: find.byKey(Key(chave)), matching: find.byType(Text)).first;
  return tester.widget<Text>(numero).data!;
}

void main() {
  group('Sessão de conferência — Windows (digitação) e permissões', () {
    testWidgets('Windows: sem câmera, o campo de tombamento é o caminho principal', (tester) async {
      await _pump(tester);
      expect(find.textContaining('Leitura por câmera indisponível nesta plataforma'), findsOneWidget);
      expect(find.byKey(const Key('campo-tombamento')), findsOneWidget);
      expect(find.textContaining('SALA 1'), findsWidgets);
      expect(find.text('Envio reservado'), findsOneWidget);
    });

    testWidgets('modo reservado: leitura entra na lista local; não conta como confirmada; zeros preservados; nada enviado', (tester) async {
      final c = await _pump(tester);
      await _digitar(tester, '00045872');
      expect(_cnt(tester, 'cnt-total'), '1');
      expect(_cnt(tester, 'cnt-reservadas'), '1');
      expect(_cnt(tester, 'cnt-confirmadas'), '0'); // reservada NÃO é oficial
      expect(c.repo.lotesEnviados, isEmpty);
      expect((await c.store.leituras('sessao-1')).single.tombamento, '00045872');
      // último patrimônio identificado, com info cadastral + local da sessão + estado oficial pendente
      expect(find.byKey(const Key('ultima-leitura')), findsOneWidget);
      expect(find.text('Notebook Dell'), findsOneWidget);
      expect(find.text('Reservada'), findsOneWidget);
      expect(find.textContaining('Resultado oficial: ainda não confirmado pelo servidor'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 11)); // timer de sync não envia reservadas
      expect(c.repo.lotesEnviados, isEmpty);
    });

    testWidgets('modo automático: envia sozinho e mostra o resultado devolvido pelo servidor', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo())
        ..respostaItem = ((l) => ResultadoEnvioItem(id: l.id, status: 'ACEITA', resultado: 'DIVERGENTE_LOCALIZACAO', aceite: 'CONTABILIZAVEL', patrimonioId: 'p', conflito: true, versaoDefasada: true, versaoEscopoRecebimento: 2));
      final c = await _pump(tester, repo: repo, envio: 'AUTOMATICO');
      await _digitar(tester, '00045872');
      await tester.pumpAndSettle();
      expect(c.repo.lotesEnviados.length, 1);
      expect(_cnt(tester, 'cnt-confirmadas'), '1');
      expect(_cnt(tester, 'cnt-divergencias'), '1');
      expect(find.text('Encontrado em outra localização'), findsOneWidget);
      expect(find.textContaining('Contado como encontrado, com divergência pendente de revisão'), findsOneWidget);
      expect(find.textContaining('Conflito entre conferências'), findsOneWidget);
      expect(find.textContaining('escopo da campanha foi revisado'), findsOneWidget);
      expect(find.text('Confirmada pelo servidor'), findsOneWidget);
    });

    testWidgets('automático sem rede: leitura fica na fila ("aguardando envio") com aviso; não vira confirmada', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo())
        ..erroEnvio = const SemConexaoException('Não foi possível conectar.');
      final c = await _pump(tester, repo: repo, envio: 'AUTOMATICO');
      await _digitar(tester, 'T1');
      expect(_cnt(tester, 'cnt-pendentes'), '1');
      expect(_cnt(tester, 'cnt-confirmadas'), '0');
      expect(find.textContaining('Sem conexão: as leituras continuam salvas'), findsOneWidget);
      expect((await c.store.leituras('sessao-1')).single.estado, EstadoLeitura.aguardandoEnvio);
    });

    testWidgets('campanha suspensa: aviso claro e dados mantidos', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo())
        ..erroEnvio = const InventarioSuspensoException('suspenso');
      await _pump(tester, repo: repo, envio: 'AUTOMATICO');
      await _digitar(tester, 'T1');
      expect(find.textContaining('Campanha suspensa'), findsWidgets);
      expect(_cnt(tester, 'cnt-pendentes'), '1');
    });

    testWidgets('mesmo bem de novo: pede confirmação (nova conferência deliberada); gera outra leitura; botão "registrar novamente"', (tester) async {
      final c = await _pump(tester);
      await _digitar(tester, 'T1');
      await tester.enterText(find.byKey(const Key('campo-tombamento')), 'T1');
      await tester.tap(find.byKey(const Key('btn-registrar-manual')));
      await tester.pumpAndSettle();
      expect(find.text('Bem já conferido nesta sessão'), findsOneWidget);
      expect(find.textContaining('continua contando UMA vez'), findsOneWidget);
      await tester.tap(find.byKey(const Key('btn-confirma-nova')));
      await tester.pumpAndSettle();
      expect(_cnt(tester, 'cnt-total'), '2');
      await tester.tap(find.byKey(const Key('btn-registrar-novamente')));
      await tester.pumpAndSettle();
      final ls = await c.store.leituras('sessao-1');
      expect(ls.length, 3);
      expect(ls.map((l) => l.id).toSet().length, 3); // UUIDs distintos
    });

    testWidgets('política de conservação obrigatória: pede a avaliação antes de registrar', (tester) async {
      final campanha = Inventario(
        id: 'inv-1', nome: 'Obrig', exercicio: 2026, identificacao: 'I', setorId: 'setor-getec', periodoInicio: null, periodoFim: null,
        dataReferencia: null, status: 'EM_ANDAMENTO', criteriosStatus: const ['DISPONIVEL'], versaoEscopoAtual: 1,
        politicaFotos: 'OPCIONAIS', politicaConservacao: 'OBRIGATORIA', politicaAprovacao: 'PERMITE_AUTOAPROVACAO', criadoEm: null,
      );
      final c = await _pump(tester, campanha: campanha);
      await tester.enterText(find.byKey(const Key('campo-tombamento')), 'T1');
      await tester.tap(find.byKey(const Key('btn-registrar-manual')));
      await tester.pumpAndSettle();
      expect(find.text('Estado de conservação'), findsOneWidget);
      expect(find.byKey(const Key('cons-NAO_AVALIADO')), findsNothing); // política obrigatória: sem "não avaliado"
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-cons-ok'))).onPressed, isNull);
      await tester.tap(find.byKey(const Key('cons-REGULAR')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('btn-cons-ok')));
      await tester.pumpAndSettle();
      expect((await c.store.leituras('sessao-1')).single.estadoConservacao, 'REGULAR');
    });

    testWidgets('pausar para a conferência; Android pausado mostra a câmera parada (sem abrir a câmera)', (tester) async {
      final c = await _pump(tester, android: true, sessaoPausada: true);
      expect(find.byKey(const Key('camera-parada')), findsOneWidget);
      expect(find.textContaining('pausada'), findsWidgets);
      expect((await c.store.sessao('sessao-1'))!.pausada, isTrue);
      await tester.tap(find.byKey(const Key('btn-pausar')));
      await tester.pump();
      expect((await c.store.sessao('sessao-1'))!.pausada, isFalse);
    });

    testWidgets('encerrar com leituras só no aparelho: aviso explícito, nada é descartado', (tester) async {
      final c = await _pump(tester);
      await _digitar(tester, 'T1');
      await tester.tap(find.byKey(const Key('btn-encerrar')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('btn-confirma-encerrar')));
      await tester.pumpAndSettle();
      expect(find.text('Há leituras ainda não enviadas'), findsOneWidget);
      expect(find.textContaining('MANTIDAS aqui'), findsOneWidget);
      expect(c.repo.sessoesEncerradas, isEmpty);
      await tester.tap(find.byKey(const Key('btn-encerrar-com-pendencias')));
      await tester.pumpAndSettle();
      expect(c.repo.sessoesEncerradas, ['sessao-1']);
      expect(c.repo.pendenciasDeclaradas.last, ('sessao-1', 1));
      expect((await c.store.leituras('sessao-1')).length, 1);
      expect(find.text('Encerrada, com leituras a enviar'), findsOneWidget);
    });
  });

  group('Lista da sessão', () {
    const rotaLista = '/inventario/inv-1/conferir/sessao-1/lista';

    Future<_Ctx> comReservadas(WidgetTester tester, {int n = 4, bool comShell = false}) async {
      final c = await _pump(tester, rota: rotaLista, comShell: comShell);
      for (var i = 1; i <= n; i++) {
        await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: '000$i');
      }
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('seleção parcial envia só as escolhidas; as demais permanecem reservadas', (tester) async {
      final c = await comReservadas(tester);
      final ls = await c.store.leituras('sessao-1');
      await tester.tap(find.byKey(Key('sel-${ls[0].id}')));
      await tester.tap(find.byKey(Key('sel-${ls[2].id}')));
      await tester.pump();
      expect(find.text('Enviar selecionadas (2)'), findsOneWidget);
      await tester.tap(find.byKey(const Key('btn-enviar-selecionadas')));
      await tester.pumpAndSettle();
      expect(c.repo.lotesEnviados.single.map((l) => l.tombamento), ['0001', '0003']);
      final depois = await c.store.leituras('sessao-1');
      expect(depois.where((l) => l.estado == EstadoLeitura.confirmada).length, 2);
      expect(depois.where((l) => l.estado == EstadoLeitura.reservada).length, 2); // restantes intactas
      expect(find.textContaining('Itens não enviados foram mantidos'), findsOneWidget);
    });

    testWidgets('enviar todas; zeros à esquerda; resultados e estados aparecem', (tester) async {
      final c = await comReservadas(tester, n: 3);
      await tester.tap(find.byKey(const Key('btn-enviar-todas')));
      await tester.pumpAndSettle();
      expect(c.repo.lotesEnviados.single.map((l) => l.tombamento), ['0001', '0002', '0003']);
      expect(find.descendant(of: find.byType(Card), matching: find.text('Confirmada pelo servidor')), findsNWidgets(3));
      expect(find.text('Enviar todas (0)'), findsOneWidget);
    });

    testWidgets('remover leitura NÃO enviada (com confirmação); leitura aceita não tem botão de remover', (tester) async {
      final c = await comReservadas(tester, n: 2);
      final ls = await c.store.leituras('sessao-1');
      await tester.tap(find.byKey(Key('remover-${ls[1].id}')));
      await tester.pumpAndSettle();
      expect(find.textContaining('diferente da anulação administrativa'), findsOneWidget);
      await tester.tap(find.byKey(const Key('btn-confirma-remover')));
      await tester.pumpAndSettle();
      expect((await c.store.leituras('sessao-1')).length, 1);
      await tester.tap(find.byKey(const Key('btn-enviar-todas')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('remover-${ls[0].id}')), findsNothing); // aceita: sem remoção local
      expect(find.byKey(Key('editar-${ls[0].id}')), findsNothing);
    });

    // ---- Remoção individual no app real (ShellRoute = Navigator aninhado) — regressão do defeito do Windows ----
    group('remoção individual (como no app: dentro de ShellRoute)', () {
      Future<void> abrirDialogo(WidgetTester tester, LeituraLocal l) async {
        await tester.tap(find.byKey(Key('remover-${l.id}')));
        await tester.pumpAndSettle();
        expect(find.text('Remover leitura deste aparelho'), findsOneWidget);
      }

      testWidgets('Cancelar fecha o diálogo, mantém a tela da lista e não modifica nada', (tester) async {
        final c = await comReservadas(tester, n: 2, comShell: true);
        final antes = await c.store.leituras('sessao-1');
        await abrirDialogo(tester, antes[0]);
        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing, reason: 'diálogo fechado');
        expect(find.byType(ConferenciaListaPage), findsOneWidget, reason: 'continua na lista (não navegou para trás)');
        expect((await c.store.leituras('sessao-1')).map((l) => l.id), antes.map((l) => l.id));
        expect(find.text('Enviar todas (2)'), findsOneWidget);
      });

      testWidgets('Remover: remove SÓ a leitura escolhida, fecha o diálogo, atualiza lista e contadores', (tester) async {
        final c = await comReservadas(tester, n: 2, comShell: true);
        final antes = await c.store.leituras('sessao-1');
        await abrirDialogo(tester, antes[1]);
        await tester.tap(find.byKey(const Key('btn-confirma-remover')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(ConferenciaListaPage), findsOneWidget);
        final depois = await c.store.leituras('sessao-1');
        expect(depois.map((l) => l.id), [antes[0].id], reason: 'a outra leitura reservada foi preservada');
        expect(find.text('Enviar todas (1)'), findsOneWidget, reason: 'contador atualizado na hora');
        expect(find.byKey(Key('remover-${antes[1].id}')), findsNothing);
        expect(find.byKey(Key('remover-${antes[0].id}')), findsOneWidget);
        expect(c.repo.lotesEnviados, isEmpty, reason: 'nada foi enviado nem anulado no servidor');
      });

      testWidgets('leitura já enviada, em trânsito ou já tentada NÃO pode ser removida (nem tem botão)', (tester) async {
        final c = await comReservadas(tester, n: 3, comShell: true);
        final ls = await c.store.leituras('sessao-1');
        // 1ª: enviada de verdade e aceita pelo servidor (fluxo real) → sem botão na tela
        await c.servico.sincronizar('sessao-1', apenasIds: {ls[0].id}, forcar: true);
        await tester.pumpAndSettle();
        expect(find.byKey(Key('remover-${ls[0].id}')), findsNothing);
        // 2ª em trânsito e 3ª já tentada (pode ter chegado ao servidor): o serviço recusa mesmo se a tela estiver defasada
        await c.store.salvarLeitura(ls[1].copyWith(estado: EstadoLeitura.enviando, tentativas: 1));
        await c.store.salvarLeitura(ls[2].copyWith(estado: EstadoLeitura.aguardandoEnvio, tentativas: 1));
        for (final l in ls) {
          await expectLater(c.servico.removerLeitura('sessao-1', l.id), throwsA(isA<AppException>()));
        }
        expect((await c.store.leituras('sessao-1')).length, 3, reason: 'nada foi apagado');
      });

      testWidgets('se a remoção falhar: mensagem clara, registro intacto e nova tentativa possível', (tester) async {
        final c = await comReservadas(tester, n: 1, comShell: true);
        final l = (await c.store.leituras('sessao-1')).single;
        c.store.falharProximaRemocao = true;
        await abrirDialogo(tester, l);
        await tester.tap(find.byKey(const Key('btn-confirma-remover')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('Não foi possível remover'), findsOneWidget);
        expect((await c.store.leituras('sessao-1')).length, 1, reason: 'registro intacto');
        await abrirDialogo(tester, l); // nova tentativa segura
        await tester.tap(find.byKey(const Key('btn-confirma-remover')));
        await tester.pumpAndSettle();
        expect((await c.store.leituras('sessao-1')), isEmpty);
      });

      testWidgets('tela da sessão e lista ficam sincronizadas; cartão da última leitura é limpo ao descartar/remover', (tester) async {
        final c = await _pump(tester, comShell: true);
        await _digitar(tester, '0001');
        await _digitar(tester, '0002');
        expect(_cnt(tester, 'cnt-total'), '2');
        expect(find.byKey(const Key('ultima-leitura')), findsOneWidget);
        expect(find.text('Reservada'), findsOneWidget);

        // vai para a lista (push), remove a ÚLTIMA leitura (0002) e volta
        await tester.tap(find.byKey(const Key('btn-lista')));
        await tester.pumpAndSettle();
        final ls = await c.store.leituras('sessao-1');
        await tester.tap(find.byKey(Key('remover-${ls[1].id}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('btn-confirma-remover')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(ConferenciaListaPage), findsOneWidget);
        tester.state<NavigatorState>(find.byType(Navigator).last).maybePop();
        await tester.pumpAndSettle();
        // sessão: contadores atualizados; o cartão da leitura removida NÃO fica como "fantasma"
        expect(_cnt(tester, 'cnt-total'), '1');
        expect(find.byKey(const Key('ultima-leitura')), findsNothing);
      });

      testWidgets('descartar: o cartão da última leitura some (não mostra "Descartada" como resultado)', (tester) async {
        final c = await _pump(tester, comShell: true);
        await _digitar(tester, '0001');
        expect(find.byKey(const Key('ultima-leitura')), findsOneWidget);
        final (d, _) = await c.servico.descartarPendentes('sessao-1');
        expect(d, 1);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('ultima-leitura')), findsNothing);
        expect(find.text('Descartada'), findsNothing);
        expect(_cnt(tester, 'cnt-total'), '0');
      });

      testWidgets('diálogos da tela da sessão (encerrar) também fecham corretamente dentro do ShellRoute', (tester) async {
        await _pump(tester, comShell: true);
        await tester.tap(find.byKey(const Key('btn-encerrar')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(const Key('btn-encerrar')), findsOneWidget, reason: 'continua na tela da sessão');
      });

      testWidgets('descartar todas continua funcionando (1 → 0) e a lista da sessão fica sincronizada', (tester) async {
        final c = await comReservadas(tester, n: 2, comShell: true);
        await tester.tap(find.byKey(const Key('btn-descartar')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('campo-confirma-descartar')), 'DESCARTAR');
        await tester.pump();
        await tester.tap(find.byKey(const Key('btn-descartar-ok')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('2 leitura(s) descartada(s)'), findsOneWidget);
        expect(find.text('Enviar todas (0)'), findsOneWidget);
        expect((await c.store.leituras('sessao-1')).every((l) => l.estado == EstadoLeitura.descartada), isTrue);
      });
    });

    testWidgets('editar observação de leitura não enviada', (tester) async {
      final c = await comReservadas(tester, n: 1);
      final l = (await c.store.leituras('sessao-1')).single;
      await tester.tap(find.byKey(Key('editar-${l.id}')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('campo-observacao')), 'etiqueta rasgada');
      await tester.tap(find.text('Salvar'));
      await tester.pumpAndSettle();
      expect((await c.store.leituras('sessao-1')).single.observacao, 'etiqueta rasgada');
    });

    testWidgets('exportar TXT e PDF entregam arquivos reais (e o aviso de estado local)', (tester) async {
      final c = await comReservadas(tester, n: 2);
      await tester.tap(find.byKey(const Key('btn-exportar-txt')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('btn-exportar-pdf')));
      await tester.pumpAndSettle();
      expect(c.salvos.length, 2);
      expect(c.salvos[0].$1, endsWith('.txt'));
      final txt = utf8.decode(c.salvos[0].$2);
      expect(txt, contains('0001'));
      expect(txt, contains('Reservada'));
      expect(c.salvos[1].$1, endsWith('.pdf'));
      expect(String.fromCharCodes(c.salvos[1].$2.sublist(0, 4)), '%PDF');
    });

    testWidgets('descartar exige digitar DESCARTAR e explica as consequências', (tester) async {
      final c = await comReservadas(tester, n: 2);
      await tester.ensureVisible(find.byKey(const Key('btn-descartar')));
      await tester.tap(find.byKey(const Key('btn-descartar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('IRREVERSÍVEL neste aparelho'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-descartar-ok'))).onPressed, isNull);
      await tester.enterText(find.byKey(const Key('campo-confirma-descartar')), 'DESCARTAR');
      await tester.pump();
      await tester.tap(find.byKey(const Key('btn-descartar-ok')));
      await tester.pumpAndSettle();
      final ls = await c.store.leituras('sessao-1');
      expect(ls.every((l) => l.estado == EstadoLeitura.descartada), isTrue);
    });

    testWidgets('requer atenção: aparece com o motivo e pode ser corrigida', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo())
        ..respostaItem = ((l) => ResultadoEnvioItem(id: l.id, status: 'REJEITADA', motivo: 'CONSERVACAO_OBRIGATORIA'));
      final c = await _pump(tester, repo: repo, rota: rotaLista);
      await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: 'T1');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('btn-enviar-todas')));
      await tester.pumpAndSettle();
      expect(find.text('Requer atenção'), findsWidgets);
      expect(find.textContaining('avaliação de conservação'), findsOneWidget);
      final l = (await c.store.leituras('sessao-1')).single;
      expect(find.byKey(Key('editar-${l.id}')), findsOneWidget);
    });
  });

  group('Início da conferência', () {
    const rotaInicio = '/inventario/inv-1/conferir';

    testWidgets('sem permissão de conferir (CONSULTA): acesso recusado', (tester) async {
      await _pump(tester, perfil: ProfilePerfil.consulta, rota: rotaInicio, abrirSessao: false);
      expect(find.textContaining('não possui permissão para conferir'), findsOneWidget);
      expect(find.byKey(const Key('btn-abrir-sessao')), findsNothing);
    });

    testWidgets('OPERADOR abre sessão: campanha, pesquisa, local e modo de envio chegam ao servidor', (tester) async {
      final c = await _pump(tester, rota: rotaInicio, abrirSessao: false);
      expect(find.textContaining('exige conexão e autorização do servidor'), findsOneWidget);
      await tester.tap(find.byKey(const Key('pesq-geral')));
      await tester.tap(find.byKey(const Key('envio-reservado')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('dd-local')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SALA 2').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('btn-abrir-sessao')));
      await tester.pumpAndSettle();
      final a = c.repo.sessoesAbertas.single;
      expect(a['inv'], 'inv-1');
      expect(a['loc'], 'loc-2');
      expect(a['pesq'], 'GERAL');
      expect(a['envio'], 'RESERVADO');
      final locais = await c.store.sessoes();
      expect(locais.single.localizacaoNome, 'SALA 2');
      expect(find.byKey(const Key('campo-tombamento')), findsOneWidget); // foi para a tela de conferência
    });

    testWidgets('abrir sessão exige localização; sem conexão a mensagem explica a diferença para sessões já abertas', (tester) async {
      final repo = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo())
        ..erroAbrirSessao = const SemConexaoException('x');
      await _pump(tester, repo: repo, rota: rotaInicio, abrirSessao: false);
      await tester.tap(find.byKey(const Key('btn-abrir-sessao')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Selecione a localização física'), findsOneWidget);
      await tester.tap(find.byKey(const Key('dd-local')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SALA 1').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('btn-abrir-sessao')));
      await tester.pumpAndSettle();
      expect(find.textContaining('exige conexão com o servidor. Uma sessão já aberta continua funcionando offline'), findsOneWidget);
    });

    testWidgets('sessão já aberta neste aparelho pode ser retomada; campanha suspensa não abre nova', (tester) async {
      await _pump(tester, rota: rotaInicio, campanha: campanhaExemplo(status: 'SUSPENSO'));
      expect(find.byKey(const Key('sessao-sessao-1')), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Continuar'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('btn-abrir-sessao'))).onPressed, isNull);
      expect(find.textContaining('não aceita novas sessões'), findsOneWidget);
      expect(find.textContaining('envio ao servidor fica bloqueado até a retomada da campanha'), findsOneWidget);
      expect(find.textContaining('Sessões já abertas neste aparelho continuam disponíveis para envio'), findsNothing);
    });

    testWidgets('aviso de leituras pendentes deixadas por OUTRO usuário no aparelho', (tester) async {
      tester.view.physicalSize = const Size(1400, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fake = FakeInventarioRepository(campanhas: [campanhaExemplo()], indicadoresDados: indicadoresExemplo());
      addTearDown(fake.dispose);
      final auth = FakeAuthRepository(initialUserId: 'user-a', profileResolver: (_) => _perfil(ProfilePerfil.operador));
      addTearDown(auth.dispose);
      final servico = ConferenciaServico(repositorio: fake, store: MemoriaConferenciaStore(), userId: 'user-a');
      addTearDown(servico.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(auth),
          permissionsRepositoryProvider.overrideWithValue(FakePermissionsRepository.paraPerfil(ProfilePerfil.operador)),
          inventarioRepositoryProvider.overrideWithValue(fake),
          conferenciaServicoProvider.overrideWith((ref) async => servico),
          pendenciasOutrosUsuariosProvider.overrideWith((ref) async => 7),
          localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoes()),
        ],
        child: MaterialApp(theme: AppTheme.light, home: const Scaffold(body: ConferenciaInicioPage(inventarioId: 'inv-1'))),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('7 leitura(s) pendente(s) neste aparelho deixadas por OUTRO usuário'), findsOneWidget);
      expect(find.textContaining('não foram apagadas'), findsOneWidget);
    });
  });

  group('Fotografias na conferência', () {
    final obrigatoria = Inventario(
      id: 'inv-1', nome: 'Com fotos', exercicio: 2026, identificacao: 'I', setorId: 'setor-getec', periodoInicio: null, periodoFim: null,
      dataReferencia: null, status: 'EM_ANDAMENTO', criteriosStatus: const ['DISPONIVEL'], versaoEscopoAtual: 1,
      politicaFotos: 'OBRIGATORIAS_TODOS', politicaConservacao: 'OPCIONAL', politicaAprovacao: 'PERMITE_AUTOAPROVACAO', criadoEm: null,
    );

    testWidgets('Windows: só seleção de arquivo (sem botões de câmera); foto entra cifrada/pendente e aparece com estado', (tester) async {
      _proximaFoto = Uint8List.fromList([0xFF, 0xD8, 0xFF, ...List<int>.filled(300, 7)]);
      final c = await _pump(tester, envio: 'RESERVADO');
      await _digitar(tester, 'T1');
      expect(find.byKey(const Key('foto-arquivo')), findsOneWidget);
      expect(find.byKey(const Key('foto-cam-ETIQUETA')), findsNothing);
      expect(find.textContaining('Fotografias desta leitura (0/5)'), findsOneWidget);
      await tester.tap(find.byKey(const Key('foto-arquivo')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Fotografias desta leitura (1/5)'), findsOneWidget);
      expect(find.text('Foto pendente de envio'), findsOneWidget);
      final ev = await c.store.evidencias('sessao-1');
      expect(ev.single.estado, EstadoEvidencia.pendente);
      expect(ev.single.leituraId, (await c.store.leituras('sessao-1')).single.id);
      expect(c.repo.uploads, isEmpty); // nada foi enviado nem "confirmado" sozinho
      expect(find.textContaining('NÃO são evidência oficial'), findsOneWidget);
    });

    testWidgets('política OBRIGATÓRIA: avisa que só vale após confirmação do servidor; permite justificar a ausência', (tester) async {
      final c = await _pump(tester, campanha: obrigatoria, envio: 'AUTOMATICO');
      await _digitar(tester, 'T1');
      await tester.pumpAndSettle();
      expect(find.textContaining('Foto EXIGIDA pela campanha: ainda não cumprida'), findsOneWidget);
      await tester.tap(find.byKey(const Key('btn-justificar-foto')));
      await tester.pumpAndSettle();
      expect(find.textContaining('revisão de ADMIN/GESTOR'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('campo-just-foto')), 'câmera do aparelho sem permissão de uso');
      await tester.pump();
      await tester.tap(find.byKey(const Key('btn-just-foto-ok')));
      await tester.pumpAndSettle();
      expect(c.repo.justificativas.length, 1);
      expect(find.textContaining('A foto continua pendente até a análise'), findsOneWidget);
    });

    testWidgets('limite de 5: botão de adicionar é desativado', (tester) async {
      _proximaFoto = Uint8List.fromList([0xFF, 0xD8, 0xFF, ...List<int>.filled(100, 3)]);
      await _pump(tester, envio: 'RESERVADO');
      await _digitar(tester, 'T1');
      for (var i = 0; i < 5; i++) {
        await tester.tap(find.byKey(const Key('foto-arquivo')));
        await tester.pumpAndSettle();
      }
      expect(find.textContaining('(5/5)'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(find.byKey(const Key('foto-arquivo'))).onPressed, isNull);
      expect(find.text('Limite de fotografias atingido.'), findsOneWidget);
    });
  });

  group('Layouts', () {
    for (final (nome, tam) in [('celular', const Size(390, 844)), ('desktop', const Size(1400, 900)), ('janela estreita', const Size(520, 700))]) {
      testWidgets('sessão, lista e início sem overflow — $nome', (tester) async {
        for (final rota in ['/inventario/inv-1/conferir/sessao-1', '/inventario/inv-1/conferir/sessao-1/lista', '/inventario/inv-1/conferir']) {
          final c = await _pump(tester, rota: rota, tamanho: tam);
          await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: '00045872', observacao: 'obs longa ' * 5);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$rota em $nome');
        }
      });
    }
  });

  // Revisão de UI/UX Android: larguras reais de celular × fonte ampliada. Cada teste verifica o que o
  // usuário percebe — identificadores/datas em UMA linha, nada fora da tela, alvos de toque ≥ 48 dp e
  // nenhuma exceção de layout (RenderFlex overflow etc.).
  group('Layout Android responsivo', () {
    const larguras = [320.0, 360.0, 393.0, 412.0, 480.0];
    const escalas = [1.0, 1.3, 1.5];
    const rotaSessao = '/inventario/inv-1/conferir/sessao-1';
    const rotaLista = '$rotaSessao/lista';
    // Tombamento com zeros à esquerda e um alfanumérico longo: nunca podem quebrar no meio.
    const tombLongo = 'ABC-000001234567890';

    void escalar(WidgetTester tester, double escala) {
      tester.platformDispatcher.textScaleFactorTestValue = escala;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }

    /// Rola a lista da página (sem arrastar com o dedo: um arrasto pode cair sobre um campo/rolagem
    /// horizontal e não mover a página) até o widget ser construído e depois o deixa visível.
    Future<void> rolarAte(WidgetTester tester, Finder f) async {
      final rolagem = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
      final pos = tester.state<ScrollableState>(rolagem).position;
      if (f.evaluate().isEmpty) {
        pos.jumpTo(0);
        await tester.pump();
        while (f.evaluate().isEmpty && pos.pixels < pos.maxScrollExtent) {
          pos.jumpTo((pos.pixels + 200).clamp(0.0, pos.maxScrollExtent));
          await tester.pump();
        }
      }
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
    }

    /// O texto cabe em UMA linha (altura do parágrafo ≤ ~1 linha da fonte ampliada) e dentro da largura.
    void umaLinha(WidgetTester tester, Finder f, double largura, String motivo) {
      expect(f, findsWidgets, reason: motivo);
      for (final e in f.evaluate()) {
        final rp = tester.renderObject<RenderParagraph>(find.descendant(of: find.byElementPredicate((x) => x == e), matching: find.byType(RichText)).first);
        final fonte = rp.text.style?.fontSize ?? 14;
        expect(rp.size.height, lessThanOrEqualTo(rp.textScaler.scale(fonte) * 1.7), reason: '$motivo: quebrou em mais de uma linha');
        final r = tester.getRect(find.byElementPredicate((x) => x == e).first);
        expect(r.left, greaterThanOrEqualTo(-0.5), reason: '$motivo: saiu pela esquerda');
        expect(r.right, lessThanOrEqualTo(largura + 0.5), reason: '$motivo: saiu pela direita');
      }
    }

    void dentroDaTela(WidgetTester tester, Finder f, Size tela, String motivo, {double insetInferior = 0, double alvoMinimo = 48}) {
      expect(f, findsOneWidget, reason: motivo);
      final r = tester.getRect(f);
      expect(r.left, greaterThanOrEqualTo(-0.5), reason: '$motivo: esquerda');
      expect(r.right, lessThanOrEqualTo(tela.width + 0.5), reason: '$motivo: direita');
      expect(r.top, greaterThanOrEqualTo(-0.5), reason: '$motivo: topo');
      expect(r.bottom, lessThanOrEqualTo(tela.height - insetInferior + 0.5), reason: '$motivo: coberto pela barra do sistema');
      expect(r.height, greaterThanOrEqualTo(alvoMinimo - 0.5), reason: '$motivo: alvo de toque < $alvoMinimo dp');
    }

    for (final w in larguras) {
      for (final escala in escalas) {
        final tela = Size(w, 800);

        testWidgets('sessão (leitura reservada): ${w.toInt()} dp, fonte ${escala}x', (tester) async {
          escalar(tester, escala);
          final c = await _pump(tester, android: true, shellMobile: true, tamanho: tela, sessaoPausada: true);
          await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: '00045872');
          await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: tombLongo, observacao: 'obs longa ' * 6);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'sem overflow');
          // Painel de contagem: cada bloco dentro da largura da tela, número em uma linha.
          for (final k in ['cnt-total', 'cnt-reservadas', 'cnt-confirmadas', 'cnt-pendentes']) {
            final b = find.byKey(Key(k));
            await rolarAte(tester, b);
            expect(tester.getRect(b).right, lessThanOrEqualTo(w + 0.5), reason: k);
            umaLinha(tester, find.descendant(of: b, matching: find.byType(Text)).first, w, k);
          }
          // Campo e botão de registrar: legíveis e acessíveis.
          final campo = find.byKey(const Key('campo-tombamento'));
          await rolarAte(tester, campo);
          expect(tester.getRect(campo).right, lessThanOrEqualTo(w + 0.5));
          expect(tester.getSize(campo).height, greaterThanOrEqualTo(48));
          final reg = find.byKey(const Key('btn-registrar-manual'));
          await rolarAte(tester, reg);
          dentroDaTela(tester, reg, tela, 'registrar');
          // Ações da sessão: todas alcançáveis (rolando) e com alvo ≥ 48 dp.
          for (final k in ['btn-pausar', 'btn-lista', 'btn-revisar-enviar', 'btn-encerrar']) {
            final b = find.byKey(Key(k));
            await rolarAte(tester, b);
            await tester.pumpAndSettle();
            dentroDaTela(tester, b, tela, k);
          }
          expect(tester.takeException(), isNull);
        });

        testWidgets('lista: tombamento/data em uma linha e ações ≥ 48 dp — ${w.toInt()} dp, fonte ${escala}x', (tester) async {
          escalar(tester, escala);
          final c = await _pump(tester, android: true, shellMobile: true, tamanho: tela, rota: rotaLista);
          await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: '00045872');
          await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: tombLongo, observacao: 'obs longa ' * 6);
          await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: '0000000000');
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'sem overflow');
          final ls = await c.store.leituras('sessao-1');
          final rolagem = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
          for (final l in ls) {
            final cartao = find.byKey(Key('leitura-${l.id}'));
            await tester.scrollUntilVisible(cartao, 150, scrollable: rolagem);
            await tester.pumpAndSettle();
            // Zeros preservados e cada identificador numa linha só.
            umaLinha(tester, find.descendant(of: cartao, matching: find.text(l.tombamento)), w, 'tombamento ${l.tombamento}');
            // Datas/horas: o padrão dd/mm/aaaa hh:mm nunca é partido em duas linhas.
            umaLinha(tester, find.descendant(of: cartao, matching: find.textContaining(RegExp(r'\d{2}/\d{2}/\d{4}'))), w, 'data/hora');
            // Ações por registro com área de toque adequada e dentro da tela (acima da barra de envio).
            for (final k in ['sel-${l.id}', 'editar-${l.id}', 'remover-${l.id}']) {
              final b = find.byKey(Key(k));
              await tester.ensureVisible(b);
              await tester.pumpAndSettle();
              dentroDaTela(tester, b, tela, k);
            }
          }
          // Barra de envio sempre visível e acima da barra do sistema.
          dentroDaTela(tester, find.byKey(const Key('btn-enviar-todas')), tela, 'enviar todas');
          dentroDaTela(tester, find.byKey(const Key('btn-enviar-selecionadas')), tela, 'enviar selecionadas');
          expect(tester.takeException(), isNull);
        });

        testWidgets('início da conferência: ${w.toInt()} dp, fonte ${escala}x', (tester) async {
          escalar(tester, escala);
          await _pump(tester, android: true, shellMobile: true, tamanho: tela, rota: '/inventario/inv-1/conferir');
          expect(tester.takeException(), isNull);
          final b = find.byKey(const Key('btn-abrir-sessao'));
          await tester.ensureVisible(b);
          await tester.pumpAndSettle();
          dentroDaTela(tester, b, tela, 'abrir sessão', alvoMinimo: 40);
        });
      }
    }

    for (final w in [320.0, 393.0]) {
      testWidgets('fotos: cartão da evidência compacto, sem quebra letra a letra — ${w.toInt()} dp, fonte 1.5x', (tester) async {
        escalar(tester, 1.5);
        _proximaFoto = Uint8List.fromList([0xFF, 0xD8, 0xFF, ...List<int>.filled(2300, 7)]);
        final tela = Size(w, 800);
        final c = await _pump(tester, android: false, shellMobile: true, tamanho: tela, envio: 'RESERVADO');
        await _digitar(tester, '00045872');
        for (var i = 0; i < 2; i++) {
          await rolarAte(tester, find.byKey(const Key('foto-arquivo')));
          await tester.tap(find.byKey(const Key('foto-arquivo')));
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
        final ev = await c.store.evidencias('sessao-1');
        expect(ev.length, 2);
        for (final e in ev) {
          final cartao = find.byKey(Key('evidencia-${e.id}'));
          await rolarAte(tester, cartao);
          expect(tester.getRect(cartao).right, lessThanOrEqualTo(w + 0.5));
          // Estado local ("pendente de envio") nunca se confunde com confirmado.
          expect(find.descendant(of: cartao, matching: find.textContaining('pendente')), findsWidgets);
          expect(find.descendant(of: cartao, matching: find.textContaining('confirmada')), findsNothing);
          final remover = find.byKey(Key('remover-foto-${e.id}'));
          await rolarAte(tester, remover);
          dentroDaTela(tester, remover, tela, 'remover foto');
          // Nenhum rótulo do cartão vira uma coluna de letras (altura ≤ 3 linhas).
          for (final t in find.descendant(of: cartao, matching: find.byType(Text)).evaluate()) {
            final rp = tester.renderObject<RenderParagraph>(find.descendant(of: find.byElementPredicate((x) => x == t), matching: find.byType(RichText)).first);
            final fonte = rp.text.style?.fontSize ?? 14;
            expect(rp.size.height, lessThanOrEqualTo(rp.textScaler.scale(fonte) * 1.7 * 3), reason: 'texto do cartão muito quebrado');
          }
        }
      });
    }

    // Composição do scanner com a câmera ATIVA (no teste não há câmera real: aparece o estado de
    // inicialização/indisponível). O painel precisa caber na largura e manter campo + Registrar à mão.
    for (final (w, escala) in [(320.0, 1.5), (360.0, 1.0), (412.0, 1.3)]) {
      testWidgets('scanner com câmera ativa: ${w.toInt()} dp, fonte ${escala}x', (tester) async {
        escalar(tester, escala);
        final tela = Size(w, 800);
        await _pump(tester, android: true, shellMobile: true, tamanho: tela, assentar: false);
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        final estado = find.byWidgetPredicate(
          (x) => x.key is ValueKey<String> && const ['camera-iniciando', 'camera-indisponivel', 'camera-permissao-negada'].contains((x.key! as ValueKey<String>).value),
        );
        expect(estado, findsOneWidget, reason: 'a câmera mostra um estado explícito (iniciando/indisponível/negada)');
        final r = tester.getRect(estado);
        expect(r.left, greaterThanOrEqualTo(-0.5));
        expect(r.right, lessThanOrEqualTo(w + 0.5));
        // O campo de tombamento e o Registrar continuam alcançáveis sem sair da página.
        for (final k in ['campo-tombamento', 'btn-registrar-manual']) {
          final f = find.byKey(Key(k));
          await tester.ensureVisible(f);
          await tester.pump(const Duration(milliseconds: 100));
          dentroDaTela(tester, f, tela, k, alvoMinimo: k == 'campo-tombamento' ? 48 : 48);
        }
      });
    }

    // Navegação do sistema: gestos (~24 dp) e 3 botões (~48 dp). A barra de envio/rolagem precisa ficar ACIMA dela.
    for (final inset in [24.0, 48.0]) {
      testWidgets('barra de navegação do sistema (${inset.toInt()} dp): lista e sessão não ficam cobertas', (tester) async {
        tester.view.padding = FakeViewPadding(bottom: inset);
        tester.view.viewPadding = FakeViewPadding(bottom: inset);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        const tela = Size(360, 800);
        final c = await _pump(tester, android: false, shellMobile: true, tamanho: tela, rota: rotaLista);
        await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: '00045872');
        await tester.pumpAndSettle();
        dentroDaTela(tester, find.byKey(const Key('btn-enviar-todas')), tela, 'enviar todas', insetInferior: inset);
        dentroDaTela(tester, find.byKey(const Key('btn-enviar-selecionadas')), tela, 'enviar selecionadas', insetInferior: inset);
        // Fim da rolagem da lista: o último conteúdo também termina acima da barra de envio.
        final rolagem = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
        final pos = tester.state<ScrollableState>(rolagem).position;
        pos.jumpTo(pos.maxScrollExtent);
        await tester.pumpAndSettle();
        final barraTop = tester.getRect(find.byKey(const Key('btn-enviar-todas'))).top;
        final ultimo = find.byKey(const Key('btn-descartar'));
        expect(tester.getRect(ultimo).bottom, lessThanOrEqualTo(barraTop + 0.5), reason: 'último item escondido atrás da barra de envio');

        // Sessão: o último botão (Encerrar sessão) alcança a área acima da barra do sistema.
        final r = GoRouter.of(tester.element(find.byType(ConferenciaListaPage)));
        r.go(rotaSessao);
        await tester.pumpAndSettle();
        final encerrar = find.byKey(const Key('btn-encerrar'));
        await rolarAte(tester, encerrar);
        final rolagem2 = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
        final pos2 = tester.state<ScrollableState>(rolagem2).position;
        pos2.jumpTo(pos2.maxScrollExtent);
        await tester.pumpAndSettle();
        dentroDaTela(tester, encerrar, tela, 'encerrar sessão', insetInferior: inset);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('teclado aberto: o campo de tombamento e o botão Registrar continuam alcançáveis (360 dp, 1.3x)', (tester) async {
      escalar(tester, 1.3);
      await _pump(tester, android: false, shellMobile: true, tamanho: const Size(360, 800));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final k in ['campo-tombamento', 'btn-registrar-manual']) {
        final f = find.byKey(Key(k));
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        final r = tester.getRect(f);
        expect(r.bottom, lessThanOrEqualTo(800 - 300 + 0.5), reason: '$k escondido pelo teclado');
        expect(r.top, greaterThanOrEqualTo(0), reason: k);
      }
    });

    testWidgets('tombamento alfanumérico longo, fonte 1.5x na sessão: sem exceções (320 dp)', (tester) async {
      escalar(tester, 1.5);
      final c = await _pump(tester, android: false, shellMobile: true, tamanho: const Size(320, 800));
      await c.servico.registrarLeitura(metodo: 'MANUAL', sessaoId: 'sessao-1', tombamento: tombLongo);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  // ----------------------------------------------------------------------------------------------------------------
  // Captura por câmera: o gancho `conferenciaDeteccoesProvider` injeta os quadros do detector no lugar do hardware.
  group('Captura por câmera: integridade das leituras', () {
    late StreamController<List<String>> cam;
    late StreamController<void> ticks;
    var relogio = Duration.zero;
    const consultaAchou = ResultadoConsultaPatrimonio(VerificacaoCadastro.encontrado);

    Future<_Ctx> abrirCamera(
      WidgetTester tester, {
      ConsultaPatrimonio? consulta,
      FakePatrimonioOcrService? ocr,
    }) async {
      cam = StreamController<List<String>>.broadcast();
      ticks = StreamController<void>.broadcast();
      addTearDown(cam.close);
      addTearDown(ticks.close);
      relogio = Duration.zero;
      final c = await _pump(
        tester,
        android: true,
        assentar: false,
        envio: 'RESERVADO',
        consulta: consulta ?? (_) async => consultaAchou,
        extras: [
          conferenciaDeteccoesProvider.overrideWithValue(cam.stream),
          scannerRelogioProvider.overrideWithValue(() => relogio),
          scannerFonteTiquesOcrProvider.overrideWithValue(() => ticks.stream),
          patrimonioOcrServiceFactoryProvider.overrideWithValue(() => ocr ?? FakePatrimonioOcrService()),
          scannerCapturaQuadroPreviewProvider.overrideWithValue(() async => (bytes: Uint8List(4), largura: 100, altura: 100)),
        ],
      );
      await tester.pump(const Duration(milliseconds: 100));
      return c;
    }

    Future<void> quadro(WidgetTester tester, List<String> valores, {int ms = 200}) async {
      relogio += Duration(milliseconds: ms);
      cam.add(valores);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<void> tiqueOcr(WidgetTester tester, {int ms = 600}) async {
      relogio += Duration(milliseconds: ms);
      ticks.add(null);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<List<LeituraLocal>> leituras(_Ctx c) => c.store.leituras('sessao-1');

    testWidgets('etiqueta parada na câmera por 30 s: UMA leitura (3607097 nunca é registrado duas vezes)', (tester) async {
      final c = await abrirCamera(tester);
      for (var i = 0; i < 150; i++) {
        await quadro(tester, ['3607097']);
      }
      final ls = await leituras(c);
      expect(ls, hasLength(1));
      expect(ls.single.tombamento, '3607097');
      expect(ls.single.verificacao, 'VERIFICADA');
      expect(find.byKey(const Key('captura-estado-registrada')), findsOneWidget);
    });

    testWidgets('callbacks simultâneos (vários quadros no mesmo instante, sem render entre eles): UMA leitura', (tester) async {
      final c = await abrirCamera(tester);
      relogio += const Duration(milliseconds: 200);
      for (var i = 0; i < 6; i++) {
        cam.add(['3607097']);
        cam.add(['3607097', '3607097']);
      }
      await tester.pump(const Duration(milliseconds: 200));
      await quadro(tester, ['3607097']);
      await quadro(tester, ['3607097']);
      expect(await leituras(c), hasLength(1));
    });

    testWidgets('GF451809 (letras): nenhuma leitura, UM aviso "Código inválido" (sem repetir a cada quadro)', (tester) async {
      final c = await abrirCamera(tester);
      for (var i = 0; i < 25; i++) {
        await quadro(tester, ['GF451809']);
      }
      expect(await leituras(c), isEmpty);
      expect(find.byKey(const Key('captura-estado-invalido')), findsOneWidget);
      expect(find.textContaining('Código inválido'), findsOneWidget);
      expect(find.textContaining('GF451809'), findsOneWidget);
    });

    testWidgets('dois patrimônios válidos em sequência: dois registros; voltar ao primeiro: "Já registrado nesta sessão"', (tester) async {
      final c = await abrirCamera(tester);
      for (var i = 0; i < 4; i++) {
        await quadro(tester, ['3607097']);
      }
      relogio += const Duration(seconds: 3);
      for (var i = 0; i < 4; i++) {
        await quadro(tester, ['451809']);
      }
      expect((await leituras(c)).map((l) => l.tombamento).toSet(), {'3607097', '451809'});
      relogio += const Duration(seconds: 3);
      for (var i = 0; i < 6; i++) {
        await quadro(tester, ['3607097']);
      }
      expect(await leituras(c), hasLength(2));
      expect(find.byKey(const Key('captura-estado-jaRegistrada')), findsOneWidget);
    });

    testWidgets('pausar e retomar com a etiqueta ainda na câmera: sem nova leitura', (tester) async {
      final c = await abrirCamera(tester);
      for (var i = 0; i < 4; i++) {
        await quadro(tester, ['3607097']);
      }
      await tester.tap(find.byKey(const Key('btn-pausar')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('btn-pausar'))); // "Retomar"
      await tester.pump(const Duration(milliseconds: 200));
      for (var i = 0; i < 10; i++) {
        await quadro(tester, ['3607097']);
      }
      expect(await leituras(c), hasLength(1));
    });

    testWidgets('patrimônio NÃO localizado no cadastro: nada é registrado até o usuário decidir; "registrar mesmo assim" marca a leitura', (tester) async {
      final c = await abrirCamera(tester, consulta: (_) async => const ResultadoConsultaPatrimonio(VerificacaoCadastro.naoLocalizado));
      for (var i = 0; i < 6; i++) {
        await quadro(tester, ['3607097']);
      }
      expect(await leituras(c), isEmpty);
      expect(find.byKey(const Key('captura-estado-naoLocalizado')), findsOneWidget);
      await tester.tap(find.byKey(const Key('captura-acao')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final ls = await leituras(c);
      expect(ls, hasLength(1));
      expect(ls.single.verificacao, 'NAO_LOCALIZADA');
      expect(ls.single.observacao, contains('após confirmação do usuário'));
    });

    testWidgets('cadastro indisponível (offline): leitura preservada como "pendente de verificação", nunca como confirmada', (tester) async {
      final c = await abrirCamera(tester, consulta: (_) async => const ResultadoConsultaPatrimonio(VerificacaoCadastro.indisponivel));
      for (var i = 0; i < 4; i++) {
        await quadro(tester, ['3607097']);
      }
      final ls = await leituras(c);
      expect(ls, hasLength(1));
      expect(ls.single.verificacao, 'PENDENTE_VERIFICACAO');
      expect(ls.single.estado, EstadoLeitura.reservada);
      expect(find.byKey(const Key('captura-estado-offline')), findsOneWidget);
      expect(find.textContaining('pendente de verificação'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const Key('captura-estado-offline')), matching: find.textContaining('confirmado pelo servidor')),
        findsNothing,
        reason: 'o cartão da captura nunca afirma confirmação do servidor para leitura apenas guardada',
      );
    });

    testWidgets('OCR estável (≥ 3 quadros), sem código de barras e confirmado no cadastro: registro AUTOMÁTICO (origem OCR)', (tester) async {
      final ocr = FakePatrimonioOcrService()..respostaPadrao = ['3607097'];
      final c = await abrirCamera(tester, ocr: ocr);
      await tiqueOcr(tester);
      await tiqueOcr(tester);
      expect(await leituras(c), isEmpty, reason: '2 quadros ainda é pouco');
      for (var i = 0; i < 4; i++) {
        await tiqueOcr(tester);
      }
      expect(ocr.chamadasCount, greaterThan(0));
      final ls = await leituras(c);
      expect(ls, hasLength(1), reason: 'e uma só, mesmo com o número parado na frente da câmera');
      expect(ls.single.tombamento, '3607097');
      expect(ls.single.origem, 'OCR');
      expect(ls.single.metodo, 'MANUAL');
      expect(ls.single.verificacao, 'VERIFICADA');
      expect(find.byKey(const Key('captura-estado-registrada')), findsOneWidget);
    });

    testWidgets('OCR com cadastro INDISPONÍVEL: nunca registra sozinho — pede confirmação e só então grava como pendente de verificação', (tester) async {
      final ocr = FakePatrimonioOcrService()..respostaPadrao = ['3607097'];
      final c = await abrirCamera(tester, ocr: ocr, consulta: (_) async => const ResultadoConsultaPatrimonio(VerificacaoCadastro.indisponivel));
      for (var i = 0; i < 6; i++) {
        await tiqueOcr(tester);
      }
      expect(await leituras(c), isEmpty);
      expect(find.byKey(const Key('captura-estado-revisao')), findsOneWidget);
      await tester.tap(find.byKey(const Key('captura-acao')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final ls = await leituras(c);
      expect(ls, hasLength(1));
      expect(ls.single.verificacao, 'PENDENTE_VERIFICACAO');
      expect(ls.single.origem, 'OCR');
    });

    testWidgets('OCR de número que NÃO existe no cadastro: nada registrado até decisão explícita', (tester) async {
      final ocr = FakePatrimonioOcrService()..respostaPadrao = ['3607097'];
      final c = await abrirCamera(tester, ocr: ocr, consulta: (_) async => const ResultadoConsultaPatrimonio(VerificacaoCadastro.naoLocalizado));
      for (var i = 0; i < 8; i++) {
        await tiqueOcr(tester);
      }
      expect(await leituras(c), isEmpty);
      expect(find.byKey(const Key('captura-estado-naoLocalizado')), findsOneWidget);
    });

    testWidgets('OCR com código de barras no quadro (mesmo ilegível): exige confirmação visual, não registra sozinho', (tester) async {
      final ocr = FakePatrimonioOcrService()..respostaPadrao = ['3607097'];
      final c = await abrirCamera(tester, ocr: ocr);
      await quadro(tester, ['SN-AB12CD'], ms: 100); // código de barras (série) à vista
      for (var i = 0; i < 4; i++) {
        await tiqueOcr(tester, ms: 300);
      }
      expect(await leituras(c), isEmpty);
      expect(find.byKey(const Key('captura-estado-revisao')), findsOneWidget);
      await tester.tap(find.byKey(const Key('captura-acao')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect((await leituras(c)).single.tombamento, '3607097');
    });

    testWidgets('OCR com letras/texto do ambiente: nada é registrado nem alertado', (tester) async {
      final ocr = FakePatrimonioOcrService()..respostaPadrao = ['GF451809', 'DELL'];
      final c = await abrirCamera(tester, ocr: ocr);
      for (var i = 0; i < 12; i++) {
        await tiqueOcr(tester);
      }
      expect(await leituras(c), isEmpty);
      expect(find.byKey(const Key('captura-estado-invalido')), findsNothing);
      expect(find.byKey(const Key('captura-estado-revisao')), findsNothing);
    });

    testWidgets('código de barras + OCR da mesma etiqueta: UMA leitura', (tester) async {
      final ocr = FakePatrimonioOcrService()..respostaPadrao = ['3607097'];
      final c = await abrirCamera(tester, ocr: ocr);
      for (var i = 0; i < 8; i++) {
        await quadro(tester, ['3607097'], ms: 100);
        await tiqueOcr(tester, ms: 100);
      }
      expect(await leituras(c), hasLength(1));
    });

    testWidgets('divergência entre OCR e código de barras: UMA leitura (a do código de barras), sinalizada para revisão', (tester) async {
      final ocr = FakePatrimonioOcrService()..respostaPadrao = ['3607079'];
      final c = await abrirCamera(tester, ocr: ocr);
      for (var i = 0; i < 8; i++) {
        await quadro(tester, ['3607097'], ms: 100);
        await tiqueOcr(tester, ms: 100);
      }
      final ls = await leituras(c);
      expect(ls.map((l) => l.tombamento), ['3607097']);
      expect(find.byKey(const Key('captura-estado-revisao')), findsOneWidget);
    });

    testWidgets('"Registrar nova conferência deste bem" é o ÚNICO caminho para repetir: cria leitura marcada como reconferência', (tester) async {
      final c = await abrirCamera(tester);
      for (var i = 0; i < 4; i++) {
        await quadro(tester, ['3607097']);
      }
      expect(await leituras(c), hasLength(1));
      await tester.ensureVisible(find.byKey(const Key('btn-registrar-novamente')));
      await tester.tap(find.byKey(const Key('btn-registrar-novamente')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final ls = await leituras(c);
      expect(ls, hasLength(2));
      expect(ls.where((l) => l.reconferencia), hasLength(1));
      expect(ls.firstWhere((l) => l.reconferencia).observacao, contains('Reconferência deliberada'));
    });
  });

  group('Lista da sessão: desempenho com muitas leituras', () {
    testWidgets('600 leituras guardadas: só as visíveis são montadas e marcar uma leitura não monta as demais', (tester) async {
      final c = await _pump(tester, rota: '/inventario/inv-1/conferir/sessao-1/lista', envio: 'RESERVADO');
      for (var i = 0; i < 600; i++) {
        await c.store.salvarLeitura(LeituraLocal(
          id: 'm$i', sessaoId: 'sessao-1', inventarioId: 'inv-1', userId: 'user-a', tombamento: '${3600000 + i}', metodo: 'CODIGO_BARRAS',
          lidoEm: DateTime.utc(2026, 11, 20, 9).add(Duration(seconds: i)), estado: EstadoLeitura.reservada,
        ));
      }
      await c.servico.pausar('sessao-1', pausada: false); // só para a tela recarregar do disco
      await tester.pumpAndSettle();
      final montadas = find.byType(LeituraTile, skipOffstage: false).evaluate().length;
      expect(montadas, lessThan(30), reason: 'ListView monta sob demanda; medido: $montadas de 600');
      await tester.tap(find.byType(Checkbox).first);
      await tester.pump();
      expect(find.byType(LeituraTile, skipOffstage: false).evaluate().length, lessThan(30));
    });
  });

  group('Lista da sessão: leituras retidas pelo portão (fila deixada pela versão anterior)', () {
    testWidgets('"Enviar todas" não envia inválida/repetida; mostra "Requer revisão" e só a repetida oferece "Enviar mesmo assim"', (tester) async {
      final c = await _pump(tester, rota: '/inventario/inv-1/conferir/sessao-1/lista', envio: 'RESERVADO');
      LeituraLocal l(String id, String t, int min) => LeituraLocal(
        id: id, sessaoId: 'sessao-1', inventarioId: 'inv-1', userId: 'user-a', tombamento: t, metodo: 'CODIGO_BARRAS',
        lidoEm: DateTime.utc(2026, 11, 20, 9, min), estado: EstadoLeitura.reservada,
      );
      for (final x in [l('a1', '3607097', 1), l('a2', '3607097', 2), l('a3', 'GF451809', 3), l('a4', '451809', 4)]) {
        await c.store.salvarLeitura(x);
      }
      await c.servico.pausar('sessao-1', pausada: false); // só para a tela recarregar do disco
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('btn-enviar-todas')));
      await tester.tap(find.byKey(const Key('btn-enviar-todas')));
      await tester.pumpAndSettle();
      expect(c.repo.lotesEnviados.expand((x) => x).map((x) => x.tombamento), ['3607097', '451809']);
      final ls = {for (final x in await c.store.leituras('sessao-1')) x.id: x};
      expect(ls['a2']!.retidaParaRevisao, isTrue);
      expect(ls['a3']!.retidaParaRevisao, isTrue);
      expect(find.textContaining('REQUER REVISÃO'), findsNWidgets(2));
      await tester.ensureVisible(find.byKey(const Key('enviar-mesmo-assim-a2')));
      expect(find.byKey(const Key('enviar-mesmo-assim-a2')), findsOneWidget);
      expect(find.byKey(const Key('enviar-mesmo-assim-a3')), findsNothing, reason: 'tombamento inválido só pode ser removido');
      expect(find.byKey(const Key('remover-a3')), findsOneWidget);
    });
  });
}
