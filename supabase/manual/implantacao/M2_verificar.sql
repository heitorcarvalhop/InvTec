-- InvTec — M2: verificacao SOMENTE LEITURA (um unico SELECT; nao chama funcoes privadas). ANTES: estado = M1.
-- DEPOIS: estado = M2 e falhas_m2 = []. md5 de pg_get_functiondef com CR removido (CRLF nao e divergencia). Arquivo em LF.
with fn(id, h_m1, h_m2) as (values
    ('public.finalizar_inventario(uuid,boolean,text,text)', '4e953f093eb9648bb06980da82606b02', '4e953f093eb9648bb06980da82606b02'),
    ('public.aprovar_inventario(uuid,uuid,text)', 'ef9b88906f26989e10ae1f080c783ee4', 'ef9b88906f26989e10ae1f080c783ee4'),
    ('public.devolver_inventario(uuid,uuid,text)', 'a7aff28a57f23b6a1e895c5f32f10c92', 'a7aff28a57f23b6a1e895c5f32f10c92'),
    ('public.confirmar_integridade_documento_inventario(uuid,text)', '0444e6e22900d0168371d33562a9a482', '0444e6e22900d0168371d33562a9a482'),
    ('public.dashboard_distribuicoes()', '09587be30f247fcafff290fc4b87754b', '09587be30f247fcafff290fc4b87754b'),
    ('public.inventario_verificar_integridade_resultado(uuid)', '91d60557dba79c9770a3d0c1fffd1157', '91d60557dba79c9770a3d0c1fffd1157'),
    ('private.inventario_hash_calcular(uuid,integer,jsonb)', '1b469964fd54684fa69d5f8240a9c8bd', '1b469964fd54684fa69d5f8240a9c8bd'),
    ('private.inventario_hash_recalculado(uuid)', 'b83aa612081385f27e094d9c88cd8178', 'b83aa612081385f27e094d9c88cd8178'),
    ('private.inventario_integridade_falhas(uuid)', '7d0e87a3def872dc07567bc9c5b031a8', '7d0e87a3def872dc07567bc9c5b031a8'),
    ('private.inventario_resultado_itens_somente_na_finalizacao()', '22922a3a7a43edc7e9461af9b44c2ed8', '22922a3a7a43edc7e9461af9b44c2ed8'),
    ('private.inventario_resultado_selar()', '0911d8fe2710c072670c2c0aef93c982', '0911d8fe2710c072670c2c0aef93c982'),
    ('private.inventario_resultado_somente_na_finalizacao()', '93f8d9085c0236daa957fd1d4a891fd0', '93f8d9085c0236daa957fd1d4a891fd0'),
    ('private.inventario_selo_calcular(uuid)', '1438fca33cdeba76f0fafcde25cc24e7', '1438fca33cdeba76f0fafcde25cc24e7'),
    ('private.inventario_selo_somente_valido()', '8eddb44bb19ee10b5589b2df614f610e', '8eddb44bb19ee10b5589b2df614f610e'),
    ('public.inventario_documento_json_oficial(uuid,integer)', 'db7e3f2cf3b633d1dc8d040e4fedca7a', 'db7e3f2cf3b633d1dc8d040e4fedca7a'),
    ('public.inventario_documento_texto_oficial(uuid,text,integer,text)', 'a7be467d743a03499acb68e4150fa45f', 'a7be467d743a03499acb68e4150fa45f'),
    ('public.inventario_dossie_oficial(uuid,text,text)', 'c70ef6f0d4c3fbcbebda85fdd8fb7e5a', '18db60f9b2ab05cfd600f9d38b6dd8f4'),
    ('public.inventario_pode_registrar_documento(uuid)', 'f5033263fdb7131513ff2b575389809c', 'f5033263fdb7131513ff2b575389809c'),
    ('public.inventario_versoes_documentais(uuid,text)', '189b32baf938c0872c6eb77f8cb9a4bc', '189b32baf938c0872c6eb77f8cb9a4bc'),
    ('private.inventario_dia(date)', 'c1184a6b1061f1285e53d53159dfd507', 'c1184a6b1061f1285e53d53159dfd507'),
    ('private.inventario_documento_corpo(jsonb,text,text,integer,text)', 'c4e1fb9047900bb5f5cb90a532ccd639', 'c4e1fb9047900bb5f5cb90a532ccd639'),
    ('private.inventario_documento_decidivel(uuid,uuid)', '8bec6f63147ef4e369a33f57caf7af6d', '10d5a508f07804af2dc3d35523f56001'),
    ('private.inventario_documento_json_texto(uuid,integer)', '9b85af795379b3585537083eb5af8c53', '9b85af795379b3585537083eb5af8c53'),
    ('private.inventario_documento_oficial_guard()', '61c9cf2264d21a0f3952ae9e09a925c5', '61c9cf2264d21a0f3952ae9e09a925c5'),
    ('private.inventario_documento_texto(uuid,text,integer,text)', '38400fb4dcf51988bc529ffc98fb6e92', '38400fb4dcf51988bc529ffc98fb6e92'),
    ('private.inventario_dossie_falhas(uuid)', '79a50f0ff676dfda21f527aad32239bb', '79a50f0ff676dfda21f527aad32239bb'),
    ('private.inventario_dossie_montar(uuid)', 'ee21da8292095ac0fb94ca5fcf87026a', 'ee21da8292095ac0fb94ca5fcf87026a'),
    ('private.inventario_dossie_sha(jsonb)', '735716f24ebd7919eb85d4cd11aad6e5', '735716f24ebd7919eb85d4cd11aad6e5'),
    ('private.inventario_dossie_somente_valido()', 'cf15f3f9385dfaebc4c0e80575036bf6', 'cf15f3f9385dfaebc4c0e80575036bf6'),
    ('private.inventario_fmt(jsonb)', '09abd0fa7b2307cb370a16871af442dd', '09abd0fa7b2307cb370a16871af442dd'),
    ('private.inventario_resultado_dossie_gravar()', '1af3f32a406ff1865977f4cbb0c6cf44', '1af3f32a406ff1865977f4cbb0c6cf44'),
    ('private.inventario_ts(timestamp with time zone)', 'adb878a0e5abfb5339595b326b55c267', 'adb878a0e5abfb5339595b326b55c267'),
    ('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'fc221862f437cec865eb95424cfcc4d0', 'fc221862f437cec865eb95424cfcc4d0'),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'f5b530a9e5b9e6d1612269132b8e6a0f', null),
    ('public.inventario_documento_assinatura(uuid)', 'e26ddc665c9ca8c9750cc7a3b1379b58', 'e26ddc665c9ca8c9750cc7a3b1379b58'),
    ('private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)', 'b113b7e0b7e67d16435efdea947e0c59', 'b113b7e0b7e67d16435efdea947e0c59'),
    ('private.inventario_assinatura_verifica(text,bytea,bytea)', '15ace384aefb7fec106c1e524f62882b', '15ace384aefb7fec106c1e524f62882b'),
    ('private.inventario_bytes_num(bytea)', '84b616949013c9b9ce7bc5af8151e1f2', '84b616949013c9b9ce7bc5af8151e1f2'),
    ('private.inventario_chave_valida()', 'eb5ab7a41cc1ff9f3fff24dcbd258933', 'eb5ab7a41cc1ff9f3fff24dcbd258933'),
    ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'ac6dca59f5010ed1b1ebd71a0fd3975b', 'ac6dca59f5010ed1b1ebd71a0fd3975b'),
    ('private.inventario_documento_protege()', '83ed5be3be518e64b88588031084f4c8', '83ed5be3be518e64b88588031084f4c8'),
    ('private.inventario_modexp(numeric,numeric,numeric)', 'ba43309a629b14d7343d9d9e3a197302', 'ba43309a629b14d7343d9d9e3a197302'),
    ('private.inventario_num_bytes(numeric,integer)', '67aad29e7303e89af4d22da06ea5e840', '67aad29e7303e89af4d22da06ea5e840'),
    ('private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)', '7da9f53ecdd7c10c1769c074807e7a5b', '7da9f53ecdd7c10c1769c074807e7a5b'),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', '12f811a8da8e58069975ecf04e1a1b3c', '12f811a8da8e58069975ecf04e1a1b3c')
), f as (
  select fn.*, (select md5(replace(pg_get_functiondef(p.oid), E'\r', '')) from pg_proc p where p.oid = to_regprocedure(fn.id)) as h from fn
), priv(fn, rol, esp) as (values
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'service_role', true),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'authenticated', false),
    ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'anon', false),
    ('public.inventario_dossie_oficial(uuid,text,text)', 'service_role', true),
    ('public.inventario_dossie_oficial(uuid,text,text)', 'authenticated', false),
    ('public.inventario_dossie_oficial(uuid,text,text)', 'anon', false),
    ('private.inventario_documento_decidivel(uuid,uuid)', 'service_role', false),
    ('private.inventario_documento_decidivel(uuid,uuid)', 'authenticated', false),
    ('private.inventario_documento_decidivel(uuid,uuid)', 'anon', false),
    ('public.inventario_documento_assinatura(uuid)', 'authenticated', true),
    ('public.inventario_documento_assinatura(uuid)', 'anon', false),
    ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'authenticated', false),
    ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'service_role', false),
    ('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'service_role', true),
    ('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'authenticated', false)
), pv as (
  select fn, rol, esp, case when to_regprocedure(fn) is null then null else has_function_privilege(rol, to_regprocedure(fn), 'execute') end as tem from priv
), cat as (
  select (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and (p.proname like 'inventario%' or p.proname like '%\_inventario' or p.proname like 'registrar_documento%')) as n_fn, (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || tg.tgname as id, md5(pg_get_triggerdef(tg.oid)) as h from pg_trigger tg join pg_class c on c.oid = tg.tgrelid where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) as t, (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || co.conname as id, md5(pg_get_constraintdef(co.oid)) as h from pg_constraint co join pg_class c on c.oid = co.conrelid where c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) as k, (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || a.attname as id, md5(format_type(a.atttypid, a.atttypmod) || a.attnotnull::text || coalesce(pg_get_expr(d.adbin, d.adrelid), '')) as h from pg_attribute a join pg_class c on c.oid = a.attrelid left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum where a.attnum > 0 and not a.attisdropped and c.relkind = 'r' and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) as c
), s as (
  select (select count(*) from f where h is distinct from h_m1) as dif_m1, (select count(*) from f where h is distinct from h_m2) as dif_m2,
    to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') is not null as rpc9,
    (select count(*) from pg_proc where proname = 'registrar_documento_oficial_inventario') as rpc_oficiais,
    exists (select 1 from pg_constraint where conrelid = 'public.inventario_documentos'::regclass and conname = 'inventario_documentos_assinatura' and contype = 'c' and not convalidated) as cons,
    (select count(*) from public.inventario_documentos where natureza = 'OFICIAL_SERVIDOR' and (assinatura is null or assinatura_kid is null or octet_length(assinatura) <> 256)) as sem_assinatura,
    exists (select 1 from supabase_migrations.schema_migrations where version = '20261128110000') as hist,
    (select count(*) from private.inventario_chaves_assinatura where revogada_em is null and comprometida_desde is null) as chaves_ativas
)
select jsonb_pretty(jsonb_build_object(
  'estado', case when s.dif_m2 = 0 and not s.rpc9 then 'M2' when s.dif_m1 = 0 and s.rpc9 then 'M1' else 'INCONSISTENTE' end,
  'rpc_9_args_existe', s.rpc9, 'rpc_registro_oficial_assinaturas', s.rpc_oficiais, 'constraint_assinatura_not_valid', s.cons,
  'documentos_oficiais_sem_assinatura', s.sem_assinatura, 'chaves_ativas', s.chaves_ativas, 'historico_m2', s.hist,
  'funcoes_inventario', cat.n_fn, 'catalogo_md5', jsonb_build_object('triggers', cat.t, 'constraints', cat.k, 'colunas', cat.c),
  'funcoes_verificadas', (select count(*) from f),
  'divergentes_de_m2', (select coalesce(jsonb_agg(id order by id), '[]'::jsonb) from f where h is distinct from h_m2),
  'privilegios_divergentes', (select coalesce(jsonb_agg(fn || ' ' || rol), '[]'::jsonb) from pv where tem is distinct from esp),
  'dados', jsonb_build_object('patrimonios', (select count(*) from public.patrimonios), 'movimentacoes', (select count(*) from public.movimentacoes),
     'inventarios', (select count(*) from public.inventarios), 'documentos', (select count(*) from public.inventario_documentos),
     'aprovacoes', (select count(*) from public.inventario_aprovacoes), 'resultados', (select count(*) from public.inventario_resultados)),
  'impressao_dados', jsonb_build_object(
    'documentos', (select md5(coalesce(string_agg(d::text, '|' order by d.id), '')) from public.inventario_documentos d),
    'aprovacoes', (select md5(coalesce(string_agg(a::text, '|' order by a.id), '')) from public.inventario_aprovacoes a),
    'resultados', (select md5(coalesce(string_agg(r::text, '|' order by r.inventario_id), '')) from public.inventario_resultados r),
    'inventarios', (select md5(coalesce(string_agg(i::text, '|' order by i.id), '')) from public.inventarios i),
    'patrimonios', (select md5(coalesce(string_agg(p::text, '|' order by p.id), '')) from public.patrimonios p),
    'movimentacoes', (select md5(coalesce(string_agg(m::text, '|' order by m.id), '')) from public.movimentacoes m)),
  'falhas_m2', to_jsonb(array_remove(array[
     case when s.rpc9 then 'rpc9_existe' end,
     case when s.rpc_oficiais <> 1 then 'rpc_oficiais<>1' end,
     case when not s.cons then 'constraint_assinatura' end,
     case when s.dif_m2 <> 0 then 'md5_funcoes' end,
     case when cat.n_fn <> 112 then 'funcoes<>112' end,
     case when cat.t <> 'eade41e6f9cf33f54510b0351e77232c' then 'triggers_md5' end,
     case when cat.k <> '479124d1c5d322857d2f25f7008b3240' then 'constraints_md5' end,
     case when cat.c <> '4aa88ecbdcdc83a3cc6c2084fa2eb90f' then 'colunas_md5' end,
     case when exists (select 1 from pv where tem is distinct from esp) then 'privilegios' end,
     case when s.sem_assinatura <> 0 then 'documento_sem_assinatura' end,
     case when s.chaves_ativas < 1 then 'sem_chave_ativa' end,
     case when not s.hist then 'historico' end
  ], null))
))
from s, cat
