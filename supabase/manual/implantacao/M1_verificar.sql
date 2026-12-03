-- InvTec — M1 (assinatura RSA): verificação SOMENTE LEITURA (um único SELECT). Rode ANTES e DEPOIS de aplicar M1_aplicar_manual.sql
-- e de novo DEPOIS de cadastrar a chave pública.   ANTES: estado = M27.   DEPOIS: estado = M1 e falhas_m1 = [].
-- Resultado: JSON com "estado" (M27 | M1 | M27_RESIDUO_M1_REVERTIDA | INCONSISTENTE), contagens, md5, privilégios, chaves públicas cadastradas e "falhas_m1".
-- md5 de pg_get_functiondef com CR removido (o SQL Editor/Windows grava CRLF; não é divergência). Não exibe nem toca em material secreto:
-- a tabela guarda só chaves PÚBLICAS.
with fn_esp(id, h_m27, h_m1) as (values
    ('inventario_documento_assinatura(uuid)', null, 'e26ddc665c9ca8c9750cc7a3b1379b58'),
    ('private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)', null, 'b113b7e0b7e67d16435efdea947e0c59'),
    ('private.inventario_assinatura_verifica(text,bytea,bytea)', null, '15ace384aefb7fec106c1e524f62882b'),
    ('private.inventario_bytes_num(bytea)', null, '84b616949013c9b9ce7bc5af8151e1f2'),
    ('private.inventario_chave_valida()', null, 'eb5ab7a41cc1ff9f3fff24dcbd258933'),
    ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', null, 'ac6dca59f5010ed1b1ebd71a0fd3975b'),
    ('private.inventario_documento_protege()', 'cdd0da20ad64cc57fc6733f49e96feb4', '83ed5be3be518e64b88588031084f4c8'),
    ('private.inventario_modexp(numeric,numeric,numeric)', null, 'ba43309a629b14d7343d9d9e3a197302'),
    ('private.inventario_num_bytes(numeric,integer)', null, '67aad29e7303e89af4d22da06ea5e840'),
    ('private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)', null, '7da9f53ecdd7c10c1769c074807e7a5b'),
    ('registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', null, '12f811a8da8e58069975ecf04e1a1b3c')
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
    ('private.inventario_selo_somente_valido()', '8eddb44bb19ee10b5589b2df614f610e'),
    ('inventario_documento_json_oficial(uuid,integer)', 'db7e3f2cf3b633d1dc8d040e4fedca7a'),
    ('inventario_documento_texto_oficial(uuid,text,integer,text)', 'a7be467d743a03499acb68e4150fa45f'),
    ('inventario_dossie_oficial(uuid,text,text)', 'c70ef6f0d4c3fbcbebda85fdd8fb7e5a'),
    ('inventario_pode_registrar_documento(uuid)', 'f5033263fdb7131513ff2b575389809c'),
    ('inventario_versoes_documentais(uuid,text)', '189b32baf938c0872c6eb77f8cb9a4bc'),
    ('private.inventario_dia(date)', 'c1184a6b1061f1285e53d53159dfd507'),
    ('private.inventario_documento_corpo(jsonb,text,text,integer,text)', 'c4e1fb9047900bb5f5cb90a532ccd639'),
    ('private.inventario_documento_decidivel(uuid,uuid)', '8bec6f63147ef4e369a33f57caf7af6d'),
    ('private.inventario_documento_json_texto(uuid,integer)', '9b85af795379b3585537083eb5af8c53'),
    ('private.inventario_documento_oficial_guard()', '61c9cf2264d21a0f3952ae9e09a925c5'),
    ('private.inventario_documento_texto(uuid,text,integer,text)', '38400fb4dcf51988bc529ffc98fb6e92'),
    ('private.inventario_dossie_falhas(uuid)', '79a50f0ff676dfda21f527aad32239bb'),
    ('private.inventario_dossie_montar(uuid)', 'ee21da8292095ac0fb94ca5fcf87026a'),
    ('private.inventario_dossie_sha(jsonb)', '735716f24ebd7919eb85d4cd11aad6e5'),
    ('private.inventario_dossie_somente_valido()', 'cf15f3f9385dfaebc4c0e80575036bf6'),
    ('private.inventario_fmt(jsonb)', '09abd0fa7b2307cb370a16871af442dd'),
    ('private.inventario_resultado_dossie_gravar()', '1af3f32a406ff1865977f4cbb0c6cf44'),
    ('private.inventario_ts(timestamp with time zone)', 'adb878a0e5abfb5339595b326b55c267'),
    ('registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'fc221862f437cec865eb95424cfcc4d0'),
    ('registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'f5b530a9e5b9e6d1612269132b8e6a0f')
), fn_atual as (
  select e.id, e.h_m27, e.h_m1,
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
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'service_role', true),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'authenticated', false),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'anon', false),
    ('public.inventario_documento_assinatura(uuid)', 'authenticated', true),
    ('public.inventario_documento_assinatura(uuid)', 'anon', false),
    ('public.inventario_documento_assinatura(uuid)', 'service_role', false),
    ('private.inventario_chave_valida()', 'service_role', false),
    ('private.inventario_chave_valida()', 'authenticated', false),
    ('private.inventario_chave_valida()', 'anon', false),
    ('private.inventario_bytes_num(bytea)', 'service_role', false),
    ('private.inventario_bytes_num(bytea)', 'authenticated', false),
    ('private.inventario_num_bytes(numeric,integer)', 'service_role', false),
    ('private.inventario_num_bytes(numeric,integer)', 'authenticated', false),
    ('private.inventario_modexp(numeric,numeric,numeric)', 'service_role', false),
    ('private.inventario_modexp(numeric,numeric,numeric)', 'authenticated', false),
    ('private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)', 'service_role', false),
    ('private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)', 'authenticated', false),
    ('private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)', 'service_role', false),
    ('private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)', 'authenticated', false),
    ('private.inventario_assinatura_verifica(text,bytea,bytea)', 'service_role', false),
    ('private.inventario_assinatura_verifica(text,bytea,bytea)', 'authenticated', false),
    ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'service_role', false),
    ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'authenticated', false),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'service_role', true),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'authenticated', false)
), priv_atual as (
  select fn, rol, esp, coalesce(has_function_privilege(rol, to_regprocedure(fn), 'execute'), false) as tem, to_regprocedure(fn) is not null as existe from priv
), m1 as (
  select
    to_regclass('private.inventario_chaves_assinatura') is not null as chaves_tabela,
    coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('private.inventario_chaves_assinatura')), false) as chaves_rls,
    (select count(*) from pg_policies where schemaname = 'private' and tablename = 'inventario_chaves_assinatura') as chaves_policies,
    coalesce(has_table_privilege('anon', to_regclass('private.inventario_chaves_assinatura'), 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'), false) as chaves_priv_anon,
    coalesce(has_table_privilege('authenticated', to_regclass('private.inventario_chaves_assinatura'), 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'), false) as chaves_priv_authenticated,
    coalesce(has_table_privilege('service_role', to_regclass('private.inventario_chaves_assinatura'), 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'), false) as chaves_priv_service_role,
    (select count(*) from pg_trigger tg where tg.tgrelid = to_regclass('private.inventario_chaves_assinatura') and not tg.tgisinternal) as chaves_triggers,
    (select string_agg(attname || ':' || format_type(atttypid, atttypmod), ',' order by attname) from pg_attribute where attrelid = 'public.inventario_documentos'::regclass and attnum > 0 and not attisdropped
        and attname in ('assinatura', 'assinatura_kid')) as colunas_novas,
    (select count(*) from t where id in ('inventario_chaves_assinatura.trg_inv_chaves_truncate', 'inventario_chaves_assinatura.trg_inv_chaves_valida')) as triggers_novos
), chaves as (
  select case when to_regclass('private.inventario_chaves_assinatura') is null then 0
              else ((xpath('/row/c/text()', query_to_xml('select count(*) as c from private.inventario_chaves_assinatura', false, true, '')))[1])::text::bigint end as n,
         case when to_regclass('private.inventario_chaves_assinatura') is null then '[]'::jsonb
              else ((xpath('/row/c/text()', query_to_xml($q$select coalesce(jsonb_agg(jsonb_build_object('kid', kid, 'algoritmo', algoritmo,
                      'rsa_2048_bits', (modulo >= power(2::numeric, 2047::numeric) and modulo < power(2::numeric, 2048::numeric)), 'expoente', expoente::text,
                      'md5_do_modulo', md5(modulo::text), 'ativa_desde', ativa_desde, 'revogada_em', revogada_em, 'comprometida_desde', comprometida_desde,
                      'descricao', descricao) order by kid), '[]'::jsonb)::text as c from private.inventario_chaves_assinatura$q$, false, true, '')))[1])::text::jsonb end as lista
), snap as (
  select
    (select count(*) from fn_atual where h is not distinct from h_m1) as fn_m1_ok,
    (select count(*) from fn_atual where h is not distinct from h_m27) as fn_m27_ok,
    (select count(*) from fn_esp where h_m27 is null) as fn_novas,
    (select count(*) from fn_atual where h is null) as fn_ausentes,
    (select count(*) from fn_esp) as fn_total,
    (select count(*) from fn_int where atual is distinct from h) as fn_fixas_alteradas,
    (select count(*) from priv_atual where tem is distinct from esp or not existe) as priv_divergentes,
    (select string_agg(fn || ' ' || rol, '; ') from priv_atual where tem is distinct from esp or not existe) as priv_detalhe
)
select jsonb_pretty(jsonb_build_object(
  'estado', case when (select fn_m1_ok from snap) = (select fn_total from snap) then 'M1'
                 when (select fn_m27_ok from snap) = (select fn_total from snap) then 'M27'
                 when (select fn_m27_ok from snap) = (select fn_total - 1 from snap) and (select count(*) from fn_atual where id = 'private.inventario_chave_valida()' and h is not distinct from h_m1) = 1 and (select fn_ausentes from snap) = (select fn_novas - 1 from snap) then 'M27_RESIDUO_M1_REVERTIDA'
                 else 'INCONSISTENTE' end,
  'funcoes_inventario', jsonb_build_object('atual', (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
                          and (p.proname like 'inventario%' or p.proname like '%\_inventario' or p.proname like 'registrar_documento%')), 'm27', 103, 'm1', 113),
  'triggers_inventario', jsonb_build_object('atual', (select n_t from cat), 'm27', 42, 'm1', 44),
  'constraints_inventario', jsonb_build_object('atual', (select n_k from cat), 'm27', 154, 'm1', 157),
  'colunas_inventario', jsonb_build_object('atual', (select n_c from cat), 'm27', 264, 'm1', 275),
  'funcoes_m1', jsonb_build_object('esperadas', (select fn_total from snap), 'batem_m1', (select fn_m1_ok from snap), 'batem_m27', (select fn_m27_ok from snap), 'ausentes', (select fn_ausentes from snap)),
  'funcoes_com_cr_informativo', (select count(*) from fn_atual where cr > 0),
  'funcoes_divergentes_de_m1', (select coalesce(jsonb_agg(id order by id), '[]'::jsonb) from fn_atual where h is distinct from h_m1),
  'funcoes_que_nao_devem_mudar_alteradas', jsonb_build_object('quantidade', (select fn_fixas_alteradas from snap), 'verificadas', (select count(*) from fn_ok),
     'quais', (select coalesce(jsonb_agg(id order by id), '[]'::jsonb) from fn_int where atual is distinct from h)),
  'm1', (select to_jsonb(m1) from m1),
  'privilegios_divergentes', jsonb_build_object('quantidade', (select priv_divergentes from snap), 'verificados', (select count(*) from priv), 'detalhe', (select priv_detalhe from snap)),
  'catalogo_md5', jsonb_build_object('colunas', (select c_md5 from cat), 'triggers', (select t_md5 from cat), 'constraints', (select k_md5 from cat),
     'esperado_m27', jsonb_build_object('colunas', 'a9faf6c0b6c5d44cabd13d6bac203c4a', 'triggers', '8c478d5b8e60a44a7961f305ce6b6dc4', 'constraints', '4d158b9400d4d7ac22b43235e73df4bd'),
     'esperado_m1', jsonb_build_object('colunas', '4aa88ecbdcdc83a3cc6c2084fa2eb90f', 'triggers', 'eade41e6f9cf33f54510b0351e77232c', 'constraints', '8ec329a1dec7d816c7c627f06d5c6175')),
  'chaves_publicas', jsonb_build_object('cadastradas', (select n from chaves), 'lista', (select lista from chaves),
     'ativas', (select count(*) from jsonb_array_elements((select lista from chaves)) e where e ->> 'revogada_em' is null and e ->> 'comprometida_desde' is null)),
  'documentos_oficiais_sem_assinatura', case when not exists (select 1 from pg_attribute where attrelid = 'public.inventario_documentos'::regclass and attname in ('assinatura', 'assinatura_kid') and not attisdropped having count(*) = 2) then null
     else ((xpath('/row/c/text()', query_to_xml($q$select count(*) as c from public.inventario_documentos where natureza = 'OFICIAL_SERVIDOR' and (assinatura is null or assinatura_kid is null)$q$, false, true, '')))[1])::text::bigint end,
  'rpc_9_args_ainda_existe_ate_a_m2', to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') is not null,
  'historico_migration_registrado', exists (select 1 from supabase_migrations.schema_migrations where version = '20261128100000'),
  'historico_m26_m27', (select coalesce(jsonb_agg(version order by version), '[]'::jsonb) from supabase_migrations.schema_migrations where version in ('20261126100000', '20261127100000')),
  'dados', jsonb_build_object(
     'patrimonios', (select count(*) from public.patrimonios), 'movimentacoes', (select count(*) from public.movimentacoes),
     'inventarios', (select count(*) from public.inventarios), 'inventario_eventos', (select count(*) from public.inventario_eventos),
     'resultados', (select count(*) from public.inventario_resultados), 'resultado_itens', (select count(*) from public.inventario_resultado_itens),
     'documentos', (select count(*) from public.inventario_documentos), 'aprovacoes', (select count(*) from public.inventario_aprovacoes),
     'selos', (select count(*) from public.inventario_resultado_selos), 'dossies', (select count(*) from public.inventario_dossies)),
  'falhas_m1', (select to_jsonb(array_remove(array[
     case when not (select chaves_tabela from m1) then 'chaves_tabela' end,
     case when not (select chaves_rls from m1) then 'chaves_rls' end,
     case when (select chaves_policies from m1) <> 0 then 'chaves_policies' end,
     case when (select chaves_priv_anon from m1) or (select chaves_priv_authenticated from m1) or (select chaves_priv_service_role from m1) then 'chaves_privilegio' end,
     case when (select chaves_triggers from m1) <> 2 then 'chaves_triggers' end,
     case when (select colunas_novas from m1) is distinct from 'assinatura:bytea,assinatura_kid:text' then 'colunas_novas' end,
     case when (select n_t from cat) <> 44 then 'triggers<>44' end,
     case when (select n_k from cat) <> 157 then 'constraints<>157' end,
     case when (select n_c from cat) <> 275 then 'colunas<>275' end,
     case when (select t_md5 from cat) <> 'eade41e6f9cf33f54510b0351e77232c' then 'triggers_md5' end,
     case when (select k_md5 from cat) <> '8ec329a1dec7d816c7c627f06d5c6175' then 'constraints_md5' end,
     case when (select c_md5 from cat) <> '4aa88ecbdcdc83a3cc6c2084fa2eb90f' then 'colunas_md5' end,
     case when (select fn_m1_ok from snap) <> (select fn_total from snap) then 'md5_funcoes' end,
     case when (select fn_fixas_alteradas from snap) <> 0 then 'funcoes_fixas_alteradas' end,
     case when (select priv_divergentes from snap) <> 0 then 'privilegios' end,
     case when (select triggers_novos from m1) <> 2 then 'triggers_novos' end,
     case when exists (select 1 from jsonb_array_elements((select lista from chaves)) e where (e ->> 'rsa_2048_bits')::boolean is not true or e ->> 'expoente' <> '65537') then 'chave_fora_do_padrao' end,
     case when not exists (select 1 from supabase_migrations.schema_migrations where version = '20261128100000') then 'historico' end
  ], null)))));
