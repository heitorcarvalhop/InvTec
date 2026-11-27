// Testes da Fase 5 (consolidação, finalização, aprovação) em Postgres ISOLADO (porta 54329, db invtec_test). Nunca produção.
// O schema "storage" criado aqui é FIXTURE DE TESTE que imita storage.objects; em produção vale o Storage real.
import pg from 'pg';
import crypto from 'node:crypto';
import { prepararAssinatura } from './inventario_assinatura_helper.mjs';
const cfg = { host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' };
const c = new pg.Client(cfg); await c.connect();
const q = (s, p) => c.query(s, p);
let _assinador = null; const assinador = async () => (_assinador ??= await prepararAssinatura(q));
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a1'), GESTOR = U('b1'), GESTOR2 = U('b2'), OPER = U('d1'), OPER2 = U('d2'), CONS = U('c1');
const uid = () => crypto.randomUUID();
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };
const sleep = ms => new Promise(r => setTimeout(r, ms));

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [GESTOR2, 'GESTOR'], [OPER, 'OPERADOR'], [OPER2, 'OPERADOR'], [CONS, 'CONSULTA']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
const SPARE = uid(), SPARE2 = uid();
await q(`insert into public.setores(id,nome) values ($1,'SPARE'),($2,'SPARE2')`, [SPARE, SPARE2]);

