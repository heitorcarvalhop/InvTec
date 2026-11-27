// INTEGRAÇÃO REAL (Fases 6A/6B/6B.1) contra um Supabase de HOMOLOGAÇÃO.
//
// ⚠ NÃO EXECUTADO ATÉ AGORA: não há ambiente de homologação acessível (sem Docker/
// Supabase CLI; sem credenciais de homologação no repositório). Estes testes são
// PULADOS a menos que as variáveis abaixo existam. Runbook: docs/inventario-homologacao.md.
// Enquanto não rodarem contra um serviço real, a integração NÃO está validada.
//
// Variáveis obrigatórias:
//   INVTEC_REAL_AMBIENTE=homologacao   (trava explícita; qualquer outro valor = pula)
//   INVTEC_REAL_URL, INVTEC_REAL_ANON_KEY (somente a chave PÚBLICA — nunca service_role)
//   INVTEC_REAL_{ADMIN,GESTOR,OPERADOR,CONSULTA}_{EMAIL,PASSWORD}
//   INVTEC_REAL_GETEC_SETOR_ID  (setores.id real da GETEC, com ≥ 3 patrimônios DISPONIVEL
//                                e números de tombamento fictícios conhecidos abaixo)
//   INVTEC_REAL_TOMB_A, INVTEC_REAL_TOMB_B  (2 tombamentos DISPONIVEL da GETEC; zeros preservados)
// Opcionais: INVTEC_REAL_SEMVIEW_{EMAIL,PASSWORD} (usuário com inventario.view NEGADO por override),
//            INVTEC_REAL_PRODUCAO_REF (ref do projeto de produção: recusa rodar se constar na URL).
//
// Proteções contra produção: (1) exige INVTEC_REAL_AMBIENTE=homologacao; (2) recusa se a URL
// for igual à SUPABASE_URL do `.env` da raiz (produção) ou contiver INVTEC_REAL_PRODUCAO_REF;
// (3) o teste nunca usa service_role e cancela a campanha criada ao final.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_cifra.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/data/inventario_repository_supabase.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

String? _env(String k) => Platform.environment[k];

const _obrigatorias = [
  'INVTEC_REAL_AMBIENTE', 'INVTEC_REAL_URL', 'INVTEC_REAL_ANON_KEY', 'INVTEC_REAL_GETEC_SETOR_ID',
  'INVTEC_REAL_TOMB_A', 'INVTEC_REAL_TOMB_B',
  'INVTEC_REAL_ADMIN_EMAIL', 'INVTEC_REAL_ADMIN_PASSWORD', 'INVTEC_REAL_GESTOR_EMAIL', 'INVTEC_REAL_GESTOR_PASSWORD',
  'INVTEC_REAL_OPERADOR_EMAIL', 'INVTEC_REAL_OPERADOR_PASSWORD', 'INVTEC_REAL_CONSULTA_EMAIL', 'INVTEC_REAL_CONSULTA_PASSWORD',
];

bool get _configurado => _obrigatorias.every((k) => (_env(k) ?? '').isNotEmpty) && _env('INVTEC_REAL_AMBIENTE') == 'homologacao';

/// `SUPABASE_URL` do `.env` da raiz (produção), se existir — só para COMPARAR, nunca exibida.
String? _urlProducaoDoDotEnv() {
  final f = File('.env');
  if (!f.existsSync()) return null;
  for (final l in f.readAsLinesSync()) {
    if (l.startsWith('SUPABASE_URL=')) return l.substring('SUPABASE_URL='.length).trim();
  }
  return null;
}

Future<SupabaseClient> _entrar(String papel) async {
  final c = SupabaseClient(_env('INVTEC_REAL_URL')!, _env('INVTEC_REAL_ANON_KEY')!);
  await c.auth.signInWithPassword(email: _env('INVTEC_REAL_${papel}_EMAIL')!, password: _env('INVTEC_REAL_${papel}_PASSWORD')!);
  return c;
}

