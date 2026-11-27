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


const sha = ch => crypto.createHash('sha256').update(ch).digest('hex');
await q(`create schema if not exists storage; create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, metadata jsonb)`);
await q(`grant usage on schema storage to service_role; grant select on storage.objects to service_role`);
const putObj = (name, size) => q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,$2::jsonb)`, [name, JSON.stringify({ size })]);
async function fin(aprov) { const k = await pronta({ aprov }, [0]); const f = await finalizar(GESTOR, k.inv); if (f.err) throw f.err; k.hash = j(f).hash_resultado; k.rev = 0; return k; }
async function novaRev(k, ch, { confirmar = true } = {}) {
  k.rev++; const path = `${k.inv}/rev${k.rev}.pdf`; const size = 1000 + k.rev; await putObj(path, size);
  const r = await svc('registrar_documento_inventario', [k.inv, 'RELATORIO_GERAL', path, size, sha(ch), k.hash, 'gerador-teste']);
  if (r.err) throw r.err; const id = j(r).documento_id;
  if (confirmar) await svc('confirmar_integridade_documento_inventario', [id, sha(ch)]);
  return { id, rev: j(r).revisao, ch };
}
const sit = async inv => j(await rpc(CONS, 'inventario_situacao_documental', [inv, 'RELATORIO_GERAL']));
const vers = async inv => (await call(CONS, `select * from public.inventario_versoes_documentais($1,'RELATORIO_GERAL')`, [inv])).res;
const fisico = async inv => (await q(`select (select hash_resultado from public.inventario_resultados where inventario_id=$1) h, (select md5(string_agg(patrimonio_id::text||resultado_final||qtd_conferencias, ',' order by patrimonio_id)) from public.inventario_resultado_itens where inventario_id=$1) i, (select indicadores::text from public.inventario_resultados where inventario_id=$1) x`, [inv])).rows[0];
let r;

// ===== X: V1 aprovada, V2 pendente, V2 devolvida, V3 aprovada =====
const X = await fin('EXIGE_OUTRO_APROVADOR');
const fis0 = await fisico(X.inv); const db0 = await snapDb();
const v1 = await novaRev(X, 'a');
r = await rpc(GESTOR2, 'aprovar_inventario', [X.inv, v1.id, 'V1 conferida']);
ok('X01 V1 aprovada (1ª aprovação aprova a campanha)', !r.err && j(r).primeira_aprovacao === true && (await status(X.inv)) === 'APROVADO', r.err?.message);
let S = await sit(X.inv);
ok('X02 situação: V1 é a vigente, sem revisão pendente', S.versao_aprovada_vigente.revisao === 1 && S.ha_revisao_pendente === false && S.total_versoes === 1 && S.resultado_fisico_imutavel === true, JSON.stringify(S));
const apV1 = (await q(`select decidido_por, decidido_em, documento_sha256, documento_id from public.inventario_aprovacoes where documento_id=$1`, [v1.id])).rows[0];
const v2 = await novaRev(X, 'b', { confirmar: false });
let V = await vers(X.inv);
ok('X03 V2 registrada: pendente de verificação; V1 continua APROVADA_VIGENTE', V.find(x => x.revisao === 2).estado_aprovacao === 'PENDENTE_VERIFICACAO' && V.find(x => x.revisao === 1).estado_aprovacao === 'APROVADA_VIGENTE' && V.find(x => x.revisao === 1).versao_aprovada_vigente === true);
S = await sit(X.inv);
ok('X04 distingue última aprovada × nova pendente', S.versao_aprovada_vigente.revisao === 1 && S.ha_revisao_pendente === true && S.revisao_pendente.revisao === 2 && S.revisao_pendente.estado === 'PENDENTE_VERIFICACAO');
r = await rpc(GESTOR2, 'aprovar_inventario', [X.inv, v2.id, null]);
ok('X05 V2 sem integridade confirmada NÃO pode ser aprovada', hint(r) === 'INTEGRIDADE_NAO_CONFIRMADA', r.err?.message);
r = await rpc(GESTOR2, 'submeter_revisao_inventario', [X.inv]);
ok('X06 submissão exige documento verificado', hint(r) === 'REVISAO_DOCUMENTAL_INEXISTENTE');
await svc('confirmar_integridade_documento_inventario', [v2.id, sha('b')]);
r = await rpc(GESTOR2, 'submeter_revisao_inventario', [X.inv]);
ok('X07 V2 verificada fica pendente de aprovação (campanha segue APROVADA)', j(r)?.revisao_pendente_aprovacao === 2 && (await status(X.inv)) === 'APROVADO');
r = await rpc(GESTOR, 'aprovar_inventario', [X.inv, v2.id, null]);
ok('X08 política EXIGE_OUTRO: quem finalizou não aprova a V2', r.err?.code === '42501' && hint(r) === 'AUTOAPROVACAO_PROIBIDA');
r = await rpc(OPER, 'aprovar_inventario', [X.inv, v2.id, null]);
ok('X09 OPERADOR não aprova V2', r.err?.code === '42501');
r = await rpc(CONS, 'aprovar_inventario', [X.inv, v2.id, null]);
ok('X10 CONSULTA não aprova V2', r.err?.code === '42501');
r = await rpc(GESTOR2, 'devolver_inventario', [X.inv, v2.id, 'curto']);
ok('X11 devolução da V2 exige motivo', r.err?.code === '22023');
r = await rpc(GESTOR2, 'devolver_inventario', [X.inv, v2.id, 'faltou citar o bloqueio aplicado']);
ok('X12 V2 devolvida sem alterar o estado da campanha (APROVADA) nem a V1', !r.err && j(r).status === 'APROVADO' && j(r).reabre_conferencia === false && (await status(X.inv)) === 'APROVADO', r.err?.message);
r = await rpc(GESTOR2, 'devolver_inventario', [X.inv, v2.id, 'faltou citar o bloqueio aplicado']);
ok('X13 devolver de novo é idempotente', j(r)?.repetida === true && +(await q(`select count(*) c from public.inventario_aprovacoes where documento_id=$1`, [v2.id])).rows[0].c === 1);
V = await vers(X.inv);
ok('X14 V2 DEVOLVIDA; V1 intacta e vigente', V.find(x => x.revisao === 2).estado_aprovacao === 'DEVOLVIDA' && V.find(x => x.revisao === 1).estado_aprovacao === 'APROVADA_VIGENTE');
r = await rpc(GESTOR2, 'aprovar_inventario', [X.inv, v2.id, null]);
ok('X15 versão devolvida não pode ser aprovada', r.err?.code === '55000');
r = await rpc(GESTOR2, 'devolver_inventario', [X.inv, v1.id, 'tentando devolver a versão aprovada']);
ok('X16 a versão aprovada vigente não pode ser devolvida', r.err?.code === '55000');
// V2 devolvida → corrigida e submetida novamente como V3
const v3 = await novaRev(X, 'c');
r = await rpc(GESTOR2, 'submeter_revisao_inventario', [X.inv]);
ok('X17 correção da devolvida (V3) submetida novamente: pendente de aprovação', j(r)?.revisao_pendente_aprovacao === 3);
r = await rpc(GESTOR2, 'aprovar_inventario', [X.inv, v1.id, null]);
ok('X18 re-aprovar a V1 é idempotente e informa que ela É a vigente (por enquanto)', j(r)?.repetida === true && j(r).e_versao_vigente === true);
r = await rpc(GESTOR2, 'aprovar_inventario', [X.inv, v3.id, 'V3 conferida']);
ok('X19 V3 aprovada (não é 1ª aprovação)', !r.err && j(r).primeira_aprovacao === false && j(r).documento_revisao === 3 && j(r).e_versao_vigente === true, r.err?.message);
V = await vers(X.inv);
const est = Object.fromEntries(V.map(x => [x.revisao, x.estado_aprovacao]));
ok('X20 V3 vigente; V1 preservada como APROVADA_SUPERADA; V2 DEVOLVIDA', est[3] === 'APROVADA_VIGENTE' && est[1] === 'APROVADA_SUPERADA' && est[2] === 'DEVOLVIDA', JSON.stringify(est));
const apV1b = (await q(`select decidido_por, decidido_em, documento_sha256, documento_id from public.inventario_aprovacoes where documento_id=$1`, [v1.id])).rows[0];
ok('X21 V1: aprovador, data, documento e hash preservados', JSON.stringify(apV1) === JSON.stringify(apV1b) && apV1b.documento_sha256 === sha('a') && apV1b.decidido_por === GESTOR2);
r = await rpc(GESTOR2, 'aprovar_inventario', [X.inv, v1.id, null]);
ok('X22 V1 reaprovada após V3: idempotente, sem virar vigente', j(r)?.repetida === true && j(r).e_versao_vigente === false);
S = await sit(X.inv);
ok('X23 situação final: vigente = V3, sem pendente, 3 versões', S.versao_aprovada_vigente.revisao === 3 && S.ha_revisao_pendente === false && S.total_versoes === 3);
const fis1 = await fisico(X.inv);
ok('X24 resultado físico congelado idêntico (hash, itens, indicadores)', JSON.stringify(fis0) === JSON.stringify(fis1));
ok('X25 patrimonios e movimentacoes intocados por todas as revisões', JSON.stringify(db0) === JSON.stringify(await snapDb()));
ok('X26 histórico de decisões preservado: APROVADO, DEVOLVIDO, APROVADO', JSON.stringify((await q(`select decisao from public.inventario_aprovacoes where inventario_id=$1 order by decidido_em`, [X.inv])).rows.map(x => x.decisao)) === '["APROVADO","DEVOLVIDO","APROVADO"]');
r = await call(GESTOR2, `update public.inventario_documentos set sha256=$2 where id=$1`, [v1.id, sha('z')], { role: 'postgres' });
ok('X27 V1 aprovada continua imutável', !!r.err);
r = await call(GESTOR2, `update public.inventarios set status='FINALIZADO' where id=$1`, [X.inv], { role: 'postgres' });
ok('X28 campanha segue terminal em APROVADO (máquina de estados intacta)', !!r.err && (await status(X.inv)) === 'APROVADO');
r = await call(GESTOR2, `update public.inventario_resultado_itens set resultado_final='NAO_ENCONTRADO' where inventario_id=$1`, [X.inv], { role: 'postgres' });
ok('X29 resultado físico segue imutável', !!r.err);
r = await send(OPER, X.sess, [item(X.nums[1])]);
ok('X30 leitura tardia após revisões continua evidência (não altera nada)', j(r)?.resultados?.[0]?.aceite === 'EVIDENCIA_POSTERIOR' && JSON.stringify(await fisico(X.inv)) === JSON.stringify(fis0));

// ===== Y: V3 criada após V2 aprovada =====
const Y = await fin('EXIGE_OUTRO_APROVADOR');
const y1 = await novaRev(Y, 'd'); await rpc(GESTOR2, 'aprovar_inventario', [Y.inv, y1.id, null]);
const y2 = await novaRev(Y, 'e');
r = await rpc(ADMIN, 'aprovar_inventario', [Y.inv, y2.id, 'V2 ok']);
ok('Y01 V2 aprovada por ADMIN (outro aprovador) após V1', !r.err && j(r).documento_revisao === 2, r.err?.message);
const y3 = await novaRev(Y, 'f');
V = await vers(Y.inv); const eY = Object.fromEntries(V.map(x => [x.revisao, x.estado_aprovacao]));
ok('Y02 V3 criada após V2 aprovada: pendente; V2 segue vigente; V1 superada', eY[3] === 'PENDENTE_APROVACAO' && eY[2] === 'APROVADA_VIGENTE' && eY[1] === 'APROVADA_SUPERADA', JSON.stringify(eY));
S = await sit(Y.inv);
ok('Y03 situação: vigente V2 × pendente V3', S.versao_aprovada_vigente.revisao === 2 && S.revisao_pendente.revisao === 3);
const y4 = await novaRev(Y, 'g', { confirmar: false });
V = await vers(Y.inv);
ok('Y04 nova revisão antes da decisão substitui a pendente (V3 SUBSTITUIDA), sem tocar as aprovadas', V.find(x => x.revisao === 3).estado_aprovacao === 'SUBSTITUIDA_ANTES_DA_DECISAO' && V.find(x => x.revisao === 2).estado_aprovacao === 'APROVADA_VIGENTE');
r = await rpc(GESTOR2, 'aprovar_inventario', [Y.inv, y3.id, null]);
ok('Y05 revisão substituída não pode mais ser aprovada', r.err?.code === '55000');

// ===== Z: autoaprovação permitida =====
const Zc = await fin('PERMITE_AUTOAPROVACAO');
const z1 = await novaRev(Zc, 'h');
r = await rpc(GESTOR, 'aprovar_inventario', [Zc.inv, z1.id, null]);
const z2 = await novaRev(Zc, 'i');
const r2 = await rpc(GESTOR, 'aprovar_inventario', [Zc.inv, z2.id, null]);
ok('Z01 política PERMITE: finalizador aprova V1 e V2 (registrado como mesma pessoa)', !r.err && !r2.err && (await q(`select count(*) c from public.inventario_aprovacoes where inventario_id=$1 and mesma_pessoa_finalizou`, [Zc.inv])).rows[0].c === '2', (r.err ?? r2.err)?.message);

// ===== Sem documento / estado indevido =====
const N = await fin('PERMITE_AUTOAPROVACAO');
r = await rpc(GESTOR2, 'aprovar_inventario', [N.inv, null, null]);
ok('N01 nenhuma aprovação sem documento definitivo', hint(r) === 'DOCUMENTO_DEFINITIVO_INEXISTENTE');
const kk = await mk(); await consolidar(kk.inv);
r = await rpc(GESTOR2, 'aprovar_inventario', [kk.inv, uid(), null]);
ok('N02 campanha não finalizada não é aprovável', r.err?.code === '55000');

// ===== Concorrência =====
const W = await fin('EXIGE_OUTRO_APROVADOR');
const w1 = await novaRev(W, 'j'); await rpc(GESTOR2, 'aprovar_inventario', [W.inv, w1.id, null]);
const w2 = await novaRev(W, 'k');
const c2 = new pg.Client(cfg); await c2.connect(); const c3 = new pg.Client(cfg); await c3.connect();
const [pa, pb] = await Promise.all([rpc(GESTOR2, 'aprovar_inventario', [W.inv, w2.id, null], { cl: c2 }), rpc(ADMIN, 'aprovar_inventario', [W.inv, w2.id, null], { cl: c3 })]);
const nAp = +(await q(`select count(*) c from public.inventario_aprovacoes where documento_id=$1 and decisao='APROVADO'`, [w2.id])).rows[0].c;
ok('C01 duas aprovações simultâneas da mesma revisão: 1 única decisão, a outra é repetida', !pa.err && !pb.err && nAp === 1 && [j(pa).repetida, j(pb).repetida].filter(Boolean).length === 1, `${pa.err?.message ?? ''} ${pb.err?.message ?? ''}`);
const W2 = await fin('EXIGE_OUTRO_APROVADOR');
const q1 = await novaRev(W2, 'm'); await rpc(GESTOR2, 'aprovar_inventario', [W2.inv, q1.id, null]);
const q2 = await novaRev(W2, 'n');
await putObj(`${W2.inv}/rev3.pdf`, 1003);
const [ap2, reg3] = await Promise.all([
  rpc(GESTOR2, 'aprovar_inventario', [W2.inv, q2.id, null], { cl: c2 }),
  rpc(null, 'registrar_documento_inventario', [W2.inv, 'RELATORIO_GERAL', `${W2.inv}/rev3.pdf`, 1003, sha('o'), W2.hash, 'g'], { cl: c3, role: 'service_role', claim: 'service_role' })]);
const stq2 = (await q(`select status from public.inventario_documentos where id=$1`, [q2.id])).rows[0].status;
const nq2 = +(await q(`select count(*) c from public.inventario_aprovacoes where documento_id=$1`, [q2.id])).rows[0].c;
ok('C02 aprovação × nova revisão simultâneas: resultado consistente (aprovada OU substituída, nunca as duas)', !reg3.err && ((stq2 === 'APROVADO' && !ap2.err && nq2 === 1) || (stq2 === 'SUBSTITUIDO' && ap2.err?.code === '55000' && nq2 === 0)), `${stq2} ${ap2.err?.message ?? ''} ${reg3.err?.message ?? ''}`);
await c2.end(); await c3.end();

// ===== Consulta e permissões de leitura =====
r = await call(CONS, `select count(*) c from public.inventario_versoes_documentais($1,'RELATORIO_GERAL')`, [X.inv]);
ok('Q01 CONSULTA lê versões documentais', !r.err && +r.res[0].c === 3);
await q(`insert into public.user_permissions(user_id,permission_key,granted,concedido_por) values ($1,'inventario.view',false,$2) on conflict (user_id,permission_key) do update set granted=false`, [OPER2, ADMIN]);
r = await rpc(OPER2, 'inventario_situacao_documental', [X.inv, 'RELATORIO_GERAL']);
ok('Q02 sem inventario.view é negado', r.err?.code === '42501');
r = await call(null, `select * from public.inventario_situacao_documental($1,'RELATORIO_GERAL')`, [X.inv], { role: 'anon' });
ok('Q03 anon negado', !!r.err);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
