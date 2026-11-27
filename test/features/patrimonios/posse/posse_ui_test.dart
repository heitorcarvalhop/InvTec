import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/auth/data/auth_repository_supabase.dart';
import 'package:invtec/features/auth/data/permissions_repository_supabase.dart';
import 'package:invtec/features/auth/domain/profile.dart';
import 'package:invtec/features/movimentacoes/data/movimentacao_repository_supabase.dart';
import 'package:invtec/features/patrimonios/data/patrimonio_repository_supabase.dart';
import 'package:invtec/features/patrimonios/data/tipo_patrimonio_repository_supabase.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio.dart';
import 'package:invtec/features/patrimonios/domain/patrimonio_detalhe.dart';
import 'package:invtec/features/patrimonios/domain/tipo_patrimonio.dart';
import 'package:invtec/features/patrimonios/posse/data/posse_repository_supabase.dart';
import 'package:invtec/features/patrimonios/posse/domain/posse_historico_item.dart';
import 'package:invtec/features/patrimonios/presentation/patrimonio_detail_page.dart';
import 'package:invtec/features/setores/data/setor_repository_supabase.dart';
import 'package:invtec/features/setores/domain/setor.dart';

import '../../auth/fake_auth_repository.dart';
import '../../auth/fake_permissions_repository.dart';
import '../../movimentacoes/fake_movimentacao_repository.dart';
import '../../setores/fake_setor_repository.dart';
import '../fake_patrimonio_repository.dart';
import '../fake_tipo_patrimonio_repository.dart';
import 'fake_posse_repository.dart';

Profile _profile(ProfilePerfil perfil) => Profile(
  id: 'fake-user-id',
  nome: 'Usuário de Teste',
  perfil: perfil,
  ativo: true,
  criadoEm: DateTime.utc(2026, 1, 1),
  atualizadoEm: DateTime.utc(2026, 1, 1),
  accessStatus: ProfileAccessStatus.active,
  rejectionCount: 0,
);

PatrimonioDetalhe _detalhe({String? posse}) => PatrimonioDetalhe(
  patrimonio: Patrimonio(
    id: '1',
    numeroPatrimonio: '3583768',
    tipoId: 'tipo-1',
    descricao: 'Microcomputador Dell',
    status: PatrimonioStatus.emUso,
    setorAtualId: 'setor-1',
    responsavelAtual: 'GETEC',
    posseAtualNome: posse,
    dataCadastro: DateTime.utc(2026, 1, 10),
    atualizadoEm: DateTime.utc(2026, 1, 10),
  ),
  tipoNome: 'Notebook',
  setorNome: 'GETEC',
);

class _Ctx {
  _Ctx(this.patrimonios, this.posse);
  final FakePatrimonioRepository patrimonios;
  final FakePosseRepository posse;
}

