-- InvTec — Módulo de Inventário, FASE 6C.3: FLUXO CONFIÁVEL DE DOCUMENTOS.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Aditiva.
--
-- Apoia a Edge Function `inventario-registrar-documento` (supabase/functions/):
--   * bucket PRIVADO `inventario-documentos` (criado só se o Storage existir);
--   * o aplicativo (authenticated) NÃO escreve no bucket nem registra documentos:
--     só LÊ arquivos de documentos já registrados E com integridade confirmada,
--     e apenas com `inventario.view` — sem INSERT/UPDATE/DELETE para clientes, de
--     modo que NENHUM arquivo definitivo pode ser substituído em silêncio;
--   * a Edge Function usa o JWT do usuário para perguntar a esta migração se ele
--     pode registrar (`inventario_pode_registrar_documento`), e service_role só
--     DENTRO da função (nunca no aplicativo) para gravar o objeto, calcular o
--     SHA-256 e chamar registrar_/confirmar_ (Fase 5).

-- =============================================================================
-- 1. Autorização do solicitante (chamada com o JWT do usuário)
-- =============================================================================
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

-- caminho de um documento registrado (somente com integridade confirmada)
create or replace function public.inventario_documento_caminho(p_documento_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d public.inventario_documentos%rowtype;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver documentos' using errcode = '42501';
  end if;
  select * into d from public.inventario_documentos where id = p_documento_id;
  if not found then
    raise exception 'Documento inexistente' using errcode = 'P0002';
  end if;
  if d.integridade_confirmada_em is null then
    raise exception 'Integridade do documento ainda não confirmada: download bloqueado' using errcode = '55000', hint = 'INTEGRIDADE_NAO_CONFIRMADA';
  end if;
  return jsonb_build_object('bucket', d.storage_bucket, 'path', d.storage_path, 'sha256', d.sha256, 'tamanho_bytes', d.tamanho_bytes,
                            'tipo', d.tipo, 'revisao', d.revisao);
end;
$$;

revoke all on function public.inventario_pode_registrar_documento(uuid) from public, anon;
grant execute on function public.inventario_pode_registrar_documento(uuid) to authenticated;
revoke all on function public.inventario_documento_caminho(uuid) from public, anon;
grant execute on function public.inventario_documento_caminho(uuid) to authenticated;

-- =============================================================================
-- 2. Storage: bucket privado + leitura controlada (idempotente)
-- =============================================================================
create or replace function private.inventario_documento_leitura_permitida(p_nome text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select (select private.has_permission('inventario.view'))
     and exists (select 1 from public.inventario_documentos d
                  where d.storage_bucket = 'inventario-documentos' and d.storage_path = p_nome
                    and d.integridade_confirmada_em is not null);
$$;
revoke all on function private.inventario_documento_leitura_permitida(text) from public, anon, authenticated;
grant execute on function private.inventario_documento_leitura_permitida(text) to authenticated;

create or replace function private.inventario_configurar_storage_documentos()
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regclass('storage.buckets') is null or to_regclass('storage.objects') is null then
    return 'STORAGE_AUSENTE';
  end if;
  execute $q$
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('inventario-documentos', 'inventario-documentos', false, 209715200,
            array['application/pdf', 'application/json', 'text/plain', 'text/csv'])
    on conflict (id) do update set public = false, file_size_limit = 209715200,
      allowed_mime_types = array['application/pdf', 'application/json', 'text/plain', 'text/csv']
  $q$;
  execute 'drop policy if exists inventario_documentos_select on storage.objects';
  -- Só SELECT para clientes: sem INSERT/UPDATE/DELETE, nenhum arquivo definitivo
  -- pode ser enviado, trocado ou apagado pelo aplicativo.
  execute $q$
    create policy inventario_documentos_select on storage.objects for select to authenticated
    using (bucket_id = 'inventario-documentos' and private.inventario_documento_leitura_permitida(name))
  $q$;
  return 'CONFIGURADO';
end;
$$;
revoke all on function private.inventario_configurar_storage_documentos() from public, anon, authenticated;
select private.inventario_configurar_storage_documentos();
