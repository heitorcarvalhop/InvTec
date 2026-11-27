import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:invtec/core/config/platform_info.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/core/theme/app_theme.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/evidencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_inicio_page.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_lista_page.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_providers.dart';
import 'package:invtec/features/inventario/conferencia/presentation/conferencia_sessao_page.dart';
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';
import 'package:invtec/features/inventario/domain/conferencia_remoto.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:invtec/features/inventario/presentation/inventario_providers.dart';
import 'package:invtec/features/localizacoes/data/localizacao_repository_supabase.dart';
import 'package:invtec/features/localizacoes/domain/localizacao.dart';
import 'package:invtec/features/localizacoes/domain/localizacao_repository.dart';

import '../../auth/fake_auth_repository.dart';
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
    routes: comShell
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
      consultaPatrimonioProvider.overrideWithValue((t) async => t == '00045872'
          ? const InfoPatrimonioExibicao(nome: 'Notebook Dell', gerencia: 'GETEC', localizacao: 'SALA 2')
          : null),
      salvarArquivoProvider.overrideWithValue((n, b, m) async { salvos.add((n, b, m)); return true; }),
      localizacaoRepositoryProvider.overrideWithValue(_FakeLocalizacoes()),
      isAndroidProvider.overrideWithValue(android),
    ],
    child: MaterialApp.router(theme: AppTheme.light, routerConfig: router),
  ));
  await tester.pumpAndSettle();
  return _Ctx(fake, store, servico, salvos);
}

Future<void> _digitar(WidgetTester tester, String codigo) async {
  await tester.enterText(find.byKey(const Key('campo-tombamento')), codigo);
  await tester.tap(find.byKey(const Key('btn-registrar-manual')));
  await tester.pumpAndSettle();
}

String _cnt(WidgetTester tester, String chave) {
  final col = tester.widget<Column>(find.byKey(Key(chave)));
  return (col.children.first as Text).data!;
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
        await c.servico.registrarLeitura(sessaoId: 'sessao-1', tombamento: '000$i');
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
      await c.servico.registrarLeitura(sessaoId: 'sessao-1', tombamento: 'T1');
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
          await c.servico.registrarLeitura(sessaoId: 'sessao-1', tombamento: '00045872', observacao: 'obs longa ' * 5);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$rota em $nome');
        }
      });
    }
  });
}
