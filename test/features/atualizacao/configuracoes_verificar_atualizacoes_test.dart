import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/features/configuracoes/presentation/configuracoes_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// `ConfiguracoesPage` não lê NENHUM provider de autenticação/permissão —
/// este teste prova isso na prática: a página é montada sem overrides de
/// `authRepositoryProvider`/`permissionsRepositoryProvider`/perfil algum, e
/// a opção "Verificar atualizações" aparece e fica habilitada mesmo assim.
/// Reflete o requisito: a checagem de atualização é acessível a QUALQUER
/// perfil autenticado, nunca uma operação ADMIN-only.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    '"Verificar atualizações" aparece em Configurações sem nenhuma checagem de perfil/permissão',
    (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: Scaffold(body: ConfiguracoesPage())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Verificar atualizações'), findsOneWidget);

      final botao = tester.widget<OutlinedButton>(
        find.ancestor(of: find.text('Verificar atualizações'), matching: find.byType(OutlinedButton)),
      );
      expect(botao.onPressed, isNotNull, reason: 'o botão deve estar habilitado, sem nenhuma trava de perfil');
    },
  );
}
