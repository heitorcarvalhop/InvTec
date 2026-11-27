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
