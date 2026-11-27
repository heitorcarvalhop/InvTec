-- InvTec — Módulo de Inventário Patrimonial, FASE 5.1: APROVAÇÃO DE REVISÕES
-- DOCUMENTAIS (somente banco).
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Depende da Fase 5.
--
-- MOTIVO: na Fase 5, APROVADO era terminal e uma revisão documental posterior
-- (V2, V3…) podia ser registrada mas nunca aprovada. Regra de negócio correta:
--   * o RESULTADO FÍSICO congelado nunca muda;
--   * o estado da CAMPANHA continua terminal em APROVADO (máquina de estados
--     das fases anteriores intacta — nenhuma alteração estrutural);
--   * a aprovação passa a ser controlada NO NÍVEL DO DOCUMENTO: cada revisão
--     tem seu próprio estado (pendente | aprovada | devolvida), a V1 aprovada
--     permanece preservada, e a revisão aprovada mais recente é a "vigente".
-- Sem alteração de tabelas: "vigente" é DERIVADA das decisões já imutáveis em
-- inventario_aprovacoes (a decisão APROVADO mais recente do tipo).
-- Funções reescritas (create or replace, mesma assinatura): aprovar_inventario,
-- devolver_inventario, submeter_revisao_inventario. Novas: leitura da situação
-- documental. Nada aqui toca patrimonios, movimentacoes, leituras ou resultados.

