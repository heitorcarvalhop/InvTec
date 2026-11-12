import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/atualizacao/data/app_update_notification_local_store.dart';
import 'package:invtec/features/atualizacao/domain/app_update_notification_local.dart';
import 'package:invtec/features/notificacoes/domain/app_notification.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppNotification _notificacaoAtualizacao({required int versionCode, DateTime? criadaEm}) {
  final id = idNotificacaoAtualizacaoLocal(versionCode);
  return AppNotification(
    id: id,
    eventId: id,
    tipo: TipoNotificacao.atualizacaoDisponivel,
    titulo: 'Atualização disponível',
    corpo: 'Versão disponível para instalação.',
    alvoUsuarioId: '',
    criadaEm: criadaEm ?? DateTime(2026, 1, 1),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AppUpdateNotificationLocalStore', () {
    test('nenhuma notificação salva -> listar() devolve null', () async {
      final store = AppUpdateNotificationLocalStore();

      expect(await store.listar(), isNull);
    });

    test('salvarOuAtualizar persiste a notificação e listar() a devolve de volta', () async {
      final store = AppUpdateNotificationLocalStore();
      final notificacao = _notificacaoAtualizacao(versionCode: 20);

      await store.salvarOuAtualizar(notificacao);
      final lida = await store.listar();

      expect(lida, isNotNull);
      expect(lida!.id, idNotificacaoAtualizacaoLocal(20));
      expect(lida.tipo, TipoNotificacao.atualizacaoDisponivel);
      expect(lida.resolvida, isFalse);
    });

    group('resolverSeVersaoAlcancada', () {
      test('buildNumberInstalado menor que o versionCode anunciado -> continua pendente', () async {
        final store = AppUpdateNotificationLocalStore();
        await store.salvarOuAtualizar(_notificacaoAtualizacao(versionCode: 20));

        await store.resolverSeVersaoAlcancada(buildNumberInstalado: 19);

        final atual = await store.listar();
        expect(atual, isNotNull);
        expect(atual!.id, idNotificacaoAtualizacaoLocal(20));
      });

      test('buildNumberInstalado igual ao versionCode anunciado -> notificação é removida', () async {
        final store = AppUpdateNotificationLocalStore();
        await store.salvarOuAtualizar(_notificacaoAtualizacao(versionCode: 20));

        await store.resolverSeVersaoAlcancada(buildNumberInstalado: 20);

        expect(await store.listar(), isNull);
      });

      test('buildNumberInstalado maior que o versionCode anunciado -> notificação é removida', () async {
        final store = AppUpdateNotificationLocalStore();
        await store.salvarOuAtualizar(_notificacaoAtualizacao(versionCode: 20));

        await store.resolverSeVersaoAlcancada(buildNumberInstalado: 21);

        expect(await store.listar(), isNull);
      });

      test('idempotente: chamar de novo depois de já resolvida não lança e continua sem notificação', () async {
        final store = AppUpdateNotificationLocalStore();
        await store.salvarOuAtualizar(_notificacaoAtualizacao(versionCode: 20));
        await store.resolverSeVersaoAlcancada(buildNumberInstalado: 20);
        expect(await store.listar(), isNull);

        await store.resolverSeVersaoAlcancada(buildNumberInstalado: 20);
        await store.resolverSeVersaoAlcancada(buildNumberInstalado: 25);

        expect(await store.listar(), isNull);
      });

      test('sem notificação ativa -> no-op, nunca lança', () async {
        final store = AppUpdateNotificationLocalStore();

        await store.resolverSeVersaoAlcancada(buildNumberInstalado: 1);

        expect(await store.listar(), isNull);
      });
    });
  });
}
