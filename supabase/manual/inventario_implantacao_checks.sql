-- InvTec — Inventário: ESTADO do catálogo para a implantação das 4 migrations (26 -> 27 -> M1 -> M2). SOMENTE LEITURA (um único SELECT).
--
-- Uso: executar ANTES e DEPOIS de cada etapa do runbook (supabase/manual/inventario_implantacao_runbook.md) e comparar o JSON
-- com a coluna "esperado" do runbook (§6). Não grava nada; pode ser executado como `postgres` no SQL Editor.
-- Os md5 são de pg_get_functiondef: só são comparáveis se o arquivo aplicado for a versão LF (sem CR) — ver runbook §2.

select jsonb_pretty(jsonb_build_object(
  -- objetos de cada migration (true = existe)
  'm26_selos_tabela',        to_regclass('public.inventario_resultado_selos') is not null,
  'm26_fn_verificar',        to_regprocedure('public.inventario_verificar_integridade_resultado(uuid)') is not null,
  'm27_dossies_tabela',      to_regclass('public.inventario_dossies') is not null,
  'm27_fn_dossie_oficial',   to_regprocedure('public.inventario_dossie_oficial(uuid,text,text)') is not null,
  'm27_rpc_oficial_9args',   to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') is not null,
  'm1_chaves_tabela',        to_regclass('private.inventario_chaves_assinatura') is not null,
  'm1_rpc_oficial_11args',   to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)') is not null,
  'm1_fn_assinatura',        to_regprocedure('public.inventario_documento_assinatura(uuid)') is not null,
  -- colunas e constraints de inventario_documentos
  'colunas_novas_documentos', (select string_agg(attname, ',' order by attname) from pg_attribute
                                where attrelid = 'public.inventario_documentos'::regclass and attnum > 0 and not attisdropped
                                  and attname in ('natureza', 'dossie_sha256', 'texto_sha256', 'assinatura_kid', 'assinatura')),
  'constraints_documentos',   (select string_agg(conname || '=' || case when convalidated then 'validada' else 'NOT VALID' end, ',' order by conname)
                                 from pg_constraint where conrelid = 'public.inventario_documentos'::regclass
                                  and conname in ('inventario_documentos_natureza', 'inventario_documentos_oficial', 'inventario_documentos_assinatura')),
  -- contagens de objetos do módulo
  'triggers_inventario',     (select count(*) from pg_trigger t join pg_class c on c.oid = t.tgrelid
                               where not t.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)),
  'funcoes_inventario',      (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
                                and (p.proname like 'inventario%' or p.proname like '%_inventario' or p.proname like 'registrar_documento%')),
  'rls_tabelas_novas',       (select string_agg(c.relname || '=' || c.relrowsecurity, ',' order by c.relname) from pg_class c
                               where c.oid in (to_regclass('public.inventario_resultado_selos'), to_regclass('public.inventario_dossies'),
                                               to_regclass('private.inventario_chaves_assinatura'))),
  -- privilégios (null = objeto ainda não existe)
  'priv', jsonb_build_object(
    'service_role_usage_private',     has_schema_privilege('service_role', 'private', 'usage'),
    'authenticated_usage_private',    has_schema_privilege('authenticated', 'private', 'usage'),
    'verificar_authenticated',        has_function_privilege('authenticated', to_regprocedure('public.inventario_verificar_integridade_resultado(uuid)'), 'execute'),
    'verificar_anon',                 has_function_privilege('anon', to_regprocedure('public.inventario_verificar_integridade_resultado(uuid)'), 'execute'),
    'rpc9_service_role',              has_function_privilege('service_role', to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)'), 'execute'),
    'rpc11_service_role',             has_function_privilege('service_role', to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)'), 'execute'),
    'rpc11_authenticated',            has_function_privilege('authenticated', to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)'), 'execute'),
    'rpc11_anon',                     has_function_privilege('anon', to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)'), 'execute'),
    'chaves_service_role_select',     has_table_privilege('service_role', to_regclass('private.inventario_chaves_assinatura'), 'select'),
    'chaves_authenticated_select',    has_table_privilege('authenticated', to_regclass('private.inventario_chaves_assinatura'), 'select'),
    'escrita_service_role_resultados', has_table_privilege('service_role', 'public.inventario_resultados', 'insert,update,delete'),
    'escrita_authenticated_documentos', has_table_privilege('authenticated', 'public.inventario_documentos', 'insert,update,delete')),
  -- corpos (md5 do pg_get_functiondef). Fora do módulo: devem ser IGUAIS em todas as etapas
  'md5', jsonb_build_object(
    'finalizar_inventario',               md5(pg_get_functiondef('public.finalizar_inventario'::regproc)),
    'aprovar_inventario',                 md5(pg_get_functiondef('public.aprovar_inventario'::regproc)),
    'devolver_inventario',                md5(pg_get_functiondef('public.devolver_inventario'::regproc)),
    'confirmar_integridade_documento',    md5(pg_get_functiondef('public.confirmar_integridade_documento_inventario'::regproc)),
    'decidivel',                          md5(pg_get_functiondef('private.inventario_documento_decidivel(uuid,uuid)'::regprocedure)),
    'registrar_documento_7args',          md5(pg_get_functiondef('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure)),
    'pode_registrar',                     md5(pg_get_functiondef('public.inventario_pode_registrar_documento(uuid)'::regprocedure)),
    'documento_protege',                  md5(pg_get_functiondef('private.inventario_documento_protege()'::regprocedure)),
    'versoes_documentais',                md5(pg_get_functiondef('public.inventario_versoes_documentais(uuid,text)'::regprocedure))),
  -- Dashboard (RPC já em produção): deve ser IDÊNTICO em todas as etapas
  'dashboard', jsonb_build_object(
    'funcoes',          (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'dashboard%'),
    'md5',              md5(pg_get_functiondef(to_regprocedure('public.dashboard_distribuicoes()'))),
    'acl',              (select p.proacl::text from pg_proc p where p.oid = to_regprocedure('public.dashboard_distribuicoes()')),
    'security_definer', (select p.prosecdef from pg_proc p where p.oid = to_regprocedure('public.dashboard_distribuicoes()')),
    'config',           (select p.proconfig::text from pg_proc p where p.oid = to_regprocedure('public.dashboard_distribuicoes()'))),
  -- dados: NENHUMA etapa pode alterar estas contagens (a chave só muda em `chaves_cadastradas`)
  'contagens', jsonb_build_object(
    'patrimonios',        (select count(*) from public.patrimonios),
    'movimentacoes',      (select count(*) from public.movimentacoes),
    'inventarios',        (select count(*) from public.inventarios),
    'inventario_eventos', (select count(*) from public.inventario_eventos),
    'resultados',         (select count(*) from public.inventario_resultados),
    'resultado_itens',    (select count(*) from public.inventario_resultado_itens),
    'documentos',         (select count(*) from public.inventario_documentos),
    'aprovacoes',         (select count(*) from public.inventario_aprovacoes),
    -- query_to_xml só executa se a tabela existir (um subselect direto falharia na análise antes de M1)
    'chaves_cadastradas', case when to_regclass('private.inventario_chaves_assinatura') is null then null
                               else ((xpath('/row/c/text()', query_to_xml('select count(*) as c from private.inventario_chaves_assinatura', false, true, '')))[1])::text::int end)
)) as estado;
