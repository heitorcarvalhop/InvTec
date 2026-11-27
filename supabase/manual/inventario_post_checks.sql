-- InvTec — Inventário Patrimonial: PÓS-CHECAGEM (SOMENTE LEITURA).
-- Cole INTEIRO no SQL Editor DEPOIS de aplicar as 11 migrations (20261117…20261125) e compare com a coluna "esperado".
-- Qualquer linha com resultado diferente do esperado = PARAR e investigar antes de liberar o módulo.

select 'A. tabelas public.inventario* criadas' as verificacao,
       (select count(*)::text from pg_tables where schemaname = 'public' and tablename like 'inventario%') as resultado,
       '22' as esperado
union all select 'B. TODAS com RLS habilitado (tabelas sem RLS)',
       (select count(*)::text from pg_tables where schemaname = 'public' and tablename like 'inventario%' and not rowsecurity), '0'
union all select 'C. nenhuma tabela do inventário com grant de escrita para anon/authenticated (INSERT/UPDATE/DELETE direto)',
       (select count(*)::text from information_schema.role_table_grants where table_schema = 'public' and table_name like 'inventario%' and grantee in ('anon', 'authenticated') and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')), '0'
union all select 'D. anon sem acesso a NENHUMA tabela do inventário',
       (select count(*)::text from information_schema.role_table_grants where table_schema = 'public' and table_name like 'inventario%' and grantee = 'anon'), '0'
union all select 'E. permissões inventario.* no catálogo',
       (select string_agg(permission_key, ', ' order by permission_key) from public.permissions where permission_key like 'inventario.%'), 'inventario.aprovar, inventario.bloqueio_global, inventario.conferir, inventario.manage, inventario.view'
union all select 'F. permissões por perfil (ADMIN/GESTOR/OPERADOR/CONSULTA)',
       (select string_agg(perfil::text || '=' || n, ', ' order by perfil::text) from (select perfil, count(*) n from public.role_permissions where permission_key like 'inventario.%' group by perfil) x), 'ADMIN=5, CONSULTA=1, GESTOR=4, OPERADOR=2'
union all select 'G. RPCs públicas do inventário (funções public.* de inventário)',
       (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and (p.proname like '%inventario%' or p.proname in ('registrar_excecao_bloqueio', 'declarar_pendencias_sessao'))), '49'
union all select 'H. funções SECURITY DEFINER do inventário SEM search_path fixo',
       (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'private') and p.prosecdef and (p.proname like '%inventario%' or p.proname like '%evidencia%' or p.proname like '%bloqueio%') and not coalesce(p.proconfig::text, '') like '%search_path%'), '0'
union all select 'I. anon pode EXECUTAR alguma RPC do inventário? (deve ser 0)',
       (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and (p.proname like '%inventario%' or p.proname like '%evidencia%' or p.proname = 'registrar_excecao_bloqueio') and has_function_privilege('anon', p.oid, 'EXECUTE')), '0'
union all select 'J. authenticated pode executar registrar_/confirmar_ documento? (DEVE ser false: só service_role)',
       (has_function_privilege('authenticated', 'public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure, 'EXECUTE')
        or has_function_privilege('authenticated', 'public.confirmar_integridade_documento_inventario(uuid,text)'::regprocedure, 'EXECUTE'))::text, 'false'
union all select 'K. service_role executa registrar_/confirmar_ documento',
       (has_function_privilege('service_role', 'public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure, 'EXECUTE')
        and has_function_privilege('service_role', 'public.confirmar_integridade_documento_inventario(uuid,text)'::regprocedure, 'EXECUTE'))::text, 'true'
union all select 'L. gatilhos de bloqueio em patrimonios/movimentacoes',
       (select string_agg(c.relname || ':' || t.tgname, ', ' order by c.relname, t.tgname) from pg_trigger t join pg_class c on c.oid = t.tgrelid where c.relname in ('patrimonios', 'movimentacoes') and t.tgname like '%inventario%' and not t.tgisinternal), 'movimentacoes:trg_inventario_bloqueio_movimentacoes, patrimonios:trg_inventario_bloqueio_patrimonios'
union all select 'M. gatilhos ORIGINAIS de patrimonios preservados (8)',
       (select count(*)::text from pg_trigger where tgrelid = 'public.patrimonios'::regclass and not tgisinternal and tgname not like '%inventario%'), '8'
union all select 'N. buckets de documentos/evidências existem e são PRIVADOS',
       coalesce((select string_agg(id || ' public=' || public::text || ' limite=' || coalesce(file_size_limit::text, '?'), ' | ' order by id) from storage.buckets where id like 'inventario-%'), '(AUSENTES)'), 'inventario-documentos public=false limite=209715200 | inventario-evidencias public=false limite=8388608'
union all select 'O. policies de storage.objects do inventário',
       coalesce((select string_agg(policyname || '(' || cmd || ')', ', ' order by policyname) from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'inventario_%'), '(NENHUMA)'), 'inventario_documentos_select(SELECT), inventario_evidencias_insert(INSERT), inventario_evidencias_select(SELECT)'
union all select 'P. policies de storage.objects que permitam UPDATE/DELETE/ALL ao inventário (deve ser 0)',
       (select count(*)::text from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'inventario_%' and cmd in ('UPDATE', 'DELETE', 'ALL')), '0'
union all select 'Q. tabelas do inventário na publicação supabase_realtime',
       coalesce((select string_agg(tablename, ', ' order by tablename) from pg_publication_tables where pubname = 'supabase_realtime' and tablename like 'inventario%'), '(nenhuma)'), 'inventario_bloqueios, inventario_divergencias, inventario_encontrados, inventario_sessoes, inventarios'
union all select 'R. publicação realtime preservou profiles e notifications',
       (select count(*)::text from pg_publication_tables where pubname = 'supabase_realtime' and tablename in ('profiles', 'notifications')), '2'
union all select 'S. nenhum inventário criado ainda (aplicação não gera dados)',
       (select count(*)::text from public.inventarios), '0'
union all select 'T. patrimônios e movimentações intactos (contagem — compare com a PRÉ-checagem)',
       (select (select count(*) from public.patrimonios)::text || ' patrimônios / ' || (select count(*) from public.movimentacoes)::text || ' movimentações'), 'igual à pré-checagem';
