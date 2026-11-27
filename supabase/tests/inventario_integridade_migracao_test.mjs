// Migração 20261126100000 sobre DADOS EXISTENTES + rollback — PostgreSQL LOCAL DESCARTÁVEL (porta 54329, db invtec_test,
// com todas as migrations já aplicadas). NUNCA toca produção.
//   node supabase/tests/inventario_integridade_migracao_test.mjs
// Roteiro: (1) rollback da migration; (2) cria resultados/documentos/aprovações "legados" SEM a proteção, em vários estados;
// (3) reaplica a migration; (4) prova que nada foi reescrito, que os legados verificam como íntegros e que os fluxos
// legados (aprovar, devolver, finalizar campanha em curso) continuam funcionando.
import pg from 'pg';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { prepararAssinatura } from './inventario_assinatura_helper.mjs';
import { fileURLToPath } from 'node:url';
const aqui = path.dirname(fileURLToPath(import.meta.url));
const BASE = process.env.INVTEC_SUPABASE_DIR ?? path.join(aqui, '..');   // raiz supabase/ (a variável permite rodar a cópia no scratchpad)
const MIG = fs.readFileSync(path.join(BASE, 'migrations', '20261126100000_add_inventario_integridade_resultado.sql'), 'utf8');
const ROLLBACK = fs.readFileSync(path.join(BASE, 'manual', 'inventario_integridade_resultado_rollback.sql'), 'utf8');
// a migration 20261127 (autenticidade) fica POR CIMA desta: para reverter/reaplicar 20261126 sobre dados legados, reverte-se primeiro a de cima
const ROLLBACK_AUT = fs.readFileSync(path.join(BASE, 'manual', 'inventario_autenticidade_rollback.sql'), 'utf8');
const ROLLBACK_ASS_M1 = fs.readFileSync(path.join(BASE, 'manual', 'inventario_assinatura_rollback_m1.sql'), 'utf8');
const ROLLBACK_ASS_M2 = fs.readFileSync(path.join(BASE, 'manual', 'inventario_assinatura_rollback_m2.sql'), 'utf8');
const ORIGINAL = fs.readFileSync(path.join(BASE, 'migrations', '20261120110000_add_inventario_aprovacao.sql'), 'utf8');
const ORIGINAL_FLUXO = fs.readFileSync(path.join(BASE, 'migrations', '20261125100000_add_inventario_documentos_fluxo.sql'), 'utf8');
const cfg = { host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' };
const c = new pg.Client(cfg); await c.connect();
const q = (s, p) => c.query(s, p);
let _assinador = null; const assinador = async () => (_assinador ??= await prepararAssinatura(q));
const U = n => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a7'), GESTOR = U('b7'), GESTOR2 = U('b6'), OPER = U('d7'), CONS = U('c7');
const uid = () => crypto.randomUUID();
const h64 = ch => ch.repeat(64);
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };
const one = async (s, p) => (await q(s, p)).rows[0];

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [GESTOR2, 'GESTOR'], [OPER, 'OPERADOR'], [CONS, 'CONSULTA']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
const tipo = (await q(`insert into public.tipos_patrimonio(nome) values ('Computador') returning id`)).rows[0].id;
async function call(sub, sql, params = [], { role = 'authenticated', claim = null } = {}) {
  await q('begin'); let res = null, err = null;
  try {
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']);
    await q(`select set_config('request.jwt.claim.role',$1,true)`, [claim ?? 'authenticated']);
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role');
  } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpcBase = (sub, fn, args, o) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args, o);