-- =============================================================================
-- 1. aprovar_inventario — também aprova revisões após a campanha aprovada
-- =============================================================================
create or replace function public.aprovar_inventario(
  p_inventario_id uuid, p_documento_id uuid, p_observacao text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_d public.inventario_documentos%rowtype;
  v_ap public.inventario_aprovacoes%rowtype;
  v_mesma boolean;
  v_primeira boolean;
  v_vigente uuid;
begin
  if not (select private.has_permission('inventario.aprovar')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para aprovar o inventário' using errcode = '42501';
  end if;
  -- mesma trava do registro de documentos: aprovações e novas revisões se serializam
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status not in ('FINALIZADO', 'APROVADO') then
    raise exception 'Só é possível aprovar inventário finalizado (atual: %)', v_inv.status using errcode = '55000';
  end if;

  -- idempotência: documento já aprovado
  select * into v_ap from public.inventario_aprovacoes
   where inventario_id = p_inventario_id and decisao = 'APROVADO' and documento_id = p_documento_id;
  if found then
    select a.documento_id into v_vigente from public.inventario_aprovacoes a
     where a.inventario_id = p_inventario_id and a.decisao = 'APROVADO'
     order by a.decidido_em desc, a.documento_revisao desc limit 1;
    return jsonb_build_object('status', v_inv.status, 'repetida', true, 'aprovacao_id', v_ap.id,
                              'documento_revisao', v_ap.documento_revisao, 'e_versao_vigente', v_vigente = p_documento_id);
  end if;

  v_primeira := v_inv.status = 'FINALIZADO';
  v_d := private.inventario_documento_decidivel(p_inventario_id, p_documento_id);
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  v_mesma := v_res.finalizado_por = auth.uid();
  if v_inv.politica_aprovacao = 'EXIGE_OUTRO_APROVADOR' and v_mesma then
    raise exception 'A política da campanha exige aprovador diferente de quem finalizou' using errcode = '42501', hint = 'AUTOAPROVACAO_PROIBIDA';
  end if;
  insert into public.inventario_aprovacoes (
    inventario_id, documento_id, decisao, decidido_por, observacao, documento_revisao, documento_sha256,
    resultado_hash, politica_aprovacao, finalizado_por, mesma_pessoa_finalizou)
  values (p_inventario_id, v_d.id, 'APROVADO', auth.uid(), nullif(btrim(coalesce(p_observacao, '')), ''),
          v_d.revisao, v_d.sha256, v_d.resultado_hash, v_inv.politica_aprovacao, v_res.finalizado_por, v_mesma)
  returning * into v_ap;
  update public.inventario_documentos set status = 'APROVADO' where id = v_d.id;
  if v_primeira then
    update public.inventarios set status = 'APROVADO' where id = p_inventario_id;
  end if;
  perform private.inventario_registrar_evento(p_inventario_id,
    case when v_primeira then 'INVENTARIO_APROVADO' else 'REVISAO_DOCUMENTAL_APROVADA' end,
    jsonb_build_object('aprovacao_id', v_ap.id, 'documento_id', v_d.id, 'revisao', v_d.revisao,
      'sha256', v_d.sha256, 'politica', v_inv.politica_aprovacao, 'mesma_pessoa_finalizou', v_mesma));
  return jsonb_build_object('status', 'APROVADO', 'repetida', false, 'aprovacao_id', v_ap.id,
    'documento_revisao', v_d.revisao, 'documento_sha256', v_d.sha256, 'e_versao_vigente', true,
    'primeira_aprovacao', v_primeira, 'natureza', 'APROVACAO_INTERNA_INVTEC');
end;
$$;

-- =============================================================================
-- 2. devolver_inventario — devolve revisão pendente sem mexer na campanha aprovada
-- =============================================================================
create or replace function public.devolver_inventario(
  p_inventario_id uuid, p_documento_id uuid, p_observacao text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_d public.inventario_documentos%rowtype;
  v_ap public.inventario_aprovacoes%rowtype;
begin
  if not (select private.has_permission('inventario.aprovar')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para devolver o relatório' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_observacao, ''))) < 10 then
    raise exception 'Informe o motivo da devolução (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select * into v_ap from public.inventario_aprovacoes
   where inventario_id = p_inventario_id and decisao = 'DEVOLVIDO' and documento_id = p_documento_id;
  if found then
    return jsonb_build_object('status', v_inv.status, 'repetida', true, 'aprovacao_id', v_ap.id, 'reabre_conferencia', false);
  end if;
  if v_inv.status not in ('FINALIZADO', 'APROVADO') then
    raise exception 'Só é possível devolver relatório de inventário finalizado/aprovado (atual: %)', v_inv.status using errcode = '55000';
  end if;
  v_d := private.inventario_documento_decidivel(p_inventario_id, p_documento_id);
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  insert into public.inventario_aprovacoes (
    inventario_id, documento_id, decisao, decidido_por, observacao, documento_revisao, documento_sha256,
    resultado_hash, politica_aprovacao, finalizado_por, mesma_pessoa_finalizou)
  values (p_inventario_id, v_d.id, 'DEVOLVIDO', auth.uid(), btrim(p_observacao), v_d.revisao, v_d.sha256,
          v_d.resultado_hash, v_inv.politica_aprovacao, v_res.finalizado_por, v_res.finalizado_por = auth.uid())
  returning * into v_ap;
  update public.inventario_documentos set status = 'DEVOLVIDO' where id = v_d.id;
  if v_inv.status = 'FINALIZADO' then
    update public.inventarios set status = 'DEVOLVIDO' where id = p_inventario_id;   -- 1ª aprovação ainda não houve
  end if;                                                                           -- APROVADO permanece APROVADO
  perform private.inventario_registrar_evento(p_inventario_id, 'RELATORIO_DEVOLVIDO', jsonb_build_object(
    'aprovacao_id', v_ap.id, 'documento_id', v_d.id, 'revisao', v_d.revisao, 'observacao', btrim(p_observacao),
    'campanha_ja_aprovada', v_inv.status = 'APROVADO'));
  return jsonb_build_object('status', case when v_inv.status = 'FINALIZADO' then 'DEVOLVIDO' else v_inv.status end,
    'repetida', false, 'aprovacao_id', v_ap.id, 'reabre_conferencia', false);
end;
$$;

-- =============================================================================
-- 3. submeter_revisao_inventario — em campanha APROVADA a revisão pendente já
--    está "submetida" (basta registro + integridade confirmada); sem mudança de estado
-- =============================================================================
create or replace function public.submeter_revisao_inventario(p_inventario_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_ult_dev integer;
  v_nova public.inventario_documentos%rowtype;
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para submeter revisão' using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status = 'FINALIZADO' then
    return jsonb_build_object('status', 'FINALIZADO', 'repetida', true);
  end if;
  if v_inv.status = 'APROVADO' then
    select * into v_nova from public.inventario_documentos d
     where d.inventario_id = p_inventario_id and d.tipo = 'RELATORIO_GERAL' and d.status = 'REGISTRADO'
       and d.integridade_confirmada_em is not null
     order by d.revisao desc limit 1;
    if not found then
      raise exception 'Não há revisão pendente verificada para aprovação' using errcode = '55000', hint = 'REVISAO_DOCUMENTAL_INEXISTENTE';
    end if;
    return jsonb_build_object('status', 'APROVADO', 'repetida', true, 'revisao_pendente_aprovacao', v_nova.revisao,
                              'documento_id', v_nova.id);
  end if;
  if v_inv.status <> 'DEVOLVIDO' then
    raise exception 'Só é possível submeter revisão de relatório devolvido (atual: %)', v_inv.status using errcode = '55000';
  end if;
  select max(d.revisao) into v_ult_dev from public.inventario_documentos d
   where d.inventario_id = p_inventario_id and d.tipo = 'RELATORIO_GERAL' and d.status = 'DEVOLVIDO';
  select * into v_nova from public.inventario_documentos d
   where d.inventario_id = p_inventario_id and d.tipo = 'RELATORIO_GERAL' and d.status = 'REGISTRADO'
     and d.integridade_confirmada_em is not null and d.revisao > coalesce(v_ult_dev, 0)
   order by d.revisao desc limit 1;
  if not found then
    raise exception 'Não há nova revisão do relatório registrada e verificada' using errcode = '55000', hint = 'REVISAO_DOCUMENTAL_INEXISTENTE';
  end if;
  update public.inventarios set status = 'FINALIZADO' where id = p_inventario_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'REVISAO_SUBMETIDA',
    jsonb_build_object('documento_id', v_nova.id, 'revisao', v_nova.revisao));
  return jsonb_build_object('status', 'FINALIZADO', 'repetida', false, 'documento_revisao', v_nova.revisao);
end;
$$;

-- =============================================================================
-- 4. Consulta: versões documentais e situação (vigente × pendente)
-- =============================================================================
create or replace function public.inventario_versoes_documentais(
  p_inventario_id uuid, p_tipo text default 'RELATORIO_GERAL')
returns table (
  documento_id uuid, revisao integer, status_documento text, estado_aprovacao text,
  versao_aprovada_vigente boolean, integridade_confirmada boolean, sha256 text, resultado_hash text,
  registrado_em timestamptz, decidido_por uuid, decidido_em timestamptz, observacao_decisao text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_vigente uuid;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select a.documento_id into v_vigente
    from public.inventario_aprovacoes a join public.inventario_documentos d on d.id = a.documento_id
   where a.inventario_id = p_inventario_id and a.decisao = 'APROVADO' and d.tipo = p_tipo
   order by a.decidido_em desc, a.documento_revisao desc limit 1;
  return query
  select d.id, d.revisao, d.status,
         case when d.status = 'APROVADO' and d.id = v_vigente then 'APROVADA_VIGENTE'
              when d.status = 'APROVADO' then 'APROVADA_SUPERADA'
              when d.status = 'DEVOLVIDO' then 'DEVOLVIDA'
              when d.status = 'SUBSTITUIDO' then 'SUBSTITUIDA_ANTES_DA_DECISAO'
              when d.integridade_confirmada_em is not null then 'PENDENTE_APROVACAO'
              else 'PENDENTE_VERIFICACAO' end,
         d.id = v_vigente, d.integridade_confirmada_em is not null, d.sha256, d.resultado_hash,
         d.registrado_em, ap.decidido_por, ap.decidido_em, ap.observacao
    from public.inventario_documentos d
    left join lateral (select x.decidido_por, x.decidido_em, x.observacao from public.inventario_aprovacoes x
                        where x.documento_id = d.id order by x.decidido_em desc limit 1) ap on true
   where d.inventario_id = p_inventario_id and d.tipo = p_tipo
   order by d.revisao;
end;
$$;

create or replace function public.inventario_situacao_documental(
  p_inventario_id uuid, p_tipo text default 'RELATORIO_GERAL')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_vig record;
  v_pend record;
  v_status text;
  v_total integer;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select i.status into v_status from public.inventarios i where i.id = p_inventario_id;
  if v_status is null then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select v.* into v_vig from public.inventario_versoes_documentais(p_inventario_id, p_tipo) v
   where v.estado_aprovacao = 'APROVADA_VIGENTE';
  select v.* into v_pend from public.inventario_versoes_documentais(p_inventario_id, p_tipo) v
   where v.estado_aprovacao in ('PENDENTE_APROVACAO', 'PENDENTE_VERIFICACAO') order by v.revisao desc limit 1;
  select count(*) into v_total from public.inventario_documentos d where d.inventario_id = p_inventario_id and d.tipo = p_tipo;
  return jsonb_build_object(
    'status_inventario', v_status,
    'total_versoes', v_total,
    'versao_aprovada_vigente', case when v_vig.documento_id is null then null else jsonb_build_object(
        'documento_id', v_vig.documento_id, 'revisao', v_vig.revisao, 'sha256', v_vig.sha256,
        'aprovado_por', v_vig.decidido_por, 'aprovado_em', v_vig.decidido_em) end,
    'revisao_pendente', case when v_pend.documento_id is null then null else jsonb_build_object(
        'documento_id', v_pend.documento_id, 'revisao', v_pend.revisao, 'estado', v_pend.estado_aprovacao) end,
    'ha_revisao_pendente', v_pend.documento_id is not null,
    'resultado_fisico_imutavel', true);
end;
$$;

revoke all on function public.inventario_versoes_documentais(uuid, text) from public, anon;
grant execute on function public.inventario_versoes_documentais(uuid, text) to authenticated;
revoke all on function public.inventario_situacao_documental(uuid, text) from public, anon;
grant execute on function public.inventario_situacao_documental(uuid, text) to authenticated;
