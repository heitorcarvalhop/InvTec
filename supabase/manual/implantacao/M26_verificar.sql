-- InvTec — M26: verificação SOMENTE LEITURA (um único SELECT). Rode ANTES e DEPOIS de aplicar M26_aplicar_manual.sql.
-- Resultado: JSON com "estado" (BASE | M26 | INCONSISTENTE), contagens, md5 de funções e "falhas_m26".
-- ANTES: estado esperado = BASE.   DEPOIS: estado esperado = M26 e "falhas_m26" = [].
-- Os md5 são de pg_get_functiondef com CR removido (v2: o SQL Editor/Windows pode gravar corpos com CRLF; isso não é divergência de conteúdo). As contagens de dados não devem mudar entre ANTES e DEPOIS.
with fn_esp(id, h_base, h_m26) as (values
    ('inventario_pode_registrar_documento(uuid)', '0012692789f299742b59b7fdfa2caf9c', '76d2305d01779dfae92d57f781b6114f'),
    ('inventario_verificar_integridade_resultado(uuid)', null, '91d60557dba79c9770a3d0c1fffd1157'),
    ('private.inventario_documento_decidivel(uuid,uuid)', '906f4933f505c115808cf22f6ad5433c', 'f45e6261243664ce2ada213c2103be8c'),
    ('private.inventario_hash_calcular(uuid,integer,jsonb)', null, '1b469964fd54684fa69d5f8240a9c8bd'),
    ('private.inventario_hash_recalculado(uuid)', null, 'b83aa612081385f27e094d9c88cd8178'),
    ('private.inventario_integridade_falhas(uuid)', null, '7d0e87a3def872dc07567bc9c5b031a8'),
    ('private.inventario_resultado_itens_somente_na_finalizacao()', null, '22922a3a7a43edc7e9461af9b44c2ed8'),
    ('private.inventario_resultado_selar()', null, '0911d8fe2710c072670c2c0aef93c982'),
    ('private.inventario_resultado_somente_na_finalizacao()', null, '93f8d9085c0236daa957fd1d4a891fd0'),
    ('private.inventario_selo_calcular(uuid)', null, '1438fca33cdeba76f0fafcde25cc24e7'),
    ('private.inventario_selo_somente_valido()', null, '8eddb44bb19ee10b5589b2df614f610e'),
    ('registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', '65cca0b5394f4c562d76a2d739c16ac9', 'b3b37a66c2b23d8ef332cb71324c0777')
), fn_ok(id, h) as (values
    ('finalizar_inventario(uuid,boolean,text,text)', '4e953f093eb9648bb06980da82606b02'),
    ('aprovar_inventario(uuid,uuid,text)', 'ef9b88906f26989e10ae1f080c783ee4'),
    ('devolver_inventario(uuid,uuid,text)', 'a7aff28a57f23b6a1e895c5f32f10c92'),
    ('confirmar_integridade_documento_inventario(uuid,text)', '0444e6e22900d0168371d33562a9a482'),
    ('dashboard_distribuicoes()', '09587be30f247fcafff290fc4b87754b')
), fn_atual as (
  select e.id, e.h_base, e.h_m26,
         (select md5(replace(pg_get_functiondef(p.oid), E'\r', '')) from pg_proc p where p.oid = to_regprocedure(e.id)) as h,
         (select length(p.prosrc) - length(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = to_regprocedure(e.id)) as cr
    from fn_esp e
), fn_int as (
  select i.id, i.h, (select md5(replace(pg_get_functiondef(p.oid), E'\r', '')) from pg_proc p where p.oid = to_regprocedure(i.id)) as atual from fn_ok i
), t as (
  select c.relname || '.' || tg.tgname as id from pg_trigger tg join pg_class c on c.oid = tg.tgrelid
   where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)
), tabs(tab) as (values ('inventario_resultados'), ('inventario_resultado_itens'), ('inventario_correcoes_posteriores'),
                        ('inventario_documentos'), ('inventario_aprovacoes'), ('inventario_eventos')),