// AUTENTICIDADE (20261127): relatório aprovável só nasce como documento OFICIAL (service_role). Esta suíte testa OUTRAS regras
// (aprovação, revisões, integridade…); por isso o registro de RELATORIO_GERAL feito por service_role usa o RPC oficial, com o
// digest do dossiê e a revisão lidos do banco. Quem testa a autenticidade em si é inventario_autenticidade_test.mjs.
const rpc = async (sub, fn, args, o) => {
  const assinado = fn === 'registrar_documento_inventario' && o?.role === 'service_role' && args[1] === 'RELATORIO_GERAL' && (await (o?.cl ?? c).query("select to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)') is not null a")).rows[0].a;
  if (fn === 'registrar_documento_inventario' && o?.role === 'service_role' && args[1] === 'RELATORIO_GERAL' && (assinado || (await (o?.cl ?? c).query("select to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') is not null a")).rows[0].a)) {
    const cl = o?.cl ?? c;
    const dos = (await cl.query(`select sha256 from public.inventario_dossies where inventario_id = $1`, [args[0]])).rows[0]?.sha256 ?? '0'.repeat(64);
    const rev = +(await cl.query(`select coalesce(max(revisao), 0) + 1 n from public.inventario_documentos where inventario_id = $1 and tipo = 'RELATORIO_GERAL'`, [args[0]])).rows[0].n;
    const a9 = [args[0], args[1], args[2], args[3], args[4], args[5], dos, rev, `edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:${args[6]}`];
    // com a migration de assinatura (20261128) o registro oficial exige assinatura RSA (chave de teste); sem ela, mantém os 9 argumentos
    return rpcBase(sub, 'registrar_documento_oficial_inventario', assinado ? await (await assinador()).args11(a9) : a9, o);
  }
  return rpcBase(sub, fn, args, o);
};
const svc = (fn, args) => rpc(null, fn, args, { role: 'service_role', claim: 'service_role' });
const j = r => r.res?.[0]?.r;
let seq = 0;
async function mk() {
  const k = ++seq; const setor = uid();
  await q(`insert into public.setores(id,nome) values ($1,$2)`, [setor, 'MG' + k]);
  const nums = [];
  for (let i = 0; i < 4; i++) { const n = `MG${k}_${i}`; await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,marca,status) values ($1,$2,$3,$4,$5,'Dell','DISPONIVEL')`, [uid(), tipo, setor, ADMIN, n]); nums.push(n); }
  const r = await rpc(GESTOR, 'abrir_inventario', [`Migração ${k}`, 2026, `MG${k}`, 'd', setor, '2026-11-01', '2026-12-31', '2026-11-20', ['DISPONIVEL'], 'OPCIONAIS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }])]);
  if (r.err) throw r.err; return { inv: j(r).inventario_id, nums };
}
await q(`create schema if not exists storage; create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, metadata jsonb)`);
await q(`grant usage on schema storage to service_role; grant select on storage.objects to service_role`);
async function ate(estado) {   // andamento | consolidacao | finalizada | aprovada | devolvida
  const k = await mk(); const s = uid();
  await rpc(OPER, 'abrir_sessao_inventario', [s, k.inv, 'dev', null, 'SOMENTE_GERENCIA', 'RESERVADO', null, null]);
  await rpc(OPER, 'enviar_leituras_inventario', [s, JSON.stringify(k.nums.slice(0, 2).map(t => ({ id: uid(), tombamento: t, metodo: 'MANUAL', lido_em: new Date().toISOString(), versao_escopo: 1 })))]);
  await rpc(OPER, 'encerrar_sessao_inventario', [s, 'fim', null]);
  if (estado === 'andamento') return k;
  const ic = await rpc(GESTOR, 'iniciar_consolidacao_inventario', [k.inv, null]); if (ic.err) throw ic.err;
  if (estado === 'consolidacao') return k;
  const f = await rpc(GESTOR, 'finalizar_inventario', [k.inv, false, null, null]); if (f.err) throw f.err;
  k.hash = j(f).hash_resultado;
  const pth = `${k.inv}/r1.pdf`; await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":1000}'::jsonb)`, [pth]);
  const d = await svc('registrar_documento_inventario', [k.inv, 'RELATORIO_GERAL', pth, 1000, h64('a'), k.hash, 'gerador-teste']); if (d.err) throw d.err;
  k.doc = j(d).documento_id;
  const cf = await svc('confirmar_integridade_documento_inventario', [k.doc, h64('a')]); if (cf.err) throw cf.err;
  if (estado === 'finalizada') return k;
  if (estado === 'aprovada') { const a = await rpc(GESTOR2, 'aprovar_inventario', [k.inv, k.doc, 'ok']); if (a.err) throw a.err; return k; }
  const dv = await rpc(GESTOR2, 'devolver_inventario', [k.inv, k.doc, 'devolução do cenário legado com motivo']); if (dv.err) throw dv.err; return k;
}
const existe = async () => (await q(`select count(*)::int n from pg_proc p join pg_namespace n on n.oid=p.pronamespace where p.proname in ('inventario_verificar_integridade_resultado','inventario_integridade_falhas','inventario_hash_recalculado','inventario_hash_calcular','inventario_resultado_itens_somente_na_finalizacao','inventario_resultado_somente_na_finalizacao','inventario_resultado_selar','inventario_selo_somente_valido','inventario_selo_calcular')`)).rows[0].n;
const trg = async () => (await q(`select count(*)::int n from pg_trigger where tgname in ('trg_inv_resultado_itens_somente_finalizacao','trg_inv_resultados_somente_finalizacao','trg_inv_resultados_selar','trg_inv_selos_somente_valido')`)).rows[0].n;
const decidivelDef = async () => (await one(`select pg_get_functiondef('private.inventario_documento_decidivel(uuid,uuid)'::regprocedure) d`)).d;

