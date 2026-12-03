-- InvTec — M27: verificação SOMENTE LEITURA (um único SELECT). Rode ANTES e DEPOIS de aplicar M27_aplicar_manual.sql.
-- Resultado: JSON com "estado" (M26 | M27 | INCONSISTENTE), contagens, md5 e "falhas_m27".  ANTES: estado = M26.  DEPOIS: estado = M27 e falhas_m27 = [].
-- md5 de pg_get_functiondef com CR removido (o SQL Editor/Windows grava CRLF; não é divergência). Os md5 esperados são os do runbook §6.1 / pacote local.
with fn_esp(id, h_m26, h_m27) as (values
    ('inventario_documento_json_oficial(uuid,integer)', null, 'db7e3f2cf3b633d1dc8d040e4fedca7a'),
    ('inventario_documento_texto_oficial(uuid,text,integer,text)', null, 'a7be467d743a03499acb68e4150fa45f'),
    ('inventario_dossie_oficial(uuid,text,text)', null, 'c70ef6f0d4c3fbcbebda85fdd8fb7e5a'),
    ('inventario_pode_registrar_documento(uuid)', '76d2305d01779dfae92d57f781b6114f', 'f5033263fdb7131513ff2b575389809c'),
    ('inventario_versoes_documentais(uuid,text)', 'c9030f9a94dad72007e50b0248746983', '189b32baf938c0872c6eb77f8cb9a4bc'),
    ('private.inventario_dia(date)', null, 'c1184a6b1061f1285e53d53159dfd507'),
    ('private.inventario_documento_corpo(jsonb,text,text,integer,text)', null, 'c4e1fb9047900bb5f5cb90a532ccd639'),
    ('private.inventario_documento_decidivel(uuid,uuid)', 'f45e6261243664ce2ada213c2103be8c', '8bec6f63147ef4e369a33f57caf7af6d'),
    ('private.inventario_documento_json_texto(uuid,integer)', null, '9b85af795379b3585537083eb5af8c53'),
    ('private.inventario_documento_oficial_guard()', null, '61c9cf2264d21a0f3952ae9e09a925c5'),
    ('private.inventario_documento_protege()', 'b2f07e4a7ca1f2fdab633593bc3084ac', 'cdd0da20ad64cc57fc6733f49e96feb4'),
    ('private.inventario_documento_texto(uuid,text,integer,text)', null, '38400fb4dcf51988bc529ffc98fb6e92'),
    ('private.inventario_dossie_falhas(uuid)', null, '79a50f0ff676dfda21f527aad32239bb'),
    ('private.inventario_dossie_montar(uuid)', null, 'ee21da8292095ac0fb94ca5fcf87026a'),
    ('private.inventario_dossie_sha(jsonb)', null, '735716f24ebd7919eb85d4cd11aad6e5'),
    ('private.inventario_dossie_somente_valido()', null, 'cf15f3f9385dfaebc4c0e80575036bf6'),
    ('private.inventario_fmt(jsonb)', null, '09abd0fa7b2307cb370a16871af442dd'),
    ('private.inventario_resultado_dossie_gravar()', null, '1af3f32a406ff1865977f4cbb0c6cf44'),
    ('private.inventario_ts(timestamp with time zone)', null, 'adb878a0e5abfb5339595b326b55c267'),
    ('registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'b3b37a66c2b23d8ef332cb71324c0777', 'fc221862f437cec865eb95424cfcc4d0'),
    ('registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', null, 'f5b530a9e5b9e6d1612269132b8e6a0f')
), fn_ok(id, h) as (values
    ('finalizar_inventario(uuid,boolean,text,text)', '4e953f093eb9648bb06980da82606b02'),
    ('aprovar_inventario(uuid,uuid,text)', 'ef9b88906f26989e10ae1f080c783ee4'),
    ('devolver_inventario(uuid,uuid,text)', 'a7aff28a57f23b6a1e895c5f32f10c92'),
    ('confirmar_integridade_documento_inventario(uuid,text)', '0444e6e22900d0168371d33562a9a482'),
    ('dashboard_distribuicoes()', '09587be30f247fcafff290fc4b87754b'),
    ('inventario_verificar_integridade_resultado(uuid)', '91d60557dba79c9770a3d0c1fffd1157'),
    ('private.inventario_hash_calcular(uuid,integer,jsonb)', '1b469964fd54684fa69d5f8240a9c8bd'),
    ('private.inventario_hash_recalculado(uuid)', 'b83aa612081385f27e094d9c88cd8178'),
    ('private.inventario_integridade_falhas(uuid)', '7d0e87a3def872dc07567bc9c5b031a8'),
    ('private.inventario_resultado_itens_somente_na_finalizacao()', '22922a3a7a43edc7e9461af9b44c2ed8'),
    ('private.inventario_resultado_selar()', '0911d8fe2710c072670c2c0aef93c982'),
    ('private.inventario_resultado_somente_na_finalizacao()', '93f8d9085c0236daa957fd1d4a891fd0'),
    ('private.inventario_selo_calcular(uuid)', '1438fca33cdeba76f0fafcde25cc24e7'),
    ('private.inventario_selo_somente_valido()', '8eddb44bb19ee10b5589b2df614f610e')
), fn_atual as (
  select e.id, e.h_m26, e.h_m27,
         (select md5(replace(pg_get_functiondef(p.oid), E'\r', '')) from pg_proc p where p.oid = to_regprocedure(e.id)) as h,
         (select length(p.prosrc) - length(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = to_regprocedure(e.id)) as cr
    from fn_esp e
), fn_int as (
  select i.id, i.h, (select md5(replace(pg_get_functiondef(p.oid), E'\r', '')) from pg_proc p where p.oid = to_regprocedure(i.id)) as atual from fn_ok i
), t as (
  select c.relname || '.' || tg.tgname as id, md5(pg_get_triggerdef(tg.oid)) as h from pg_trigger tg join pg_class c on c.oid = tg.tgrelid
   where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)
), k as (
  select c.relname || '.' || co.conname as id, md5(pg_get_constraintdef(co.oid)) as h from pg_constraint co join pg_class c on c.oid = co.conrelid
   where c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)
), col as (
  select c.relname || '.' || a.attname as id, md5(format_type(a.atttypid, a.atttypmod) || a.attnotnull::text || coalesce(pg_get_expr(d.adbin, d.adrelid), '')) as h
    from pg_attribute a join pg_class c on c.oid = a.attrelid left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
   where a.attnum > 0 and not a.attisdropped and c.relkind = 'r' and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)
), cat as (
  select (select count(*) from t) as n_t, (select md5(string_agg(id || h, ',' order by id)) from t) as t_md5,
         (select count(*) from k) as n_k, (select md5(string_agg(id || h, ',' order by id)) from k) as k_md5,
         (select count(*) from col) as n_c, (select md5(string_agg(id || h, ',' order by id)) from col) as c_md5
), priv(fn, rol, esp) as (values
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'service_role', true),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'authenticated', false),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'anon', false),
    ('public.inventario_dossie_oficial(uuid,text,text)', 'service_role', true),
    ('public.inventario_dossie_oficial(uuid,text,text)', 'authenticated', false),
    ('public.inventario_dossie_oficial(uuid,text,text)', 'anon', false),
    ('public.inventario_documento_json_oficial(uuid,integer)', 'service_role', true),
    ('public.inventario_documento_json_oficial(uuid,integer)', 'authenticated', false),
    ('public.inventario_documento_texto_oficial(uuid,text,integer,text)', 'service_role', true),
    ('public.inventario_documento_texto_oficial(uuid,text,integer,text)', 'authenticated', false),
    ('public.inventario_versoes_documentais(uuid,text)', 'authenticated', true),
    ('public.inventario_versoes_documentais(uuid,text)', 'anon', false),
    ('public.inventario_pode_registrar_documento(uuid)', 'authenticated', true),
    ('public.inventario_pode_registrar_documento(uuid)', 'anon', false),
    ('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'service_role', true),
    ('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'authenticated', false),
    ('private.inventario_dossie_montar(uuid)', 'authenticated', false),
    ('private.inventario_documento_texto(uuid,text,integer,text)', 'authenticated', false),
    ('private.inventario_documento_corpo(jsonb,text,text,integer,text)', 'service_role', false)
), priv_atual as (
  select fn, rol, esp, coalesce(has_function_privilege(rol, to_regprocedure(fn), 'execute'), false) as tem, to_regprocedure(fn) is not null as existe from priv
), m27 as (
  select
    to_regclass('public.inventario_dossies') is not null as dossies_tabela,
    coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('public.inventario_dossies')), false) as dossies_rls,
    exists (select 1 from pg_policies where tablename = 'inventario_dossies' and policyname = 'inventario_dossies_select') as dossies_policy,
    coalesce(has_table_privilege('authenticated', to_regclass('public.inventario_dossies'), 'SELECT'), false) as dossies_select_authenticated,
    coalesce(has_table_privilege('authenticated', to_regclass('public.inventario_dossies'), 'INSERT,UPDATE,DELETE,TRUNCATE'), false) as dossies_escrita_authenticated,
    coalesce(has_table_privilege('service_role', to_regclass('public.inventario_dossies'), 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE'), false) as dossies_qualquer_service_role,
    (select string_agg(attname, ',' order by attname) from pg_attribute where attrelid = 'public.inventario_documentos'::regclass and attnum > 0 and not attisdropped
        and attname in ('natureza', 'dossie_sha256', 'texto_sha256')) as colunas_novas,
    (select string_agg(conname || '=' || case when convalidated then 'validada' else 'NOT VALID' end, ',' order by conname) from pg_constraint
      where conrelid = 'public.inventario_documentos'::regclass and conname in ('inventario_documentos_natureza', 'inventario_documentos_oficial')) as constraints_documentos,
    (select count(*) from t where id in ('inventario_documentos.trg_inv_documentos_oficial_guard', 'inventario_dossies.trg_inv_dossies_imutavel', 'inventario_dossies.trg_inv_dossies_imutavel_t', 'inventario_dossies.trg_inv_dossies_somente_valido', 'inventario_resultados.trg_inv_resultados_dossie')) as triggers_novos
), snap as (
  select
    (select count(*) from fn_atual where h is not distinct from h_m27) as fn_m27_ok,
    (select count(*) from fn_atual where h is not distinct from h_m26) as fn_m26_ok,
    (select count(*) from fn_esp) as fn_total,
    (select count(*) from fn_int where atual is distinct from h) as fn_fixas_alteradas,
    (select count(*) from priv_atual where tem is distinct from esp or not existe) as priv_divergentes,
    (select string_agg(fn || ' ' || rol, '; ') from priv_atual where tem is distinct from esp or not existe) as priv_detalhe
)
select jsonb_pretty(jsonb_build_object(
  'estado', case when (select fn_m27_ok from snap) = (select fn_total from snap) and (select dossies_tabela from m27) then 'M27'
                 when (select fn_m26_ok from snap) = (select fn_total from snap) and not (select dossies_tabela from m27) then 'M26'
                 else 'INCONSISTENTE' end,
  'funcoes_inventario', jsonb_build_object('atual', (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
                          and (p.proname like 'inventario%' or p.proname like '%\_inventario' or p.proname like 'registrar_documento%')), 'm26', 87, 'm27', 103),
  'triggers_inventario', jsonb_build_object('atual', (select n_t from cat), 'm26', 37, 'm27', 42),
  'constraints_inventario', jsonb_build_object('atual', (select n_k from cat), 'm26', 148, 'm27', 154),
  'colunas_inventario', jsonb_build_object('atual', (select n_c from cat), 'm26', 254, 'm27', 264),
  'funcoes_alteradas_ou_novas', jsonb_build_object('esperadas', (select fn_total from snap), 'batem_m27', (select fn_m27_ok from snap), 'batem_m26', (select fn_m26_ok from snap)),
  'funcoes_com_cr_informativo', (select count(*) from fn_atual where cr > 0),
  'funcoes_divergentes_de_m27', (select coalesce(jsonb_agg(id order by id), '[]'::jsonb) from fn_atual where h is distinct from h_m27),
  'funcoes_que_nao_devem_mudar_alteradas', (select fn_fixas_alteradas from snap),
  'm27', (select to_jsonb(m27) from m27),
  'privilegios_divergentes', jsonb_build_object('quantidade', (select priv_divergentes from snap), 'detalhe', (select priv_detalhe from snap)),
  'catalogo_md5', jsonb_build_object('colunas', (select c_md5 from cat), 'triggers', (select t_md5 from cat), 'constraints', (select k_md5 from cat),
     'esperado_m26', jsonb_build_object('colunas', 'a71cce452db0e8a921bc08cadf732cd4', 'triggers', '0f9b3ddbd3411d2c16ad271936a08abb', 'constraints', 'b177571a154397309fae3dcc7593ae36'),
     'esperado_m27', jsonb_build_object('colunas', 'a9faf6c0b6c5d44cabd13d6bac203c4a', 'triggers', '8c478d5b8e60a44a7961f305ce6b6dc4', 'constraints', '4d158b9400d4d7ac22b43235e73df4bd')),
  'historico_migration_registrado', exists (select 1 from supabase_migrations.schema_migrations where version = '20261127100000'),
  'dados', jsonb_build_object(
     'patrimonios', (select count(*) from public.patrimonios), 'movimentacoes', (select count(*) from public.movimentacoes),
     'inventarios', (select count(*) from public.inventarios), 'inventario_eventos', (select count(*) from public.inventario_eventos),
     'resultados', (select count(*) from public.inventario_resultados), 'resultado_itens', (select count(*) from public.inventario_resultado_itens),
     'documentos', (select count(*) from public.inventario_documentos), 'aprovacoes', (select count(*) from public.inventario_aprovacoes),
     'selos', (select count(*) from public.inventario_resultado_selos),
     'dossies', case when to_regclass('public.inventario_dossies') is null then null else ((xpath('/row/c/text()', query_to_xml('select count(*) as c from public.inventario_dossies', false, true, '')))[1])::text::bigint end),
  'falhas_m27', (select to_jsonb(array_remove(array[
     case when not (select dossies_tabela from m27) then 'dossies_tabela' end,
     case when not (select dossies_rls from m27) then 'dossies_rls' end,
     case when not (select dossies_policy from m27) then 'dossies_policy' end,
     case when not (select dossies_select_authenticated from m27) then 'dossies_select_authenticated' end,
     case when (select dossies_escrita_authenticated from m27) then 'dossies_escrita_authenticated' end,
     case when (select dossies_qualquer_service_role from m27) then 'dossies_service_role' end,
     case when (select colunas_novas from m27) is distinct from 'dossie_sha256,natureza,texto_sha256' then 'colunas_novas' end,
     case when (select constraints_documentos from m27) is distinct from 'inventario_documentos_natureza=validada,inventario_documentos_oficial=validada' then 'constraints_documentos' end,
     case when (select n_t from cat) <> 42 then 'triggers<>42' end,
     case when (select n_k from cat) <> 154 then 'constraints<>154' end,
     case when (select n_c from cat) <> 264 then 'colunas<>264' end,
     case when (select t_md5 from cat) <> '8c478d5b8e60a44a7961f305ce6b6dc4' then 'triggers_md5' end,
     case when (select k_md5 from cat) <> '4d158b9400d4d7ac22b43235e73df4bd' then 'constraints_md5' end,
     case when (select c_md5 from cat) <> 'a9faf6c0b6c5d44cabd13d6bac203c4a' then 'colunas_md5' end,
     case when (select fn_m27_ok from snap) <> (select fn_total from snap) then 'md5_funcoes' end,
     case when (select fn_fixas_alteradas from snap) <> 0 then 'funcoes_fixas_alteradas' end,
     case when (select priv_divergentes from snap) <> 0 then 'privilegios' end,
     case when (select triggers_novos from m27) <> 5 then 'triggers_novos' end,
     case when not exists (select 1 from supabase_migrations.schema_migrations where version = '20261127100000') then 'historico' end
  ], null)))));
