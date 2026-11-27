// Rollback da migration 20261127 (autenticidade) — PostgreSQL LOCAL DESCARTÁVEL (porta 54329, db invtec_test, com TODAS as
// migrations aplicadas). NUNCA toca produção.   node supabase/tests/inventario_autenticidade_rollback_test.mjs
// Roteiro: (1) campanha finalizada com dossiê; (2) rollback; (3) corpos das 5 funções = corpos das migrations de origem (byte a
// byte) e nada destrutivo (dossiê/colunas/linhas permanecem); (4) comportamento anterior volta (e a vulnerabilidade também — dito
// no próprio script de rollback); (5) reaplica a migration: tudo volta e uma nova finalização gera dossiê.
import pg from 'pg';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { prepararAssinatura } from './inventario_assinatura_helper.mjs';
const aqui = path.dirname(fileURLToPath(import.meta.url));
const BASE = process.env.INVTEC_SUPABASE_DIR ?? path.join(aqui, '..');
const rd = (...p) => fs.readFileSync(path.join(BASE, ...p), 'utf8').replace(/\r\n/g, '\n');
const MIG = rd('migrations', '20261127100000_add_inventario_autenticidade_documentos.sql');
const ROLLBACK = rd('manual', 'inventario_autenticidade_rollback.sql');
// a assinatura (20261128*) é uma camada SOBRE a autenticidade: para reverter 20261127 reverte-se antes M2 e M1, e reaplica-se M1/M2 depois
const M1 = rd('migrations', '20261128100000_add_inventario_assinatura_chaves.sql');
const M2 = rd('migrations', '20261128110000_enforce_inventario_assinatura_documentos.sql');
const RB_M1 = rd('manual', 'inventario_assinatura_rollback_m1.sql');
const RB_M2 = rd('manual', 'inventario_assinatura_rollback_m2.sql');
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'invtec_test' });
await c.connect();
const q = (s, p) => c.query(s, p);
const one = async (s, p) => (await q(s, p)).rows[0];
const U = (n) => `00000000-0000-0000-0000-0000000000${n}`;
const ADMIN = U('a5'), GESTOR = U('b5'), GESTOR2 = U('f5'), OPER = U('d5');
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
const j = (r) => r.res?.[0]?.r;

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
const funcSrc = async (assinatura) => (await one(`select prosrc from pg_proc where oid = $1::regprocedure`, [assinatura])).prosrc;
/** corpo ($$ ... $$) da função cujo "create or replace function <inicio>" aparece na migration de origem */
const corpoDe = (texto, inicio) => { const i = texto.indexOf(inicio); const a = texto.indexOf('$$', i) + 2; const b = texto.indexOf('\n$$;', a); return texto.slice(a, b + 1); };

// (1) estado com a migration
const A = await campanha('A');
const dosA = await one(`select sha256 from public.inventario_dossies where inventario_id=$1`, [A.inv]);
ok('R01 com a migration: a finalização gerou o dossiê', !!dosA?.sha256);
const SIG = await prepararAssinatura(q);
const regA = async () => rpc(null, 'registrar_documento_oficial_inventario', await SIG.args11([A.inv, 'RELATORIO_GERAL', `${A.inv}/p.pdf`, 10, 'a'.repeat(64), A.hash, dosA.sha256, 1, 'edge:inventario-registrar-documento:pdf-oficial-v1:gerado-no-servidor:x']), { role: 'service_role', claim: 'service_role' });
const relA = await regA();
await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":10}'::jsonb)`, [`${A.inv}/p.pdf`]);
const relA2 = await regA();
ok('R02 registro oficial funciona antes do rollback (o primeiro falha sem objeto; o segundo registra)', !!relA.err && !relA2.err && j(relA2).natureza === 'OFICIAL_SERVIDOR', relA2.err?.message);
const antes = await one(`select (select count(*)::int from public.inventario_documentos) docs, (select count(*)::int from public.inventario_dossies) dos, (select count(*)::int from public.inventarios) inv`);

// (2) rollback
const rbm2 = await q(RB_M2); const rbm1 = await q(RB_M1);
ok('R03a rollback de M2 e depois de M1 (assinatura) executam sem erro', !!rbm2 && !!rbm1);
const rb = await q(ROLLBACK);
ok('R03 rollback executa sem erro (transação única)', !!rb);