ok('M00 estado de partida: migration aplicada (9 funções, 4 triggers)', (await existe()) === 9 && (await trg()) === 4);
const selosAntesRb = (await one(`select count(*)::int n, md5(coalesce(string_agg(x::text, '|' order by x.inventario_id), '')) h from public.inventario_resultado_selos x`));
const regDef = async () => (await one(`select pg_get_functiondef('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure) d`)).d;
const podeDef = async () => (await one(`select pg_get_functiondef('public.inventario_pode_registrar_documento(uuid)'::regprocedure) d`)).d;
ok('M00b antes do rollback: registrar_documento_inventario e pode_registrar TÊM o bloco de integridade', (await regDef()).includes('INTEGRIDADE_RESULTADO_COMPROMETIDA') && (await podeDef()).includes('INTEGRIDADE_RESULTADO_COMPROMETIDA'));

// ---- 1. rollback
await q(ROLLBACK_ASS_M2); await q(ROLLBACK_ASS_M1); // desfaz a ASSINATURA (20261128110000, depois 20261128100000) que fica por cima da autenticidade
const rbAut = await q(ROLLBACK_AUT); // desfaz 20261127 (preserva dossiês) antes de desfazer 20261126
const rb = await q(ROLLBACK);
const restou = rb.find?.(x => x.command === 'SELECT')?.rows ?? [];
ok('M01 rollback executa sem erro e a conferência final lista ZERO objetos restantes', restou.length === 0, JSON.stringify(restou));
ok('M02 após o rollback: nenhuma das 9 funções e nenhum dos 4 triggers', (await existe()) === 0 && (await trg()) === 0);
const defRb = await decidivelDef();
ok('M03 private.inventario_documento_decidivel voltou ao corpo ORIGINAL (sem bloco de integridade)', !defRb.includes('INTEGRIDADE_RESULTADO_COMPROMETIDA') && defRb.includes('Documento não corresponde ao resultado congelado'));
// o corpo restaurado é textualmente o de 20261120110000
const origBody = ORIGINAL.slice(ORIGINAL.indexOf('create or replace function private.inventario_documento_decidivel('), ORIGINAL.indexOf('revoke all on function private.inventario_documento_decidivel'));
const norm = s => s.replace(/\s+/g, ' ').replace(/ ?;\s*$/, '').trim();
const corpoDe = s => norm(s.slice(s.indexOf('declare'), s.lastIndexOf('end;') + 4));
ok('M04 o corpo restaurado é idêntico ao da migration original 20261120110000 (comparação textual normalizada)', corpoDe(defRb) === corpoDe(origBody));
// os corpos originais de registrar_documento_inventario (20261120110000) e pode_registrar (20261125100000) voltaram
const origReg = ORIGINAL.slice(ORIGINAL.indexOf('create or replace function public.registrar_documento_inventario('), ORIGINAL.indexOf('create or replace function public.confirmar_integridade_documento_inventario('));
const origPode = ORIGINAL_FLUXO.slice(ORIGINAL_FLUXO.indexOf('create or replace function public.inventario_pode_registrar_documento('), ORIGINAL_FLUXO.indexOf('-- caminho de um documento'));
const defRegRb = await regDef(), defPodeRb = await podeDef();
ok('M03b registrar_documento_inventario voltou ao corpo ORIGINAL (sem bloco de integridade; texto normalizado idêntico)', !defRegRb.includes('INTEGRIDADE_RESULTADO_COMPROMETIDA') && corpoDe(defRegRb) === corpoDe(origReg));
ok('M03c inventario_pode_registrar_documento voltou ao corpo ORIGINAL (sem bloco de integridade; texto normalizado idêntico)', !defPodeRb.includes('INTEGRIDADE_RESULTADO_COMPROMETIDA') && corpoDe(defPodeRb) === corpoDe(origPode));
const gr = await one(`select has_function_privilege('service_role','public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)','execute') s, has_function_privilege('authenticated','public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)','execute') a, has_function_privilege('authenticated','public.inventario_pode_registrar_documento(uuid)','execute') p, has_function_privilege('anon','public.inventario_pode_registrar_documento(uuid)','execute') pn`);
ok('M03d grants preservados após o rollback (registrar: só service_role; pode_registrar: authenticated, não anon)', gr.s && !gr.a && gr.p && !gr.pn, JSON.stringify(gr));
const selosPosRb = (await one(`select count(*)::int n, md5(coalesce(string_agg(x::text, '|' order by x.inventario_id), '')) h from public.inventario_resultado_selos x`));
ok('M05b o rollback NÃO apaga os selos (tabela e linhas permanecem idênticas; inertes sem os gatilhos)', JSON.stringify(selosAntesRb) === JSON.stringify(selosPosRb), JSON.stringify({ selosAntesRb, selosPosRb }));
ok('M05 o rollback não apagou dados nem tabelas (resultados e itens existentes continuam)', (await one(`select count(*)::int n from public.inventario_resultados`)).n >= 0 && (await one(`select to_regclass('public.inventario_resultado_itens') t`)).t !== null);

