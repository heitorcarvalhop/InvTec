-- InvTec — Inventário: conferência POR PASSO (SOMENTE LEITURA). Rode após CADA migration e compare com a tabela de
-- `inventario_deployment_procedure.md` (colunas na mesma ordem). Divergiu = parar.
select
  (select count(*) from pg_tables where schemaname = 'public' and tablename like 'inventario%') as tabelas,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and (p.proname like '%inventario%' or p.proname in ('registrar_excecao_bloqueio', 'declarar_pendencias_sessao'))) as rpcs_publicas,
  (select count(*) from public.permissions where permission_key like 'inventario.%') as permissoes,
  (select count(*) from pg_trigger tg join pg_class cl on cl.oid = tg.tgrelid where cl.relname in ('patrimonios', 'movimentacoes') and tg.tgname like '%inventario%') as gatilhos_bloqueio,
  (select count(*) from pg_policies where schemaname = 'storage' and policyname like 'inventario_%') as policies_storage,
  (select count(*) from pg_publication_tables where pubname = 'supabase_realtime' and tablename like 'inventario%') as tabelas_realtime,
  (select count(*) from storage.buckets where id like 'inventario-%') as buckets;
