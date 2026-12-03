import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:invtec/core/errors/app_exception.dart';
import 'package:invtec/features/inventario/conferencia/data/conferencia_store.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_exportacao.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_models.dart';
import 'package:invtec/features/inventario/conferencia/domain/conferencia_servico.dart';
import 'package:invtec/features/inventario/conferencia/domain/debounce_leitura.dart';
import 'package:invtec/features/inventario/domain/conferencia_remoto.dart';
import 'package:invtec/features/inventario/domain/inventario.dart';

import '../fake_inventario_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // rootBundle (fontes do PDF)
  late Directory raiz;
  late FakeInventarioRepository repo;
  late DateTime agora;
  var seq = 0;

  setUp(() {
    raiz = Directory.systemTemp.createTempSync('invtec_svc_');
    repo = FakeInventarioRepository(campanhas: [campanhaExemplo()]);
    agora = DateTime.utc(2026, 11, 20, 10);
    seq = 0;
  });
  tearDown(() {
    repo.dispose();
    if (raiz.existsSync()) raiz.deleteSync(recursive: true);
  });

  ConferenciaServico novo({String user = 'user-a', Directory? dir, int lote = limiteLeiturasPorEnvio, FakeInventarioRepository? r}) =>
      ConferenciaServico(
        repositorio: r ?? repo,
        store: ConferenciaStoreArquivo(raiz: dir ?? raiz, userId: user),
        userId: user,
        userNome: 'Usuário $user',
        agora: () => agora,
        novoId: () => '00000000-0000-4000-8000-${(++seq).toString().padLeft(12, '0')}',
        tamanhoLote: lote,
      );

  Future<SessaoLocal> abrir(ConferenciaServico s, {String envio = 'AUTOMATICO', Inventario? inv}) => s.abrirSessao(
    inventario: inv ?? campanhaExemplo(), modoPesquisa: 'SOMENTE_GERENCIA', modoEnvio: envio,
    localizacaoId: 'loc-1', localizacaoNome: 'SALA 1',
  );

  group('Controle de repetição (debounce)', () {
    test('mesma etiqueta contínua: UMA leitura; some da vista e volta: nova', () {
      var t = Duration.zero;
      final d = DebounceLeitura(janela: const Duration(seconds: 3), relogio: () => t);
      expect(d.aceitar('00045872'), isTrue);
      var aceitas = 0;
      for (var i = 0; i < 60; i++) { // câmera parada na mesma etiqueta por 12 s (5 quadros/s)
        t += const Duration(milliseconds: 200);
        if (d.aceitar('00045872')) aceitas++;
      }
      expect(aceitas, 0);
      t += const Duration(seconds: 4); // sai de cena por mais que a janela
      expect(d.aceitar('00045872'), isTrue);
    });
    test('códigos diferentes passam imediatamente; zeros contam (00045872 ≠ 45872)', () {
      final d = DebounceLeitura(relogio: () => Duration.zero);
      expect(d.aceitar('00045872'), isTrue);
      expect(d.aceitar('45872'), isTrue);
      expect(d.aceitar('AB-12x'), isTrue);
      expect(d.aceitar('00045872'), isFalse);
    });
  });

  group('Sessão e leitura (persistidas antes de qualquer envio)', () {
    test('abrir sessão usa o servidor e persiste usuário, campanha, local, horário e UUID', () async {
      final s = await abrir(novo());
      expect(repo.sessoesAbertas.single['id'], s.id);
      expect(repo.sessoesAbertas.single['loc'], 'loc-1');
      expect(repo.sessoesAbertas.single['envio'], 'AUTOMATICO');
      final lida = await novo().sessao(s.id); // outra instância = reinício
      expect(lida!.userId, 'user-a');
      expect(lida.inventarioId, 'inv-1');
      expect(lida.localizacaoNome, 'SALA 1');
      expect(lida.iniciadaEm, agora);
    });

    test('abrir sessão NOVA exige conexão (mensagem clara); campanha não ativa é recusada; com fotos o servidor decide', () async {
      repo.erroAbrirSessao = const SemConexaoException('x');
      await expectLater(abrir(novo()), throwsA(isA<SemConexaoException>().having((e) => e.message, 'm', contains('exige conexão'))));
      repo.erroAbrirSessao = null;
      await expectLater(abrir(novo(), inv: campanhaExemplo(status: 'SUSPENSO')), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('não aceita novas sessões'))));
      final foto = Inventario(
        id: 'i', nome: 'N', exercicio: 2026, identificacao: 'I', setorId: 's', periodoInicio: null, periodoFim: null, dataReferencia: null,
        status: 'EM_ANDAMENTO', criteriosStatus: const ['DISPONIVEL'], versaoEscopoAtual: 1, politicaFotos: 'OBRIGATORIAS_TODOS',
        politicaConservacao: 'OPCIONAL', politicaAprovacao: 'PERMITE_AUTOAPROVACAO', criadoEm: null,
      );
      // com fotos exigidas o servidor decide (campanha só existe se o Storage estiver configurado)
      expect((await abrir(novo(), inv: foto)).politicaFotos, 'OBRIGATORIAS_TODOS');
      expect(repo.sessoesAbertas.length, 1);
    });

    test('tombamento exato: zeros à esquerda e alfanumérico preservados no armazenamento E no envio', () async {
      final svc = novo();
      final s = await abrir(svc);
      final a = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: '  00045872 ');
      final b = await svc.registrarLeitura(sessaoId: s.id, tombamento: 'AB-12x', metodo: 'MANUAL');
      expect(a.tombamento, '00045872');
      expect(b.tombamento, 'AB-12x'); // sem upper/lower, sem remover zeros
      await svc.sincronizar(s.id);
      expect(repo.lotesEnviados.single.map((l) => l.tombamento), ['00045872', 'AB-12x']);
      expect(jsonEncode(repo.lotesEnviados.single.first.toJson()), contains('"tombamento":"00045872"'));
    });

    test('leitura vazia é recusada; campos do envio seguem o contrato (versão do escopo, local, horário original)', () async {
      final svc = novo();
      final s = await abrir(svc);
      await expectLater(svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: '   '), throwsA(isA<AppException>()));
      agora = DateTime.utc(2026, 11, 20, 10, 5, 30);
      final l = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1', observacao: ' caixa amassada ');
      agora = DateTime.utc(2026, 11, 20, 18); // enviada horas depois (offline)
      await svc.sincronizar(s.id, forcar: true);
      final j = repo.lotesEnviados.single.single.toJson();
      expect(j['id'], l.id);
      expect(j['lido_em'], '2026-11-20T10:05:30.000Z'); // horário ORIGINAL
      expect(j['versao_escopo'], 1);
      expect(j['localizacao_observada_id'], 'loc-1');
      expect(j['observacao'], 'caixa amassada');
    });

    test('cada conferência deliberada tem UUID próprio; reenvio mantém o UUID', () async {
      final svc = novo();
      final s = await abrir(svc);
      final l1 = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      final l2 = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1'); // nova conferência deliberada
      expect(l1.id, isNot(l2.id));
      repo.erroEnvio = const SemConexaoException('sem rede');
      await svc.sincronizar(s.id);
      repo.erroEnvio = null;
      agora = agora.add(const Duration(minutes: 10));
      await svc.sincronizar(s.id);
      final ids = repo.lotesEnviados.expand((l) => l).map((x) => x.id).toList();
      expect(ids.where((i) => i == l1.id).length, 1); // 1ª tentativa falhou antes de gravar → só 1 lote chegou
      final ls = await svc.leituras(s.id);
      expect({for (final l in ls) l.id}, {l1.id, l2.id}); // UUIDs estáveis
    });

    test('conservação: política OBRIGATÓRIA exige avaliação; com justificativa exige texto; categoria inválida recusada', () async {
      final svc = novo();
      final obrig = await abrir(svc, inv: Inventario(
        id: 'i2', nome: 'Obrig', exercicio: 2026, identificacao: 'I', setorId: 's', periodoInicio: null, periodoFim: null, dataReferencia: null,
        status: 'EM_ANDAMENTO', criteriosStatus: const ['DISPONIVEL'], versaoEscopoAtual: 1, politicaFotos: 'OPCIONAIS',
        politicaConservacao: 'OBRIGATORIA', politicaAprovacao: 'PERMITE_AUTOAPROVACAO', criadoEm: null));
      await expectLater(svc.registrarLeitura(metodo: 'MANUAL', sessaoId: obrig.id, tombamento: 'T1'), throwsA(isA<ConservacaoPendenteException>()));
      await expectLater(svc.registrarLeitura(metodo: 'MANUAL', sessaoId: obrig.id, tombamento: 'T1', estadoConservacao: 'NAO_AVALIADO'), throwsA(isA<ConservacaoPendenteException>()));
      await expectLater(svc.registrarLeitura(metodo: 'MANUAL', sessaoId: obrig.id, tombamento: 'T1', estadoConservacao: 'EXCELENTE'), throwsA(isA<AppException>()));
      final ok = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: obrig.id, tombamento: 'T1', estadoConservacao: 'REGULAR');
      expect(ok.estadoConservacao, 'REGULAR');

      final just = await abrir(svc, inv: Inventario(
        id: 'i3', nome: 'Just', exercicio: 2026, identificacao: 'I', setorId: 's', periodoInicio: null, periodoFim: null, dataReferencia: null,
        status: 'EM_ANDAMENTO', criteriosStatus: const ['DISPONIVEL'], versaoEscopoAtual: 1, politicaFotos: 'OPCIONAIS',
        politicaConservacao: 'NAO_AVALIADO_COM_JUSTIFICATIVA', politicaAprovacao: 'PERMITE_AUTOAPROVACAO', criadoEm: null));
      await expectLater(svc.registrarLeitura(metodo: 'MANUAL', sessaoId: just.id, tombamento: 'T1', estadoConservacao: 'NAO_AVALIADO'), throwsA(isA<ConservacaoPendenteException>()));
      expect((await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: just.id, tombamento: 'T1', estadoConservacao: 'NAO_AVALIADO', justificativaConservacao: 'sem acesso ao equipamento')).estadoConservacao, 'NAO_AVALIADO');
    });
  });

  group('Modo automático × reservado', () {
    test('automático: leitura nasce "aguardando envio"; só vira confirmada depois do servidor', () async {
      final svc = novo();
      final s = await abrir(svc);
      final l = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      expect(l.estado, EstadoLeitura.aguardandoEnvio);
      expect((await svc.contagem(s.id)).confirmadas, 0); // no aparelho ≠ oficial
      final r = await svc.sincronizar(s.id);
      expect(r.aceitas, 1);
      final c = await svc.contagem(s.id);
      expect((c.confirmadas, c.soNoAparelho), (1, 0));
    });

    test('reservado: NADA é enviado sozinho; seleção parcial envia só as escolhidas e mantém o resto', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final l = [for (var i = 1; i <= 4; i++) await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T$i')];
      expect(l.every((x) => x.estado == EstadoLeitura.reservada), isTrue);
      final auto = await svc.sincronizar(s.id); // sem seleção: reservadas NÃO saem
      expect(auto.enviadas, 0);
      expect(repo.lotesEnviados, isEmpty);

      final parcial = await svc.sincronizar(s.id, apenasIds: {l[0].id, l[2].id});
      expect(parcial.aceitas, 2);
      final ls = await svc.leituras(s.id);
      expect(ls.where((x) => x.estado == EstadoLeitura.confirmada).map((x) => x.tombamento), ['T1', 'T3']);
      expect(ls.where((x) => x.estado == EstadoLeitura.reservada).map((x) => x.tombamento), ['T2', 'T4']); // não perdidos

      await svc.sincronizar(s.id, apenasIds: {l[1].id, l[3].id});
      expect((await svc.contagem(s.id)).confirmadas, 4);
    });

    test('reservado: editar observação e remover leitura equivocada ANTES de enviar', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final a = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      final b = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'ERRADO');
      await svc.editarLeitura(a.id, sessaoId: s.id, observacao: 'riscado');
      await svc.removerLeitura(s.id, b.id);
      final ls = await svc.leituras(s.id);
      expect(ls.map((x) => x.tombamento), ['T1']);
      expect(ls.single.observacao, 'riscado');
      await svc.sincronizar(s.id, apenasIds: {a.id});
      expect(repo.lotesEnviados.single.map((x) => x.tombamento), ['T1']); // a removida nunca saiu
    });

    test('leitura aceita NÃO pode ser removida nem editada localmente (anulação é administrativa)', () async {
      final svc = novo();
      final s = await abrir(svc);
      final l = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      await svc.sincronizar(s.id);
      await expectLater(svc.removerLeitura(s.id, l.id), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('anulá-la'))));
      await expectLater(svc.editarLeitura(l.id, sessaoId: s.id, observacao: 'x'), throwsA(isA<AppException>()));
      expect((await svc.leituras(s.id)).single.estado, EstadoLeitura.confirmada); // continua lá
    });
  });

  group('Falhas, retentativas e idempotência', () {
    test('falha de conexão: leitura volta à fila, conta a tentativa, aguarda backoff e reenvia com o MESMO UUID', () async {
      final svc = novo();
      final s = await abrir(svc);
      final l = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.erroEnvio = const SemConexaoException('sem rede');
      final r1 = await svc.sincronizar(s.id);
      expect(r1.falhaRede, isTrue);
      var atual = (await svc.leituras(s.id)).single;
      expect(atual.estado, EstadoLeitura.aguardandoEnvio);
      expect(atual.tentativas, 1);
      expect(atual.proximaTentativaEm!.isAfter(agora), isTrue);

      repo.erroEnvio = null;
      final cedo = await svc.sincronizar(s.id); // antes do backoff: não tenta
      expect(cedo.enviadas, 0);
      agora = agora.add(const Duration(minutes: 1));
      final r2 = await svc.sincronizar(s.id);
      expect(r2.aceitas, 1);
      atual = (await svc.leituras(s.id)).single;
      expect(atual.id, l.id);
      expect(atual.estado, EstadoLeitura.confirmada);
    });

    test('backoff cresce e respeita o teto', () async {
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.erroEnvio = const SemConexaoException('x');
      final esperas = <Duration>[];
      for (var i = 0; i < 9; i++) {
        await svc.sincronizar(s.id, forcar: true);
        esperas.add((await svc.leituras(s.id)).single.proximaTentativaEm!.difference(agora));
      }
      expect(esperas.first, const Duration(seconds: 10)); // 5s × 2^1
      expect(esperas.last, const Duration(minutes: 5)); // teto
      expect(esperas.every((e) => e <= const Duration(minutes: 5)), isTrue);
    });

    test('resposta perdida (servidor gravou, rede caiu): o reenvio volta DUPLICADA e não contamos duas vezes', () async {
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.perderRespostaNoProximoEnvio = true;
      final r1 = await svc.sincronizar(s.id);
      expect(r1.falhaRede, isTrue);
      expect(repo.gravadasNoServidor.length, 1); // já estava no servidor
      agora = agora.add(const Duration(minutes: 1));
      final r2 = await svc.sincronizar(s.id);
      expect((r2.aceitas, r2.duplicadas), (0, 1));
      final l = (await svc.leituras(s.id)).single;
      expect(l.estado, EstadoLeitura.duplicada);
      expect((await svc.contagem(s.id)).confirmadas, 1);
      expect(repo.gravadasNoServidor.length, 1);
    });

    test('item "aguardando" que já foi tentado NÃO pode ser removido (pode ter chegado)', () async {
      final svc = novo();
      final s = await abrir(svc);
      final l = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.erroEnvio = const SemConexaoException('x');
      await svc.sincronizar(s.id);
      await expectLater(svc.removerLeitura(s.id, l.id), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('pode ter chegado'))));
    });

    test('app fecha durante o envio: item "enviando" volta à fila ao reiniciar, UUID preservado', () async {
      final svc = novo();
      final s = await abrir(svc);
      final l = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.bloqueioEnvio = Completer<void>(); // envio "pendurado"
      final futuro = svc.sincronizar(s.id);
      // espera ATIVA (sem depender de tempo fixo, que é frágil sob carga)
      for (var i = 0; i < 200; i++) {
        if ((await novo().leituras(s.id)).single.estado == EstadoLeitura.enviando) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect((await novo().leituras(s.id)).single.estado, EstadoLeitura.enviando); // persistido ANTES do envio

      // "reinicia": outro processo (novo serviço/novo store) só vê o diário
      final depois = novo();
      expect(await depois.recuperar(), 1);
      final recuperada = (await depois.leituras(s.id)).single;
      expect((recuperada.id, recuperada.estado, recuperada.tentativas), (l.id, EstadoLeitura.aguardandoEnvio, 1));

      repo.bloqueioEnvio!.complete();
      await futuro;
      final r = await depois.sincronizar(s.id, forcar: true); // reenvio com o mesmo UUID → servidor deduplica
      expect(r.duplicadas, 1);
    });

    test('lote parcial: item inválido NÃO elimina os válidos; erro fica explicado e é corrigível', () async {
      repo.respostaItem = (l) => l.tombamento == 'RUIM'
          ? ResultadoEnvioItem(id: l.id, status: 'REJEITADA', motivo: 'CONSERVACAO_OBRIGATORIA')
          : ResultadoEnvioItem(id: l.id, status: 'ACEITA', resultado: 'ENCONTRADO', aceite: 'CONTABILIZAVEL');
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      final ruim = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'RUIM');
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T3');
      final r = await svc.sincronizar(s.id);
      expect((r.aceitas, r.rejeitadas), (2, 1));
      final r2 = (await svc.leituras(s.id)).firstWhere((x) => x.id == ruim.id);
      expect(r2.estado, EstadoLeitura.requerAtencao);
      expect(r2.ultimoErro, contains('avaliação de conservação'));
      expect(r2.editavelOuRemovivel, isTrue); // rejeitada: o servidor não a tem

      // corrige e reenvia (mesmo UUID, agora aceita)
      repo.respostaItem = null;
      await svc.editarLeitura(ruim.id, sessaoId: s.id, estadoConservacao: 'BOM');
      expect((await svc.leituras(s.id)).firstWhere((x) => x.id == ruim.id).estado, EstadoLeitura.aguardandoEnvio);
      await svc.sincronizar(s.id, forcar: true);
      expect((await svc.leituras(s.id)).firstWhere((x) => x.id == ruim.id).estado, EstadoLeitura.confirmada);
    });

    test('mais de 500 leituras: envio em lotes de no máximo 500', () async {
      final svc = novo();
      final s = await abrir(svc);
      for (var i = 0; i < 1200; i++) {
        await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'L$i');
      }
      final r = await svc.sincronizar(s.id);
      expect(repo.lotesEnviados.map((l) => l.length), [500, 500, 200]);
      expect(r.aceitas, 1200);
      expect((await svc.contagem(s.id)).confirmadas, 1200);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('duas sincronizações simultâneas na mesma sessão: a segunda não duplica o envio', () async {
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.bloqueioEnvio = Completer<void>();
      final a = svc.sincronizar(s.id);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final b = await svc.sincronizar(s.id);
      expect(b.jaEmAndamento, isTrue);
      repo.bloqueioEnvio!.complete();
      await a;
      expect(repo.lotesEnviados.length, 1);
    });
  });

  group('Estado da campanha durante o envio', () {
    test('campanha SUSPENSA: dados mantidos, envio adiado, tentativa devolvida; depois de retomada envia', () async {
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.erroEnvio = const InventarioSuspensoException('suspenso');
      final r = await svc.sincronizar(s.id);
      expect(r.campanhaSuspensa, isTrue);
      var l = (await svc.leituras(s.id)).single;
      expect((l.estado, l.tentativas), (EstadoLeitura.aguardandoEnvio, 0)); // nada foi gravado no servidor
      expect(l.editavelOuRemovivel, isTrue);
      expect((await svc.sessao(s.id))!.statusCampanhaConhecido, 'SUSPENSO');
      expect(l.proximaTentativaEm!.difference(agora), const Duration(minutes: 5));
      repo.erroEnvio = null;
      await svc.sincronizar(s.id, forcar: true);
      l = (await svc.leituras(s.id)).single;
      expect(l.estado, EstadoLeitura.confirmada);
    });

    test('campanha FINALIZADA/CANCELADA: leitura tardia vira evidência posterior (não conta)', () async {
      repo.statusInventario = 'FINALIZADO';
      repo.respostaItem = (l) => ResultadoEnvioItem(id: l.id, status: 'ACEITA', resultado: 'ENCONTRADO', aceite: 'EVIDENCIA_POSTERIOR', patrimonioId: 'p');
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      final r = await svc.sincronizar(s.id);
      expect((r.aceitas, r.evidenciasPosteriores), (0, 1));
      final l = (await svc.leituras(s.id)).single;
      expect(l.estado, EstadoLeitura.evidenciaPosterior);
      final c = await svc.contagem(s.id);
      expect((c.confirmadas, c.evidenciasPosteriores), (0, 1));
      expect((await svc.sessao(s.id))!.statusCampanhaConhecido, 'FINALIZADO');
    });

    test('sem permissão (removido da equipe): envio bloqueado com mensagem, dados preservados', () async {
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.erroEnvio = const AcessoInsuficienteException('Sem permissão para conferir neste inventário');
      final r = await svc.sincronizar(s.id);
      expect(r.semPermissao, isTrue);
      expect((await svc.sessao(s.id))!.bloqueioEnvio, contains('Sem permissão'));
      expect((await svc.leituras(s.id)).single.estado, EstadoLeitura.aguardandoEnvio);
    });

    test('resultados do servidor ficam na leitura: outra gerência, fora do escopo, divergente, conflito, versão defasada', () async {
      const casos = {'B9': 'OUTRA_GERENCIA', 'T7': 'FORA_DO_ESCOPO', 'T3': 'DIVERGENTE_LOCALIZACAO', 'X': 'NAO_IDENTIFICADO'};
      repo.versaoEscopoServidor = 3;
      repo.respostaItem = (l) => ResultadoEnvioItem(
        id: l.id, status: 'ACEITA', resultado: casos[l.tombamento] ?? 'ENCONTRADO', aceite: 'CONTABILIZAVEL',
        patrimonioId: l.tombamento == 'X' ? null : 'p-${l.tombamento}', versaoEscopoRecebimento: 3,
        versaoDefasada: (l.versaoEscopo ?? 3) < 3, conflito: l.tombamento == 'T3',
      );
      final svc = novo();
      final s = await abrir(svc); // sessão conhece escopo v1
      for (final t in ['B9', 'T7', 'T3', 'X', 'T1']) {
        await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: t);
      }
      await svc.sincronizar(s.id);
      final ls = {for (final l in await svc.leituras(s.id)) l.tombamento: l};
      expect(ls['B9']!.resultado, 'OUTRA_GERENCIA');
      expect(ls['T7']!.resultado, 'FORA_DO_ESCOPO');
      expect(ls['X']!.resultado, 'NAO_IDENTIFICADO');
      expect(ls['T3']!.conflito, isTrue);
      expect(ls['T1']!.versaoDefasada, isTrue); // lida com v1, servidor já está na v3
      expect((await svc.sessao(s.id))!.versaoEscopoConhecida, 3); // próxima leitura usa a versão nova
      final nova = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T9');
      expect(nova.versaoEscopo, 3);
      final c = await svc.contagem(s.id);
      expect(c.divergencias, 4); // todos com resultado ≠ ENCONTRADO, e SÓ depois de aceitos
    });
  });

  group('Encerramento, pendências e descarte consciente', () {
    test('com leituras só no aparelho, encerrar exige decisão; mantendo, nada é descartado e o servidor é informado', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T2');
      await expectLater(svc.encerrarSessao(s.id), throwsA(isA<PendenciasLocaisException>().having((e) => e.quantidade, 'q', 2)));
      expect(repo.sessoesEncerradas, isEmpty);

      final enc = await svc.encerrarSessao(s.id, aceitarPendencias: true);
      expect(enc.estado, EstadoSessaoLocal.encerradaComPendencias);
      expect(repo.sessoesEncerradas, [s.id]);
      expect(repo.pendenciasDeclaradas.last, (s.id, 2)); // contrato da Fase 5
      expect((await svc.leituras(s.id)).length, 2); // mantidas
      await expectLater(svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T3'), throwsA(isA<AppException>())); // não aceita novas

      // a sessão encerrada AINDA envia (contrato da Fase 3) e, quitada, declara 0
      await svc.sincronizar(s.id, apenasIds: (await svc.leituras(s.id)).map((l) => l.id).toSet());
      expect((await svc.sessao(s.id))!.estado, EstadoSessaoLocal.encerrada);
      expect(repo.pendenciasDeclaradas.last, (s.id, 0));
    });

    test('sem pendências, encerra direto; sem conexão, não encerra e avisa', () async {
      final svc = novo();
      final s = await abrir(svc);
      repo.erroEncerrar = const SemConexaoException('x');
      await expectLater(svc.encerrarSessao(s.id), throwsA(isA<SemConexaoException>().having((e) => e.message, 'm', contains('exige conexão'))));
      expect((await svc.sessao(s.id))!.estado, EstadoSessaoLocal.ativa);
      repo.erroEncerrar = null;
      expect((await svc.encerrarSessao(s.id)).estado, EstadoSessaoLocal.encerrada);
    });

    test('não encerra com envio em andamento', () async {
      final svc = novo();
      final s = await abrir(svc);
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');
      repo.bloqueioEnvio = Completer<void>();
      final f = svc.sincronizar(s.id);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await expectLater(svc.encerrarSessao(s.id), throwsA(isA<AppException>().having((e) => e.message, 'm', contains('em andamento'))));
      repo.bloqueioEnvio!.complete();
      await f;
    });

    test('descarte consciente: só o que o servidor com certeza não tem; já tentadas e aceitas ficam', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final nunca = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'NUNCA');
      final tentada = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'TENTADA');
      final aceita = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'ACEITA');
      await svc.sincronizar(s.id, apenasIds: {aceita.id});
      repo.erroEnvio = const SemConexaoException('x');
      await svc.sincronizar(s.id, apenasIds: {tentada.id}); // falhou: pode ter chegado
      repo.erroEnvio = null;
      final (d, m) = await svc.descartarPendentes(s.id);
      expect((d, m), (1, 1));
      final ls = {for (final l in await svc.leituras(s.id)) l.id: l};
      expect(ls[nunca.id]!.estado, EstadoLeitura.descartada);
      expect(ls[tentada.id]!.estado, EstadoLeitura.aguardandoEnvio);
      expect(ls[aceita.id]!.estado, EstadoLeitura.confirmada);
    });
  });

  group('Usuários e concorrência entre funcionários', () {
    test('troca de usuário: dados pendentes de A permanecem e B não os enxerga nem usa', () async {
      final a = novo(user: 'user-a');
      final s = await abrir(a, envio: 'RESERVADO');
      await a.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T1');

      final b = novo(user: 'user-b');
      expect(await b.sessoes(), isEmpty);
      await expectLater(b.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'T9'), throwsA(isA<AppException>()));
      await expectLater(b.sincronizar(s.id), throwsA(isA<AppException>()));
      expect(await ConferenciaStoreArquivo.pendenciasPorUsuario(raiz), {'user-a': 1});
      expect((await novo(user: 'user-a').leituras(s.id)).length, 1); // nada foi descartado
    });

    test('dois funcionários conferem o MESMO bem: cada leitura tem UUID próprio e ambas chegam (o servidor conta uma vez)', () async {
      final repoCompartilhado = FakeInventarioRepository(campanhas: [campanhaExemplo()]);
      addTearDown(repoCompartilhado.dispose);
      final a = novo(user: 'user-a', r: repoCompartilhado);
      final b = ConferenciaServico(
        repositorio: repoCompartilhado,
        store: ConferenciaStoreArquivo(raiz: Directory.systemTemp.createTempSync('invtec_b_'), userId: 'user-b'),
        userId: 'user-b', novoId: () => 'bbbbbbbb-0000-4000-8000-${(++seq).toString().padLeft(12, '0')}',
      );
      final sa = await abrir(a);
      final sb = await abrir(b);
      final la = await a.registrarLeitura(metodo: 'MANUAL', sessaoId: sa.id, tombamento: '00045872');
      final lb = await b.registrarLeitura(metodo: 'MANUAL', sessaoId: sb.id, tombamento: '00045872');
      expect(la.id, isNot(lb.id));
      final ra = await a.sincronizar(sa.id);
      final rb = await b.sincronizar(sb.id);
      expect((ra.aceitas, rb.aceitas), (1, 1));
      expect(repoCompartilhado.gravadasNoServidor.length, 2);
    });
  });

  group('Exportação da lista', () {
    test('TXT: cabeçalho, contagens, aviso de estado local e uma linha por leitura (zeros preservados)', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      final a = await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: '00045872', observacao: 'ok');
      await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: 'AB-12x');
      await svc.sincronizar(s.id, apenasIds: {a.id});
      final txt = gerarTxtSessao((await svc.sessao(s.id))!, await svc.leituras(s.id), geradoEm: agora);
      expect(txt, contains('Campanha: Inventário GETEC 2026'));
      expect(txt, contains('Modo de envio: reservado'));
      expect(txt, contains('Confirmadas: 1 | Reservadas: 1'));
      expect(txt, contains('estado LOCAL'));
      expect(txt, contains('| 00045872 | Confirmada pelo servidor | Encontrado sem divergência'));
      expect(txt, contains('| AB-12x | Reservada'));
      expect(txt.split('\n').where((l) => l.startsWith('#')).length, 2);
    });

    test('PDF é gerado (cabeçalho %PDF) e pagina listas grandes', () async {
      final svc = novo();
      final s = await abrir(svc, envio: 'RESERVADO');
      for (var i = 0; i < 120; i++) {
        await svc.registrarLeitura(metodo: 'MANUAL', sessaoId: s.id, tombamento: '00$i');
      }
      final ls = await svc.leituras(s.id);
      final pdf = await gerarPdfSessao((await svc.sessao(s.id))!, ls, geradoEm: agora);
      expect(String.fromCharCodes(pdf.sublist(0, 4)), '%PDF');
      final pequeno = await gerarPdfSessao((await svc.sessao(s.id))!, ls.take(2).toList(), geradoEm: agora);
      expect(pdf.length, greaterThan(pequeno.length));
    });
  });
}