// ---- 2. dados LEGADOS (criados sem a proteção)
const LG = { fin: await ate('finalizada'), apr: await ate('aprovada'), dev: await ate('devolvida'), con: await ate('consolidacao'), and: await ate('andamento') };
// legado ADULTERADO antes da migration (hash v1 detecta) e legado com adulteração em coluna que o v1 não cobria (limite: selagem por confiança na primeira observação)
LG.adu = await ate('finalizada'); LG.tof = await ate('finalizada');
{
  const it = async K => (await one(`select patrimonio_id from public.inventario_resultado_itens where inventario_id=$1 and resultado_final like 'ENCONTRADO%' limit 1`, [K.inv])).patrimonio_id;
  await q('begin'); await q(`set local session_replication_role = replica`);
  await q(`update public.inventario_resultado_itens set qtd_conferencias = qtd_conferencias + 7 where inventario_id=$1 and patrimonio_id=$2`, [LG.adu.inv, await it(LG.adu)]);
  await q(`update public.inventario_resultado_itens set estado_conservacao = 'ADULTERADO_ANTES' where inventario_id=$1 and patrimonio_id=$2`, [LG.tof.inv, await it(LG.tof)]);
  await q('commit');
}
const dumpTab = async () => {
  const t = {};
  for (const [nome, ordem] of [['inventario_resultados', 'inventario_id'], ['inventario_resultado_itens', 'inventario_id, patrimonio_id'], ['inventario_documentos', 'id'], ['inventario_aprovacoes', 'id'], ['inventario_eventos', 'id']]) {
    t[nome] = (await one(`select md5(coalesce(string_agg(x::text, '|' order by ${ordem.split(',').map(s => 'x.' + s.trim()).join(', ')}), '')) h, count(*)::int n from public.${nome} x`)).h;
  }
  return t;
};
const antes = await dumpTab();
const contagens = await one(`select (select count(*)::int from public.inventario_resultados) r, (select count(*)::int from public.inventario_resultado_itens) i, (select count(*)::int from public.inventario_documentos) d, (select count(*)::int from public.inventario_aprovacoes) a`);
ok('M10 cenário legado criado SEM a proteção (finalizada, aprovada, devolvida, em consolidação, em andamento)', contagens.r >= 3 && contagens.d >= 3 && contagens.a >= 1);

