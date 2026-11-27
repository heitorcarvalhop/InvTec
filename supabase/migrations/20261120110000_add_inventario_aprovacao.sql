-- InvTec — Módulo de Inventário Patrimonial, FASE 5 (parte B): DOCUMENTOS E
-- APROVAÇÃO INTERNA.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Depende da parte A.
--
-- Contrato de documentos (a geração real dos PDFs é etapa FUTURA):
--   * Só o fluxo confiável (service_role — futura Edge Function que gera o PDF,
--     grava no bucket `inventario-documentos` e recalcula o hash) pode REGISTRAR
--     e CONFIRMAR a integridade de um documento. O app (authenticated) NÃO
--     consegue registrar documento nem enviar hash: um hash vindo do cliente
--     nunca é prova de nada.
--   * registrar_documento_inventario RECUSA se o objeto não existir em
--     storage.objects com o tamanho informado (ou se o Storage não existir).
--   * Aprovação exige documento RELATORIO_GERAL registrado, com integridade
--     confirmada (segunda passagem que recalcula o hash do arquivo), ligado ao
--     hash do resultado congelado. Sem isso: NENHUMA aprovação é possível.
--   * Revisões documentais: cada registro gera nova revisão (calculada no
--     servidor); versões anteriores são preservadas; nova revisão exige nova
--     decisão. Devolução não reabre a campanha para leituras.
--   * Aprovação é INTERNA ao InvTec: não é assinatura eletrônica nem
--     homologação externa.

