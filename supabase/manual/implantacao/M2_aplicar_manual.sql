-- =====================================================================================================================
-- InvTec — Implantacao MANUAL da M2 (20261128110000_enforce_inventario_assinatura_documentos). Ver M2_LEIA-ME.md.
-- Conteudo da M2 preservado integralmente (LF, SHA-256 ab7b132d8435cc22d43a012b6d9c83a6de3fe52e251cb260a98ef959af013604).
-- EFEITO: remove o RPC oficial de 9 argumentos (registro sem assinatura); aprovacao passa a exigir assinatura valida;
-- constraint NOT VALID em inventario_documentos. NAO altera dados, chaves, secrets nem a Edge Function.
-- Uma unica transacao: ou tudo e aplicado e conferido, ou nada. Se o editor acusar transacao abortada: rollback;
-- =====================================================================================================================
begin;
set local lock_timeout = '3s';
set local statement_timeout = '60s';
do $$
declare v_id text; v_h text; v_n integer;
begin
  if current_setting('lock_timeout') <> '3s' then raise exception 'lock_timeout NAO aplicado: abortar'; end if;
  if to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') is null
     or exists (select 1 from pg_constraint where conname = 'inventario_documentos_assinatura')
     or exists (select 1 from supabase_migrations.schema_migrations where version = '20261128110000') then
    raise exception 'M2 ja aplicada (ou residuo dela): nada a fazer';
  end if;
  select count(*) into v_n from supabase_migrations.schema_migrations where version in ('20261126100000', '20261127100000', '20261128100000');
  if v_n <> 3 then raise exception 'Historico incompleto: M26, M27 e M1 sao pre-requisitos (% de 3)', v_n; end if;
  for v_id, v_h in select key, value from jsonb_each_text('{"public.finalizar_inventario(uuid,boolean,text,text)":"4e953f093eb9648bb06980da82606b02","public.aprovar_inventario(uuid,uuid,text)":"ef9b88906f26989e10ae1f080c783ee4","public.devolver_inventario(uuid,uuid,text)":"a7aff28a57f23b6a1e895c5f32f10c92","public.confirmar_integridade_documento_inventario(uuid,text)":"0444e6e22900d0168371d33562a9a482","public.dashboard_distribuicoes()":"09587be30f247fcafff290fc4b87754b","public.inventario_verificar_integridade_resultado(uuid)":"91d60557dba79c9770a3d0c1fffd1157","private.inventario_hash_calcular(uuid,integer,jsonb)":"1b469964fd54684fa69d5f8240a9c8bd","private.inventario_hash_recalculado(uuid)":"b83aa612081385f27e094d9c88cd8178","private.inventario_integridade_falhas(uuid)":"7d0e87a3def872dc07567bc9c5b031a8","private.inventario_resultado_itens_somente_na_finalizacao()":"22922a3a7a43edc7e9461af9b44c2ed8","private.inventario_resultado_selar()":"0911d8fe2710c072670c2c0aef93c982","private.inventario_resultado_somente_na_finalizacao()":"93f8d9085c0236daa957fd1d4a891fd0","private.inventario_selo_calcular(uuid)":"1438fca33cdeba76f0fafcde25cc24e7","private.inventario_selo_somente_valido()":"8eddb44bb19ee10b5589b2df614f610e","public.inventario_documento_json_oficial(uuid,integer)":"db7e3f2cf3b633d1dc8d040e4fedca7a","public.inventario_documento_texto_oficial(uuid,text,integer,text)":"a7be467d743a03499acb68e4150fa45f","public.inventario_dossie_oficial(uuid,text,text)":"c70ef6f0d4c3fbcbebda85fdd8fb7e5a","public.inventario_pode_registrar_documento(uuid)":"f5033263fdb7131513ff2b575389809c","public.inventario_versoes_documentais(uuid,text)":"189b32baf938c0872c6eb77f8cb9a4bc","private.inventario_dia(date)":"c1184a6b1061f1285e53d53159dfd507","private.inventario_documento_corpo(jsonb,text,text,integer,text)":"c4e1fb9047900bb5f5cb90a532ccd639","private.inventario_documento_decidivel(uuid,uuid)":"8bec6f63147ef4e369a33f57caf7af6d","private.inventario_documento_json_texto(uuid,integer)":"9b85af795379b3585537083eb5af8c53","private.inventario_documento_oficial_guard()":"61c9cf2264d21a0f3952ae9e09a925c5","private.inventario_documento_texto(uuid,text,integer,text)":"38400fb4dcf51988bc529ffc98fb6e92","private.inventario_dossie_falhas(uuid)":"79a50f0ff676dfda21f527aad32239bb","private.inventario_dossie_montar(uuid)":"ee21da8292095ac0fb94ca5fcf87026a","private.inventario_dossie_sha(jsonb)":"735716f24ebd7919eb85d4cd11aad6e5","private.inventario_dossie_somente_valido()":"cf15f3f9385dfaebc4c0e80575036bf6","private.inventario_fmt(jsonb)":"09abd0fa7b2307cb370a16871af442dd","private.inventario_resultado_dossie_gravar()":"1af3f32a406ff1865977f4cbb0c6cf44","private.inventario_ts(timestamp with time zone)":"adb878a0e5abfb5339595b326b55c267","public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)":"fc221862f437cec865eb95424cfcc4d0","public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)":"f5b530a9e5b9e6d1612269132b8e6a0f","public.inventario_documento_assinatura(uuid)":"e26ddc665c9ca8c9750cc7a3b1379b58","private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)":"b113b7e0b7e67d16435efdea947e0c59","private.inventario_assinatura_verifica(text,bytea,bytea)":"15ace384aefb7fec106c1e524f62882b","private.inventario_bytes_num(bytea)":"84b616949013c9b9ce7bc5af8151e1f2","private.inventario_chave_valida()":"eb5ab7a41cc1ff9f3fff24dcbd258933","private.inventario_documento_assinatura_estado(public.inventario_documentos)":"ac6dca59f5010ed1b1ebd71a0fd3975b","private.inventario_documento_protege()":"83ed5be3be518e64b88588031084f4c8","private.inventario_modexp(numeric,numeric,numeric)":"ba43309a629b14d7343d9d9e3a197302","private.inventario_num_bytes(numeric,integer)":"67aad29e7303e89af4d22da06ea5e840","private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)":"7da9f53ecdd7c10c1769c074807e7a5b","public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)":"12f811a8da8e58069975ecf04e1a1b3c"}'::jsonb) loop
    if to_regprocedure(v_id) is null or md5(replace(pg_get_functiondef(to_regprocedure(v_id)), E'\r', '')) <> v_h then
      raise exception 'Estado inesperado: % difere do estado M1 conhecido', v_id;
    end if;
  end loop;
  if (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and (p.proname like 'inventario%' or p.proname like '%\_inventario' or p.proname like 'registrar_documento%')) <> 113 or (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || tg.tgname as id, md5(pg_get_triggerdef(tg.oid)) as h from pg_trigger tg join pg_class c on c.oid = tg.tgrelid where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> 'eade41e6f9cf33f54510b0351e77232c' or (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || co.conname as id, md5(pg_get_constraintdef(co.oid)) as h from pg_constraint co join pg_class c on c.oid = co.conrelid where c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '8ec329a1dec7d816c7c627f06d5c6175' or (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || a.attname as id, md5(format_type(a.atttypid, a.atttypmod) || a.attnotnull::text || coalesce(pg_get_expr(d.adbin, d.adrelid), '')) as h from pg_attribute a join pg_class c on c.oid = a.attrelid left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum where a.attnum > 0 and not a.attisdropped and c.relkind = 'r' and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '4aa88ecbdcdc83a3cc6c2084fa2eb90f' then
    raise exception 'Catalogo (funcoes/triggers/constraints/colunas) difere do estado M1 conhecido';
  end if;
  if not exists (select 1 from private.inventario_chaves_assinatura where revogada_em is null and comprometida_desde is null) then
    raise exception 'Nao ha chave publica ativa: depois da M2 nada oficial poderia ser registrado';
  end if;
  select count(*) into v_n from public.inventario_documentos d where d.natureza = 'OFICIAL_SERVIDOR' and private.inventario_documento_assinatura_estado(d) <> 'OK';
  if v_n <> 0 then raise exception '% documento(s) oficial(is) sem assinatura valida: revisar antes de aplicar a M2', v_n; end if;
  if not exists (select 1 from public.inventario_aprovacoes a join public.inventario_documentos d on d.id = a.documento_id
                  where a.decisao = 'APROVADO' and d.tipo = 'RELATORIO_GERAL' and d.natureza = 'OFICIAL_SERVIDOR'
                    and d.sha256 = a.documento_sha256 and private.inventario_documento_assinatura_estado(d) = 'OK') then
    raise exception 'Fluxo assinado ainda nao comprovado: nenhum relatorio assinado e aprovado';
  end if;
  perform set_config('invtec.m2_antes', jsonb_build_object(
    'documentos', (select md5(coalesce(string_agg(d::text, '|' order by d.id), '')) from public.inventario_documentos d),
    'aprovacoes', (select md5(coalesce(string_agg(a::text, '|' order by a.id), '')) from public.inventario_aprovacoes a),
    'resultados', (select md5(coalesce(string_agg(r::text, '|' order by r.inventario_id), '')) from public.inventario_resultados r),
    'inventarios', (select md5(coalesce(string_agg(i::text, '|' order by i.id), '')) from public.inventarios i),
    'patrimonios', (select md5(coalesce(string_agg(p::text, '|' order by p.id), '')) from public.patrimonios p),
    'movimentacoes', (select md5(coalesce(string_agg(m::text, '|' order by m.id), '')) from public.movimentacoes m))::text, true);
end $$;
-- ---------------------------------------------------- INICIO DA M2 (verbatim) -----------------------------------------
-- InvTec — Inventário: ASSINATURA dos documentos oficiais (M2 — enforce). Depende de 20261128100000 (M1).
--
-- STATUS: PREPARADA LOCALMENTE e testada em PostgreSQL local isolado. NÃO aplicada em produção.
--
-- FECHA O S28: remove o RPC oficial de 9 args (registro sem assinatura). A partir daqui o único caminho para criar um documento
-- OFICIAL_SERVIDOR é o RPC de 11 args, que exige assinatura RSA válida de uma chave pública ativa. A aprovação re-verifica a assinatura.
-- A constraint nasce NOT VALID: linhas oficiais anteriores sem assinatura (se existirem) ficam, mas deixam de ser aprováveis
-- (DOCUMENTO_SEM_ASSINATURA) e a revisão seguinte é gerada assinada.
--
-- ORDEM DE IMPLANTAÇÃO SEGURA (a ser feita só com autorização explícita): M1 -> inserir a chave pública -> implantar a Edge Function
-- assinadora -> testar o fluxo -> M2. Reverter M2 reabre o S28 (supabase/manual/inventario_assinatura_rollback_m2.sql).

-- Pré-requisito (ordem de implantação): M1 (20261128100000) DEVE estar aplicada, com o RPC de 11 args e o verificador. Sem esta
-- verificação a migration falharia só mais adiante (coluna inexistente), com mensagem pouco clara; falha antes de remover qualquer coisa.
do $$
begin
  if to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)') is null
     or to_regprocedure('private.inventario_documento_assinatura_estado(public.inventario_documentos)') is null then
    raise exception 'Pré-requisito ausente: aplique antes a migration 20261128100000 (assinatura, M1)' using errcode = '55000';
  end if;
end $$;

drop function if exists public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text);

alter table public.inventario_documentos drop constraint if exists inventario_documentos_assinatura;
alter table public.inventario_documentos add constraint inventario_documentos_assinatura
  check (natureza <> 'OFICIAL_SERVIDOR'
         or (coalesce(assinatura_kid ~ '^[a-z0-9][a-z0-9._-]{0,39}$', false) and octet_length(assinatura) = 256)) not valid;

-- Aprovação: corpo de 20261127100000 + verificação da assinatura
create or replace function private.inventario_documento_decidivel(
  p_inventario_id uuid, p_documento_id uuid)
returns public.inventario_documentos
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.inventario_documentos%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_falhas text[];
  v_dos text[];
  v_est text;
begin
  if p_documento_id is null then
    raise exception 'Não há relatório definitivo registrado e verificado' using errcode = '55000', hint = 'DOCUMENTO_DEFINITIVO_INEXISTENTE';
  end if;
  select * into v_d from public.inventario_documentos
   where id = p_documento_id and inventario_id = p_inventario_id for update;
  if not found or v_d.tipo <> 'RELATORIO_GERAL' then
    raise exception 'Relatório definitivo inexistente para este inventário' using errcode = '55000', hint = 'DOCUMENTO_DEFINITIVO_INEXISTENTE';
  end if;
  if v_d.integridade_confirmada_em is null then
    raise exception 'Integridade do documento ainda não confirmada' using errcode = '55000', hint = 'INTEGRIDADE_NAO_CONFIRMADA';
  end if;
  if v_d.status <> 'REGISTRADO' then
    raise exception 'Documento já decidido ou substituído (status %)', v_d.status using errcode = '55000';
  end if;
  if exists (select 1 from public.inventario_documentos x
              where x.inventario_id = p_inventario_id and x.tipo = v_d.tipo and x.revisao > v_d.revisao) then
    raise exception 'Existe revisão mais recente do relatório' using errcode = '55000';
  end if;
  -- NOVO: só documento GERADO NO SERVIDOR a partir do dossiê congelado é aprovável
  if v_d.natureza is distinct from 'OFICIAL_SERVIDOR' then
    raise exception 'Documento não certificado: o conteúdo não foi gerado pelo servidor a partir do dossiê congelado'
      using errcode = '55000', hint = 'DOCUMENTO_NAO_CERTIFICADO';
  end if;
  -- NOVO (M2): a ASSINATURA é re-verificada na hora da decisão (remontada só com o que está gravado na linha do documento)
  v_est := private.inventario_documento_assinatura_estado(v_d);
  if v_est <> 'OK' then
    raise exception 'Documento sem assinatura válida de chave confiável (%): decisão recusada', v_est
      using errcode = '55000', hint = case v_est when 'SEM_ASSINATURA' then 'DOCUMENTO_SEM_ASSINATURA'
                                                 when 'CHAVE_COMPROMETIDA' then 'DOCUMENTO_ASSINATURA_COMPROMETIDA'
                                                 else 'DOCUMENTO_ASSINATURA_INVALIDA' end;
  end if;
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if v_res.hash_resultado is distinct from v_d.resultado_hash then
    raise exception 'Documento não corresponde ao resultado congelado' using errcode = '55000';
  end if;
  v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): decisão recusada', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  -- NOVO: o dossiê precisa estar íntegro e ser exatamente o que o documento declara
  v_dos := private.inventario_dossie_falhas(p_inventario_id);
  if cardinality(v_dos) > 0
     or v_d.dossie_sha256 is distinct from (select d.sha256 from public.inventario_dossies d where d.inventario_id = p_inventario_id) then
    raise exception 'Dossiê congelado inconsistente (%): decisão recusada', array_to_string(coalesce(nullif(v_dos, '{}'), array['DOSSIE_DIVERGENTE']), ', ')
      using errcode = '55000', hint = 'DOSSIE_COMPROMETIDO';
  end if;
  return v_d;