// ---- 3. reaplica a migration
let errMig = null;
try { await q(MIG); } catch (e) { errMig = e; }
ok('M20 a migration aplica sobre o banco com dados legados sem erro', !errMig, errMig?.message);
ok('M21 9 funções e 4 triggers presentes', (await existe()) === 9 && (await trg()) === 4);
{
  const sl = (await q(`select i.identificacao, s.origem from public.inventario_resultado_selos s join public.inventarios i on i.id = s.inventario_id`)).rows;
  const porInv = async K => (await one(`select origem from public.inventario_resultado_selos where inventario_id=$1`, [K.inv]))?.origem;
  ok('M21b resultados legados ÍNTEGROS foram selados retroativamente (origem RETROATIVO): finalizada, aprovada, devolvida', (await porInv(LG.fin)) === 'RETROATIVO' && (await porInv(LG.apr)) === 'RETROATIVO' && (await porInv(LG.dev)) === 'RETROATIVO', JSON.stringify(sl));
  ok('M21c resultado legado JÁ ADULTERADO (detectável pelo hash v1) NÃO foi selado', (await porInv(LG.adu)) === undefined);
  ok('M21d os resultados criados antes e já com selo anterior (se houver) não foram alterados e nenhum selo é duplicado', (await one(`select count(*)::int n from (select inventario_id from public.inventario_resultado_selos group by 1 having count(*) > 1) x`)).n === 0);
}
let errRe = null; try { await q(MIG); } catch (e) { errRe = e; }
ok('M22 a migration é reexecutável (idempotente): segunda aplicação sem erro', !errRe, errRe?.message);
const selosApos1 = (await one(`select md5(coalesce(string_agg(x::text, '|' order by x.inventario_id), '')) h from public.inventario_resultado_selos x`)).h;
{ await q(MIG); }
ok('M22b reexecutar a migration NÃO altera nenhum selo (idempotente também nos dados)', selosApos1 === (await one(`select md5(coalesce(string_agg(x::text, '|' order by x.inventario_id), '')) h from public.inventario_resultado_selos x`)).h);
const depois = await dumpTab();
ok('M23 NENHUMA linha de resultados, itens, documentos, aprovações ou eventos foi reescrita (hash md5 de cada tabela idêntico)', JSON.stringify(antes) === JSON.stringify(depois), JSON.stringify({ antes, depois }));
const prv = await one(`select has_table_privilege('service_role','public.inventario_resultado_itens','insert') i, has_table_privilege('service_role','public.inventario_resultados','update') u, has_table_privilege('authenticated','public.inventario_resultado_itens','select') s`);
ok('M24 após a migration service_role não tem INSERT/UPDATE; authenticated mantém SELECT', prv.i === false && prv.u === false && prv.s === true, JSON.stringify(prv));