priv as (
  select tab, r.rol, p.priv, has_table_privilege(r.rol, 'public.' || tab, p.priv) as tem
    from tabs, (values ('service_role'), ('anon'), ('authenticated')) r(rol),
         (values ('INSERT'), ('UPDATE'), ('DELETE'), ('TRUNCATE'), ('REFERENCES'), ('TRIGGER')) p(priv)
   where to_regclass('public.' || tab) is not null
), m26 as (
  select
    to_regclass('public.inventario_resultado_selos') is not null as selos_tabela,
    to_regprocedure('public.inventario_verificar_integridade_resultado(uuid)') is not null as fn_verificar,
    coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('public.inventario_resultado_selos')), false) as selos_rls,
    exists (select 1 from pg_policies where tablename = 'inventario_resultado_selos' and policyname = 'inventario_resultado_selos_select') as selos_policy,
    coalesce(has_function_privilege('authenticated', to_regprocedure('public.inventario_verificar_integridade_resultado(uuid)'), 'execute'), false) as verificar_authenticated,
    coalesce(has_function_privilege('anon', to_regprocedure('public.inventario_verificar_integridade_resultado(uuid)'), 'execute'), false) as verificar_anon,
    coalesce(has_table_privilege('authenticated', to_regclass('public.inventario_resultado_selos'), 'SELECT'), false) as selos_select_authenticated,
    coalesce(has_table_privilege('authenticated', to_regclass('public.inventario_resultado_selos'), 'INSERT,UPDATE,DELETE'), false) as selos_escrita_authenticated,
    coalesce(has_table_privilege('service_role', to_regclass('public.inventario_resultado_selos'), 'SELECT,INSERT,UPDATE,DELETE'), false) as selos_qualquer_service_role,
    coalesce(has_function_privilege('service_role', 'public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure, 'execute'), false) as registrar7_service_role,
    coalesce(has_function_privilege('authenticated', 'public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure, 'execute'), true) as registrar7_authenticated,
    (select count(*) from t where id in (
       'inventario_resultado_selos.trg_inv_selos_imutavel', 'inventario_resultado_selos.trg_inv_selos_imutavel_t',
       'inventario_resultado_selos.trg_inv_selos_somente_valido', 'inventario_resultados.trg_inv_resultados_selar',
       'inventario_resultado_itens.trg_inv_resultado_itens_somente_finalizacao', 'inventario_resultados.trg_inv_resultados_somente_finalizacao')) as triggers_novos
), snap as (
  select
    (select count(*) from fn_atual where h is not distinct from h_m26) as fn_m26_ok,
    (select count(*) from fn_atual where h is not distinct from h_base) as fn_base_ok,
    (select count(*) from fn_esp) as fn_total,
    (select count(*) from fn_int where atual is distinct from h) as fn_intocadas_alteradas,
    (select count(*) from priv where tem) as escritas_diretas_remanescentes,
    (select string_agg(rol || ':' || tab || ':' || priv, ', ') from priv where tem) as escritas_diretas_detalhe
)
select jsonb_pretty(jsonb_build_object(
  'estado', case when (select fn_m26_ok from snap) = (select fn_total from snap) and (select selos_tabela from m26) then 'M26'
                 when (select fn_base_ok from snap) = (select fn_total from snap) and not (select selos_tabela from m26) then 'BASE'
                 else 'INCONSISTENTE' end,
  'funcoes_inventario', jsonb_build_object('atual', (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
                          and (p.proname like 'inventario%' or p.proname like '%\_inventario' or p.proname like 'registrar_documento%')), 'base', 78, 'm26', 87),
  'triggers_inventario', jsonb_build_object('atual', (select count(*) from t), 'base', 31, 'm26', 37),
  'constraints_inventario', jsonb_build_object('atual', (select count(*) from pg_constraint co join pg_class c on c.oid = co.conrelid
                          where c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)), 'base', 143, 'm26', 148),
  'funcoes_alteradas_ou_novas', jsonb_build_object('esperadas', (select fn_total from snap), 'batem_m26', (select fn_m26_ok from snap), 'batem_base', (select fn_base_ok from snap)),
  'funcoes_com_cr_informativo', (select count(*) from fn_atual where cr > 0),
  'nota_md5', 'md5 de pg_get_functiondef com CR removido (CRLF vindo do SQL Editor/Windows nao e divergencia); funcoes_com_cr_informativo conta quantas ainda tem CR',
  'funcoes_divergentes_de_m26', (select coalesce(jsonb_agg(id order by id), '[]'::jsonb) from fn_atual where h is distinct from h_m26),
  'funcoes_que_nao_devem_mudar_alteradas', (select fn_intocadas_alteradas from snap),
  'm26', (select to_jsonb(m26) from m26),
  'escritas_diretas_remanescentes_nas_6_tabelas', jsonb_build_object('quantidade', (select escritas_diretas_remanescentes from snap), 'detalhe', (select escritas_diretas_detalhe from snap)),
  'historico_migration_registrado', exists (select 1 from supabase_migrations.schema_migrations where version = '20261126100000'),
  'dados', jsonb_build_object(
     'patrimonios', (select count(*) from public.patrimonios), 'movimentacoes', (select count(*) from public.movimentacoes),
     'inventarios', (select count(*) from public.inventarios), 'inventario_eventos', (select count(*) from public.inventario_eventos),
     'resultados', (select count(*) from public.inventario_resultados), 'resultado_itens', (select count(*) from public.inventario_resultado_itens),
     'documentos', (select count(*) from public.inventario_documentos), 'aprovacoes', (select count(*) from public.inventario_aprovacoes),
     'selos', case when to_regclass('public.inventario_resultado_selos') is null then null else ((xpath('/row/c/text()', query_to_xml('select count(*) as c from public.inventario_resultado_selos', false, true, '')))[1])::text::bigint end),
  'falhas_m26', (select to_jsonb(array_remove(array[
     case when not (select selos_tabela from m26) then 'selos_tabela' end,
     case when not (select fn_verificar from m26) then 'fn_verificar' end,
     case when not (select selos_rls from m26) then 'selos_rls' end,
     case when not (select selos_policy from m26) then 'selos_policy' end,
     case when not (select verificar_authenticated from m26) then 'verificar_authenticated' end,
     case when (select verificar_anon from m26) then 'verificar_anon' end,
     case when not (select selos_select_authenticated from m26) then 'selos_select_authenticated' end,
     case when (select selos_escrita_authenticated from m26) then 'selos_escrita_authenticated' end,
     case when (select selos_qualquer_service_role from m26) then 'selos_service_role' end,
     case when (select count(*) from t) <> 37 then 'triggers<>37' end,
     case when (select fn_m26_ok from snap) <> (select fn_total from snap) then 'md5_funcoes' end,
     case when (select fn_intocadas_alteradas from snap) <> 0 then 'funcoes_intocadas_alteradas' end,
     case when (select escritas_diretas_remanescentes from snap) <> 0 then 'escritas_diretas' end,
     case when (select triggers_novos from m26) <> 6 then 'triggers_novos' end,
     case when not exists (select 1 from supabase_migrations.schema_migrations where version = '20261126100000') then 'historico' end
  ], null)))));