// (3) corpos restaurados = corpos das migrations de origem
const M26 = rd('migrations', '20261126100000_add_inventario_integridade_resultado.sql');
const M20 = rd('migrations', '20261120110000_add_inventario_aprovacao.sql');
const M21 = rd('migrations', '20261121100000_add_inventario_aprovacao_revisoes.sql');
for (const [rotulo, assinatura, texto, inicio] of [
  ['decidivel', 'private.inventario_documento_decidivel(uuid,uuid)', M26, 'create or replace function private.inventario_documento_decidivel('],
  ['pode_registrar', 'public.inventario_pode_registrar_documento(uuid)', M26, 'create or replace function public.inventario_pode_registrar_documento('],
  ['registrar (7 args)', 'public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', M26, 'create or replace function public.registrar_documento_inventario('],
  ['protege', 'private.inventario_documento_protege()', M20, 'create or replace function private.inventario_documento_protege('],
  ['versoes_documentais', 'public.inventario_versoes_documentais(uuid,text)', M21, 'create or replace function public.inventario_versoes_documentais('],
]) {
  ok(`R04 corpo restaurado de ${rotulo} é IDÊNTICO ao da migration de origem`, (await funcSrc(assinatura)) === corpoDe(texto, inicio));
}
const resto = await one(`select to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') o, to_regprocedure('public.inventario_dossie_oficial(uuid,text,text)') d, to_regprocedure('public.inventario_documento_json_oficial(uuid,integer)') jo,
  to_regprocedure('public.inventario_documento_texto_oficial(uuid,text,integer,text)') tx, to_regprocedure('private.inventario_documento_texto(uuid,text,integer,text)') tx2, to_regprocedure('private.inventario_documento_corpo(jsonb,text,text,integer,text)') tx3, to_regprocedure('private.inventario_fmt(jsonb)') tx4,
  (select count(*)::int from pg_trigger where tgname in ('trg_inv_resultados_dossie','trg_inv_dossies_somente_valido','trg_inv_documentos_oficial_guard') and not tgisinternal) t,
  (select count(*)::int from information_schema.columns where table_name='inventario_versoes_documentais') x`);
ok('R05 funções novas e gatilhos removidos', !resto.o && !resto.d && !resto.jo && !resto.tx && !resto.tx2 && !resto.tx3 && !resto.tx4 && resto.t === 0);
const dep = await one(`select (select count(*)::int from public.inventario_documentos) docs, (select count(*)::int from public.inventario_dossies) dos, (select count(*)::int from public.inventarios) inv`);
ok('R06 NADA destrutivo: mesmos documentos, dossiês e campanhas; tabela e colunas preservadas', JSON.stringify(antes) === JSON.stringify(dep) && !!(await one(`select 1 a from information_schema.columns where table_name='inventario_documentos' and column_name='natureza'`)));
const vs = await call(GESTOR, `select * from public.inventario_versoes_documentais($1,'PACOTE_ANALISE')`, [A.inv]);
ok('R07 após o rollback, inventario_versoes_documentais volta ao formato anterior (sem natureza/dossie_sha256)', !vs.err && !('natureza' in (vs.res[0] ?? {})), vs.err?.message);

// (4) comportamento anterior (a vulnerabilidade documentada VOLTA — declarado no rollback)
const B = await campanha('B');
await q(`insert into storage.objects(bucket_id,name,metadata) values ('inventario-documentos',$1,'{"size":10}'::jsonb)`, [`${B.inv}/r.pdf`]);
const regLegado = await rpc(null, 'registrar_documento_inventario', [B.inv, 'RELATORIO_GERAL', `${B.inv}/r.pdf`, 10, 'b'.repeat(64), B.hash, 'edge:legado'], { role: 'service_role', claim: 'service_role' });
ok('R08 após o rollback, a assinatura antiga volta a registrar RELATORIO_GERAL (comportamento anterior; a vulnerabilidade volta)', !regLegado.err && !!j(regLegado).documento_id, regLegado.err?.message);
ok('R09 e a finalização continua funcionando SEM dossiê (campanha B sem dossiê)', !(await one(`select 1 a from public.inventario_dossies where inventario_id=$1`, [B.inv])));

// (5) reaplica
await q(MIG);
await q(M1); await q(M2);
const C2 = await campanha('C');
ok('R10 reaplicar a migration funciona sobre os dados existentes e a nova finalização volta a gerar dossiê', !!(await one(`select 1 a from public.inventario_dossies where inventario_id=$1`, [C2.inv])));
const docB = await one(`select natureza from public.inventario_documentos where inventario_id=$1 and tipo='RELATORIO_GERAL'`, [B.inv]);
ok('R11 o relatório registrado durante o rollback fica NAO_CERTIFICADO ao reaplicar (default), e deixa de ser aprovável', docB.natureza === 'NAO_CERTIFICADO');
const docBid = (await one(`select id from public.inventario_documentos where inventario_id=$1 and tipo='RELATORIO_GERAL'`, [B.inv])).id;
await q(`update public.inventario_documentos set integridade_confirmada_em = now() where id=$1`, [docBid]);
const ap = await rpc(GESTOR2, 'aprovar_inventario', [B.inv, docBid, 'x']);
ok('R12 aprovar esse relatório é recusado (DOCUMENTO_NAO_CERTIFICADO ou DOSSIE ausente)', !!ap.err && ['DOCUMENTO_NAO_CERTIFICADO', 'DOSSIE_COMPROMETIDO'].includes(ap.err.hint), `${ap.err?.hint} ${ap.err?.message}`);

console.log(out.join('\n'));
console.log(`\n${pass} PASS / ${fail} FAIL`);
await c.end(); process.exit(fail ? 1 : 0);
