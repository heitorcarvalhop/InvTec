-- InvTec — Módulo de Inventário, FASE 6C.1: EVIDÊNCIAS FOTOGRÁFICAS (banco + Storage).
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. NÃO validada contra um
-- Supabase/Storage reais (só contra PostgreSQL local com um schema "storage" de
-- FIXTURE nos testes). Aditiva: não altera migrations anteriores.
--
-- Modelo:
--   * Bucket PRIVADO `inventario-evidencias` (nunca público). Caminho DETERMINÍSTICO
--     `<inventario_id>/<leitura_id>/<evidencia_id>.<ext>` — conhecer o caminho NÃO dá
--     acesso: INSERT/SELECT em storage.objects passam por policies que checam usuário,
--     campanha, leitura e permissão efetiva; não há UPDATE/DELETE para o cliente.
--   * A foto só vira evidência (`REGISTRADA`) por RPC do próprio usuário DONO da
--     leitura, que confere no Storage a existência do objeto, tamanho e tipo.
--     O SHA-256 é o DECLARADO pelo aparelho (guardado para conferência futura);
--     `integridade_verificada_em` só é preenchido por verificação confiável
--     (service_role) — "cumprida" para a política exige registro confirmado pelo
--     servidor; verificação de bytes no backend é etapa à parte.
--   * Políticas de fotos (OBRIGATORIAS_TODOS / OBRIGATORIAS_SITUACAO_PROBLEMATICA)
--     passam a ser aceitas SE o Storage e o bucket existirem
--     (private.inventario_fotos_suportadas()). Exigência por patrimônio ÚNICO
--     encontrado; a ausência pode ser JUSTIFICADA (revisão ADMIN/GESTOR). Evidência
--     pendente ou justificativa em revisão bloqueiam a finalização normal.
--   * Evidência de leitura ANULADA ou recebida após a finalização é preservada,
--     mas não conta para a exigência.

-- =============================================================================
-- 1. Tabelas
-- =============================================================================
create table public.inventario_evidencias (
  id uuid primary key,                                   -- gerado no aparelho (idempotência)
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  leitura_id uuid not null references public.inventario_leituras (id) on delete restrict,
  sessao_id uuid not null references public.inventario_sessoes (id) on delete restrict,
  user_id uuid not null references public.profiles (id) on delete restrict,
  tipo text not null,
  storage_bucket text not null default 'inventario-evidencias',
  storage_path text not null,
  mime text not null,
  tamanho_bytes bigint not null,
  sha256_declarado text not null,
  observacao text,
  posterior boolean not null default false,              -- recebida após a finalização: não conta
  status text not null default 'REGISTRADA',
  integridade_verificada_em timestamptz,                 -- só por verificação confiável
  registrada_em timestamptz not null default now(),
  constraint inventario_evidencias_tipo check (tipo in ('ETIQUETA', 'EQUIPAMENTO', 'DANO', 'OUTRA')),
  constraint inventario_evidencias_mime check (mime in ('image/jpeg', 'image/png', 'image/webp')),
  constraint inventario_evidencias_tamanho check (tamanho_bytes > 0 and tamanho_bytes <= 8388608),
  constraint inventario_evidencias_sha check (sha256_declarado ~ '^[0-9a-f]{64}$'),
  constraint inventario_evidencias_status check (status in ('REGISTRADA')),
  constraint inventario_evidencias_bucket check (storage_bucket = 'inventario-evidencias'),
  unique (storage_bucket, storage_path)
);
create index inventario_evidencias_leitura_idx on public.inventario_evidencias (leitura_id);
create index inventario_evidencias_inv_idx on public.inventario_evidencias (inventario_id, registrada_em);

create table public.inventario_evidencia_excecoes (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  leitura_id uuid not null references public.inventario_leituras (id) on delete restrict,
  user_id uuid not null references public.profiles (id) on delete restrict,
  justificativa text not null,
  status text not null default 'PENDENTE_REVISAO',
  criada_em timestamptz not null default now(),
  revisada_por uuid references public.profiles (id) on delete restrict,
  revisada_em timestamptz,
  observacao_revisao text,
  constraint inventario_evidencia_excecoes_just check (char_length(btrim(justificativa)) >= 10),
  constraint inventario_evidencia_excecoes_status check (status in ('PENDENTE_REVISAO', 'ACEITA', 'REJEITADA')),
  unique (leitura_id)
);

create trigger trg_inv_evidencias_imutavel before update or delete on public.inventario_evidencias
  for each row execute function private.inventario_bloquear_alteracao();

