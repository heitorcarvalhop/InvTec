// Rollback e idempotência das migrations de ASSINATURA (20261128100000 = M1, 20261128110000 = M2) — PostgreSQL LOCAL DESCARTÁVEL
// (porta 54329, db invtec_test, com TODAS as migrations aplicadas). NUNCA toca produção.
//   node supabase/tests/inventario_assinatura_rollback_test.mjs
// Roteiro: (1) campanha finalizada + documento oficial ASSINADO; (2) M1 não pode ser revertida antes de M2; (3) rollback de M2 (corpos = 20261127,
// nada destrutivo, o S28 REABRE e isso é demonstrado); (4) rollback de M1 (funções removidas, colunas/linhas/chaves preservadas, corpo de
// protege = 20261127); (5) reaplicação de M1 e M2 (e uma SEGUNDA reaplicação: idempotência): a assinatura gravada continua válida e o S28 fecha de novo.
import pg from 'pg';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { prepararAssinatura } from './inventario_assinatura_helper.mjs';
const aqui = path.dirname(fileURLToPath(import.meta.url));
const BASE = process.env.INVTEC_SUPABASE_DIR ?? path.join(aqui, '..');
const rd = (...p) => fs.readFileSync(path.join(BASE, ...p), 'utf8').replace(/\r\n/g, '\n');
const M27 = rd('migrations', '20261127100000_add_inventario_autenticidade_documentos.sql');
const M1 = rd('migrations', '20261128100000_add_inventario_assinatura_chaves.sql');
const M2 = rd('migrations', '20261128110000_enforce_inventario_assinatura_documentos.sql');
const RB_M1 = rd('manual', 'inventario_assinatura_rollback_m1.sql');
const RB_M2 = rd('manual', 'inventario_assinatura_rollback_m2.sql');
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
const one = async (s, p) => (await q(s, p)).rows[0];
const U = (n) => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a7'), GESTOR = U('b7'), GESTOR2 = U('f7'), OPER = U('d7');
const uid = () => crypto.randomUUID();
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };
async function call(sub, sql, params = [], { role = 'authenticated', claim } = {}) {
  await q('begin'); let res = null, err = null;
  try {
    await q(`set local role ${role}`); await q(`select set_config('request.jwt.claim.sub',$1,true)`, [sub ?? '']); await q(`select set_config('request.jwt.claim.role',$1,true)`, [claim ?? role]);
    try { res = (await q(sql, params)).rows; } catch (e) { err = e; }
    if (!err) await q('reset role');
  } finally { await q(err ? 'rollback' : 'commit'); }
  return { res, err };
}
const rpc = (sub, fn, args, o) => call(sub, `select public.${fn}(${args.map((_, i) => '$' + (i + 1)).join(',')}) r`, args, o);
const srv = (fn, args) => rpc(null, fn, args, { role: 'service_role', claim: 'service_role' });
const j = (r) => r.res?.[0]?.r;
const funcSrc = async (assinatura) => (await one(`select prosrc from pg_proc where oid = $1::regprocedure`, [assinatura])).prosrc;
const existe = async (assinatura) => !!(await one(`select to_regprocedure($1) o`, [assinatura])).o;
const corpoDe = (texto, inicio) => { const i = texto.indexOf(inicio); const a = texto.indexOf('$$', i) + 2; const b = texto.indexOf('\n$$;', a); return texto.slice(a, b + 1); };
const R9 = 'public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)';
const R11 = 'public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)';
const FUNCS_M1 = ['public.inventario_documento_assinatura(uuid)', 'private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'private.inventario_assinatura_verifica(text,bytea,bytea)',
  'private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)', 'private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)',
  'private.inventario_modexp(numeric,numeric,numeric)', 'private.inventario_num_bytes(numeric,integer)', 'private.inventario_bytes_num(bytea)'];