create table public.inventario_documentos (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  tipo text not null,
  revisao integer not null,
  status text not null default 'REGISTRADO',
  storage_bucket text not null,
  storage_path text not null,
  tamanho_bytes bigint not null,
  sha256 text not null,
  resultado_hash text not null,               -- amarra o documento ao resultado congelado
  gerador text not null,                      -- identificação do fluxo gerador
  storage_verificado_em timestamptz not null, -- objeto existia no Storage com o tamanho informado
  integridade_confirmada_em timestamptz,      -- hash recalculado por segunda passagem
  registrado_em timestamptz not null default now(),
  constraint inventario_documentos_tipo check (tipo in (
    'RELATORIO_GERAL', 'CADERNO_EVIDENCIAS', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE')),
  constraint inventario_documentos_status check (status in ('REGISTRADO', 'APROVADO', 'DEVOLVIDO', 'SUBSTITUIDO')),
  constraint inventario_documentos_sha check (sha256 ~ '^[0-9a-f]{64}$'),
  constraint inventario_documentos_tamanho check (tamanho_bytes > 0),
  constraint inventario_documentos_bucket check (storage_bucket = 'inventario-documentos'),
  unique (inventario_id, tipo, revisao),
  unique (storage_bucket, storage_path)
);

create table public.inventario_aprovacoes (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  documento_id uuid not null references public.inventario_documentos (id) on delete restrict,
  decisao text not null,
  decidido_por uuid not null references public.profiles (id) on delete restrict,
  decidido_em timestamptz not null default now(),
  observacao text,
  documento_revisao integer not null,
  documento_sha256 text not null,
  resultado_hash text not null,
  politica_aprovacao text not null,
  finalizado_por uuid not null,
  mesma_pessoa_finalizou boolean not null,
  constraint inventario_aprovacoes_decisao check (decisao in ('APROVADO', 'DEVOLVIDO')),
  constraint inventario_aprovacoes_devolucao_obs check (
    decisao = 'APROVADO' or char_length(btrim(coalesce(observacao, ''))) >= 10)
);
create index inventario_aprovacoes_inv_idx on public.inventario_aprovacoes (inventario_id, decidido_em);

create trigger trg_inv_aprovacoes_imutavel before update or delete on public.inventario_aprovacoes
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_documentos_sem_delete before delete on public.inventario_documentos
  for each row execute function private.inventario_bloquear_alteracao();

create or replace function private.inventario_documento_protege()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id is distinct from old.id or new.inventario_id is distinct from old.inventario_id
     or new.tipo is distinct from old.tipo or new.revisao is distinct from old.revisao
     or new.storage_bucket is distinct from old.storage_bucket or new.storage_path is distinct from old.storage_path
     or new.tamanho_bytes is distinct from old.tamanho_bytes or new.sha256 is distinct from old.sha256
     or new.resultado_hash is distinct from old.resultado_hash or new.gerador is distinct from old.gerador
     or new.storage_verificado_em is distinct from old.storage_verificado_em
     or new.registrado_em is distinct from old.registrado_em
     or (old.integridade_confirmada_em is not null and new.integridade_confirmada_em is distinct from old.integridade_confirmada_em)
     or (old.status in ('APROVADO', 'DEVOLVIDO') and new.status <> old.status
         and not (old.status = 'APROVADO' and new.status = 'APROVADO')) then
    raise exception 'Documento registrado é imutável (só status e confirmação de integridade evoluem)' using errcode = '42501';
  end if;
  return new;
end;
$$;
create trigger trg_inv_documentos_protege before update on public.inventario_documentos
  for each row execute function private.inventario_documento_protege();

alter table public.inventario_documentos enable row level security;
alter table public.inventario_aprovacoes enable row level security;
create policy inventario_documentos_select on public.inventario_documentos
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_aprovacoes_select on public.inventario_aprovacoes
  for select to authenticated using ((select private.has_permission('inventario.view')));
revoke all on table public.inventario_documentos, public.inventario_aprovacoes from public, anon, authenticated;
grant select on table public.inventario_documentos, public.inventario_aprovacoes to authenticated;

-- =============================================================================
-- Registro e confirmação de integridade — SOMENTE service_role
-- =============================================================================
create or replace function public.registrar_documento_inventario(
  p_inventario_id uuid, p_tipo text, p_storage_path text, p_tamanho_bytes bigint,
  p_sha256 text, p_resultado_hash text, p_gerador text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_ex public.inventario_documentos%rowtype;
  v_n bigint;
  v_rev integer;
  v_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Documentos só podem ser registrados pelo fluxo confiável de geração' using errcode = '42501';
  end if;
  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' or coalesce(p_tamanho_bytes, 0) <= 0
     or btrim(coalesce(p_storage_path, '')) = '' or btrim(coalesce(p_gerador, '')) = '' then
    raise exception 'Dados do documento inválidos' using errcode = '22023';
  end if;

  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if not found or v_inv.status not in ('FINALIZADO', 'DEVOLVIDO', 'APROVADO') then
    raise exception 'Só há documento para inventário finalizado (atual: %)', v_inv.status using errcode = '55000';
  end if;
  if p_resultado_hash is distinct from v_res.hash_resultado then
    raise exception 'Documento não corresponde ao resultado congelado' using errcode = '22023', hint = 'RESULTADO_HASH_DIVERGENTE';
  end if;

  select * into v_ex from public.inventario_documentos
   where storage_bucket = 'inventario-documentos' and storage_path = p_storage_path;
  if found then
    if v_ex.inventario_id = p_inventario_id and v_ex.tipo = p_tipo and v_ex.sha256 = p_sha256 then
      return jsonb_build_object('documento_id', v_ex.id, 'revisao', v_ex.revisao, 'repetida', true);
    end if;
    raise exception 'Caminho de armazenamento já utilizado por outro documento' using errcode = '23505';
  end if;

  -- o objeto precisa EXISTIR no Storage com o tamanho informado
  if to_regclass('storage.objects') is null then
    raise exception 'Storage indisponível: não é possível verificar o arquivo' using errcode = '55000', hint = 'STORAGE_INDISPONIVEL';
  end if;
  execute 'select count(*) from storage.objects o where o.bucket_id = $1 and o.name = $2 and (o.metadata ->> ''size'')::bigint = $3'
    into v_n using 'inventario-documentos', p_storage_path, p_tamanho_bytes;
  if v_n = 0 then
    raise exception 'Arquivo não encontrado no Storage com o tamanho informado' using errcode = '22023', hint = 'ARQUIVO_NAO_ENCONTRADO';
  end if;

  select coalesce(max(d.revisao), 0) + 1 into v_rev from public.inventario_documentos d
   where d.inventario_id = p_inventario_id and d.tipo = p_tipo;
  update public.inventario_documentos set status = 'SUBSTITUIDO'
   where inventario_id = p_inventario_id and tipo = p_tipo and status = 'REGISTRADO';
  insert into public.inventario_documentos (
    inventario_id, tipo, revisao, storage_bucket, storage_path, tamanho_bytes, sha256,
    resultado_hash, gerador, storage_verificado_em)
  values (p_inventario_id, p_tipo, v_rev, 'inventario-documentos', p_storage_path, p_tamanho_bytes, p_sha256,
          p_resultado_hash, btrim(p_gerador), now())
  returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'DOCUMENTO_REGISTRADO',
    jsonb_build_object('documento_id', v_id, 'tipo', p_tipo, 'revisao', v_rev, 'sha256', p_sha256, 'gerador', btrim(p_gerador)));
  return jsonb_build_object('documento_id', v_id, 'revisao', v_rev, 'repetida', false);
end;
$$;

create or replace function public.confirmar_integridade_documento_inventario(
  p_documento_id uuid, p_sha256_recalculado text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.inventario_documentos%rowtype;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Integridade só pode ser confirmada pelo fluxo confiável' using errcode = '42501';
  end if;
  select * into v_d from public.inventario_documentos where id = p_documento_id for update;
  if not found then
    raise exception 'Documento inexistente' using errcode = 'P0002';
  end if;
  if v_d.integridade_confirmada_em is not null then
    return jsonb_build_object('confirmado', true, 'repetida', true);
  end if;
  if p_sha256_recalculado = v_d.sha256 then
    update public.inventario_documentos set integridade_confirmada_em = now() where id = p_documento_id;
    perform private.inventario_registrar_evento(v_d.inventario_id, 'DOCUMENTO_INTEGRIDADE_CONFIRMADA',
      jsonb_build_object('documento_id', p_documento_id, 'revisao', v_d.revisao));
    return jsonb_build_object('confirmado', true, 'repetida', false);
  end if;
  perform private.inventario_registrar_evento(v_d.inventario_id, 'DOCUMENTO_INTEGRIDADE_DIVERGENTE',
    jsonb_build_object('documento_id', p_documento_id, 'revisao', v_d.revisao));
  return jsonb_build_object('confirmado', false, 'repetida', false);
end;
$$;

-- =============================================================================
-- Decisão interna: aprovar / devolver / submeter revisão
-- =============================================================================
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
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if v_res.hash_resultado is distinct from v_d.resultado_hash then
    raise exception 'Documento não corresponde ao resultado congelado' using errcode = '55000';
  end if;
  return v_d;
end;
$$;
revoke all on function private.inventario_documento_decidivel(uuid, uuid) from public, anon, authenticated;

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
begin
  if not (select private.has_permission('inventario.aprovar')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para aprovar o inventário' using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status = 'APROVADO' then
    select * into v_ap from public.inventario_aprovacoes
     where inventario_id = p_inventario_id and decisao = 'APROVADO' and documento_id = p_documento_id;
    if found then
      return jsonb_build_object('status', 'APROVADO', 'repetida', true, 'aprovacao_id', v_ap.id);
    end if;
    raise exception 'Inventário já aprovado com outro documento' using errcode = '55000';
  end if;
  if v_inv.status <> 'FINALIZADO' then
    raise exception 'Só é possível aprovar inventário finalizado (atual: %)', v_inv.status using errcode = '55000';
  end if;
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
  update public.inventarios set status = 'APROVADO' where id = p_inventario_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'INVENTARIO_APROVADO', jsonb_build_object(
    'aprovacao_id', v_ap.id, 'documento_id', v_d.id, 'revisao', v_d.revisao, 'sha256', v_d.sha256,
    'politica', v_inv.politica_aprovacao, 'mesma_pessoa_finalizou', v_mesma));
  return jsonb_build_object('status', 'APROVADO', 'repetida', false, 'aprovacao_id', v_ap.id,
    'documento_revisao', v_d.revisao, 'documento_sha256', v_d.sha256,
    'natureza', 'APROVACAO_INTERNA_INVTEC');
end;
$$;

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
  if v_inv.status = 'DEVOLVIDO' then
    select * into v_ap from public.inventario_aprovacoes
     where inventario_id = p_inventario_id and decisao = 'DEVOLVIDO' and documento_id = p_documento_id;
    if found then
      return jsonb_build_object('status', 'DEVOLVIDO', 'repetida', true, 'aprovacao_id', v_ap.id);
    end if;
  end if;
  if v_inv.status <> 'FINALIZADO' then
    raise exception 'Só é possível devolver inventário finalizado (atual: %)', v_inv.status using errcode = '55000';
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
  update public.inventarios set status = 'DEVOLVIDO' where id = p_inventario_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'RELATORIO_DEVOLVIDO', jsonb_build_object(
    'aprovacao_id', v_ap.id, 'documento_id', v_d.id, 'revisao', v_d.revisao, 'observacao', btrim(p_observacao)));
  return jsonb_build_object('status', 'DEVOLVIDO', 'repetida', false, 'aprovacao_id', v_ap.id,
    'reabre_conferencia', false);
end;
$$;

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
-- Grants
-- =============================================================================
revoke all on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) from public, anon, authenticated;
grant execute on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) to service_role;
revoke all on function public.confirmar_integridade_documento_inventario(uuid, text) from public, anon, authenticated;
grant execute on function public.confirmar_integridade_documento_inventario(uuid, text) to service_role;
revoke all on function public.aprovar_inventario(uuid, uuid, text) from public, anon;
grant execute on function public.aprovar_inventario(uuid, uuid, text) to authenticated;
revoke all on function public.devolver_inventario(uuid, uuid, text) from public, anon;
grant execute on function public.devolver_inventario(uuid, uuid, text) to authenticated;
revoke all on function public.submeter_revisao_inventario(uuid) from public, anon;
grant execute on function public.submeter_revisao_inventario(uuid) to authenticated;