create or replace function private.inventario_excecao_evid_protege()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'exceção de evidência é imutável (delete bloqueado)' using errcode = '42501';
  end if;
  if new.id is distinct from old.id or new.inventario_id is distinct from old.inventario_id
     or new.leitura_id is distinct from old.leitura_id or new.user_id is distinct from old.user_id
     or new.justificativa is distinct from old.justificativa or new.criada_em is distinct from old.criada_em then
    raise exception 'exceção de evidência só muda de status por revisão' using errcode = '42501';
  end if;
  return new;
end;
$$;
create trigger trg_inv_excecao_evid_protege before update or delete on public.inventario_evidencia_excecoes
  for each row execute function private.inventario_excecao_evid_protege();

alter table public.inventario_evidencias enable row level security;
alter table public.inventario_evidencia_excecoes enable row level security;
create policy inventario_evidencias_select on public.inventario_evidencias
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_evidencia_excecoes_select on public.inventario_evidencia_excecoes
  for select to authenticated using ((select private.has_permission('inventario.view')));
revoke all on table public.inventario_evidencias, public.inventario_evidencia_excecoes from public, anon, authenticated;
grant select on table public.inventario_evidencias, public.inventario_evidencia_excecoes to authenticated;

-- =============================================================================
-- 2. Storage: suporte, bucket privado e policies (idempotente; só se existir Storage)
-- =============================================================================
create or replace function private.inventario_fotos_suportadas()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v boolean := false;
begin
  if to_regclass('storage.buckets') is null or to_regclass('storage.objects') is null then
    return false;
  end if;
  execute 'select exists (select 1 from storage.buckets b where b.id = $1 and b.public is not true)'
    into v using 'inventario-evidencias';
  return coalesce(v, false);
end;
$$;
revoke all on function private.inventario_fotos_suportadas() from public, anon, authenticated;