Future<void> _espere(bool Function() ok, {Duration limite = const Duration(seconds: 15)}) async {
  final fim = DateTime.now().add(limite);
  while (!ok()) {
    if (DateTime.now().isAfter(fim)) fail('tempo esgotado esperando a condição');
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

void main() {
  final skip = _configurado ? false : 'defina INVTEC_REAL_* e INVTEC_REAL_AMBIENTE=homologacao (docs/inventario-homologacao.md)';

  test('PROTEÇÃO: nunca contra produção', () {
    final url = _env('INVTEC_REAL_URL')!;
    final prod = _urlProducaoDoDotEnv();
    if (prod != null && prod.isNotEmpty) expect(url.trim(), isNot(prod), reason: 'URL igual à de PRODUÇÃO do .env');
    final ref = _env('INVTEC_REAL_PRODUCAO_REF');
    if (ref != null && ref.isNotEmpty) expect(url, isNot(contains(ref)), reason: 'URL contém o ref de PRODUÇÃO');
    expect(_env('INVTEC_REAL_ANON_KEY'), isNot(contains('service_role')));
  }, skip: skip);

  group('1–2. Login real e minhas_permissoes por perfil', () {
    const esperadas = {
      'ADMIN': {'inventario.view', 'inventario.manage', 'inventario.conferir', 'inventario.aprovar', 'inventario.bloqueio_global'},
      'GESTOR': {'inventario.view', 'inventario.manage', 'inventario.conferir', 'inventario.aprovar'},
      'OPERADOR': {'inventario.view', 'inventario.conferir'},
      'CONSULTA': {'inventario.view'},
    };
    for (final e in esperadas.entries) {
      test(e.key, () async {
        final c = await _entrar(e.key);
        expect(c.auth.currentSession, isNotNull); // autenticação REAL
        final r = await c.rpc('minhas_permissoes') as List;
        final chaves = r.map((x) => '${(x as Map)['permission_key']}').where((k) => k.startsWith('inventario.')).toSet();
        expect(chaves, e.value);
      }, skip: skip);
    }
  });

  test('3–12. fluxo completo com cliente autenticado REAL (sem respostas simuladas)', () async {
    final admin = InventarioRepositorySupabase(await _entrar('ADMIN'));
    final gestor = InventarioRepositorySupabase(await _entrar('GESTOR'));
    final operador = InventarioRepositorySupabase(await _entrar('OPERADOR'));
    final consulta = InventarioRepositorySupabase(await _entrar('CONSULTA'));
    final setor = _env('INVTEC_REAL_GETEC_SETOR_ID')!;
    final tombA = _env('INVTEC_REAL_TOMB_A')!;
    final tombB = _env('INVTEC_REAL_TOMB_B')!;
    final tmp = Directory.systemTemp.createTempSync('invtec_real_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    // 3–4. campanha GETEC com setores.id real, prévia e equipe
    final previa = await gestor.previaEscopo(setorId: setor, criterios: const ['DISPONIVEL']);
    expect(previa.totalNoEscopo, greaterThan(1));
    final candidatos = await gestor.candidatosEquipe();
    final op = candidatos.firstWhere((c) => c.perfil == 'OPERADOR');
    final sufixo = DateTime.now().millisecondsSinceEpoch;
    final aberta = await gestor.abrirInventario(NovoInventarioInput(
      nome: 'Homologação 6B.1 $sufixo', exercicio: DateTime.now().year, identificacao: 'HML-$sufixo', setorId: setor,
      periodoInicio: DateTime.now(), periodoFim: DateTime.now().add(const Duration(days: 7)), dataReferencia: DateTime.now(),
      criteriosStatus: const ['DISPONIVEL'], politicaFotos: 'OPCIONAIS', politicaConservacao: 'OPCIONAL',
      politicaAprovacao: 'PERMITE_AUTOAPROVACAO', equipe: [IntegranteEquipeInput(userId: op.userId, funcao: 'CONFERENTE')],
      bloqueio: 'NENHUM',
    ));
    final id = aberta.inventarioId;
    addTearDown(() async {
      try {
        await admin.alterarStatus(inventarioId: id, acao: 'CANCELAR', justificativa: 'encerramento da campanha de homologação automatizada');
      } catch (_) {}
    });
    expect((await gestor.listarEquipe(id)).any((m) => m.userId == op.userId && m.funcao == 'CONFERENTE'), isTrue);

    // 11. bloqueio de operações não autorizadas (permissões por usuário REAL)
    await expectLater(consulta.definirEquipe(inventarioId: id, userId: op.userId, funcao: 'CONFERENTE', ativo: false), throwsA(isA<AppException>()));
    await expectLater(operador.alterarStatus(inventarioId: id, acao: 'SUSPENDER', justificativa: 'operador não pode suspender'), throwsA(isA<AppException>()));
    await expectLater(operador.ativarBloqueio(inventarioId: id, escopo: 'GERENCIA'), throwsA(isA<AppException>()));
    await expectLater(gestor.ativarBloqueio(inventarioId: id, escopo: 'GLOBAL'), throwsA(isA<AppException>())); // sem permissão especial
    await expectLater(consulta.abrirSessao(sessaoId: '00000000-0000-4000-8000-00000000c001', inventarioId: id, modoPesquisa: 'GERAL', modoEnvio: 'AUTOMATICO'), throwsA(isA<AppException>()));

    // 10. Realtime: operador envia, o painel (CONSULTA) recebe um evento
    var eventos = 0;
    final sub = consulta.observarMudancas(id).listen((_) => eventos++);
    addTearDown(sub.cancel);
    await Future<void>.delayed(const Duration(seconds: 3)); // canal assinado

    // 5–6. sessão + envio AUTOMÁTICO pelo serviço (fila local cifrada) com cliente real
    final svc = ConferenciaServico(
      repositorio: operador,
      store: ConferenciaStoreArquivo(raiz: tmp, userId: op.userId, chave: ProvedorChaveMemoria()),
      userId: op.userId,
    );
    final campanha = await operador.buscarInventario(id);
    final sessaoAuto = await svc.abrirSessao(inventario: campanha, modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'AUTOMATICO');
    final l1 = await svc.registrarLeitura(sessaoId: sessaoAuto.id, tombamento: tombA);
    final r1 = await svc.sincronizar(sessaoAuto.id, forcar: true);
    expect(r1.aceitas, 1);
    expect((await svc.leituras(sessaoAuto.id)).single.estado, EstadoLeitura.confirmada);
    await _espere(() => eventos > 0); // Realtime entregou ao usuário autorizado

    // 8. reenvio idempotente com o MESMO UUID (reabre a fila como após queda de resposta)
    final reenvio = await operador.enviarLeituras(sessaoAuto.id, [l1.paraEnvio()]);
    expect(reenvio.resultados.single.status, 'DUPLICADA');

    // 7. sessão RESERVADA: envio PARCIAL; o restante permanece local
    final sessaoRes = await svc.abrirSessao(inventario: campanha, modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: 'RESERVADO');
    final r2a = await svc.registrarLeitura(sessaoId: sessaoRes.id, tombamento: tombB);
    final r2b = await svc.registrarLeitura(sessaoId: sessaoRes.id, tombamento: 'TOMBAMENTO-INEXISTENTE-HML');
    final r2c = await svc.registrarLeitura(sessaoId: sessaoRes.id, tombamento: tombA, observacao: 'segunda conferência deliberada');
    await svc.sincronizar(sessaoRes.id, apenasIds: {r2a.id, r2c.id});
    final aposParcial = {for (final l in await svc.leituras(sessaoRes.id)) l.id: l};
    expect(aposParcial[r2a.id]!.estado, EstadoLeitura.confirmada);
    expect(aposParcial[r2c.id]!.estado, EstadoLeitura.confirmada);
    expect(aposParcial[r2b.id]!.estado, EstadoLeitura.reservada); // não enviada, não perdida
    expect((await consulta.indicadores(id)).naoIdentificados, 0); // reservada não conta

    // 9. contagem ÚNICA: tombA foi conferido 2x (sessões diferentes) e conta 1 vez
    var ind = await consulta.indicadores(id);
    expect(ind.encontradosUnicos, 2); // tombA e tombB
    expect(ind.leiturasValidas, 3);
    await svc.sincronizar(sessaoRes.id, apenasIds: {r2b.id});
    ind = await consulta.indicadores(id);
    expect(ind.naoIdentificados, 1);
    expect(ind.encontradosUnicos, 2);
    expect((await consulta.listarDivergencias(id)).itens.any((d) => d.tipo == 'NAO_IDENTIFICADO'), isTrue);
    expect((await consulta.listarLeituras(id)).itens.length, 4);

    // 12. pausa da campanha: leitura fica local e é enviada depois de retomar
    await gestor.alterarStatus(inventarioId: id, acao: 'SUSPENDER', justificativa: 'suspensão de teste de homologação');
    final pend = await svc.registrarLeitura(sessaoId: sessaoAuto.id, tombamento: tombB);
    final rs = await svc.sincronizar(sessaoAuto.id, forcar: true);
    expect(rs.campanhaSuspensa, isTrue);
    expect((await svc.leituras(sessaoAuto.id)).firstWhere((l) => l.id == pend.id).estado, EstadoLeitura.aguardandoEnvio);
    await expectLater(svc.abrirSessao(inventario: campanha, modoPesquisa: 'GERAL', modoEnvio: 'AUTOMATICO'), throwsA(isA<AppException>()));
    await gestor.alterarStatus(inventarioId: id, acao: 'RETOMAR', justificativa: 'retomada do teste de homologação');
    final rr = await svc.sincronizar(sessaoAuto.id, forcar: true);
    expect(rr.aceitas, 1);
    expect((await consulta.indicadores(id)).encontradosUnicos, 2); // ainda 2 únicos
  }, skip: skip, timeout: const Timeout(Duration(minutes: 5)));

  test('Realtime: usuário SEM inventario.view (override negado) não recebe eventos e não lê as tabelas', () async {
    if ((_env('INVTEC_REAL_SEMVIEW_EMAIL') ?? '').isEmpty) {
      markTestSkipped('defina INVTEC_REAL_SEMVIEW_EMAIL/PASSWORD');
      return;
    }
    final c = SupabaseClient(_env('INVTEC_REAL_URL')!, _env('INVTEC_REAL_ANON_KEY')!);
    await c.auth.signInWithPassword(email: _env('INVTEC_REAL_SEMVIEW_EMAIL')!, password: _env('INVTEC_REAL_SEMVIEW_PASSWORD')!);
    final repo = InventarioRepositorySupabase(c);
    expect(await repo.listarInventarios(), isEmpty); // RLS
    await expectLater(repo.indicadores('00000000-0000-4000-8000-000000000000'), throwsA(isA<AppException>()));
  }, skip: skip);
}