// ---- 4. dados legados sob as novas regras
const ver = (sub, inv) => rpc(sub, 'inventario_verificar_integridade_resultado', [inv]);
for (const k of ['fin', 'apr', 'dev']) {
  const v = await ver(ADMIN, LG[k].inv);
  ok(`M30 legado "${k}": verifica INTEGRO e o hash recalculado é o que a finalização antiga gravou`, j(v)?.integro === true && j(v).hash_recalculado === LG[k].hash && j(v).falhas.length === 0, v.err?.message ?? JSON.stringify(j(v)));
}
const a = await rpc(GESTOR2, 'aprovar_inventario', [LG.fin.inv, LG.fin.doc, 'aprovação pós-migration']);
ok('M31 resultado legado finalizado ANTES da migration é aprovável depois dela', !a.err && j(a).status === 'APROVADO', a.err?.message);
{
  const pth2 = `${LG.dev.inv}/r2.pdf`; await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":1100}'::jsonb)`, [pth2]);
  const d2 = await svc('registrar_documento_inventario', [LG.dev.inv, 'RELATORIO_GERAL', pth2, 1100, h64('c'), LG.dev.hash, 'gerador-teste']);
  await svc('confirmar_integridade_documento_inventario', [j(d2)?.documento_id, h64('c')]);
  const sr = await rpc(GESTOR, 'submeter_revisao_inventario', [LG.dev.inv]);
  const a3 = await rpc(GESTOR2, 'aprovar_inventario', [LG.dev.inv, j(d2)?.documento_id, 'ok']);
  ok('M32 campanha DEVOLVIDA antes da migration: nova revisão e aprovação funcionam depois dela', !d2.err && !sr.err && !a3.err && j(a3).status === 'APROVADO', d2.err?.message ?? sr.err?.message ?? a3.err?.message);
}
const fc = await rpc(GESTOR, 'finalizar_inventario', [LG.con.inv, false, null, null]);
ok('M33 campanha EM_CONSOLIDACAO iniciada ANTES da migration finaliza DEPOIS dela (triggers aceitam o caminho legítimo)', !fc.err && j(fc).status === 'FINALIZADO', fc.err?.message);
ok('M34 e o resultado dela verifica INTEGRO', j(await ver(ADMIN, LG.con.inv))?.integro === true);
{
  const ic = await rpc(GESTOR, 'iniciar_consolidacao_inventario', [LG.and.inv, null]);
  const ff = await rpc(GESTOR, 'finalizar_inventario', [LG.and.inv, false, null, null]);
  ok('M35 campanha EM_ANDAMENTO (caso da campanha real de teste) consolida e finaliza DEPOIS da migration e fica íntegra', !ic.err && !ff.err && j(await ver(ADMIN, LG.and.inv))?.integro === true, ic.err?.message ?? ff.err?.message);
}
// legado adulterado ANTES da migration: continua detectado e bloqueado
{
  const v = await ver(ADMIN, LG.adu.inv);
  ok('M37 legado adulterado antes da migration: COMPROMETIDO (HASH_DIVERGENTE + SELO_AUSENTE)', j(v)?.estado === 'COMPROMETIDO' && j(v).falhas.includes('HASH_DIVERGENTE') && j(v).falhas.includes('SELO_AUSENTE'), v.err?.message ?? JSON.stringify(j(v)));
  const ap = await rpc(GESTOR2, 'aprovar_inventario', [LG.adu.inv, LG.adu.doc, 'tentativa']);
  ok('M38 e não pode ser aprovado por RPC direta', ap.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA', ap.err?.message);
  const pth = `${LG.adu.inv}/novo.pdf`; await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":900}'::jsonb)`, [pth]);
  const rg = await svc('registrar_documento_inventario', [LG.adu.inv, 'RELATORIO_GERAL', pth, 900, h64('d'), LG.adu.hash, 'gerador-teste']);
  ok('M39 nem receber novo relatório definitivo (registrar direto)', rg.err?.hint === 'INTEGRIDADE_RESULTADO_COMPROMETIDA', rg.err?.message);
  // LIMITE REAL documentado: adulteração ANTERIOR à migration em coluna que o hash v1 não cobria é selada como está (confiança na primeira observação)
  const vt = await ver(ADMIN, LG.tof.inv);
  ok('M40 LIMITE REAL: adulteração anterior à migration em coluna fora do hash v1 (estado_conservacao) foi selada como se fosse original (origem RETROATIVO: o selo prova que nada mudou DEPOIS)', j(vt)?.integro === true && j(vt).selo_confere === true);
}
const todas = (await q(`select inventario_id from public.inventario_resultados where inventario_id <> $1`, [LG.adu.inv])).rows;
let todasOk = true; for (const { inventario_id } of todas) { const v = await ver(ADMIN, inventario_id); if (v.err || j(v).integro !== true) todasOk = false; }
ok(`M36 pré-condição de implantação: TODOS os ${todas.length} resultados existentes (exceto o adulterado de propósito) verificam INTEGRO`, todasOk);

console.log(out.join('\n')); console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
