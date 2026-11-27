-- InvTec — Inventário: ROLLBACK da migration 20261126100000_add_inventario_integridade_resultado.
--
-- NÃO destrutivo: não apaga nenhuma tabela, linha, campanha, resultado, documento, aprovação ou SELO. Remove só o que a
-- migration acrescentou em termos de lógica (4 triggers, 9 funções) e devolve ao corpo original (copiado byte a byte das
-- migrations de origem):
--   * private.inventario_documento_decidivel        <- 20261120110000_add_inventario_aprovacao.sql
--   * public.registrar_documento_inventario         <- 20261120110000_add_inventario_aprovacao.sql
--   * public.inventario_pode_registrar_documento    <- 20261125100000_add_inventario_documentos_fluxo.sql
--
-- A tabela public.inventario_resultado_selos PERMANECE (somente leitura, imutável, sem escrita para nenhum papel de
-- aplicação): é dado derivado e inerte sem os gatilhos. Reaplicar a migration reaproveita os selos já gravados e sela
-- (origem RETROATIVO) apenas os resultados criados enquanto a proteção esteve ausente e que ainda estejam íntegros.
-- NÃO devolve privilégios: a migration retirou escrita direta de service_role/anon/authenticated nas tabelas de
-- evidência, privilégio que em PRODUÇÃO nenhum desses papéis tinha (verificado em leitura antes da migration).
--
-- Reverta o APP antes de aplicar este rollback (um app novo sobre banco sem a verificação mostra "indisponível" e bloqueia).
-- Depois de aplicar o rollback, repita o BLOCO D de supabase/manual/inventario_integridade_resultado_checks.sql.
-- Testado em PostgreSQL local (aplicar → rollback → reaplicar), NÃO em produção.

begin;

drop trigger if exists trg_inv_resultado_itens_somente_finalizacao on public.inventario_resultado_itens;
drop trigger if exists trg_inv_resultados_somente_finalizacao on public.inventario_resultados;
drop trigger if exists trg_inv_resultados_selar on public.inventario_resultados;
drop trigger if exists trg_inv_selos_somente_valido on public.inventario_resultado_selos;

-- corpos originais -------------------------------------------------------------------------------------------------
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
revoke all on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) from public, anon, authenticated;
grant execute on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) to service_role;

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
  return jsonb_build_object('status', v.status, 'hash_resultado', r.hash_resultado, 'versao_escopo', r.versao_escopo,
                            'usuario_id', auth.uid());
end;
$$;
revoke all on function public.inventario_pode_registrar_documento(uuid) from public, anon;
grant execute on function public.inventario_pode_registrar_documento(uuid) to authenticated;

-- funções acrescentadas pela migration ----------------------------------------------------------------------------------
drop function if exists public.inventario_verificar_integridade_resultado(uuid);
drop function if exists private.inventario_integridade_falhas(uuid);
drop function if exists private.inventario_hash_recalculado(uuid);
drop function if exists private.inventario_hash_calcular(uuid, integer, jsonb);
drop function if exists private.inventario_resultado_itens_somente_na_finalizacao();
drop function if exists private.inventario_resultado_somente_na_finalizacao();
drop function if exists private.inventario_resultado_selar();
drop function if exists private.inventario_selo_somente_valido();
drop function if exists private.inventario_selo_calcular(uuid);

-- Conferência (deve listar ZERO linhas):
select 'RESTOU' as situacao, p.proname::text as objeto
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private')
   and p.proname in ('inventario_verificar_integridade_resultado', 'inventario_integridade_falhas', 'inventario_hash_recalculado',
                     'inventario_hash_calcular', 'inventario_resultado_itens_somente_na_finalizacao', 'inventario_resultado_somente_na_finalizacao',
                     'inventario_resultado_selar', 'inventario_selo_somente_valido', 'inventario_selo_calcular')
union all
select 'RESTOU', tgname::text from pg_trigger
 where tgname in ('trg_inv_resultado_itens_somente_finalizacao', 'trg_inv_resultados_somente_finalizacao', 'trg_inv_resultados_selar', 'trg_inv_selos_somente_valido')
union all
select 'RESTOU', 'bloco de integridade em ' || p.proname::text
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private')
   and p.proname in ('inventario_documento_decidivel', 'registrar_documento_inventario', 'inventario_pode_registrar_documento')
   and (pg_get_functiondef(p.oid) like '%INTEGRIDADE_RESULTADO_COMPROMETIDA%' or pg_get_functiondef(p.oid) like '%INTEGRIDADE_INDISPONIVEL%');

commit;
