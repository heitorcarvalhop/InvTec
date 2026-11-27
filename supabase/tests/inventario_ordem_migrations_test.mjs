// ORDEM DAS MIGRATIONS 20261126 (integridade) > 20261127 (autenticidade) > 20261128100000 (M1) > 20261128110000 (M2) — PostgreSQL LOCAL DESCARTÁVEL.
// Cria bancos próprios (invtec_ord_tpl, invtec_ord) no servidor local (porta 54329); NÃO usa nem altera o invtec_test. NUNCA toca produção.
//   INVTEC_SUPABASE_DIR=<pasta supabase> node supabase/tests/inventario_ordem_migrations_test.mjs
// Aplica as migrations em ordens ERRADAS e exige que cada uma recuse com mensagem clara e SEM efeito colateral (nada pela metade).
import pg from 'pg'; import fs from 'fs'; import path from 'path';
const SUP = process.env.INVTEC_SUPABASE_DIR ?? path.resolve(new URL('..', import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
const MIG = path.join(SUP, 'migrations');
const adm = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'postgres' });
await adm.connect();
const cli = async (db) => { const x = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: db }); await x.connect(); return x; };
let pass = 0, fail = 0; const out = [];
const ok = (n, cond, extra = '') => { cond ? pass++ : fail++; out.push(`${cond ? 'PASS' : 'FAIL'}  ${n}${extra ? '  -> ' + extra : ''}`); };

const PRELUDE = `
do $$ begin
 if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
 if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
 if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin bypassrls; end if;
 if not exists (select 1 from pg_roles where rolname='supabase_auth_admin') then create role supabase_auth_admin nologin; end if;
end $$;
create schema if not exists auth; create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create extension if not exists "uuid-ossp" with schema extensions;
create table auth.users(id uuid primary key default gen_random_uuid(), email text, raw_user_meta_data jsonb default '{}', raw_app_meta_data jsonb default '{}', created_at timestamptz default now());
create function auth.uid() returns uuid language sql stable as $f$ select nullif(current_setting('request.jwt.claim.sub', true),'')::uuid $f$;
create function auth.role() returns text language sql stable as $f$ select coalesce(nullif(current_setting('request.jwt.claim.role', true),''),'anon') $f$;
create function auth.jwt() returns jsonb language sql stable as $f$ select '{}'::jsonb $f$;
grant usage on schema auth, extensions to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;
create publication supabase_realtime;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;`;
const M = { 26: '20261126100000', 27: '20261127100000', M1: '20261128100000', M2: '20261128110000' };
const arq = (k) => fs.readdirSync(MIG).find((f) => f.startsWith(M[k]));
const sqlDe = (k) => fs.readFileSync(path.join(MIG, arq(k)), 'utf8');

// base = tudo ANTES de 20261126 (o que a produção já tem), menos as 4 migrations que não estão na produção
const EXCLUI = ['20261022140000', '20261022140100', '20261023150000', '20261023150100'];
await adm.query('drop database if exists invtec_ord_tpl');
await adm.query(`create database invtec_ord_tpl encoding UTF8 template template0 lc_collate "C" lc_ctype "C"`);
{
  const d = await cli('invtec_ord_tpl'); await d.query(PRELUDE);
  for (const f of fs.readdirSync(MIG).filter((x) => x.endsWith('.sql') && x < '20261126' && !EXCLUI.some((e) => x.startsWith(e))).sort()) {
    let sql = fs.readFileSync(path.join(MIG, f), 'utf8');
    if (f.startsWith('20261005120000')) sql = sql.replace("then 'ACTIVE' else 'BLOCKED' end", "then 'ACTIVE'::public.profile_access_status else 'BLOCKED'::public.profile_access_status end");
    await d.query(sql);
  }
  await d.end();
}
async function cenario(seq) {
  await adm.query('drop database if exists invtec_ord'); await adm.query('create database invtec_ord template invtec_ord_tpl');
  const d = await cli('invtec_ord'); const r = {};
  for (const k of seq) { try { await d.query(sqlDe(k)); r[k] = { ok: true }; } catch (e) { r[k] = { ok: false, code: e.code, msg: e.message }; } }
  const est = (await d.query(`select
      (select string_agg(p.pronargs::text, ',' order by p.pronargs) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='registrar_documento_oficial_inventario') as args,
      to_regclass('private.inventario_chaves_assinatura') is not null as chaves,
      to_regprocedure('private.inventario_integridade_falhas(uuid)') is not null as integridade,
      to_regclass('public.inventario_dossies') is not null as dossie,
      exists (select 1 from information_schema.columns where table_schema='public' and table_name='inventario_documentos' and column_name='natureza') as natureza,
      exists (select 1 from information_schema.columns where table_schema='public' and table_name='inventario_documentos' and column_name='assinatura') as assinatura`)).rows[0];
  await d.end(); return { r, est };
}
const recusou = (x) => x && x.ok === false && x.code === '55000' && /Pré-requisito ausente/.test(x.msg);