for (const [id, perfil] of [[ADMIN, 'ADMIN'], [GESTOR, 'GESTOR'], [GESTOR2, 'GESTOR'], [OPER, 'OPERADOR']]) {
  await q(`insert into auth.users(id,email,raw_user_meta_data) values ($1,$2,'{"nome":"t"}')`, [id, `${id}@t.test`]);
  await q(`update public.profiles set nome='t', perfil=$2::public.perfil_usuario, ativo=true, access_status='ACTIVE' where id=$1`, [id, perfil]);
}
await q(`create schema if not exists storage`);
await q(`create table if not exists storage.buckets(id text primary key, name text, public boolean default false, file_size_limit bigint, allowed_mime_types text[])`);
await q(`create table if not exists storage.objects(id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets(id), name text, owner uuid, metadata jsonb)`);
await q(`alter table storage.objects enable row level security`);
await q(`grant usage on schema storage to authenticated, service_role; grant select, insert, update, delete on storage.objects to authenticated; grant select on storage.objects to service_role`);
await q(`select private.inventario_configurar_storage_documentos()`);
async function campanha(rotulo) {
  const SETOR = uid(); await q(`insert into public.setores(id,nome,sigla) values ($1,$2,$3)`, [SETOR, `Gerência ${rotulo}`, `G${rotulo}`]);
  const L = uid(); await q(`insert into public.localizacoes(id,setor_id,nome) values ($1,$2,$3)`, [L, SETOR, `SALA ${rotulo}`]);
  const tipo = (await q(`select id from public.tipos_patrimonio order by nome limit 1`)).rows[0].id;
  await q(`insert into public.patrimonios(id,tipo_id,setor_atual_id,criado_por,numero_patrimonio,descricao,localizacao_atual_id,status) values ($1,$2,$3,$4,$5,$6,$7,'DISPONIVEL')`, [uid(), tipo, SETOR, ADMIN, `${rotulo}0`, `Bem ${rotulo}0`, L]);
  const ab = await rpc(GESTOR, 'abrir_inventario', [`Campanha ${rotulo}`, 2026, `INV-${rotulo}`, 'd', SETOR, '2026-11-01', '2026-12-31', '2026-11-24', ['DISPONIVEL'], 'OPCIONAIS', 'OPCIONAL', 'EXIGE_OUTRO_APROVADOR', JSON.stringify([{ user_id: OPER, funcao: 'CONFERENTE' }, { user_id: GESTOR, funcao: 'COORDENADOR' }])]);
  if (ab.err) throw ab.err;
  const INV = j(ab).inventario_id; const sid = uid();
  await rpc(OPER, 'abrir_sessao_inventario', [sid, INV, 'dev', L, 'GERAL', 'AUTOMATICO', null, null]);
  await rpc(OPER, 'enviar_leituras_inventario', [sid, JSON.stringify([{ id: uid(), tombamento: `${rotulo}0`, metodo: 'MANUAL', lido_em: new Date().toISOString(), versao_escopo: 1 }])]);
  await rpc(GESTOR, 'iniciar_consolidacao_inventario', [INV, null]);
  await rpc(OPER, 'encerrar_sessao_inventario', [sid, null, null]);
  const f = await rpc(GESTOR, 'finalizar_inventario', [INV, false, null, 'ressalva']);
  if (f.err) throw f.err;
  return { inv: INV, hash: j(f).hash_resultado };
}
const SIG = await prepararAssinatura(q, 'edge-rb-1');
const GER = 'edge:inventario-registrar-documento:pdf-oficial-v2:gerado-no-servidor:rb';
const plantar = async (p, n) => q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,jsonb_build_object('size',$2::bigint))`, [p, n]);
const sha = (s) => crypto.createHash('sha256').update(s).digest('hex');
const dosDe = async (inv) => (await one(`select sha256 from public.inventario_dossies where inventario_id=$1`, [inv])).sha256;
const estado = async (id) => (await one(`select private.inventario_documento_assinatura_estado(d) e from public.inventario_documentos d where id=$1`, [id])).e;
const snap = async () => one(`select (select count(*)::int from public.inventario_documentos) docs, (select count(*)::int from public.inventario_dossies) dos,
  (select count(*)::int from public.inventarios) inv, (select count(*)::int from private.inventario_chaves_assinatura) chaves,
  (select count(*)::int from public.inventario_documentos where assinatura is not null) assinados`);

// (1) estado com M1+M2
const A = await campanha('A');
const dosA = await dosDe(A.inv);
const pA = `${A.inv}/RELATORIO_GERAL/${sha('A')}.pdf`; await plantar(pA, 100);
const a9 = [A.inv, 'RELATORIO_GERAL', pA, 100, sha('A'), A.hash, dosA, 1, GER];
const reg = await srv('registrar_documento_oficial_inventario', await SIG.args11(a9));
ok('Q01 com M1+M2: o documento oficial ASSINADO é registrado e a assinatura confere (estado OK)', !reg.err && j(reg).natureza === 'OFICIAL_SERVIDOR' && (await estado(j(reg).documento_id)) === 'OK', reg.err?.message);
const docA = j(reg).documento_id;
ok('Q02 com M2: o RPC de 9 args NÃO existe (S28 fechado) e o de 11 args existe', !(await existe(R9)) && (await existe(R11)));
const antes = await snap();

// (2) M1 não pode ser revertida antes de M2
let errM1 = null; try { await q(RB_M1); } catch (e) { errM1 = e; await q('rollback'); } // o script abre a própria transação: depois do erro é preciso encerrá-la
ok('Q03 reverter M1 ANTES de M2 é recusado (55000) e nada muda', errM1?.code === '55000' && JSON.stringify(await snap()) === JSON.stringify(antes) && (await existe(R11)), errM1?.message);

// (3) rollback de M2
await q(RB_M2);
ok('Q04 rollback de M2 executa sem erro (transação única)', true);
for (const [rotulo, assinatura, inicio] of [
  ['registrar oficial (9 args)', R9, 'create or replace function public.registrar_documento_oficial_inventario('],
  ['decidivel', 'private.inventario_documento_decidivel(uuid,uuid)', 'create or replace function private.inventario_documento_decidivel('],
  ['dossie_oficial', 'public.inventario_dossie_oficial(uuid,text,text)', 'create or replace function public.inventario_dossie_oficial('],
]) ok(`Q05 corpo restaurado de ${rotulo} é IDÊNTICO ao de 20261127100000`, (await funcSrc(assinatura)) === corpoDe(M27, inicio));
ok('Q06 a constraint de assinatura foi removida e o RPC de 11 args (M1) continua', !(await one(`select 1 a from pg_constraint where conname='inventario_documentos_assinatura'`)) && (await existe(R11)));
ok('Q07 NADA destrutivo: mesmas linhas, assinaturas e chaves', JSON.stringify(await snap()) === JSON.stringify(antes));
// S28 REABRE sem M2 — dito explicitamente
const fake = `PDF FALSO ${crypto.randomUUID()}`; const pF = `${A.inv}/RELATORIO_GERAL/${sha(fake)}.pdf`; await plantar(pF, fake.length);
const rev = +(await one(`select coalesce(max(revisao),0)+1 n from public.inventario_documentos where inventario_id=$1 and tipo='RELATORIO_GERAL'`, [A.inv])).n;
const s28 = await srv('registrar_documento_oficial_inventario', [A.inv, 'RELATORIO_GERAL', pF, fake.length, sha(fake), A.hash, dosA, rev, GER]);
ok('Q08 [LIMITE declarado] SEM M2 o S28 REABRE: service_role registra um PDF arbitrário pelo RPC de 9 args', !s28.err && j(s28).natureza === 'OFICIAL_SERVIDOR', s28.err?.message);
await q(`set session_replication_role = replica`); await q(`delete from public.inventario_documentos where storage_path=$1`, [pF]); await q(`update public.inventario_documentos set status='REGISTRADO' where id=$1`, [docA]); await q(`set session_replication_role = origin`);
const fake2 = `PDF ASSINADO ${crypto.randomUUID()}`; const pS = `${A.inv}/RELATORIO_GERAL/${sha(fake2)}.pdf`; await plantar(pS, fake2.length);
const regS = await srv('registrar_documento_oficial_inventario', await SIG.args11([A.inv, 'RELATORIO_GERAL', pS, fake2.length, sha(fake2), A.hash, dosA, rev, GER]));
ok('Q09 sem M2, o fluxo ASSINADO (11 args) continua funcionando', !regS.err && (await estado(j(regS).documento_id)) === 'OK', regS.err?.message);
await q(`set session_replication_role = replica`); await q(`delete from public.inventario_documentos where storage_path=$1`, [pS]); await q(`update public.inventario_documentos set status='REGISTRADO' where id=$1`, [docA]); await q(`set session_replication_role = origin`);

// (4) rollback de M1
await q(RB_M1);
ok('Q10 rollback de M1 executa sem erro (transação única)', true);
const restam = [];
for (const f of [...FUNCS_M1, R11]) if (await existe(f)) restam.push(f);
ok('Q11 funções de M1 removidas (verificador, construtor de mensagem, estado, auditoria e RPC de 11 args)', restam.length === 0, restam.join(', '));
ok('Q12 corpo de protege restaurado = 20261127100000', (await funcSrc('private.inventario_documento_protege()')) === corpoDe(M27, 'create or replace function private.inventario_documento_protege()'));
const dep = await snap();
ok('Q13 NADA destrutivo: colunas assinatura_kid/assinatura, linhas, assinaturas gravadas e chaves públicas preservadas', JSON.stringify(dep) === JSON.stringify(antes)
  && (await one(`select count(*)::int n from information_schema.columns where table_name='inventario_documentos' and column_name in ('assinatura_kid','assinatura')`)).n === 2);
ok('Q14 a tabela de chaves continua inerte: sem privilégio algum para service_role/authenticated/anon', !(await one(`select has_table_privilege('service_role','private.inventario_chaves_assinatura','select') a`)).a
  && !(await one(`select has_table_privilege('authenticated','private.inventario_chaves_assinatura','select') a`)).a);

// (5) reaplica (e reaplica DE NOVO: idempotência)
await q(M1); await q(M2);
ok('Q15 reaplicar M1 e M2 funciona sobre os dados existentes', (await existe(R11)) && !(await existe(R9)));
for (const [rotulo, assinatura, texto, inicio] of [
  ['decidivel', 'private.inventario_documento_decidivel(uuid,uuid)', M2, 'create or replace function private.inventario_documento_decidivel('],
  ['dossie_oficial', 'public.inventario_dossie_oficial(uuid,text,text)', M2, 'create or replace function public.inventario_dossie_oficial('],
  ['protege', 'private.inventario_documento_protege()', M1, 'create or replace function private.inventario_documento_protege()'],
  ['registrar oficial (11 args)', R11, M1, 'create or replace function public.registrar_documento_oficial_inventario('],
]) ok(`Q16 corpo de ${rotulo} após reaplicar = o da migration`, (await funcSrc(assinatura)) === corpoDe(texto, inicio));
ok('Q17 a assinatura gravada ANTES do rollback continua válida (estado OK) depois de reaplicar', (await estado(docA)) === 'OK');
await q(M1); await q(M2);
ok('Q18 reaplicar uma SEGUNDA vez não falha e não altera o estado (idempotência)', JSON.stringify(await snap()) === JSON.stringify(antes) && (await estado(docA)) === 'OK');
const rev2 = +(await one(`select coalesce(max(revisao),0)+1 n from public.inventario_documentos where inventario_id=$1 and tipo='RELATORIO_GERAL'`, [A.inv])).n;
const s28b = await srv('registrar_documento_oficial_inventario', [A.inv, 'RELATORIO_GERAL', pF, fake.length, sha(fake), A.hash, dosA, rev2, GER]);
ok('Q19 com M2 de volta o S28 está FECHADO de novo (9 args: 42883)', s28b.err?.code === '42883', s28b.err?.message);
const ap = await rpc(GESTOR2, 'aprovar_inventario', [A.inv, docA, 'ok']);
await q(`update public.inventario_documentos set integridade_confirmada_em = coalesce(integridade_confirmada_em, now()) where id=$1`, [docA]);
const ap2 = await rpc(GESTOR2, 'aprovar_inventario', [A.inv, docA, 'ok']);
ok('Q20 o documento assinado antes do rollback ainda é aprovável depois (assinatura reverificada na decisão)', !ap2.err, `${ap.err?.hint ?? ''} ${ap2.err?.hint ?? ''} ${ap2.err?.message ?? ''}`);

console.log(out.join('\n'));
console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
