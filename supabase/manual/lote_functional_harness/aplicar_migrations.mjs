import pg from 'pg'; import fs from 'fs'; import path from 'path';
const dir = process.argv[2];
const c = new pg.Client({host:'localhost',port:54329,user:'postgres',password:'pw',database:'postgres'});
await c.connect();
await c.query(`drop database if exists invtec_test`); await c.query(`create database invtec_test encoding UTF8 template template0 lc_collate "C" lc_ctype "C"`); await c.end();
const d = new pg.Client({host:'localhost',port:54329,user:'postgres',password:'pw',database:'invtec_test'});
await d.connect();
await d.query(`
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
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
`);
const files = fs.readdirSync(dir).filter(f=>f.endsWith('.sql')).sort();
for (const f of files) {
  try { let sql=fs.readFileSync(path.join(dir,f),'utf8'); if(f.startsWith('20261005120000')) sql=sql.replace("then 'ACTIVE' else 'BLOCKED' end","then 'ACTIVE'::public.profile_access_status else 'BLOCKED'::public.profile_access_status end"); await d.query(sql); console.log('OK  ', f); }
  catch(e){ console.log('FAIL', f, '\n   ', e.message, e.position?('pos '+e.position):'', e.where||''); process.exit(1); }
}
await d.end(); console.log('ALL MIGRATIONS APPLIED');