// O1 controle: ordem correta
{ const { r, est } = await cenario(['26', '27', 'M1', 'M2']);
  ok('O1 ordem correta 26 > 27 > M1 > M2: todas aplicam; fica só o RPC de 11 args, a tabela de chaves e a integridade', r[26].ok && r[27].ok && r.M1.ok && r.M2.ok && est.args === '11' && est.chaves && est.integridade && est.dossie, JSON.stringify(est)); }
// O2 27 sem 26
{ const { r, est } = await cenario(['27']);
  ok('O2 27 SEM 26: recusada com "Pré-requisito ausente" (55000) e SEM efeito colateral (nem dossiê, nem coluna natureza)', recusou(r[27]) && !est.dossie && !est.natureza && !est.integridade, `${r[27].code} ${r[27].msg?.slice(0, 80)} ${JSON.stringify(est)}`); }
// O3 M1 sem 27 (26 presente)
{ const { r, est } = await cenario(['26', 'M1']);
  ok('O3 M1 sem 27 (26 aplicada): recusada com "Pré-requisito ausente" e sem efeito colateral (sem tabela de chaves, sem coluna de assinatura)', r[26].ok && recusou(r.M1) && !est.chaves && !est.assinatura, `${r.M1.code} ${r.M1.msg?.slice(0, 80)} ${JSON.stringify(est)}`); }
// O4 M1 sem 26 e 27
{ const { r, est } = await cenario(['M1']);
  ok('O4 M1 sem 26 e sem 27: recusada com "Pré-requisito ausente" e sem efeito colateral', recusou(r.M1) && !est.chaves && !est.assinatura, `${r.M1.code} ${r.M1.msg?.slice(0, 80)}`); }
// O5 M2 sem M1: recusada ANTES de remover o RPC de 9 args (a recusa não pode fechar o S28 "pela metade" nem quebrar o fluxo existente)
{ const { r, est } = await cenario(['26', '27', 'M2']);
  ok('O5 M2 SEM M1: recusada com "Pré-requisito ausente" e o RPC de 9 args permanece (nada removido)', r[26].ok && r[27].ok && recusou(r.M2) && est.args === '9', `${r.M2.code} ${r.M2.msg?.slice(0, 80)} args=${est.args}`); }
// O6 M2 antes de M1, depois M1
{ const { r, est } = await cenario(['26', '27', 'M2', 'M1']);
  ok('O6 26 > 27 > M2 > M1: M2 recusada, M1 aplica; o estado fica "M1 sem M2" (RPCs de 9 e 11 args: S28 ainda aberto, mas consistente)', recusou(r.M2) && r.M1.ok && est.args === '9,11' && est.chaves, JSON.stringify(est)); }
// O7 reaplicação (idempotência) sobre o conjunto completo, na ordem
{ await adm.query('drop database if exists invtec_ord'); await adm.query('create database invtec_ord template invtec_ord_tpl');
  const d = await cli('invtec_ord'); let erro = null;
  try { for (const k of ['26', '27', 'M1', 'M2', '26', '27', 'M1', 'M2']) await d.query(sqlDe(k)); } catch (e) { erro = e; }
  const args = (await d.query(`select string_agg(p.pronargs::text, ',') a from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='registrar_documento_oficial_inventario'`)).rows[0].a;
  await d.end();
  ok('O7 reaplicar 26 > 27 > M1 > M2 por cima do conjunto completo (idempotência): sem erro, continua só o RPC de 11 args', erro === null && args === '11', erro?.message ?? `args=${args}`); }
// O8 a ordem lexicográfica dos arquivos (o que `supabase db push` usa) já é a ordem correta
{ const nomes = fs.readdirSync(MIG).filter((x) => x.endsWith('.sql')).sort();
  const pos = (k) => nomes.findIndex((x) => x.startsWith(M[k]));
  ok('O8 a ordem alfabética dos arquivos (usada pelo `supabase db push`) é 26 < 27 < M1 < M2 e todas vêm depois das migrations que a produção já tem', pos(26) < pos(27) && pos(27) < pos('M1') && pos('M1') < pos('M2') && pos(26) > nomes.findIndex((x) => x.startsWith('20261125100000')), nomes.slice(-5).join(', ')); }

await adm.query('drop database if exists invtec_ord'); await adm.query('drop database if exists invtec_ord_tpl'); await adm.end();
console.log(out.join('\n'));
console.log(`\n${pass} PASS / ${fail} FAIL`);
process.exit(fail ? 1 : 0);