-- O cliente só envia objetos cujo caminho é <inventario>/<leitura>/<arquivo> de uma
-- leitura SUA, em campanha ativa onde ele pode conferir.
create or replace function private.inventario_evidencia_upload_permitido(p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_inv uuid;
  v_leit uuid;
  v_partes text[] := string_to_array(p_name, '/');
begin
  if array_length(v_partes, 1) <> 3 then return false; end if;
  begin
    v_inv := v_partes[1]::uuid;
    v_leit := v_partes[2]::uuid;
  exception when others then
    return false;
  end;
  return exists (
    select 1 from public.inventario_leituras l
    join public.inventarios i on i.id = l.inventario_id
    where l.id = v_leit and l.inventario_id = v_inv and l.user_id = auth.uid()
      and i.status in ('EM_ANDAMENTO', 'EM_CONSOLIDACAO', 'SUSPENSO')
  ) and private.inventario_pode_conferir(v_inv);
end;
$$;
revoke all on function private.inventario_evidencia_upload_permitido(text) from public, anon, authenticated;
grant execute on function private.inventario_evidencia_upload_permitido(text) to authenticated;

create or replace function private.inventario_evidencia_leitura_permitida(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_permission('inventario.view')
     and exists (select 1 from public.inventario_evidencias e
                  where e.storage_bucket = 'inventario-evidencias' and e.storage_path = p_name);
$$;
revoke all on function private.inventario_evidencia_leitura_permitida(text) from public, anon, authenticated;
grant execute on function private.inventario_evidencia_leitura_permitida(text) to authenticated;

create or replace function private.inventario_configurar_storage()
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
    values ('inventario-evidencias', 'inventario-evidencias', false, 8388608,
            array['image/jpeg', 'image/png', 'image/webp'])
    on conflict (id) do update set public = false, file_size_limit = 8388608,
      allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp']
  $q$;
  execute 'drop policy if exists inventario_evidencias_insert on storage.objects';
  execute 'drop policy if exists inventario_evidencias_select on storage.objects';
  execute $q$
    create policy inventario_evidencias_insert on storage.objects for insert to authenticated
    with check (bucket_id = 'inventario-evidencias' and private.inventario_evidencia_upload_permitido(name))
  $q$;
  execute $q$
    create policy inventario_evidencias_select on storage.objects for select to authenticated
    using (bucket_id = 'inventario-evidencias' and private.inventario_evidencia_leitura_permitida(name))
  $q$;
  return 'CONFIGURADO';
end;
$$;
revoke all on function private.inventario_configurar_storage() from public, anon, authenticated;
select private.inventario_configurar_storage();

-- =============================================================================
-- 3. RPC — registrar evidência (idempotente; dono da leitura)
-- =============================================================================
create or replace function public.registrar_evidencia_inventario(
  p_id uuid, p_leitura_id uuid, p_tipo text, p_mime text, p_tamanho_bytes bigint,
  p_sha256 text, p_observacao text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_l public.inventario_leituras%rowtype;
  v_inv public.inventarios%rowtype;
  v_ex public.inventario_evidencias%rowtype;
  v_path text;
  v_ext text;
  v_n integer;
  v_posterior boolean;
begin
  if not (select private.has_permission('inventario.conferir')) then
    raise exception 'Sem permissão para registrar evidências' using errcode = '42501';
  end if;
  if p_id is null or p_tipo not in ('ETIQUETA', 'EQUIPAMENTO', 'DANO', 'OUTRA')
     or p_mime not in ('image/jpeg', 'image/png', 'image/webp')
     or coalesce(p_tamanho_bytes, 0) <= 0 or p_tamanho_bytes > 8388608
     or p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'Dados da evidência inválidos (tipo, formato, tamanho ou hash)' using errcode = '22023';
  end if;
  select * into v_l from public.inventario_leituras where id = p_leitura_id;
  if not found then
    raise exception 'Leitura inexistente' using errcode = 'P0002';
  end if;
  if v_l.user_id <> auth.uid() then
    raise exception 'A evidência só pode ser registrada por quem fez a leitura' using errcode = '42501';
  end if;
  v_ext := case p_mime when 'image/jpeg' then 'jpg' when 'image/png' then 'png' else 'webp' end;
  v_path := v_l.inventario_id::text || '/' || p_leitura_id::text || '/' || p_id::text || '.' || v_ext;

  select * into v_ex from public.inventario_evidencias where id = p_id;
  if found then
    if v_ex.leitura_id = p_leitura_id and v_ex.sha256_declarado = p_sha256 then
      return jsonb_build_object('evidencia_id', p_id, 'status', v_ex.status, 'repetida', true);
    end if;
    raise exception 'Identificador de evidência já utilizado' using errcode = '23505';
  end if;

  select * into v_inv from public.inventarios where id = v_l.inventario_id for share;
  if v_inv.status = 'SUSPENSO' then
    raise exception 'Inventário suspenso: mantenha a evidência no dispositivo e envie depois'
      using errcode = '55000', hint = 'INVENTARIO_SUSPENSO';
  end if;
  if exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = p_leitura_id) then
    raise exception 'Leitura anulada: não recebe novas evidências' using errcode = '55000';
  end if;
  select count(*) into v_n from public.inventario_evidencias e where e.leitura_id = p_leitura_id;
  if v_n >= 5 then
    raise exception 'Limite de 5 evidências por leitura atingido' using errcode = '55000', hint = 'LIMITE_EVIDENCIAS';
  end if;

  -- o objeto precisa EXISTIR no Storage, com o tamanho e o tipo informados
  if to_regclass('storage.objects') is null then
    raise exception 'Storage indisponível' using errcode = '55000', hint = 'STORAGE_INDISPONIVEL';
  end if;
  execute 'select count(*) from storage.objects o where o.bucket_id = $1 and o.name = $2
           and (o.metadata ->> ''size'')::bigint = $3 and coalesce(o.metadata ->> ''mimetype'', $4) = $4'
    into v_n using 'inventario-evidencias', v_path, p_tamanho_bytes, p_mime;
  if v_n = 0 then
    raise exception 'Arquivo não encontrado no Storage com o tamanho e o tipo informados'
      using errcode = '22023', hint = 'ARQUIVO_NAO_ENCONTRADO';
  end if;

  v_posterior := v_inv.status in ('FINALIZADO', 'APROVADO', 'DEVOLVIDO', 'CANCELADO');
  insert into public.inventario_evidencias (
    id, inventario_id, leitura_id, sessao_id, user_id, tipo, storage_path, mime, tamanho_bytes,
    sha256_declarado, observacao, posterior)
  values (p_id, v_l.inventario_id, p_leitura_id, v_l.sessao_id, auth.uid(), p_tipo, v_path, p_mime,
          p_tamanho_bytes, p_sha256, nullif(btrim(coalesce(p_observacao, '')), ''), v_posterior);
  return jsonb_build_object('evidencia_id', p_id, 'status', 'REGISTRADA', 'repetida', false,
                            'posterior', v_posterior, 'storage_path', v_path);
end;
$$;

-- =============================================================================
-- 4. Exigência de evidência por patrimônio ÚNICO encontrado
-- =============================================================================
create or replace function private.inventario_exigencias_evidencia(p_inventario_id uuid)
returns table (patrimonio_id uuid, leitura_id uuid, motivo text, tem_evidencia boolean, excecao_status text)
language sql
stable
security definer
set search_path = ''
as $$
  select v.patrimonio_id, en.ultima_leitura_id,
         case when i.politica_fotos = 'OBRIGATORIAS_TODOS' then 'POLITICA_TODOS'
              when v.com_divergencia then 'DIVERGENCIA'
              else 'CONSERVACAO_PROBLEMATICA' end,
         exists (select 1 from public.inventario_evidencias e
                  join public.inventario_leituras l2 on l2.id = e.leitura_id
                 where e.inventario_id = v.inventario_id and l2.patrimonio_id = v.patrimonio_id
                   and not e.posterior
                   and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l2.id)),
         (select x.status from public.inventario_evidencia_excecoes x
            join public.inventario_leituras l3 on l3.id = x.leitura_id
           where x.inventario_id = v.inventario_id and l3.patrimonio_id = v.patrimonio_id
             and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l3.id)
           order by (x.status = 'ACEITA') desc, x.criada_em desc limit 1)
    from private.v_inventario_encontrados_vigentes v
    join public.inventarios i on i.id = v.inventario_id
    join public.inventario_encontrados en on en.inventario_id = v.inventario_id and en.patrimonio_id = v.patrimonio_id
    join public.inventario_leituras l on l.id = en.ultima_leitura_id
   where v.inventario_id = p_inventario_id
     and i.politica_fotos <> 'OPCIONAIS'
     and (i.politica_fotos = 'OBRIGATORIAS_TODOS' or v.com_divergencia
          or l.estado_conservacao in ('RUIM', 'POSSIVELMENTE_INSERVIVEL'));
