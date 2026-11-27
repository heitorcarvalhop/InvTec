-- InvTec — Inventário Patrimonial: ROLLBACK COMPLETO (DESTRUTIVO — só se o módulo precisar ser REMOVIDO).
--
-- Remove TUDO que as migrations 20261117…20261128 criaram: gatilhos de bloqueio, tabelas do inventário (e
-- todos os dados delas: campanhas, leituras, resultados congelados, documentos, aprovações, exceções),
-- funções, permissões inventario.* e policies de Storage. NÃO toca em patrimônios, movimentações, posse,
-- setores, perfis nem nas permissões antigas.
--
-- ANTES: confirme backup (PASSO 0 do procedimento). Se já existirem campanhas reais, ISTO APAGA O HISTÓRICO.
-- Buckets: apagar arquivos de buckets é feito PELO PAINEL (Storage) — este script NÃO apaga objetos nem buckets;
-- ele só remove as policies. Depois, no painel, esvazie e exclua `inventario-evidencias` e `inventario-documentos`.
-- Testado em PostgreSQL local (aplicar → rollback → esquema idêntico ao anterior), NÃO em produção.

begin;

-- 1. gatilhos de bloqueio nas tabelas ORIGINAIS
drop trigger if exists trg_inventario_bloqueio_patrimonios on public.patrimonios;
drop trigger if exists trg_inventario_bloqueio_movimentacoes on public.movimentacoes;

-- 2. policies de Storage (objetos e buckets permanecem até limpeza manual)
drop policy if exists inventario_evidencias_insert on storage.objects;
drop policy if exists inventario_evidencias_select on storage.objects;
drop policy if exists inventario_documentos_select on storage.objects;

-- 3. tabelas do inventário (CASCADE leva FKs, índices, triggers, policies RLS e a entrada no realtime)
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'public' and tablename like 'inventario%' loop
    execute format('drop table if exists public.%I cascade', t);
  end loop;
end $$;

-- 3b. chaves PÚBLICAS de assinatura dos documentos (20261128100000; schema private; só chaves públicas, nenhum segredo)
drop table if exists private.inventario_chaves_assinatura cascade;

-- 4. funções do inventário (public e private)
do $$
declare f record;
begin
  for f in
    select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) as args
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where (n.nspname = 'public' and (p.proname like '%inventario%' or p.proname in ('registrar_excecao_bloqueio', 'registrar_evidencia_inventario', 'justificar_ausencia_evidencia', 'revisar_excecao_evidencia', 'declarar_pendencias_sessao')))
        or (n.nspname = 'private' and (p.proname like '%inventario%'))
  loop
    execute format('drop function if exists %I.%I(%s) cascade', f.nspname, f.proname, f.args);
  end loop;
end $$;

-- 5. permissões do módulo (role_permissions/user_permissions caem por FK ou são removidas aqui)
delete from public.user_permissions where permission_key like 'inventario.%';
delete from public.role_permissions where permission_key like 'inventario.%';
delete from public.permissions where permission_key like 'inventario.%';

-- Conferência (deve listar ZERO linhas):
select 'RESTOU' as situacao, tablename as objeto from pg_tables where schemaname in ('public', 'private') and tablename like 'inventario%'
union all select 'RESTOU', p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'private') and p.proname like '%inventario%'
union all select 'RESTOU', permission_key from public.permissions where permission_key like 'inventario.%';

commit;
