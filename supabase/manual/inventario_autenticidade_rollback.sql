-- InvTec — Inventário: ROLLBACK da migration 20261127100000_add_inventario_autenticidade_documentos.
--
-- STATUS: PREPARADO LOCALMENTE e testado em PostgreSQL local isolado (aplicar -> rollback -> reaplicar). NÃO executado em produção.
--
-- NÃO destrutivo: preserva a tabela public.inventario_dossies (imutável, inerte sem os gatilhos), as colunas
-- inventario_documentos.natureza / dossie_sha256 e TODAS as linhas (campanhas, resultados, documentos, aprovações).
-- (a coluna inventario_documentos.texto_sha256 e a constraint de oficial ficam: preservam o que foi registrado)
-- Remove: gatilhos de dossiê/guard de documento oficial, as funções novas, e devolve ao corpo ANTERIOR (copiado byte a byte
-- das migrations de origem):
--   * private.inventario_documento_decidivel        <- 20261126100000_add_inventario_integridade_resultado.sql
--   * public.inventario_pode_registrar_documento    <- 20261126100000_add_inventario_integridade_resultado.sql
--   * public.registrar_documento_inventario         <- 20261126100000_add_inventario_integridade_resultado.sql
--   * private.inventario_documento_protege          <- 20261120110000_add_inventario_aprovacao.sql
--   * public.inventario_versoes_documentais         <- 20261121100000_add_inventario_aprovacao_revisoes.sql
--
-- ATENÇÃO: depois do rollback a aprovação volta a aceitar QUALQUER relatório registrado (sem natureza/dossiê): a vulnerabilidade de
-- autenticidade documentada em docs/inventario-autenticidade-documentos.md VOLTA. Reverta o APP e a EDGE FUNCTION antes.
-- A Edge Function nova NÃO funciona sem a migration (usa inventario_dossie_oficial); a antiga volta a registrar relatório via 7 args.

begin;

drop trigger if exists trg_inv_resultados_dossie on public.inventario_resultados;
drop trigger if exists trg_inv_dossies_somente_valido on public.inventario_dossies;
drop trigger if exists trg_inv_documentos_oficial_guard on public.inventario_documentos;

drop function if exists public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text);
drop function if exists public.inventario_dossie_oficial(uuid, text, text);
drop function if exists public.inventario_documento_json_oficial(uuid, integer);
drop function if exists public.inventario_documento_texto_oficial(uuid, text, integer, text);
drop function if exists private.inventario_documento_texto(uuid, text, integer, text);
drop function if exists private.inventario_documento_corpo(jsonb, text, text, integer, text);
drop function if exists private.inventario_fmt(jsonb);
drop function if exists private.inventario_documento_json_texto(uuid, integer);
drop function if exists private.inventario_resultado_dossie_gravar();
drop function if exists private.inventario_dossie_somente_valido();
drop function if exists private.inventario_documento_oficial_guard();
drop function if exists private.inventario_dossie_falhas(uuid);
drop function if exists private.inventario_dossie_montar(uuid);
drop function if exists private.inventario_dossie_sha(jsonb);
-- (private.inventario_ts / inventario_dia ficam: utilitários imutáveis sem efeito colateral)

-- corpos anteriores -------------------------------------------------------------------------------------------------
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
  -- NOVO: o conteúdo gravado precisa bater com o hash gravado (e com as cópias dele). Decisão apenas sobre
  -- dados que passam na verificação; sem exceção, sem parâmetro de contorno.
  v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): decisão recusada', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  return v_d;
end;
$$;
revoke all on function private.inventario_documento_decidivel(uuid, uuid) from public, anon, authenticated;

create or replace function public.inventario_pode_registrar_documento(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  r public.inventario_resultados%rowtype;
  v_falhas text[];
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para registrar documentos do inventário' using errcode = '42501';
  end if;
  select * into v from public.inventarios where id = p_inventario_id;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  if not found or v.status not in ('FINALIZADO', 'DEVOLVIDO', 'APROVADO') then
    raise exception 'Só há documento para inventário finalizado (atual: %)', v.status
      using errcode = '55000', hint = 'RESULTADO_NAO_CONGELADO';
  end if;
  -- NOVO: o resultado precisa estar íntegro ANTES de a Edge Function receber/gravar qualquer byte
  begin
    v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  exception when others then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end;
  if v_falhas is null then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): registro de documento recusado', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  return jsonb_build_object('status', v.status, 'hash_resultado', r.hash_resultado, 'versao_escopo', r.versao_escopo,
                            'usuario_id', auth.uid());
end;
$$;
revoke all on function public.inventario_pode_registrar_documento(uuid) from public, anon;
grant execute on function public.inventario_pode_registrar_documento(uuid) to authenticated;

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
  v_falhas text[];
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
  -- NOVO: parada dura no servidor, ANTES de qualquer retorno idempotente e de qualquer gravação. Não há parâmetro de
  -- contorno; vale para chamadas diretas à RPC (service_role) independentemente da Edge Function e do Flutter.
  begin
    v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  exception when others then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end;
  if v_falhas is null then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): registro de documento recusado', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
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
revoke all on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) from public, anon, authenticated;
grant execute on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) to service_role;

drop function if exists public.inventario_versoes_documentais(uuid, text);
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
revoke all on function public.inventario_versoes_documentais(uuid, text) from public, anon;
grant execute on function public.inventario_versoes_documentais(uuid, text) to authenticated;

commit;