$$;
revoke all on function private.inventario_exigencias_evidencia(uuid) from public, anon, authenticated;

create or replace function private.inventario_pendencias_evidencia(p_inventario_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'evidencias_exigidas', count(*),
    'evidencias_cumpridas', count(*) filter (where tem_evidencia),
    'evidencias_pendentes', count(*) filter (where not tem_evidencia and coalesce(excecao_status, '') not in ('ACEITA', 'PENDENTE_REVISAO')),
    'excecoes_evidencia_em_revisao', count(*) filter (where not tem_evidencia and excecao_status = 'PENDENTE_REVISAO'),
    'excecoes_evidencia_aceitas', count(*) filter (where not tem_evidencia and excecao_status = 'ACEITA'))
  from private.inventario_exigencias_evidencia(p_inventario_id);
$$;
revoke all on function private.inventario_pendencias_evidencia(uuid) from public, anon, authenticated;

create or replace function public.inventario_listar_exigencias_evidencia(
  p_inventario_id uuid, p_apenas_pendentes boolean default true)
returns table (patrimonio_id uuid, leitura_id uuid, numero_patrimonio text, motivo text,
               tem_evidencia boolean, excecao_status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  return query
  select x.patrimonio_id, x.leitura_id, f.numero_patrimonio, x.motivo, x.tem_evidencia, x.excecao_status
    from private.inventario_exigencias_evidencia(p_inventario_id) x
    left join public.inventario_fotografia_itens f on f.inventario_id = p_inventario_id and f.patrimonio_id = x.patrimonio_id
   where not coalesce(p_apenas_pendentes, true) or (not x.tem_evidencia and coalesce(x.excecao_status, '') <> 'ACEITA')
   order by f.numero_patrimonio, x.patrimonio_id
   limit 500;
end;
$$;

-- =============================================================================
-- 5. Justificativa de ausência de foto + revisão administrativa
-- =============================================================================
create or replace function public.justificar_ausencia_evidencia(p_leitura_id uuid, p_justificativa text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_l public.inventario_leituras%rowtype;
  v_pol text;
  v_id uuid;
begin
  if not (select private.has_permission('inventario.conferir')) then
    raise exception 'Sem permissão para justificar' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
    raise exception 'Justificativa obrigatória (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  select * into v_l from public.inventario_leituras where id = p_leitura_id;
  if not found then
    raise exception 'Leitura inexistente' using errcode = 'P0002';
  end if;
  if v_l.user_id <> auth.uid() then
    raise exception 'Só quem fez a leitura pode justificar a ausência da foto' using errcode = '42501';
  end if;
  select i.politica_fotos into v_pol from public.inventarios i where i.id = v_l.inventario_id for share;
  if v_pol = 'OPCIONAIS' then
    raise exception 'A campanha não exige fotografias' using errcode = '55000';
  end if;
  if v_l.aceite <> 'CONTABILIZAVEL' then
    raise exception 'Leitura recebida após o encerramento: não se aplica' using errcode = '55000';
  end if;
  insert into public.inventario_evidencia_excecoes (inventario_id, leitura_id, user_id, justificativa)
  values (v_l.inventario_id, p_leitura_id, auth.uid(), btrim(p_justificativa))
  on conflict (leitura_id) do nothing
  returning id into v_id;
  if v_id is null then
    return jsonb_build_object('repetida', true);
  end if;
  perform private.inventario_registrar_evento(v_l.inventario_id, 'EVIDENCIA_AUSENCIA_JUSTIFICADA',
    jsonb_build_object('leitura_id', p_leitura_id, 'excecao_id', v_id));
  return jsonb_build_object('excecao_id', v_id, 'status', 'PENDENTE_REVISAO', 'repetida', false);
end;
$$;

create or replace function public.revisar_excecao_evidencia(p_excecao_id uuid, p_decisao text, p_observacao text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_x public.inventario_evidencia_excecoes%rowtype;
  v_status text;
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para revisar justificativas' using errcode = '42501';
  end if;
  if p_decisao not in ('ACEITA', 'REJEITADA') or char_length(btrim(coalesce(p_observacao, ''))) < 5 then
    raise exception 'Decisão inválida ou observação curta' using errcode = '22023';
  end if;
  select * into v_x from public.inventario_evidencia_excecoes where id = p_excecao_id for update;
  if not found then
    raise exception 'Justificativa inexistente' using errcode = 'P0002';
  end if;
  select i.status into v_status from public.inventarios i where i.id = v_x.inventario_id for share;
  if v_status in ('FINALIZADO', 'APROVADO', 'DEVOLVIDO', 'CANCELADO') then
    raise exception 'Resultados congelados' using errcode = '55000', hint = 'RESULTADO_CONGELADO';
  end if;
  update public.inventario_evidencia_excecoes
     set status = p_decisao, revisada_por = auth.uid(), revisada_em = now(), observacao_revisao = btrim(p_observacao)
   where id = p_excecao_id;
  perform private.inventario_registrar_evento(v_x.inventario_id, 'EVIDENCIA_JUSTIFICATIVA_REVISADA',
    jsonb_build_object('excecao_id', p_excecao_id, 'decisao', p_decisao));
  return jsonb_build_object('excecao_id', p_excecao_id, 'status', p_decisao);
end;
$$;

-- =============================================================================
-- 6. Listagem de evidências (metadados; o arquivo é lido pelo Storage sob RLS)
-- =============================================================================
create or replace function public.inventario_listar_evidencias(
  p_inventario_id uuid, p_leitura_id uuid default null, p_incluir_anuladas boolean default false)
returns table (id uuid, leitura_id uuid, sessao_id uuid, user_id uuid, tipo text, storage_path text,
               mime text, tamanho_bytes bigint, observacao text, posterior boolean, registrada_em timestamptz,
               leitura_anulada boolean, tombamento_lido text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  return query
  select e.id, e.leitura_id, e.sessao_id, e.user_id, e.tipo, e.storage_path, e.mime, e.tamanho_bytes,
         e.observacao, e.posterior, e.registrada_em,
         exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = e.leitura_id),
         l.tombamento_lido
    from public.inventario_evidencias e
    join public.inventario_leituras l on l.id = e.leitura_id
   where e.inventario_id = p_inventario_id
     and (p_leitura_id is null or e.leitura_id = p_leitura_id)
     and (coalesce(p_incluir_anuladas, false)
          or not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = e.leitura_id))
   order by e.registrada_em, e.id
   limit 2000;
end;
$$;

-- =============================================================================
-- 7. Pendências de evidência na prontidão e na finalização
-- =============================================================================
create or replace function private.inventario_pendencias(p_inventario_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'sessoes_abertas', (select count(*) from public.inventario_sessoes s where s.inventario_id = p_inventario_id and s.status = 'ABERTA'),
    'sessoes_abertas_ids', coalesce((select jsonb_agg(s.id order by s.iniciada_em) from public.inventario_sessoes s
                                      where s.inventario_id = p_inventario_id and s.status = 'ABERTA'), '[]'::jsonb),
    'sessoes_com_pendencia_declarada', (select count(*) from public.inventario_sessoes s
                                         where s.inventario_id = p_inventario_id and s.pendentes_declarados > 0),
    'sessoes_com_pendencia_declarada_ids', coalesce((select jsonb_agg(s.id) from public.inventario_sessoes s
                                         where s.inventario_id = p_inventario_id and s.pendentes_declarados > 0), '[]'::jsonb),
    'leituras_pendentes_declaradas', coalesce((select sum(s.pendentes_declarados) from public.inventario_sessoes s
                                         where s.inventario_id = p_inventario_id), 0),
    'divergencias_pendentes_revisao', (select count(*) from public.inventario_divergencias d
        where d.inventario_id = p_inventario_id and d.status = 'PENDENTE'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)),
    'divergencias_em_analise', (select count(*) from public.inventario_divergencias d
        where d.inventario_id = p_inventario_id and d.status = 'ENCAMINHADA'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id))) || private.inventario_pendencias_evidencia(p_inventario_id);