end;
$$;
revoke all on function private.inventario_documento_decidivel(uuid, uuid) from public, anon, authenticated;

-- Entrega de metadados à Edge Function: documento oficial SEM assinatura válida não é reaproveitado como "existente" (gera-se nova revisão assinada)
create or replace function public.inventario_dossie_oficial(
  p_inventario_id uuid, p_tipo text, p_versao_gerador text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  d public.inventario_dossies%rowtype;
  r public.inventario_resultados%rowtype;
  v_rev integer;
  v_ex public.inventario_documentos%rowtype;
  v_falhas text[];
  v_dos text[];
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Reservado ao fluxo confiável do servidor' using errcode = '42501';
  end if;
  if p_tipo not in ('RELATORIO_GERAL', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE') or btrim(coalesce(p_versao_gerador, '')) = '' then
    raise exception 'Tipo de documento oficial inválido' using errcode = '22023';
  end if;
  select * into v from public.inventarios where id = p_inventario_id;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  if v.id is null or r.inventario_id is null or v.status not in ('FINALIZADO', 'DEVOLVIDO', 'APROVADO') then
    raise exception 'Só há documento para inventário finalizado' using errcode = '55000', hint = 'RESULTADO_NAO_CONGELADO';
  end if;
  v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  v_dos := private.inventario_dossie_falhas(p_inventario_id);
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%)', array_to_string(v_falhas, ', ') using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  if cardinality(v_dos) > 0 then
    raise exception 'Dossiê congelado inconsistente ou ausente (%)', array_to_string(v_dos, ', ') using errcode = '55000', hint = 'DOSSIE_COMPROMETIDO';
  end if;
  select * into d from public.inventario_dossies where inventario_id = p_inventario_id;
  select coalesce(max(x.revisao), 0) + 1 into v_rev from public.inventario_documentos x
   where x.inventario_id = p_inventario_id and x.tipo = p_tipo;
  -- idempotência: o conteúdo é função do dossiê + gerador; a última revisão oficial viva do mesmo gerador é reaproveitada
  select * into v_ex from public.inventario_documentos x
   where x.inventario_id = p_inventario_id and x.tipo = p_tipo and x.natureza = 'OFICIAL_SERVIDOR'
   order by x.revisao desc limit 1;
  if not found or v_ex.status not in ('REGISTRADO', 'APROVADO') or v_ex.dossie_sha256 is distinct from d.sha256
     or position(':' || p_versao_gerador || ':' in v_ex.gerador) = 0
     or private.inventario_documento_assinatura_estado(v_ex) <> 'OK' then
    v_ex := null;
  end if;
  return jsonb_build_object(
    'dossie_sha256', d.sha256, 'esquema', d.esquema_versao, 'hash_resultado', r.hash_resultado, 'tipo', p_tipo,
    'proxima_revisao', v_rev,
    'existente', case when v_ex.id is null then null else jsonb_build_object(
        'documento_id', v_ex.id, 'revisao', v_ex.revisao, 'storage_path', v_ex.storage_path, 'sha256', v_ex.sha256,
        'tamanho_bytes', v_ex.tamanho_bytes, 'confirmado', v_ex.integridade_confirmada_em is not null) end);
end;
$$;
-- ---------------------------------------------------- FIM DA M2 (verbatim) --------------------------------------------
-- ---------------------------------------------------- CONFERENCIA INTERNA (aborta e reverte tudo se falhar) -----------
do $$
declare v_id text; v_h text; v_falhas text[] := '{}'; v_f record; v_n integer; v_d public.inventario_documentos%rowtype;
begin
  if to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') is not null then v_falhas := v_falhas || 'rpc9_existe'::text; end if;
  select count(*) into v_n from pg_proc where proname = 'registrar_documento_oficial_inventario';
  if v_n <> 1 then v_falhas := v_falhas || ('rpc_oficial_assinaturas=' || v_n); end if;
  for v_id, v_h in select key, value from jsonb_each_text('{"public.finalizar_inventario(uuid,boolean,text,text)":"4e953f093eb9648bb06980da82606b02","public.aprovar_inventario(uuid,uuid,text)":"ef9b88906f26989e10ae1f080c783ee4","public.devolver_inventario(uuid,uuid,text)":"a7aff28a57f23b6a1e895c5f32f10c92","public.confirmar_integridade_documento_inventario(uuid,text)":"0444e6e22900d0168371d33562a9a482","public.dashboard_distribuicoes()":"09587be30f247fcafff290fc4b87754b","public.inventario_verificar_integridade_resultado(uuid)":"91d60557dba79c9770a3d0c1fffd1157","private.inventario_hash_calcular(uuid,integer,jsonb)":"1b469964fd54684fa69d5f8240a9c8bd","private.inventario_hash_recalculado(uuid)":"b83aa612081385f27e094d9c88cd8178","private.inventario_integridade_falhas(uuid)":"7d0e87a3def872dc07567bc9c5b031a8","private.inventario_resultado_itens_somente_na_finalizacao()":"22922a3a7a43edc7e9461af9b44c2ed8","private.inventario_resultado_selar()":"0911d8fe2710c072670c2c0aef93c982","private.inventario_resultado_somente_na_finalizacao()":"93f8d9085c0236daa957fd1d4a891fd0","private.inventario_selo_calcular(uuid)":"1438fca33cdeba76f0fafcde25cc24e7","private.inventario_selo_somente_valido()":"8eddb44bb19ee10b5589b2df614f610e","public.inventario_documento_json_oficial(uuid,integer)":"db7e3f2cf3b633d1dc8d040e4fedca7a","public.inventario_documento_texto_oficial(uuid,text,integer,text)":"a7be467d743a03499acb68e4150fa45f","public.inventario_dossie_oficial(uuid,text,text)":"18db60f9b2ab05cfd600f9d38b6dd8f4","public.inventario_pode_registrar_documento(uuid)":"f5033263fdb7131513ff2b575389809c","public.inventario_versoes_documentais(uuid,text)":"189b32baf938c0872c6eb77f8cb9a4bc","private.inventario_dia(date)":"c1184a6b1061f1285e53d53159dfd507","private.inventario_documento_corpo(jsonb,text,text,integer,text)":"c4e1fb9047900bb5f5cb90a532ccd639","private.inventario_documento_decidivel(uuid,uuid)":"10d5a508f07804af2dc3d35523f56001","private.inventario_documento_json_texto(uuid,integer)":"9b85af795379b3585537083eb5af8c53","private.inventario_documento_oficial_guard()":"61c9cf2264d21a0f3952ae9e09a925c5","private.inventario_documento_texto(uuid,text,integer,text)":"38400fb4dcf51988bc529ffc98fb6e92","private.inventario_dossie_falhas(uuid)":"79a50f0ff676dfda21f527aad32239bb","private.inventario_dossie_montar(uuid)":"ee21da8292095ac0fb94ca5fcf87026a","private.inventario_dossie_sha(jsonb)":"735716f24ebd7919eb85d4cd11aad6e5","private.inventario_dossie_somente_valido()":"cf15f3f9385dfaebc4c0e80575036bf6","private.inventario_fmt(jsonb)":"09abd0fa7b2307cb370a16871af442dd","private.inventario_resultado_dossie_gravar()":"1af3f32a406ff1865977f4cbb0c6cf44","private.inventario_ts(timestamp with time zone)":"adb878a0e5abfb5339595b326b55c267","public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)":"fc221862f437cec865eb95424cfcc4d0","public.inventario_documento_assinatura(uuid)":"e26ddc665c9ca8c9750cc7a3b1379b58","private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)":"b113b7e0b7e67d16435efdea947e0c59","private.inventario_assinatura_verifica(text,bytea,bytea)":"15ace384aefb7fec106c1e524f62882b","private.inventario_bytes_num(bytea)":"84b616949013c9b9ce7bc5af8151e1f2","private.inventario_chave_valida()":"eb5ab7a41cc1ff9f3fff24dcbd258933","private.inventario_documento_assinatura_estado(public.inventario_documentos)":"ac6dca59f5010ed1b1ebd71a0fd3975b","private.inventario_documento_protege()":"83ed5be3be518e64b88588031084f4c8","private.inventario_modexp(numeric,numeric,numeric)":"ba43309a629b14d7343d9d9e3a197302","private.inventario_num_bytes(numeric,integer)":"67aad29e7303e89af4d22da06ea5e840","private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)":"7da9f53ecdd7c10c1769c074807e7a5b","public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)":"12f811a8da8e58069975ecf04e1a1b3c"}'::jsonb) loop
    if to_regprocedure(v_id) is null or md5(replace(pg_get_functiondef(to_regprocedure(v_id)), E'\r', '')) <> v_h then v_falhas := v_falhas || ('md5:' || v_id); end if;
  end loop;
  if (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and (p.proname like 'inventario%' or p.proname like '%\_inventario' or p.proname like 'registrar_documento%')) <> 112 then v_falhas := v_falhas || 'funcoes<>112'::text; end if;
  if (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || tg.tgname as id, md5(pg_get_triggerdef(tg.oid)) as h from pg_trigger tg join pg_class c on c.oid = tg.tgrelid where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> 'eade41e6f9cf33f54510b0351e77232c' then v_falhas := v_falhas || 'triggers_md5'::text; end if;
  if (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || co.conname as id, md5(pg_get_constraintdef(co.oid)) as h from pg_constraint co join pg_class c on c.oid = co.conrelid where c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '479124d1c5d322857d2f25f7008b3240' then v_falhas := v_falhas || 'constraints_md5'::text; end if;
  if (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || a.attname as id, md5(format_type(a.atttypid, a.atttypmod) || a.attnotnull::text || coalesce(pg_get_expr(d.adbin, d.adrelid), '')) as h from pg_attribute a join pg_class c on c.oid = a.attrelid left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum where a.attnum > 0 and not a.attisdropped and c.relkind = 'r' and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '4aa88ecbdcdc83a3cc6c2084fa2eb90f' then v_falhas := v_falhas || 'colunas_md5'::text; end if;
  if not exists (select 1 from pg_constraint where conrelid = 'public.inventario_documentos'::regclass and conname = 'inventario_documentos_assinatura' and contype = 'c' and not convalidated) then
    v_falhas := v_falhas || 'constraint_assinatura'::text;
  end if;
  for v_f in select * from (values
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
    ('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'authenticated', false)) as t(fn, rol, esp) loop
    if to_regprocedure(v_f.fn) is null or has_function_privilege(v_f.rol, to_regprocedure(v_f.fn), 'execute') is distinct from v_f.esp then
      v_falhas := v_falhas || ('priv:' || v_f.fn || ':' || v_f.rol);
    end if;
  end loop;
  -- assinaturas existentes continuam validas e copias adulteradas / sem assinatura sao recusadas pelo verificador (leitura pura)
  for v_d in select * from public.inventario_documentos where natureza = 'OFICIAL_SERVIDOR' loop
    if private.inventario_documento_assinatura_estado(v_d) <> 'OK' then v_falhas := v_falhas || ('assinatura:' || v_d.id); end if;
    v_d.sha256 := repeat('0', 64);
    if private.inventario_documento_assinatura_estado(v_d) = 'OK' then v_falhas := v_falhas || ('adulterado_aceito:' || v_d.id); end if;
    v_d.assinatura := null; v_d.assinatura_kid := null;
    if private.inventario_documento_assinatura_estado(v_d) <> 'SEM_ASSINATURA' then v_falhas := v_falhas || ('sem_assinatura_nao_detectado:' || v_d.id); end if;
  end loop;
  if current_setting('invtec.m2_antes')::jsonb <> jsonb_build_object(
    'documentos', (select md5(coalesce(string_agg(d::text, '|' order by d.id), '')) from public.inventario_documentos d),
    'aprovacoes', (select md5(coalesce(string_agg(a::text, '|' order by a.id), '')) from public.inventario_aprovacoes a),
    'resultados', (select md5(coalesce(string_agg(r::text, '|' order by r.inventario_id), '')) from public.inventario_resultados r),
    'inventarios', (select md5(coalesce(string_agg(i::text, '|' order by i.id), '')) from public.inventarios i),
    'patrimonios', (select md5(coalesce(string_agg(p::text, '|' order by p.id), '')) from public.patrimonios p),
    'movimentacoes', (select md5(coalesce(string_agg(m::text, '|' order by m.id), '')) from public.movimentacoes m)) then v_falhas := v_falhas || 'dados_alterados'::text; end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Conferencia interna da M2 FALHOU (nada foi gravado): %', array_to_string(v_falhas, ', ');
  end if;
end $$;
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261128110000', 'enforce_inventario_assinatura_documentos',
        array['-- aplicada manualmente; fonte: supabase/migrations/20261128110000_enforce_inventario_assinatura_documentos.sql (LF, sha256 ab7b132d8435cc22d43a012b6d9c83a6de3fe52e251cb260a98ef959af013604)'])
on conflict (version) do nothing;
commit;