async function call(sub, sql, params = [], { role = 'authenticated', cl = c, claim = null } = {}) {
  await cl.query('begin'); let res = null, err = null;
  try {
    await cl.query(`set local role ${role}`); await cl.query(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    await cl.query(`select set_config('request.jwt.claim.role',$1,true)`, [claim ?? 'authenticated']);
    try { res = (await cl.query(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await cl.query('reset role');
  } finally { await cl.query(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpcBase = (sub, fn, args, o) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args, o);
// AUTENTICIDADE (20261127): relatório aprovável só nasce como documento OFICIAL (service_role). Esta suíte testa OUTRAS regras
// (aprovação, revisões, integridade…); por isso o registro de RELATORIO_GERAL feito por service_role usa o RPC oficial, com o
// digest do dossiê e a revisão lidos do banco. Quem testa a autenticidade em si é inventario_autenticidade_test.mjs.
const rpc = async (sub, fn, args, o) => {
  if (fn === 'registrar_documento_inventario' && o?.role === 'service_role' && args[1] === 'RELATORIO_GERAL') {
    const cl = o?.cl ?? c;
    const dos = (await cl.query(`select sha256 from public.inventario_dossies where inventario_id = $1`, [args[0]])).rows[0]?.sha256 ?? '0'.repeat(64);
    const rev = +(await cl.query(`select coalesce(max(revisao), 0) + 1 n from public.inventario_documentos where inventario_id = $1 and tipo = 'RELATORIO_GERAL'`, [args[0]])).rows[0].n;
    // ASSINATURA (20261128): o RPC oficial exige assinatura RSA válida de chave pública cadastrada; a suíte assina como a Edge Function (chave de teste)
    const a9 = [args[0], args[1], args[2], args[3], args[4], args[5], dos, rev, `edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:${args[6]}`];
    return rpcBase(sub, 'registrar_documento_oficial_inventario', await (await assinador()).args11(a9), o);
  }
  return rpcBase(sub, fn, args, o);
};
const svc = (fn, args) => rpc(null, fn, args, { role: 'service_role', claim: 'service_role' });
const j = r => r.res?.[0]?.r;
const hint = r => r.err?.hint;

let seq = 0;
async function mk({ crit = ['DISPONIVEL'], aprov = 'EXIGE_OUTRO_APROVADOR', status = ['DISPONIVEL', 'DISPONIVEL', 'DISPONIVEL'] } = {}) {
  const n = ++seq; const setor = uid();
  await q(`insert into public.setores(id,nome) values ($1,$2)`, [setor, 'SET' + n]);
  const pats = [], nums = [];
  for (let i = 0; i < status.length; i++) {
    const id = uid(), num = `N${n}_${i}`;
    await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status,responsavel_atual) values ($1,$2,$3,$4,$5,'Dell',$6::public.patrimonio_status,$7)`,
      [id, tipo, setor, ADMIN, num, status[i], status[i] === 'EM_USO' ? 'Fulano' : null]);
    pats.push(id); nums.push(num);
  }
  const r = await rpc(GESTOR, 'abrir_inventario', [`Campanha ${n}`, 2026, `C${n}`, 'd', setor, '2026-11-01', '2026-12-31', '2026-11-20', crit,
    'OPCIONAIS', 'OPCIONAL', aprov, JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: OPER2, funcao: 'CONFERENTE' }])]);
  if (r.err) throw r.err;
  return { n, setor, inv: j(r).inventario_id, pats, nums };
}
const sess = async (sub, inv, loc = null) => { const id = uid(); const r = await rpc(sub, 'abrir_sessao_inventario', [id, inv, 'dev', loc, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]); return { id, r }; };
const item = (t, extra = {}) => ({ id: uid(), tombamento: t, metodo: 'CODIGO_BARRAS', lido_em: new Date().toISOString(), versao_escopo: 1, ...extra });
const send = (sub, sid, itens, o) => rpc(sub, 'enviar_leituras_inventario', [sid, JSON.stringify(itens)], o);
const ind = async inv => j(await rpc(GESTOR, 'inventario_indicadores', [inv]));
const status = async inv => (await q(`select status from public.inventarios where id=$1`, [inv])).rows[0].status;
const prontidao = async inv => j(await rpc(GESTOR, 'inventario_prontidao_finalizacao', [inv]));
const snapDb = async () => (await q(`select (select count(*) from public.movimentacoes) m, (select md5(string_agg(t::text, '|' order by id)) from public.patrimonios t) p`)).rows[0];
const consolidar = inv => rpc(GESTOR, 'iniciar_consolidacao_inventario', [inv, null]);
const finalizar = (sub, inv, exc = false, just = null, res = null) => rpc(sub, 'finalizar_inventario', [inv, exc, just, res]);
// campanha pronta para finalizar sem pendências
async function pronta(opts, leituras = [0]) {
  const k = await mk(opts); const s = await sess(OPER, k.inv);
  if (leituras.length) await send(OPER, s.id, leituras.map(i => item(k.nums[i])));
  await rpc(OPER, 'encerrar_sessao_inventario', [s.id, 'fim', null]);
  await consolidar(k.inv); k.sess = s.id; return k;
}

// ================= A. Consolidação =================
const A = await mk();
const snap0 = await snapDb();
let r = await rpc(OPER, 'iniciar_consolidacao_inventario', [A.inv, null]);
ok('A01 OPERADOR não inicia consolidação', r.err?.code === '42501');
r = await rpc(CONS, 'iniciar_consolidacao_inventario', [A.inv, null]);
ok('A02 CONSULTA não inicia consolidação', r.err?.code === '42501');
const sA = await sess(OPER, A.inv);
await send(OPER, sA.id, [item(A.nums[0])]);
r = await consolidar(A.inv);
ok('A03 GESTOR inicia consolidação', !r.err && j(r).status === 'EM_CONSOLIDACAO' && j(r).repetida === false, r.err?.message);
r = await rpc(ADMIN, 'iniciar_consolidacao_inventario', [A.inv, null]);
ok('A04 repetir consolidação é idempotente (ADMIN)', j(r)?.repetida === true && (await status(A.inv)) === 'EM_CONSOLIDACAO');
const nEv = +(await q(`select count(*) c from public.inventario_eventos where inventario_id=$1 and tipo='CONSOLIDACAO_INICIADA'`, [A.inv])).rows[0].c;
ok('A05 transição auditada uma única vez', nEv === 1);
r = await sess(OPER2, A.inv);
ok('A06 nova sessão após consolidação recusada', r.r.err?.code === '55000');
r = await send(OPER, sA.id, [item(A.nums[1])]);
ok('A07 sessão existente continua enviando durante a consolidação (conta)', j(r)?.resultados?.[0]?.aceite === 'CONTABILIZAVEL');
let P = await prontidao(A.inv);
ok('A08 prontidão: sessão aberta bloqueia finalização normal', P.pode_finalizar_normal === false && P.motivos_bloqueio.includes('SESSOES_ABERTAS') && P.pendencias.sessoes_abertas === 1);
ok('A09 prontidão avisa que sincronização de dispositivos NÃO é verificável', P.sincronizacao_dispositivos_verificavel === false && /não comprova/.test(P.aviso_sincronizacao));
r = await finalizar(GESTOR, A.inv);
ok('A10 finalização normal bloqueada por sessão aberta', r.err?.code === '55000' && hint(r) === 'FINALIZACAO_NORMAL_BLOQUEADA', r.err?.message);
r = await rpc(OPER, 'declarar_pendencias_sessao', [sA.id, 3, null]);
ok('A11 dispositivo declara 3 leituras locais pendentes', !r.err && j(r).pendentes_declarados === 3, r.err?.message);
await rpc(OPER, 'encerrar_sessao_inventario', [sA.id, 'fim', null]);
P = await prontidao(A.inv);
ok('A12 sessão encerrada com pendência declarada ainda bloqueia', P.motivos_bloqueio.includes('ENVIOS_PENDENTES_DECLARADOS') && !P.motivos_bloqueio.includes('SESSOES_ABERTAS') && P.pendencias.leituras_pendentes_declaradas === 3);
r = await rpc(GESTOR, 'declarar_pendencias_sessao', [sA.id, 0, null]);
ok('A13 gestão só zera pendência com motivo', r.err?.code === '22023');
r = await rpc(GESTOR, 'declarar_pendencias_sessao', [sA.id, 5, 'tentando aumentar contagem']);
ok('A14 gestão não pode declarar valor > 0 pelo dispositivo', r.err?.code === '22023');
r = await rpc(OPER2, 'declarar_pendencias_sessao', [sA.id, 0, 'motivo muito longo aqui']);
ok('A15 outro operador não mexe na sessão alheia', r.err?.code === '42501');
r = await rpc(GESTOR, 'declarar_pendencias_sessao', [sA.id, 0, 'dispositivo descartado pela coordenação']);
ok('A16 gestão zera pendência com motivo (auditado)', !r.err && +(await q(`select count(*) c from public.inventario_eventos where inventario_id=$1 and tipo='PENDENCIA_SESSAO_DECLARADA'`, [A.inv])).rows[0].c === 2);
// divergência pendente bloqueia
const sA2 = { id: sA.id };
await send(OPER, sA2.id, [item('ZZZ-NAO-EXISTE')]);
P = await prontidao(A.inv);
ok('A17 divergência pendente de revisão bloqueia finalização normal', P.motivos_bloqueio.includes('DIVERGENCIAS_PENDENTES_REVISAO') && P.pendencias.divergencias_pendentes_revisao === 1);
const dv = (await q(`select id from public.inventario_divergencias where inventario_id=$1`, [A.inv])).rows[0].id;
r = await rpc(GESTOR, 'revisar_divergencia_inventario', [dv, 'ENCAMINHADA', 'encaminhada ao setor']);
P = await prontidao(A.inv);
ok('A18 divergência encaminhada (em análise) NÃO bloqueia; "em análise" = encaminhadas', P.pode_finalizar_normal === true && P.pendencias.divergencias_em_analise === 1, JSON.stringify(P.motivos_bloqueio));
r = await rpc(OPER, 'finalizar_inventario', [A.inv, false, null, null]);
ok('A19 OPERADOR não finaliza', r.err?.code === '42501');
r = await rpc(CONS, 'finalizar_inventario', [A.inv, false, null, null]);
ok('A20 CONSULTA não finaliza', r.err?.code === '42501');
// ================= B. Finalização normal =================
r = await finalizar(GESTOR, A.inv);
const FA = j(r);
ok('B01 GESTOR finaliza normalmente', !r.err && FA.status === 'FINALIZADO' && FA.tipo_finalizacao === 'NORMAL' && /^[0-9a-f]{64}$/.test(FA.hash_resultado), r.err?.message);
const items = (await q(`select resultado_final r, count(*)::int c from public.inventario_resultado_itens where inventario_id=$1 group by 1`, [A.inv])).rows;
const cnt = k => items.find(x => x.r === k)?.c ?? 0;
ok('B02 congelou 3 itens: 2 encontrados, 1 NÃO ENCONTRADO (resultado legítimo)', cnt('ENCONTRADO_SEM_DIVERGENCIA') === 2 && cnt('NAO_ENCONTRADO') === 1 && cnt('ENCONTRADO_COM_DIVERGENCIA') === 0, JSON.stringify(items));
r = await rpc(CONS, 'inventario_resultado_final', [A.inv]);
const RF = j(r);
ok('B03 resultado final legível por inventario.view e coerente com itens', !r.err && RF.indicadores.previstos === 3 && RF.indicadores.encontrados_unicos === 2 && RF.indicadores.pendentes_conferencia === 1 && RF.visao === 'CONGELADO_NA_FINALIZACAO');
ok('B04 pendências conhecidas e ressalva de sincronização preservadas', RF.pendencias_na_finalizacao.divergencias_em_analise === 1 && /dispositivos desconectados/.test(RF.ressalva_sincronizacao));
r = await finalizar(ADMIN, A.inv);
ok('B05 repetir a finalização é idempotente (mesmo hash)', j(r)?.repetida === true && j(r).hash_resultado === FA.hash_resultado && +(await q(`select count(*) c from public.inventario_resultados where inventario_id=$1`, [A.inv])).rows[0].c === 1);
ok('B06 finalização não alterou patrimonios nem movimentacoes', JSON.stringify(await snapDb()) === JSON.stringify(snap0));
ok('B07 estado FINALIZADO e evento registrado', (await status(A.inv)) === 'FINALIZADO' && +(await q(`select count(*) c from public.inventario_eventos where inventario_id=$1 and tipo='INVENTARIO_FINALIZADO'`, [A.inv])).rows[0].c === 1);
// leituras tardias
const indFrozen = await ind(A.inv);
const late = item(A.nums[2], { lido_em: new Date(Date.now() - 3600000).toISOString() });
r = await send(OPER, sA.id, [late]);
ok('B08 leitura tardia vira EVIDENCIA_POSTERIOR', j(r)?.resultados?.[0]?.aceite === 'EVIDENCIA_POSTERIOR', JSON.stringify(j(r)?.resultados?.[0]));
const indAfter = await ind(A.inv);
ok('B09 evidência tardia não altera indicadores nem resultado congelado', indAfter.encontrados_unicos === indFrozen.encontrados_unicos && indAfter.pendentes_conferencia === 1 && indAfter.evidencias_posteriores === 1 &&
  (await q(`select resultado_final r from public.inventario_resultado_itens where inventario_id=$1 and patrimonio_id=$2`, [A.inv, A.pats[2]])).rows[0].r === 'NAO_ENCONTRADO');
const lt = (await q(`select user_id, sessao_id, lido_em, recebido_em, aceite from public.inventario_leituras where id=$1`, [late.id])).rows[0];
ok('B10 evidência mantém identidade, origem e horário originais', lt.user_id === OPER && lt.sessao_id === sA.id && new Date(lt.lido_em) < new Date(lt.recebido_em) && lt.aceite === 'EVIDENCIA_POSTERIOR');
ok('B11 campanha continua FINALIZADA (leitura tardia não reabre)', (await status(A.inv)) === 'FINALIZADO');
const lid = (await q(`select id from public.inventario_leituras where inventario_id=$1 and aceite='CONTABILIZAVEL' limit 1`, [A.inv])).rows[0].id;
r = await rpc(GESTOR, 'anular_leitura_inventario', [lid, 'tentativa de anular após congelar']);
ok('B12 anulação após finalização recusada (resultado congelado)', r.err?.code === '55000');
r = await rpc(GESTOR, 'revisar_divergencia_inventario', [dv, 'DESCARTADA', 'tentativa pós-finalização']);
ok('B13 revisão de divergência após finalização recusada', r.err?.code === '55000');
r = await rpc(ADMIN, 'revisar_escopo_inventario', [A.inv, ['DISPONIVEL', 'BAIXADO'], 'tentativa pós finalização', true]);
ok('B14 revisão de escopo após finalização recusada', r.err?.code === '55000');
r = await call(GESTOR, `update public.inventario_resultado_itens set resultado_final='NAO_ENCONTRADO'`, [], { role: 'postgres' });
ok('B15 itens congelados imutáveis (mesmo para o dono)', !!r.err);
r = await call(GESTOR, `update public.inventario_resultados set tipo_finalizacao='EXCEPCIONAL'`, [], { role: 'postgres' });
ok('B16 cabeçalho congelado imutável', !!r.err);
r = await call(GESTOR, `update public.inventarios set status='APROVADO' where id=$1`, [A.inv]);
ok('B17 cliente não altera status diretamente', !!r.err);
r = await call(GESTOR, `update public.inventarios set status='EM_ANDAMENTO' where id=$1`, [A.inv], { role: 'postgres' });
ok('B18 máquina de estados impede FINALIZADO → EM_ANDAMENTO', !!r.err);
r = await rpc(GESTOR, 'registrar_correcao_posterior_inventario', [A.inv, 'ANULACAO_LEITURA', 'leitura do patrimônio 2 foi equivocada', A.pats[1], null]);
ok('B19 correção posterior documentada sem alterar o resultado congelado', !r.err && j(r).altera_resultado_congelado === false &&
  (await rpc(CONS, 'inventario_resultado_final', [A.inv])).res[0].r.hash_resultado === FA.hash_resultado, r.err?.message);
r = await rpc(OPER, 'registrar_correcao_posterior_inventario', [A.inv, 'OUTRA', 'tentativa de operador sem permissão', null, null]);
ok('B20 OPERADOR não registra correção posterior', r.err?.code === '42501');
r = await call(CONS, `select * from public.inventario_listar_resultado_itens($1,'NAO_ENCONTRADO',50,null,null)`, [A.inv]);
ok('B22 lista de NÃO ENCONTRADOS = 1 item', !r.err && r.res.length === 1 && r.res[0].patrimonio_id === A.pats[2], r.err?.message);

// ================= C. Finalização excepcional =================
const Cx = await mk(); const sC = await sess(OPER, Cx.inv); await send(OPER, sC.id, [item(Cx.nums[0])]);
await consolidar(Cx.inv);
r = await finalizar(GESTOR, Cx.inv, true, 'justificativa excepcional bastante longa');
ok('C01 GESTOR não faz finalização excepcional', r.err?.code === '42501');
r = await finalizar(ADMIN, Cx.inv, true, 'curta');
ok('C02 excepcional exige justificativa ≥ 20 caracteres', r.err?.code === '22023');
r = await finalizar(ADMIN, Cx.inv, true, 'Equipe encerrou o expediente com dispositivo offline; prazo regimental', 'Resultado limitado a leituras enviadas');
const FC = j(r);
ok('C03 ADMIN finaliza excepcionalmente com sessão aberta', !r.err && FC.tipo_finalizacao === 'EXCEPCIONAL' && FC.sessoes_encerradas === 1, r.err?.message);
const rfc = j(await rpc(CONS, 'inventario_resultado_final', [Cx.inv]));
ok('C04 pendências, justificativa e ressalvas preservadas no resultado', rfc.pendencias_na_finalizacao.sessoes_abertas === 1 && rfc.ressalvas === 'Resultado limitado a leituras enviadas' && /dispositivo offline/.test(rfc.justificativa));
r = await send(OPER, sC.id, [item(Cx.nums[1])]);
ok('C05 a sessão que estava aberta agora só gera evidência posterior', j(r)?.resultados?.[0]?.aceite === 'EVIDENCIA_POSTERIOR');
const Cn = await pronta({}, [0]);
r = await finalizar(ADMIN, Cn.inv, true, 'justificativa longa o bastante aqui');
ok('C06 excepcional sem pendências é recusada (use a normal)', r.err?.code === '22023');
r = await finalizar(GESTOR, Cn.inv);
ok('C07 normal ok na campanha sem pendências', !r.err && j(r).tipo_finalizacao === 'NORMAL');

// ================= D. Estados =================
const D1 = await mk();
r = await finalizar(GESTOR, D1.inv);
ok('D01 não finaliza sem consolidar', r.err?.code === '55000');
await rpc(GESTOR, 'alterar_status_inventario', [D1.inv, 'SUSPENDER', 'pausa de teste automatizado']);
r = await consolidar(D1.inv);
ok('D02 campanha suspensa não consolida', r.err?.code === '55000');
await rpc(GESTOR, 'alterar_status_inventario', [D1.inv, 'RETOMAR', 'retomada de teste automatizado']);
await consolidar(D1.inv);
r = await rpc(GESTOR, 'reverter_consolidacao_inventario', [D1.inv, 'consolidação iniciada por engano']);
ok('D03 só ADMIN reverte consolidação', r.err?.code === '42501');
r = await rpc(ADMIN, 'reverter_consolidacao_inventario', [D1.inv, 'curta']);
ok('D04 reverter exige justificativa', r.err?.code === '22023');
r = await rpc(ADMIN, 'reverter_consolidacao_inventario', [D1.inv, 'consolidação iniciada por engano']);
ok('D05 ADMIN reverte e a campanha volta a andamento', !r.err && (await status(D1.inv)) === 'EM_ANDAMENTO');
r = await rpc(ADMIN, 'reverter_consolidacao_inventario', [D1.inv, 'consolidação iniciada por engano']);
ok('D06 reverter é idempotente', j(r)?.repetida === true);
r = await sess(OPER, D1.inv);
ok('D07 reversão permite novas sessões', !r.r.err);
await consolidar(D1.inv);
await rpc(ADMIN, 'alterar_status_inventario', [D1.inv, 'CANCELAR', 'cancelamento durante consolidação']);
r = await finalizar(ADMIN, D1.inv);
ok('D08 campanha cancelada não finaliza', r.err?.code === '55000' && (await status(D1.inv)) === 'CANCELADO');
// (envio em cancelada já coberto na Fase 3; aqui conferimos evidência com sessão real)
const D2 = await mk(); const sD2 = await sess(OPER, D2.inv);
await rpc(ADMIN, 'alterar_status_inventario', [D2.inv, 'CANCELAR', 'cancelamento antes de consolidar']);
r = await send(OPER, sD2.id, [item(D2.nums[0])]);
ok('D09 cancelada: leitura tardia = evidência posterior', j(r)?.resultados?.[0]?.aceite === 'EVIDENCIA_POSTERIOR');

// ================= E. Fotos =================
const sFoto = uid(); await q(`insert into public.setores(id,nome) values ($1,'SETFOTO')`, [sFoto]);
r = await rpc(GESTOR, 'abrir_inventario', ['Campanha Foto', 2026, 'FOTO', 'd', sFoto, '2026-11-01', '2026-12-31', '2026-11-20', ['DISPONIVEL'], 'OBRIGATORIAS_TODOS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', '[]']);
ok('E01 não abre campanha que exige fotos (sem suporte real)', r.err?.code === '55000' && hint(r) === 'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL', r.err?.message);
const E = await mk();
await q(`alter table public.inventarios disable trigger trg_inventarios_politica_fotos`);
await q(`update public.inventarios set politica_fotos='OBRIGATORIAS_TODOS' where id=$1`, [E.inv]);
await q(`alter table public.inventarios enable trigger trg_inventarios_politica_fotos`);
await consolidar(E.inv);
P = await prontidao(E.inv);
ok('E02 prontidão acusa evidência fotográfica indisponível', P.motivos_bloqueio.includes('EVIDENCIA_FOTOGRAFICA_INDISPONIVEL') && P.pode_finalizar_normal === false);
r = await finalizar(GESTOR, E.inv);
ok('E03 finalização normal recusada (fotos exigidas e não verificáveis)', r.err?.code === '55000' && hint(r) === 'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL');
r = await finalizar(ADMIN, E.inv, true, 'tentativa de ignorar a exigência de fotos');
ok('E04 nem a finalização excepcional contorna a exigência de fotos', r.err?.code === '55000' && (await status(E.inv)) === 'EM_CONSOLIDACAO');

// ================= F. Bloqueios =================
const BA = await mk(), BB = await mk();
await rpc(GESTOR, 'ativar_bloqueio_inventario', [BA.inv, 'GERENCIA', 'bloqueio A gerência']);
await rpc(ADMIN, 'ativar_bloqueio_inventario', [BA.inv, 'GLOBAL', 'bloqueio A global']);
await rpc(GESTOR, 'ativar_bloqueio_inventario', [BB.inv, 'GERENCIA', 'bloqueio B gerência']);
const mov = (pid, dest) => rpc(GESTOR, 'registrar_movimentacao', [pid, 'TRANSFERENCIA', dest, null, 'teste', null, null, null, null, null, false]);
const sF = await sess(OPER, BA.inv); await send(OPER, sF.id, [item(BA.nums[0])]); await rpc(OPER, 'encerrar_sessao_inventario', [sF.id, 'f', null]);
await consolidar(BA.inv);
r = await mov(BA.pats[1], SPARE);
ok('F01 durante a consolidação os bloqueios continuam valendo', r.err?.code === '55006');
r = await finalizar(GESTOR, BA.inv);
ok('F02 finalização libera os 2 bloqueios da própria campanha', j(r)?.bloqueios_liberados === 2, r.err?.message);
const ativos = (await q(`select inventario_id i, count(*)::int c from public.inventario_bloqueios where ativo group by 1`)).rows;
ok('F03 bloqueio da OUTRA campanha permanece ativo', ativos.find(x => x.i === BB.inv)?.c === 1 && !ativos.find(x => x.i === BA.inv));
r = await mov(BA.pats[1], SPARE);
ok('F04 após finalizar, movimentação da gerência A é liberada (global de A liberado)', !r.err, r.err?.message);
r = await mov(BB.pats[0], SPARE2);
ok('F05 gerência B segue bloqueada pela campanha B', r.err?.code === '55006');
r = await mov(BA.pats[2], BB.setor);
ok('F06 movimentação para a gerência B também segue bloqueada', r.err?.code === '55006');

// ================= G. Escopo revisado e congelamento =================
const G = await mk({ crit: ['DISPONIVEL', 'EM_USO'], status: ['DISPONIVEL', 'DISPONIVEL', 'EM_USO', 'BAIXADO'] });
const sG = await sess(OPER, G.inv); await send(OPER, sG.id, [item(G.nums[0]), item(G.nums[2])]);
await rpc(ADMIN, 'revisar_escopo_inventario', [G.inv, ['DISPONIVEL'], 'retirar bem em uso do escopo vigente', true]);
await rpc(OPER, 'encerrar_sessao_inventario', [sG.id, 'f', null]);
await consolidar(G.inv);
r = await finalizar(GESTOR, G.inv);
const rg = j(await rpc(CONS, 'inventario_resultado_final', [G.inv]));
const itG = (await q(`select count(*)::int c, count(*) filter (where resultado_final like 'ENCONTRADO%')::int f from public.inventario_resultado_itens where inventario_id=$1`, [G.inv])).rows[0];
ok('G01 congelado na versão 2: 2 previstos, 1 encontrado (bem retirado não conta)', !r.err && rg.versao_escopo === 2 && rg.indicadores.previstos === 2 && rg.indicadores.encontrados_unicos === 1 && itG.c === 2 && itG.f === 1, JSON.stringify([rg.indicadores.previstos, rg.indicadores.encontrados_unicos, itG]));
const itBem = (await q(`select 1 from public.inventario_resultado_itens where inventario_id=$1 and patrimonio_id=$2`, [G.inv, G.pats[2]])).rows.length;
ok('G02 bem retirado do escopo não aparece nos itens congelados, mas a leitura permanece', itBem === 0 && +(await q(`select count(*) c from public.inventario_leituras where inventario_id=$1 and patrimonio_id=$2`, [G.inv, G.pats[2]])).rows[0].c === 1);

// ================= H. Histórico da época × reprocessado =================
const H = await mk({ status: ['DISPONIVEL', 'DISPONIVEL', 'BAIXADO'] });
const sH = await sess(OPER, H.inv); const itH = item(H.nums[0]); await send(OPER, sH.id, [itH]);
await sleep(30);
await rpc(ADMIN, 'revisar_escopo_inventario', [H.inv, ['DISPONIVEL', 'BAIXADO'], 'incluir baixados para conferência', true]);
await sleep(30);
await rpc(GESTOR, 'anular_leitura_inventario', [itH.id, 'leitura anulada depois da revisão']);
r = await call(CONS, `select * from public.inventario_evolucao_escopo($1)`, [H.inv]);
const h1 = r.res?.find(x => x.versao === 1), h2 = r.res?.find(x => x.versao === 2);
ok('H01 época v1: a leitura era conhecida (1 encontrado = 50%)', Number(h1.encontrados_epoca) === 1 && Number(h1.percentual_epoca) === 50, JSON.stringify(h1));
ok('H02 reprocessado v1: aplica a anulação de hoje (0 encontrados)', Number(h1.encontrados_reprocessado) === 0 && Number(h1.percentual_reprocessado) === 0);
ok('H03 v2 (vigente): época já inclui a anulação (0) — 3 previstos', Number(h2.previstos) === 3 && Number(h2.encontrados_epoca) === 0 && Number(h2.encontrados_reprocessado) === 0);
ok('H04 as duas visões têm colunas distintas e rotuladas (sem coluna ambígua)', Object.keys(h1).includes('encontrados_epoca') && Object.keys(h1).includes('encontrados_reprocessado') && !Object.keys(h1).includes('percentual'));
r = await call(CONS, `select * from public.inventario_evolucao_conferencia($1,'dia',null,null)`, [H.inv]);
ok('H05 série temporal expõe época e reprocessado separadamente', !r.err && r.res.length >= 1 && 'acumulado_encontrados_epoca' in r.res[0] && 'acumulado_encontrados_reprocessado' in r.res[0], r.err?.message);
r = await call(CONS, `select * from public.inventario_evolucao_conferencia($1,'dia',null,null)`, [A.inv]);
ok('H06 sem anulações as duas visões coincidem (campanha A)', r.res.every(x => Number(x.acumulado_encontrados_epoca) === Number(x.acumulado_encontrados_reprocessado)) || r.res.length === 0);

// ================= I. Documentos e aprovação =================
const sha = ch => ch.repeat(64);
async function fin(aprov) { const k = await pronta({ aprov }, [0]); const f = await finalizar(GESTOR, k.inv); if (f.err) throw f.err; k.hash = j(f).hash_resultado; return k; }
const I1 = await fin('EXIGE_OUTRO_APROVADOR');
r = await rpc(GESTOR2, 'aprovar_inventario', [I1.inv, null, null]);
ok('I01 aprovar sem documento definitivo é impossível', r.err?.code === '55000' && hint(r) === 'DOCUMENTO_DEFINITIVO_INEXISTENTE', r.err?.message);
r = await rpc(GESTOR2, 'aprovar_inventario', [I1.inv, uid(), null]);
ok('I02 aprovar com documento inexistente é impossível', r.err?.code === '55000');
r = await rpc(GESTOR, 'registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', 'x/r1.pdf', 1000, sha('a'), I1.hash, 'teste']);
ok('I03 cliente (authenticated) não registra documento nem hash', !!r.err);
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r1.pdf`, 1000, sha('a'), I1.hash, 'gerador-teste']);
ok('I04 sem Storage/arquivo verificável o registro é recusado (STORAGE_INDISPONIVEL)', hint(r) === 'STORAGE_INDISPONIVEL', r.err?.message);
// fixture de Storage (somente teste)
await q(`create schema if not exists storage; create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, metadata jsonb)`);
await q(`grant usage on schema storage to service_role; grant select on storage.objects to service_role`);
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r1.pdf`, 1000, sha('a'), I1.hash, 'gerador-teste']);
ok('I05 arquivo inexistente no Storage recusado', hint(r) === 'ARQUIVO_NAO_ENCONTRADO', r.err?.message);
const putObj = (name, size) => q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,$2::jsonb)`, [name, JSON.stringify({ size })]);
await putObj(`${I1.inv}/r1.pdf`, 1000);
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r1.pdf`, 999, sha('a'), I1.hash, 'gerador-teste']);
ok('I06 tamanho divergente do objeto recusado', hint(r) === 'ARQUIVO_NAO_ENCONTRADO');
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r1.pdf`, 1000, sha('a'), sha('f'), 'gerador-teste']);
ok('I07 documento de outro resultado (hash do resultado) recusado', hint(r) === 'RESULTADO_HASH_DIVERGENTE');
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r1.pdf`, 1000, 'XYZ', I1.hash, 'gerador-teste']);
ok('I08 sha256 malformado recusado', r.err?.code === '22023');
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r1.pdf`, 1000, sha('a'), I1.hash, 'gerador-teste']);
const D1id = j(r)?.documento_id;
ok('I09 fluxo confiável registra o documento (revisão 1)', !r.err && j(r).revisao === 1 && !j(r).repetida, r.err?.message);
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r1.pdf`, 1000, sha('a'), I1.hash, 'gerador-teste']);
ok('I10 registro repetido é idempotente', j(r)?.repetida === true && j(r).documento_id === D1id);
r = await rpc(GESTOR2, 'aprovar_inventario', [I1.inv, D1id, null]);
ok('I11 aprovar documento sem integridade confirmada é impossível', hint(r) === 'INTEGRIDADE_NAO_CONFIRMADA', r.err?.message);
r = await rpc(GESTOR2, 'confirmar_integridade_documento_inventario', [D1id, sha('a')]);
ok('I12 cliente não confirma integridade', !!r.err);
r = await svc('confirmar_integridade_documento_inventario', [D1id, sha('b')]);
ok('I13 hash recalculado divergente NÃO confirma (e fica auditado)', j(r)?.confirmado === false &&
  +(await q(`select count(*) c from public.inventario_eventos where inventario_id=$1 and tipo='DOCUMENTO_INTEGRIDADE_DIVERGENTE'`, [I1.inv])).rows[0].c === 1);
r = await rpc(GESTOR2, 'aprovar_inventario', [I1.inv, D1id, null]);
ok('I14 divergência de hash mantém a aprovação bloqueada', hint(r) === 'INTEGRIDADE_NAO_CONFIRMADA');
r = await svc('confirmar_integridade_documento_inventario', [D1id, sha('a')]);
ok('I15 integridade confirmada pelo fluxo confiável', j(r)?.confirmado === true);
r = await rpc(GESTOR, 'aprovar_inventario', [I1.inv, D1id, null]);
ok('I16 política EXIGE_OUTRO: quem finalizou NÃO pode aprovar (identidade do servidor)', r.err?.code === '42501' && hint(r) === 'AUTOAPROVACAO_PROIBIDA', r.err?.message);
r = await rpc(OPER, 'aprovar_inventario', [I1.inv, D1id, null]);
ok('I17 OPERADOR não aprova', r.err?.code === '42501');
r = await rpc(CONS, 'aprovar_inventario', [I1.inv, D1id, null]);
ok('I18 CONSULTA não aprova', r.err?.code === '42501');
r = await rpc(GESTOR2, 'aprovar_inventario', [I1.inv, D1id, 'conferido']);
ok('I19 outro GESTOR aprova (aprovação interna)', !r.err && j(r).status === 'APROVADO' && j(r).natureza === 'APROVACAO_INTERNA_INVTEC' && j(r).documento_sha256 === sha('a'), r.err?.message);
const ap = (await q(`select decidido_por, mesma_pessoa_finalizou m, politica_aprovacao p, documento_revisao rv, resultado_hash h from public.inventario_aprovacoes where inventario_id=$1`, [I1.inv])).rows[0];
ok('I20 aprovação registra aprovador, política, revisão e hash do resultado', ap.decidido_por === GESTOR2 && ap.m === false && ap.p === 'EXIGE_OUTRO_APROVADOR' && ap.rv === 1 && ap.h === I1.hash);
r = await rpc(GESTOR2, 'aprovar_inventario', [I1.inv, D1id, null]);
ok('I21 aprovar de novo é idempotente', j(r)?.repetida === true && +(await q(`select count(*) c from public.inventario_aprovacoes where inventario_id=$1`, [I1.inv])).rows[0].c === 1);
r = await call(GESTOR2, `update public.inventario_documentos set sha256=$2 where id=$1`, [D1id, sha('c')], { role: 'postgres' });
ok('I22 documento aprovado imutável (hash não muda)', !!r.err);
r = await call(GESTOR2, `delete from public.inventario_aprovacoes`, [], { role: 'postgres' });
ok('I23 aprovações imutáveis', !!r.err);
await putObj(`${I1.inv}/r2.pdf`, 2000);
r = await svc('registrar_documento_inventario', [I1.inv, 'RELATORIO_GERAL', `${I1.inv}/r2.pdf`, 2000, sha('d'), I1.hash, 'gerador-teste']);
const stD1 = (await q(`select status from public.inventario_documentos where id=$1`, [D1id])).rows[0].status;
ok('I24 correção posterior gera revisão 2 e NÃO sobrescreve o documento aprovado', j(r)?.revisao === 2 && stD1 === 'APROVADO' && (await status(I1.inv)) === 'APROVADO');

// autoaprovação permitida
const I2 = await fin('PERMITE_AUTOAPROVACAO');
await putObj(`${I2.inv}/r1.pdf`, 500);
const d2 = j(await svc('registrar_documento_inventario', [I2.inv, 'RELATORIO_GERAL', `${I2.inv}/r1.pdf`, 500, sha('e'), I2.hash, 'gerador-teste'])).documento_id;
await svc('confirmar_integridade_documento_inventario', [d2, sha('e')]);
r = await rpc(GESTOR, 'aprovar_inventario', [I2.inv, d2, null]);
ok('I25 política PERMITE: quem finalizou pode aprovar (registrado como mesma pessoa)', !r.err && (await q(`select mesma_pessoa_finalizou m from public.inventario_aprovacoes where inventario_id=$1`, [I2.inv])).rows[0].m === true, r.err?.message);
// documento de outro inventário
r = await rpc(GESTOR2, 'aprovar_inventario', [(await fin('PERMITE_AUTOAPROVACAO')).inv, d2, null]);
ok('I26 documento de outro inventário não vale', r.err?.code === '55000');

// ================= J. Devolução e revisão documental =================
const J = await fin('EXIGE_OUTRO_APROVADOR');
await putObj(`${J.inv}/r1.pdf`, 700); await putObj(`${J.inv}/r2.pdf`, 800);
const j1 = j(await svc('registrar_documento_inventario', [J.inv, 'RELATORIO_GERAL', `${J.inv}/r1.pdf`, 700, sha('1'), J.hash, 'g'])).documento_id;
await svc('confirmar_integridade_documento_inventario', [j1, sha('1')]);
r = await rpc(GESTOR2, 'devolver_inventario', [J.inv, j1, 'curto']);
ok('J01 devolução exige motivo', r.err?.code === '22023');
r = await rpc(OPER, 'devolver_inventario', [J.inv, j1, 'motivo da devolução do relatório']);
ok('J02 OPERADOR não devolve', r.err?.code === '42501');
r = await rpc(GESTOR2, 'devolver_inventario', [J.inv, j1, 'esclarecer divergências de localização']);
ok('J03 GESTOR devolve para esclarecimentos', !r.err && j(r).status === 'DEVOLVIDO' && j(r).reabre_conferencia === false, r.err?.message);
r = await rpc(GESTOR2, 'devolver_inventario', [J.inv, j1, 'esclarecer divergências de localização']);
ok('J04 devolver de novo é idempotente', j(r)?.repetida === true);
r = await sess(OPER, J.inv);
ok('J05 devolução NÃO reabre para novas sessões', r.r.err?.code === '55000');
const sJ = J.sess;
r = await send(OPER, sJ, [item(J.nums[1])]);
ok('J06 leitura após devolução = evidência posterior, resultado intacto', j(r)?.resultados?.[0]?.aceite === 'EVIDENCIA_POSTERIOR' && (await q(`select hash_resultado h from public.inventario_resultados where inventario_id=$1`, [J.inv])).rows[0].h === J.hash);
r = await rpc(GESTOR2, 'aprovar_inventario', [J.inv, j1, null]);
ok('J07 não aprova inventário devolvido', r.err?.code === '55000');
r = await rpc(GESTOR, 'submeter_revisao_inventario', [J.inv]);
ok('J08 submeter sem nova revisão verificada é impossível', hint(r) === 'REVISAO_DOCUMENTAL_INEXISTENTE');
const j2 = j(await svc('registrar_documento_inventario', [J.inv, 'RELATORIO_GERAL', `${J.inv}/r2.pdf`, 800, sha('2'), J.hash, 'g'])).documento_id;
r = await rpc(GESTOR, 'submeter_revisao_inventario', [J.inv]);
ok('J09 revisão sem integridade confirmada não é submetida', hint(r) === 'REVISAO_DOCUMENTAL_INEXISTENTE');
await svc('confirmar_integridade_documento_inventario', [j2, sha('2')]);
const st1 = (await q(`select status from public.inventario_documentos where id=$1`, [j1])).rows[0].status;
ok('J10 versão anterior preservada como DEVOLVIDO; revisão 2 REGISTRADA', st1 === 'DEVOLVIDO' && (await q(`select status s, revisao r from public.inventario_documentos where id=$1`, [j2])).rows[0].r === 2);
r = await rpc(OPER, 'submeter_revisao_inventario', [J.inv]);
ok('J11 OPERADOR não submete revisão', r.err?.code === '42501');
r = await rpc(GESTOR, 'submeter_revisao_inventario', [J.inv]);
ok('J12 submissão da revisão volta para FINALIZADO (aguardando nova aprovação)', !r.err && j(r).status === 'FINALIZADO' && (await status(J.inv)) === 'FINALIZADO', r.err?.message);
r = await rpc(GESTOR, 'submeter_revisao_inventario', [J.inv]);
ok('J13 submeter de novo é idempotente', j(r)?.repetida === true);
r = await rpc(GESTOR2, 'aprovar_inventario', [J.inv, j1, null]);
ok('J14 versão devolvida (rev. 1) não pode ser aprovada', r.err?.code === '55000');
r = await rpc(GESTOR2, 'aprovar_inventario', [J.inv, j2, 'esclarecimentos ok']);
ok('J15 nova revisão exige e recebe nova aprovação', !r.err && j(r).documento_revisao === 2 && (await status(J.inv)) === 'APROVADO', r.err?.message);
const hist = (await q(`select decisao from public.inventario_aprovacoes where inventario_id=$1 order by decidido_em`, [J.inv])).rows.map(x => x.decisao);
ok('J16 histórico preservado: DEVOLVIDO → APROVADO; 2 documentos mantidos', JSON.stringify(hist) === '["DEVOLVIDO","APROVADO"]' && +(await q(`select count(*) c from public.inventario_documentos where inventario_id=$1`, [J.inv])).rows[0].c === 2);

// ================= K. Concorrência real =================
const c2 = new pg.Client(cfg); await c2.connect();
const c3 = new pg.Client(cfg); await c3.connect();
async function openTx(cl, sub) { await cl.query('begin'); await cl.query(`set local role authenticated`); await cl.query(`select set_config('request.jwt.claim.sub',$1,true)`, [sub]); }
// K1: envio em curso (aceito antes), finalização espera
const K1 = await pronta({}, []);
await rpc(GESTOR, 'ativar_bloqueio_inventario', [K1.inv, 'GERENCIA', 'bloqueio concorrência 1']);
const itK1 = item(K1.nums[0]);
await openTx(c2, OPER);
const rs = await c2.query(`select public.enviar_leituras_inventario($1,$2) r`, [K1.sess, JSON.stringify([itK1])]);      // segura FOR SHARE, sem commit
let settled = false;
const pFin = (async () => { await openTx(c3, GESTOR); const x = await c3.query(`select public.finalizar_inventario($1,false,null,null) r`, [K1.inv]); await c3.query('commit'); return x.rows[0].r; })().then(v => { settled = true; return v; }, e => { settled = true; throw e; });
await sleep(500);
ok('K01 finalização ESPERA o envio em curso (não passa por cima)', settled === false);
await c2.query('commit');
const fk1 = await pFin;
const itensK1 = (await q(`select patrimonio_id p, resultado_final r from public.inventario_resultado_itens where inventario_id=$1`, [K1.inv])).rows;
const lk1 = (await q(`select aceite from public.inventario_leituras where id=$1`, [itK1.id])).rows[0];
ok('K02 leitura aceita INTEIRA antes do fechamento: entra no resultado congelado', lk1.aceite === 'CONTABILIZAVEL' && itensK1.find(x => x.p === K1.pats[0]).r === 'ENCONTRADO_SEM_DIVERGENCIA' && fk1.indicadores.encontrados_unicos === 1, JSON.stringify(fk1.indicadores));
ok('K03 contagem congelada consistente com os itens (1 encontrado, 2 não)', itensK1.filter(x => x.r.startsWith('ENCONTRADO')).length === fk1.indicadores.encontrados_unicos && fk1.indicadores.pendentes_conferencia === 2);
const blK1 = (await q(`select ativo from public.inventario_bloqueios where inventario_id=$1`, [K1.inv])).rows;
ok('K04 bloqueio liberado exatamente uma vez, só depois da leitura', blK1.length === 1 && blK1[0].ativo === false && fk1.bloqueios_liberados === 1);

// K2: finalização em curso, envio espera e vira evidência posterior
const K2 = await pronta({}, [0]);
await openTx(c3, GESTOR);
const f2 = await c3.query(`select public.finalizar_inventario($1,false,null,null) r`, [K2.inv]);   // segura FOR UPDATE, sem commit
const itK2 = item(K2.nums[1]);
let settled2 = false;
const pSend = (async () => { await openTx(c2, OPER); const x = await c2.query(`select public.enviar_leituras_inventario($1,$2) r`, [K2.sess, JSON.stringify([itK2])]); await c2.query('commit'); return x.rows[0].r; })().then(v => { settled2 = true; return v; }, e => { settled2 = true; throw e; });
await sleep(500);
ok('K05 envio ESPERA a finalização em curso', settled2 === false);
await c3.query('commit');
const sk2 = await pSend;
const frozenK2 = f2.rows[0].r;
ok('K06 leitura que chegou durante o fechamento é tratada como POSTERIOR', sk2.resultados[0].aceite === 'EVIDENCIA_POSTERIOR', JSON.stringify(sk2.resultados[0]));
ok('K07 resultado congelado inalterado (1 encontrado) e indicadores vivos idem', frozenK2.indicadores.encontrados_unicos === 1 && (await ind(K2.inv)).encontrados_unicos === 1 &&
  (await q(`select resultado_final r from public.inventario_resultado_itens where inventario_id=$1 and patrimonio_id=$2`, [K2.inv, K2.pats[1]])).rows[0].r === 'NAO_ENCONTRADO');
// K3: finalizações simultâneas idempotentes
const K3 = await pronta({}, [0]);
const c4 = new pg.Client(cfg); await c4.connect();
const [fa, fb] = await Promise.all([rpc(GESTOR, 'finalizar_inventario', [K3.inv, false, null, null], { cl: c2 }), rpc(ADMIN, 'finalizar_inventario', [K3.inv, false, null, null], { cl: c4 })]);
await c4.end();
const nRes = +(await q(`select count(*) c from public.inventario_resultados where inventario_id=$1`, [K3.inv])).rows[0].c;
ok('K08 duas finalizações simultâneas: um único resultado, ambas respondem o mesmo hash', !fa.err && !fb.err && nRes === 1 && j(fa).hash_resultado === j(fb).hash_resultado && [j(fa).repetida, j(fb).repetida].filter(Boolean).length === 1, `${fa.err?.message ?? ''} ${fb.err?.message ?? ''}`);
await c2.end(); await c3.end();

// ================= L. Permissões gerais e integridade =================
r = await call(CONS, `select count(*) c from public.inventario_resultados`, []);
ok('L01 CONSULTA lê resultados (inventario.view)', !r.err && +r.res[0].c >= 1);
r = await call(CONS, `delete from public.inventario_resultados`, []);
ok('L02 CONSULTA não grava em resultados', !!r.err);
for (const fn of ['inventario_prontidao_finalizacao', 'inventario_resultado_final']) {
  await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.view',false,$2) on conflict (user_id,permission_key) do update set granted=false`, [OPER2, ADMIN]);
  r = await rpc(OPER2, fn, [A.inv]);
  ok(`L03-${fn}: sem inventario.view negado`, r.err?.code === '42501');
}
r = await call(null, `select * from public.finalizar_inventario($1,false,null,null)`, [A.inv], { role: 'anon' });
ok('L04 anon sem acesso às RPCs de fechamento', !!r.err);
r = await call(GESTOR, `select * from public.registrar_documento_inventario($1,'RELATORIO_GERAL','x',1,$2,$2,'g')`, [A.inv, sha('a')]);
ok('L05 authenticated sem EXECUTE no registro de documentos', r.err?.code === '42501');
const pubs = (await q(`select tablename from pg_publication_tables where pubname='supabase_realtime' and tablename in ('inventarios')`)).rows;
ok('L06 mudanças de estado seguem publicadas via inventarios (RLS inventario.view)', pubs.length === 1);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