$$;
create or replace function public.inventario_prontidao_finalizacao(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_p jsonb;
  v_motivos jsonb := '[]'::jsonb;
  v_ind jsonb;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  v_p := private.inventario_pendencias(p_inventario_id);
  v_ind := public.inventario_indicadores(p_inventario_id);
  if v_inv.status <> 'EM_CONSOLIDACAO' then
    v_motivos := v_motivos || to_jsonb('INVENTARIO_NAO_ESTA_EM_CONSOLIDACAO'::text);
  end if;
  if (v_p ->> 'sessoes_abertas')::int > 0 then v_motivos := v_motivos || to_jsonb('SESSOES_ABERTAS'::text); end if;
  if (v_p ->> 'sessoes_com_pendencia_declarada')::int > 0 then v_motivos := v_motivos || to_jsonb('ENVIOS_PENDENTES_DECLARADOS'::text); end if;
  if (v_p ->> 'divergencias_pendentes_revisao')::int > 0 then v_motivos := v_motivos || to_jsonb('DIVERGENCIAS_PENDENTES_REVISAO'::text); end if;
  if (v_p ->> 'evidencias_pendentes')::int > 0 or (v_p ->> 'excecoes_evidencia_em_revisao')::int > 0 then
    v_motivos := v_motivos || to_jsonb('EVIDENCIAS_PENDENTES'::text);
  end if;
  if v_inv.politica_fotos <> 'OPCIONAIS' and not private.inventario_fotos_suportadas() then
    v_motivos := v_motivos || to_jsonb('EVIDENCIA_FOTOGRAFICA_INDISPONIVEL'::text);
  end if;
  return jsonb_build_object(
    'inventario_id', p_inventario_id, 'status', v_inv.status, 'versao_escopo', v_inv.versao_escopo_atual,
    'pode_finalizar_normal', jsonb_array_length(v_motivos) = 0,
    'motivos_bloqueio', v_motivos,
    'pendencias', v_p,
    'previstos', v_ind -> 'previstos', 'encontrados_unicos', v_ind -> 'encontrados_unicos',
    'nao_encontrados_ate_agora', v_ind -> 'pendentes_conferencia',
    'sincronizacao_dispositivos_verificavel', false,
    'aviso_sincronizacao', 'O servidor conhece apenas o que foi enviado. A ausência de pendências no banco não comprova que todos os dispositivos estejam sincronizados.');
end;
$$;
create or replace function public.finalizar_inventario(
  p_inventario_id uuid, p_excepcional boolean default false,
  p_justificativa text default null, p_ressalvas text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_pend jsonb;
  v_bloqueada boolean;
  v_ind jsonb;
  v_hash text;
  v_itens text;
  v_lib integer;
  v_enc integer;
  v_tab text;
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR'))
     or not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para finalizar o inventário' using errcode = '42501';
  end if;
  p_excepcional := coalesce(p_excepcional, false);
  if p_excepcional and not (select private.has_perfil('ADMIN')) then
    raise exception 'Somente ADMIN pode finalizar excepcionalmente' using errcode = '42501';
  end if;
  if p_excepcional and char_length(btrim(coalesce(p_justificativa, ''))) < 20 then
    raise exception 'Finalização excepcional exige justificativa (mínimo 20 caracteres)' using errcode = '22023';
  end if;

  -- serializa com envio de leituras (FOR SHARE) e com qualquer outra transição
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;

  if v_inv.status in ('FINALIZADO', 'APROVADO', 'DEVOLVIDO') then   -- idempotência
    select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
    return jsonb_build_object('status', v_inv.status, 'repetida', true, 'tipo_finalizacao', v_res.tipo_finalizacao,
      'finalizado_por', v_res.finalizado_por, 'finalizado_em', v_res.finalizado_em,
      'versao_escopo', v_res.versao_escopo, 'hash_resultado', v_res.hash_resultado);
  end if;
  if v_inv.status <> 'EM_CONSOLIDACAO' then
    raise exception 'Inicie a consolidação antes de finalizar (estado atual: %)', v_inv.status using errcode = '55000';
  end if;
  if v_inv.politica_fotos <> 'OPCIONAIS' and not private.inventario_fotos_suportadas() then
    raise exception 'Evidências fotográficas exigidas pela campanha não podem ser verificadas (armazenamento inexistente)'
      using errcode = '55000', hint = 'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL';
  end if;

  -- Estatísticas ANTES das consultas pesadas, mas SÓ quando estiverem defasadas: logo após cargas em massa
  -- (escopo de ~11 mil bens) o planejador sem estatísticas escolhia um plano ruim (6 a 8 s para 11.450 itens,
  -- acima do statement_timeout padrão do Supabase para `authenticated`; com estatísticas: ~0,15 s). Em operação
  -- normal o autovacuum já analisou e NENHUM ANALYZE é executado (critério: modificações desde o último
  -- analyze > max(500, 10 % das linhas vivas)).
  for v_tab in select unnest(array['inventario_escopo_itens', 'inventario_leituras', 'inventario_encontrados']) loop
    if exists (select 1 from pg_stat_user_tables st
                where st.schemaname = 'public' and st.relname = v_tab
                  and st.n_mod_since_analyze > greatest(500, 0.1 * st.n_live_tup)) then
      execute format('analyze public.%I', v_tab);
    end if;
  end loop;

  v_pend := private.inventario_pendencias(p_inventario_id);
  v_bloqueada := (v_pend ->> 'sessoes_abertas')::int > 0
              or (v_pend ->> 'sessoes_com_pendencia_declarada')::int > 0
              or (v_pend ->> 'divergencias_pendentes_revisao')::int > 0
              or (v_pend ->> 'evidencias_pendentes')::int > 0
              or (v_pend ->> 'excecoes_evidencia_em_revisao')::int > 0;
  if v_bloqueada and not p_excepcional then
    raise exception 'Finalização normal bloqueada: % sessão(ões) aberta(s), % com envio pendente declarado, % divergência(s) pendente(s) de revisão, % evidência(s) fotográfica(s) pendente(s)',
      v_pend ->> 'sessoes_abertas', v_pend ->> 'sessoes_com_pendencia_declarada', v_pend ->> 'divergencias_pendentes_revisao',
      (v_pend ->> 'evidencias_pendentes')::int + (v_pend ->> 'excecoes_evidencia_em_revisao')::int
      using errcode = '55000', hint = 'FINALIZACAO_NORMAL_BLOQUEADA';
  end if;
  if p_excepcional and not v_bloqueada then
    raise exception 'Não há pendências: use a finalização normal' using errcode = '22023';
  end if;

  -- encerra as sessões ainda abertas (o que elas enviarem depois é evidência posterior)
  update public.inventario_sessoes
     set status = 'ENCERRADA', encerrada_em = greatest(now(), iniciada_em),
         observacao_encerramento = 'Encerrada automaticamente na finalização do inventário'
   where inventario_id = p_inventario_id and status = 'ABERTA';
  get diagnostics v_enc = row_count;

  v_ind := public.inventario_indicadores(p_inventario_id);

  insert into public.inventario_resultado_itens (
    inventario_id, patrimonio_id, versao_escopo, resultado_final, qtd_conferencias, primeira_lido_em,
    ultima_lido_em, ultima_leitura_id, setor_observado_id, localizacao_observada_id, estado_conservacao)
  select p_inventario_id, e.patrimonio_id, v_inv.versao_escopo_atual,
         case when v.patrimonio_id is null then 'NAO_ENCONTRADO'
              when v.com_divergencia then 'ENCONTRADO_COM_DIVERGENCIA'
              else 'ENCONTRADO_SEM_DIVERGENCIA' end,
         coalesce(v.qtd_conferencias, 0), v.primeira_lido_em, v.ultima_lido_em,
         case when v.patrimonio_id is not null then en.ultima_leitura_id end,
         case when v.patrimonio_id is not null then en.setor_observado_id end,
         case when v.patrimonio_id is not null then en.localizacao_observada_id end,
         l.estado_conservacao
    from public.inventario_escopo_itens e
    left join private.v_inventario_encontrados_vigentes v
      on v.inventario_id = e.inventario_id and v.patrimonio_id = e.patrimonio_id
    left join public.inventario_encontrados en
      on en.inventario_id = e.inventario_id and en.patrimonio_id = e.patrimonio_id and v.patrimonio_id is not null
    left join public.inventario_leituras l on l.id = en.ultima_leitura_id
   where e.inventario_id = p_inventario_id and e.versao_saida is null;

  select string_agg(ri.patrimonio_id::text || '|' || ri.resultado_final || '|' || ri.qtd_conferencias
                    || '|' || coalesce(ri.ultima_leitura_id::text, ''), ';' order by ri.patrimonio_id)
    into v_itens from public.inventario_resultado_itens ri where ri.inventario_id = p_inventario_id;
  v_hash := encode(sha256(convert_to(
    p_inventario_id::text || '|v' || v_inv.versao_escopo_atual || '|' || v_ind::text || '|' || coalesce(v_itens, ''), 'UTF8')), 'hex');

  -- libera SOMENTE os bloqueios desta campanha
  update public.inventario_bloqueios
     set ativo = false, suspenso_por = auth.uid(), suspenso_em = now(),
         motivo_suspensao = 'Finalização do inventário'
   where inventario_id = p_inventario_id and ativo;
  get diagnostics v_lib = row_count;

  insert into public.inventario_resultados (
    inventario_id, versao_escopo, tipo_finalizacao, finalizado_por, justificativa, ressalvas,
    pendencias_na_finalizacao, indicadores, bloqueios_liberados, sessoes_encerradas_na_finalizacao, hash_resultado)
  values (p_inventario_id, v_inv.versao_escopo_atual,
          case when p_excepcional then 'EXCEPCIONAL' else 'NORMAL' end, auth.uid(),
          nullif(btrim(coalesce(p_justificativa, '')), ''), nullif(btrim(coalesce(p_ressalvas, '')), ''),
          v_pend, v_ind, v_lib, v_enc, v_hash);

  update public.inventarios set status = 'FINALIZADO' where id = p_inventario_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'INVENTARIO_FINALIZADO', jsonb_build_object(
    'tipo', case when p_excepcional then 'EXCEPCIONAL' else 'NORMAL' end,
    'versao_escopo', v_inv.versao_escopo_atual, 'hash_resultado', v_hash, 'pendencias', v_pend,
    'bloqueios_liberados', v_lib, 'sessoes_encerradas', v_enc,
    'justificativa', nullif(btrim(coalesce(p_justificativa, '')), '')));

  return jsonb_build_object('status', 'FINALIZADO', 'repetida', false,
    'tipo_finalizacao', case when p_excepcional then 'EXCEPCIONAL' else 'NORMAL' end,
    'versao_escopo', v_inv.versao_escopo_atual, 'hash_resultado', v_hash,
    'bloqueios_liberados', v_lib, 'sessoes_encerradas', v_enc,
    'indicadores', v_ind, 'pendencias', v_pend);
end;
$$;

-- =============================================================================
-- 8. Grants
-- =============================================================================
revoke all on function public.registrar_evidencia_inventario(uuid, uuid, text, text, bigint, text, text) from public, anon;
grant execute on function public.registrar_evidencia_inventario(uuid, uuid, text, text, bigint, text, text) to authenticated;
revoke all on function public.justificar_ausencia_evidencia(uuid, text) from public, anon;
grant execute on function public.justificar_ausencia_evidencia(uuid, text) to authenticated;
revoke all on function public.revisar_excecao_evidencia(uuid, text, text) from public, anon;
grant execute on function public.revisar_excecao_evidencia(uuid, text, text) to authenticated;
revoke all on function public.inventario_listar_evidencias(uuid, uuid, boolean) from public, anon;
grant execute on function public.inventario_listar_evidencias(uuid, uuid, boolean) to authenticated;
revoke all on function public.inventario_listar_exigencias_evidencia(uuid, boolean) from public, anon;
grant execute on function public.inventario_listar_exigencias_evidencia(uuid, boolean) to authenticated;
revoke all on function public.finalizar_inventario(uuid, boolean, text, text) from public, anon;
grant execute on function public.finalizar_inventario(uuid, boolean, text, text) to authenticated;
revoke all on function public.inventario_prontidao_finalizacao(uuid) from public, anon;
grant execute on function public.inventario_prontidao_finalizacao(uuid) to authenticated;