Future<_Ctx> _pump(
  WidgetTester tester, {
  ProfilePerfil perfil = ProfilePerfil.admin,
  Set<String>? permissoes,
  String? posseInicial,
  Object? erro,
  Size tamanho = const Size(1400, 2400),
}) async {
  tester.view.physicalSize = tamanho;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final patrimonios = FakePatrimonioRepository(
    itens: [_detalhe(posse: posseInicial)],
  );
  late final FakePosseRepository posse;
  posse = FakePosseRepository(
    posseInicial: posseInicial,
    erro: erro,
    // Simula o refetch real: o servidor passa a devolver a nova posse.
    aoAlterar: (nova) => patrimonios.substituirDetalhe(_detalhe(posse: nova)),
  );
  final auth = FakeAuthRepository(
    initialUserId: 'fake-user-id',
    profileResolver: (_) => _profile(perfil),
  );
  addTearDown(auth.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(auth),
        permissionsRepositoryProvider.overrideWithValue(
          permissoes == null
              ? FakePermissionsRepository.paraPerfil(perfil)
              : FakePermissionsRepository(chaves: permissoes),
        ),
        patrimonioRepositoryProvider.overrideWithValue(patrimonios),
        posseRepositoryProvider.overrideWithValue(posse),
        tipoPatrimonioRepositoryProvider.overrideWithValue(
          FakeTipoPatrimonioRepository(
            tipos: [
              TipoPatrimonio(id: 'tipo-1', nome: 'Notebook', ativo: true, criadoEm: DateTime.now()),
            ],
          ),
        ),
        setorRepositoryProvider.overrideWithValue(
          FakeSetorRepository(
            setores: [Setor(id: 'setor-1', nome: 'GETEC', ativo: true, criadoEm: DateTime.now())],
          ),
        ),
        movimentacaoRepositoryProvider.overrideWithValue(FakeMovimentacaoRepository()),
      ],
      child: const MaterialApp(
        home: Scaffold(body: PatrimonioDetailPage(id: '1')),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _Ctx(patrimonios, posse);
}

Future<void> _digitar(WidgetTester tester, String texto) async {
  await tester.enterText(find.byKey(const Key('posse-campo-nome')), texto);
  await tester.pump();
}

void main() {
  group('exibição', () {
    testWidgets('sem possuidor mostra "Posse não informada" e "Atribuir posse"', (tester) async {
      await _pump(tester);
      expect(find.text('Posse do equipamento'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('posse-atual-texto'))).data, 'Posse não informada');
      expect(find.text('Atribuir posse'), findsOneWidget);
    });

    testWidgets('com possuidor mostra o nome e "Alterar posse"; Responsabilidade institucional intacta', (tester) async {
      await _pump(tester, posseInicial: 'João da Silva');
      expect(tester.widget<Text>(find.byKey(const Key('posse-atual-texto'))).data, 'João da Silva');
      expect(find.text('Alterar posse'), findsOneWidget);
      // responsavel_atual continua exibido na sua própria seção
      expect(find.text('Responsável atual'), findsOneWidget);
      expect(find.text('GETEC'), findsWidgets);
    });

    for (final perfil in [ProfilePerfil.admin, ProfilePerfil.gestor, ProfilePerfil.operador]) {
      testWidgets('${perfil.value} vê o botão de posse', (tester) async {
        await _pump(tester, perfil: perfil);
        expect(find.byKey(const Key('posse-alterar-botao')), findsOneWidget);
      });
    }

    testWidgets('CONSULTA vê a posse mas não o botão (somente leitura)', (tester) async {
      await _pump(tester, perfil: ProfilePerfil.consulta, posseInicial: 'Maria');
      expect(find.text('Maria'), findsOneWidget);
      expect(find.byKey(const Key('posse-alterar-botao')), findsNothing);
    });

    testWidgets('CONSULTA com patrimonio.alterar_posse concedida por override continua sem botão', (tester) async {
      await _pump(
        tester,
        perfil: ProfilePerfil.consulta,
        permissoes: {'patrimonio.view', 'patrimonio.alterar_posse'},
      );
      expect(find.byKey(const Key('posse-alterar-botao')), findsNothing);
    });

    testWidgets('OPERADOR sem a permissão granular (revogada) não vê o botão', (tester) async {
      await _pump(tester, perfil: ProfilePerfil.operador, permissoes: {'patrimonio.view'});
      expect(find.byKey(const Key('posse-alterar-botao')), findsNothing);
    });
  });

  group('janela desktop (Windows): redimensionável, mouse e teclado', () {
    final tamanhos = <String, Size>{
      'mínima 800x600': const Size(800, 600),
      'comum 1280x720': const Size(1280, 720),
      'grande 1920x1080': const Size(1920, 1080),
    };
    for (final e in tamanhos.entries) {
      testWidgets('${e.key}: card, modal, confirmação e histórico sem overflow', (tester) async {
        const nomeLongo = 'Maria Aparecida D\'Ávila-Souza Albuquerque de Nascimento Figueiredo';
        final ctx = await _pump(tester, tamanho: e.value, posseInicial: nomeLongo);
        expect(tester.takeException(), isNull);
        expect(find.text('Posse do equipamento'), findsOneWidget);
        await tester.ensureVisible(find.byKey(const Key('posse-alterar-botao')));
        await tester.tap(find.byKey(const Key('posse-alterar-botao')));
        await tester.pumpAndSettle();
        expect(find.text('Alterar posse do patrimônio'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _digitar(tester, 'Ana');
        await tester.tap(find.byKey(const Key('posse-confirmar')));
        await tester.pumpAndSettle();
        expect(find.text('Confirmar alteração de posse?'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('posse-confirmacao-ok')));
        await tester.pumpAndSettle();
        expect(ctx.posse.chamadas.single.novaPosse, 'Ana');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('teclado: Esc fecha o modal sem enviar nada', (tester) async {
      final ctx = await _pump(tester, tamanho: const Size(1280, 720), posseInicial: 'João');
      await tester.ensureVisible(find.byKey(const Key('posse-alterar-botao')));
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      expect(find.text('Alterar posse do patrimônio'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Alterar posse do patrimônio'), findsNothing);
      expect(ctx.posse.chamadas, isEmpty);
    });
  });

  group('operações', () {
    testWidgets('atribuir: normaliza, confirma, envia, atualiza a tela e mostra sucesso', (tester) async {
      final ctx = await _pump(tester);
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      expect(find.text('Alterar posse do patrimônio'), findsOneWidget);
      expect(find.text('3583768'), findsWidgets);

      await _digitar(tester, '  João   da Silva ');
      await tester.tap(find.byKey(const Key('posse-confirmar')));
      await tester.pumpAndSettle();
      // confirmação clara antes de salvar
      expect(find.text('Confirmar alteração de posse?'), findsOneWidget);
      expect(find.text('Nova posse: João da Silva'), findsOneWidget);
      expect(find.text('Posse anterior: Posse não informada'), findsOneWidget);
      expect(ctx.posse.chamadas, isEmpty, reason: 'nada enviado antes da confirmação');

      await tester.tap(find.byKey(const Key('posse-confirmacao-ok')));
      await tester.pumpAndSettle();

      expect(ctx.posse.chamadas, hasLength(1));
      expect(ctx.posse.chamadas.single.novaPosse, 'João da Silva');
      expect(ctx.posse.chamadas.single.posseEsperada, isNull);
      expect(find.text('Posse atualizada com sucesso.'), findsOneWidget);
      // UI atualizada depois de salvar
      expect(tester.widget<Text>(find.byKey(const Key('posse-atual-texto'))).data, 'João da Silva');
      expect(find.text('Alterar posse'), findsOneWidget);
    });

    testWidgets('alterar: envia a posse que a tela mostrava como esperada (controle otimista)', (tester) async {
      final ctx = await _pump(tester, posseInicial: 'João da Silva');
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      await _digitar(tester, "Maria D'Ávila-Souza");
      await tester.tap(find.byKey(const Key('posse-confirmar')));
      await tester.pumpAndSettle();
      expect(find.text('Posse anterior: João da Silva'), findsOneWidget);
      await tester.tap(find.byKey(const Key('posse-confirmacao-ok')));
      await tester.pumpAndSettle();

      expect(ctx.posse.chamadas.single.posseEsperada, 'João da Silva');
      expect(ctx.posse.chamadas.single.novaPosse, "Maria D'Ávila-Souza");
      expect(tester.widget<Text>(find.byKey(const Key('posse-atual-texto'))).data, "Maria D'Ávila-Souza");
    });

    testWidgets('retirar posse: confirma, envia null e volta a "Posse não informada"', (tester) async {
      final ctx = await _pump(tester, posseInicial: 'Maria Oliveira');
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('posse-retirar')));
      await tester.pumpAndSettle();
      expect(find.text('Retirar a posse deste patrimônio?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('posse-confirmacao-ok')));
      await tester.pumpAndSettle();

      expect(ctx.posse.chamadas.single.novaPosse, isNull);
      expect(tester.widget<Text>(find.byKey(const Key('posse-atual-texto'))).data, 'Posse não informada');
    });

    testWidgets('"Retirar posse" só existe quando há possuidor', (tester) async {
      await _pump(tester);
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('posse-retirar')), findsNothing);
    });

    testWidgets('cancelar na confirmação não envia nada', (tester) async {
      final ctx = await _pump(tester);
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      await _digitar(tester, 'Ana');
      await tester.tap(find.byKey(const Key('posse-confirmar')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('posse-confirmacao-cancelar')));
      await tester.pumpAndSettle();
      expect(ctx.posse.chamadas, isEmpty);
    });

    testWidgets('nome inválido (vazio/só espaços/só dígitos) é rejeitado sem chamar o backend', (tester) async {
      final ctx = await _pump(tester);
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      for (final v in ['', '    ', '12345']) {
        await _digitar(tester, v);
        await tester.tap(find.byKey(const Key('posse-confirmar')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('posse-confirmacao-ok')), findsNothing, reason: '"$v"');
      }
      expect(ctx.posse.chamadas, isEmpty);
    });

    testWidgets('mesmo nome da posse atual: avisa e não chama o backend (sem histórico duplicado)', (tester) async {
      final ctx = await _pump(tester, posseInicial: 'João da Silva');
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      await _digitar(tester, '  João  da Silva ');
      await tester.tap(find.byKey(const Key('posse-confirmar')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('posse-erro')), findsOneWidget);
      expect(ctx.posse.chamadas, isEmpty);
    });

    testWidgets('erro do backend: mostra a mensagem, NÃO mostra sucesso e NÃO altera a tela', (tester) async {
      final ctx = await _pump(
        tester,
        erro: const AppException('Você não possui permissão para alterar a posse deste patrimônio.'),
      );
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      await _digitar(tester, 'Ana');
      await tester.tap(find.byKey(const Key('posse-confirmar')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('posse-confirmacao-ok')));
      await tester.pumpAndSettle();

      expect(ctx.posse.chamadas, hasLength(1));
      expect(find.byKey(const Key('posse-erro')), findsOneWidget);
      expect(find.text('Posse atualizada com sucesso.'), findsNothing);
      expect(find.text('Alterar posse do patrimônio'), findsOneWidget, reason: 'modal continua aberto');
      expect(ctx.posse.posseAtual, isNull);
    });

    testWidgets('conflito de edição concorrente: mostra aviso e não sobrescreve', (tester) async {
      final ctx = await _pump(tester);
      // outra pessoa atribuiu enquanto este usuário editava
      ctx.posse.posseAtual = 'Outra Pessoa';
      await tester.tap(find.byKey(const Key('posse-alterar-botao')));
      await tester.pumpAndSettle();
      await _digitar(tester, 'Ana');
      await tester.tap(find.byKey(const Key('posse-confirmar')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('posse-confirmacao-ok')));
      await tester.pumpAndSettle();
      expect(find.textContaining('outra operação'), findsOneWidget);
      expect(ctx.posse.posseAtual, 'Outra Pessoa');
    });
  });

  group('histórico de posse', () {
    testWidgets('seção expansível lista do mais recente ao mais antigo com autor e horário', (tester) async {
      final ctx = await _pump(tester, posseInicial: 'João');
      ctx.posse.historico.addAll([
        _item('2', 'João', 'Maria', 'ALTERACAO', DateTime.utc(2026, 11, 16, 12, 15), 'Fulano Gestor'),
        _item('1', null, 'João', 'ATRIBUICAO', DateTime.utc(2026, 11, 10, 9, 0), null),
      ]);
      expect(find.text('Histórico de posse'), findsOneWidget);
      expect(find.text('João → Maria'), findsNothing, reason: 'colapsado: ainda não carregou');
      await tester.ensureVisible(find.byKey(const Key('posse-historico-expansion')));
      await tester.tap(find.text('Histórico de posse'));
      await tester.pumpAndSettle();

      expect(find.text('João → Maria'), findsOneWidget);
      expect(find.text('Posse não informada → João'), findsOneWidget);
      expect(find.text('Alterado por: Fulano Gestor'), findsOneWidget);
      // autor sem nome legível: nunca inventado
      expect(find.text('Alterado por: não disponível'), findsOneWidget);
      final y1 = tester.getTopLeft(find.text('João → Maria')).dy;
      final y2 = tester.getTopLeft(find.text('Posse não informada → João')).dy;
      expect(y1, lessThan(y2), reason: 'mais recente primeiro');
      expect(find.textContaining('Alteração'), findsOneWidget);
      expect(find.textContaining('Atribuição'), findsOneWidget);
    });

    testWidgets('sem eventos: mensagem vazia; sem ações de editar/excluir', (tester) async {
      await _pump(tester);
      await tester.ensureVisible(find.byKey(const Key('posse-historico-expansion')));
      await tester.tap(find.text('Histórico de posse'));
      await tester.pumpAndSettle();
      expect(find.text('Nenhuma alteração de posse registrada.'), findsOneWidget);
    });
  });
}

PosseHistoricoItem _item(
  String id,
  String? ant,
  String? nova,
  String tipo,
  DateTime em,
  String? autor,
) => PosseHistoricoItem(
  id: id,
  patrimonioId: '1',
  tipo: PosseTipoOperacao.fromValue(tipo),
  posseAnterior: ant,
  posseNova: nova,
  realizadoPor: 'u',
  realizadoPorNome: autor,
  realizadoEm: em,
);
