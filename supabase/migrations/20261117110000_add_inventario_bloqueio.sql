-- InvTec — Módulo de Inventário Patrimonial, FASE 2: BLOQUEIO E ESTADOS.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Depende de
-- 20261117100000_add_inventario_fundacao.sql.
--
-- Bloqueio na CAMADA DO BANCO (não só na UI), por triggers nos dois pontos
-- de estrangulamento por onde TODA alteração patrimonial passa — inclusive
-- RPCs SECURITY DEFINER, SEI, importações, ajuste direto, retificação e
-- versões antigas do app:
--   * public.movimentacoes  (BEFORE INSERT) — toda movimentação/aceite/SEI/lote;
--   * public.patrimonios    (BEFORE INSERT/UPDATE) — setor, localização, status,
--     tombamento e responsável (ajuste direto, retificação, tombamento, etc.).
-- NÃO bloqueia: posse (registro operacional, fora do escopo de movimentação),
-- observação/metadados cadastrais sem efeito de gerência/localização/situação.
--
-- Semântica:
--   * GERENCIA: bloqueia operações cuja origem OU destino (ou setor atual do
--     bem) seja a gerência do inventário (saída, entrada ou alteração).
--   * GLOBAL: bloqueia toda movimentação patrimonial de qualquer gerência.
--     Exige inventario.bloqueio_global (ADMIN por padrão) + perfil ADMIN/GESTOR.
--   * Suspender o inventário ≠ suspender o bloqueio (ações independentes).
--   * Cancelar/finalizar libera SOMENTE os bloqueios daquela campanha.
--   * Exceção administrativa: ADMIN abre uma janela justificada e limitada
--     (registrar_excecao_bloqueio); cada operação permitida por ela é auditada.
--     A fotografia histórica nunca é alterada.
--   * Condição de corrida: ativar o bloqueio toma LOCK SHARE ROW EXCLUSIVE em
--     movimentacoes e patrimonios — espera as transações em curso confirmarem
--     e impede novas escritas até o commit do bloqueio.
--   * auth.uid() nulo (manutenção/service role) NÃO tem exceção: quem precisar
--     fazer manutenção deve suspender o bloqueio de forma explícita e auditada.

-- =============================================================================
-- 1. Tabelas
-- =============================================================================
create table public.inventario_bloqueios (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  escopo text not null,
  setor_id uuid references public.setores (id) on delete restrict,
  ativo boolean not null default true,
  justificativa text,
  ativado_por uuid not null references public.profiles (id) on delete restrict,
  ativado_em timestamptz not null default now(),
  suspenso_por uuid references public.profiles (id) on delete restrict,
  suspenso_em timestamptz,
  motivo_suspensao text,
  constraint inventario_bloqueios_escopo check (
    (escopo = 'GERENCIA' and setor_id is not null) or (escopo = 'GLOBAL' and setor_id is null))
);
create unique index inventario_bloqueios_ativo_key
  on public.inventario_bloqueios (inventario_id, escopo) where ativo;
create index inventario_bloqueios_ativos_idx on public.inventario_bloqueios (ativo) where ativo;

create table public.inventario_excecoes_bloqueio (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  admin_id uuid not null references public.profiles (id) on delete restrict,
  justificativa text not null,
  criado_em timestamptz not null default now(),
  valido_ate timestamptz not null,
  constraint inventario_excecoes_justif check (char_length(btrim(justificativa)) >= 10)
);

create table public.inventario_excecoes_uso (
  id uuid primary key default gen_random_uuid(),
  excecao_id uuid not null references public.inventario_excecoes_bloqueio (id) on delete restrict,
  tabela text not null,
  operacao text not null,
  patrimonio_id uuid,
  usado_em timestamptz not null default now()
);

create trigger trg_inventario_excecoes_imutavel
  before update or delete on public.inventario_excecoes_uso
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inventario_excecoes_bloq_imutavel
  before update or delete on public.inventario_excecoes_bloqueio
  for each row execute function private.inventario_bloquear_alteracao();

alter table public.inventario_bloqueios enable row level security;
alter table public.inventario_excecoes_bloqueio enable row level security;
alter table public.inventario_excecoes_uso enable row level security;
create policy inventario_bloqueios_select on public.inventario_bloqueios
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_excecoes_bloqueio_select on public.inventario_excecoes_bloqueio
  for select to authenticated using ((select private.has_permission('inventario.manage')));
create policy inventario_excecoes_uso_select on public.inventario_excecoes_uso
  for select to authenticated using ((select private.has_permission('inventario.manage')));
revoke all on table public.inventario_bloqueios, public.inventario_excecoes_bloqueio,
  public.inventario_excecoes_uso from public, anon, authenticated;
grant select on table public.inventario_bloqueios, public.inventario_excecoes_bloqueio,
  public.inventario_excecoes_uso to authenticated;

-- =============================================================================
-- 2. Verificação central (usada pelos triggers)
-- =============================================================================
create or replace function private.inventario_verificar_bloqueio(
  p_setores uuid[], p_patrimonio_id uuid, p_tabela text, p_operacao text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_bloqueios uuid[];
  v_invs uuid[];
  v_excecao uuid;
  v_nome text;
begin
  select array_agg(b.id), array_agg(distinct b.inventario_id)
    into v_bloqueios, v_invs
  from public.inventario_bloqueios b
  join public.inventarios i on i.id = b.inventario_id
  where b.ativo
    and i.status in ('EM_ANDAMENTO', 'SUSPENSO', 'EM_CONSOLIDACAO')
    and (b.escopo = 'GLOBAL' or b.setor_id = any (p_setores));
  if v_bloqueios is null then
    return;
  end if;

  -- exceção administrativa vigente do próprio usuário (precisa ser ADMIN agora)
  select e.id into v_excecao
  from public.inventario_excecoes_bloqueio e
  where e.admin_id = auth.uid()
    and e.inventario_id = any (v_invs)
    and e.valido_ate > now()
    and exists (select 1 from public.profiles p
                where p.id = auth.uid() and p.ativo is true
                  and p.access_status = 'ACTIVE' and p.perfil = 'ADMIN')
  order by e.criado_em desc limit 1;

  if v_excecao is not null then
    insert into public.inventario_excecoes_uso (excecao_id, tabela, operacao, patrimonio_id)
    values (v_excecao, p_tabela, p_operacao, p_patrimonio_id);
    return;
  end if;

  select i.nome into v_nome from public.inventarios i where i.id = v_invs[1];
  raise exception 'Movimentações bloqueadas pelo inventário "%". Aguarde a liberação do bloqueio.', v_nome
    using errcode = '55006', hint = 'INVENTARIO_BLOQUEIO';
end;
$$;
revoke all on function private.inventario_verificar_bloqueio(uuid[], uuid, text, text)
  from public, anon, authenticated;

create or replace function private.trg_inventario_bloqueio_movimentacoes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_setor_atual uuid;
begin
  select p.setor_atual_id into v_setor_atual from public.patrimonios p where p.id = new.patrimonio_id;
  perform private.inventario_verificar_bloqueio(
    array_remove(array[new.origem_id, new.destino_id, v_setor_atual], null),
    new.patrimonio_id, 'movimentacoes', tg_op);
  return new;
end;
$$;

create or replace function private.trg_inventario_bloqueio_patrimonios()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    perform private.inventario_verificar_bloqueio(array[new.setor_atual_id], new.id, 'patrimonios', tg_op);
  elsif new.setor_atual_id is distinct from old.setor_atual_id
     or new.localizacao_atual_id is distinct from old.localizacao_atual_id
     or new.status is distinct from old.status
     or new.numero_patrimonio is distinct from old.numero_patrimonio
     or new.responsavel_atual is distinct from old.responsavel_atual then
    perform private.inventario_verificar_bloqueio(
      array[old.setor_atual_id, new.setor_atual_id], new.id, 'patrimonios', tg_op);
  end if;
  return new;
end;
$$;

create trigger trg_inventario_bloqueio_movimentacoes
  before insert on public.movimentacoes
  for each row execute function private.trg_inventario_bloqueio_movimentacoes();
create trigger trg_inventario_bloqueio_patrimonios
  before insert or update on public.patrimonios
  for each row execute function private.trg_inventario_bloqueio_patrimonios();

-- =============================================================================
-- 3. RPC — ativar / suspender bloqueio
-- =============================================================================
create or replace function private.inventario_pode_bloqueio(p_escopo text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_perfil('ADMIN', 'GESTOR')
     and case when p_escopo = 'GLOBAL'
              then private.has_permission('inventario.bloqueio_global')
              else private.has_permission('inventario.manage') end;
$$;
revoke all on function private.inventario_pode_bloqueio(text) from public, anon, authenticated;

create or replace function public.ativar_bloqueio_inventario(
  p_inventario_id uuid, p_escopo text, p_justificativa text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_id uuid;
begin
  if p_escopo is null or p_escopo not in ('GERENCIA', 'GLOBAL') then
    raise exception 'Escopo de bloqueio inválido' using errcode = '22023';
  end if;
  if not (select private.inventario_pode_bloqueio(p_escopo)) then
    raise exception 'Sem permissão para ativar o bloqueio %', p_escopo using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status not in ('EM_ANDAMENTO', 'SUSPENSO', 'EM_CONSOLIDACAO') then
    raise exception 'Inventário % não permite bloqueio', v_inv.status using errcode = '55000';
  end if;
  if exists (select 1 from public.inventario_bloqueios b
             where b.inventario_id = p_inventario_id and b.escopo = p_escopo and b.ativo) then
    raise exception 'Bloqueio % já está ativo' , p_escopo using errcode = '23505';
  end if;

  -- espera escritas em curso e impede novas até este commit (corrida)
  lock table public.movimentacoes in share row exclusive mode;
  lock table public.patrimonios in share row exclusive mode;

  insert into public.inventario_bloqueios (inventario_id, escopo, setor_id, justificativa, ativado_por)
  values (p_inventario_id, p_escopo,
          case when p_escopo = 'GERENCIA' then v_inv.setor_id end,
          nullif(btrim(coalesce(p_justificativa, '')), ''), auth.uid())
  returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'BLOQUEIO_ATIVADO',
    jsonb_build_object('bloqueio_id', v_id, 'escopo', p_escopo, 'justificativa', p_justificativa));
  return jsonb_build_object('bloqueio_id', v_id, 'escopo', p_escopo);
end;
$$;

create or replace function public.suspender_bloqueio_inventario(
  p_bloqueio_id uuid, p_motivo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_b public.inventario_bloqueios%rowtype;
begin
  select * into v_b from public.inventario_bloqueios where id = p_bloqueio_id for update;
  if not found then
    raise exception 'Bloqueio inexistente' using errcode = 'P0002';
  end if;
  if not (select private.inventario_pode_bloqueio(v_b.escopo)) then
    raise exception 'Sem permissão para suspender o bloqueio %', v_b.escopo using errcode = '42501';
  end if;
  if not v_b.ativo then
    raise exception 'Bloqueio já está suspenso' using errcode = '55000';
  end if;
  if char_length(btrim(coalesce(p_motivo, ''))) < 10 then
    raise exception 'Motivo obrigatório (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  update public.inventario_bloqueios
     set ativo = false, suspenso_por = auth.uid(), suspenso_em = now(), motivo_suspensao = btrim(p_motivo)
   where id = p_bloqueio_id;
  perform private.inventario_registrar_evento(v_b.inventario_id, 'BLOQUEIO_SUSPENSO',
    jsonb_build_object('bloqueio_id', p_bloqueio_id, 'escopo', v_b.escopo, 'motivo', btrim(p_motivo)));
  return jsonb_build_object('ok', true);
end;
$$;

-- =============================================================================
-- 4. RPC — exceção administrativa (somente ADMIN)
-- =============================================================================
create or replace function public.registrar_excecao_bloqueio(
  p_inventario_id uuid, p_justificativa text, p_minutos integer default 30)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_ate timestamptz;
begin
  if not (select private.has_perfil('ADMIN')) then
    raise exception 'Somente ADMIN pode registrar exceção ao bloqueio' using errcode = '42501';
  end if;
  if not exists (select 1 from public.inventarios i where i.id = p_inventario_id
                 and i.status in ('EM_ANDAMENTO', 'SUSPENSO', 'EM_CONSOLIDACAO')) then
    raise exception 'Inventário inexistente ou encerrado' using errcode = 'P0002';
  end if;
  if char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
    raise exception 'Justificativa obrigatória (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  if p_minutos is null or p_minutos < 1 or p_minutos > 240 then
    raise exception 'Duração da exceção deve ficar entre 1 e 240 minutos' using errcode = '22023';
  end if;
  v_ate := now() + make_interval(mins => p_minutos);
  insert into public.inventario_excecoes_bloqueio (inventario_id, admin_id, justificativa, valido_ate)
  values (p_inventario_id, auth.uid(), btrim(p_justificativa), v_ate) returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'EXCECAO_BLOQUEIO_REGISTRADA',
    jsonb_build_object('excecao_id', v_id, 'valido_ate', v_ate, 'justificativa', btrim(p_justificativa)));
  return jsonb_build_object('excecao_id', v_id, 'valido_ate', v_ate);
end;
$$;

-- =============================================================================
-- 5. RPC — suspender / retomar / cancelar inventário
-- =============================================================================
create or replace function public.alterar_status_inventario(
  p_inventario_id uuid, p_acao text, p_justificativa text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_novo text;
  v_lib integer := 0;
begin
  if p_acao is null or p_acao not in ('SUSPENDER', 'RETOMAR', 'CANCELAR') then
    raise exception 'Ação inválida' using errcode = '22023';
  end if;
  if p_acao = 'CANCELAR' then
    if not (select private.has_perfil('ADMIN')) or not (select private.has_permission('inventario.manage')) then
      raise exception 'Somente ADMIN pode cancelar o inventário' using errcode = '42501';
    end if;
  elsif not (select private.has_permission('inventario.manage'))
        or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para alterar o estado do inventário' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
    raise exception 'Justificativa obrigatória (mínimo 10 caracteres)' using errcode = '22023';
  end if;

  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;

  if p_acao = 'SUSPENDER' then
    if v_inv.status <> 'EM_ANDAMENTO' then
      raise exception 'Só é possível suspender um inventário em andamento' using errcode = '55000';
    end if;
    v_novo := 'SUSPENSO';
  elsif p_acao = 'RETOMAR' then
    if v_inv.status <> 'SUSPENSO' then
      raise exception 'Só é possível retomar um inventário suspenso' using errcode = '55000';
    end if;
    v_novo := 'EM_ANDAMENTO';
  else
    if v_inv.status not in ('EM_ANDAMENTO', 'SUSPENSO', 'EM_CONSOLIDACAO', 'DEVOLVIDO') then
      raise exception 'Inventário % não pode ser cancelado', v_inv.status using errcode = '55000';
    end if;
    v_novo := 'CANCELADO';
    -- libera SOMENTE os bloqueios desta campanha
    update public.inventario_bloqueios
       set ativo = false, suspenso_por = auth.uid(), suspenso_em = now(),
           motivo_suspensao = 'Cancelamento do inventário'
     where inventario_id = p_inventario_id and ativo;
    get diagnostics v_lib = row_count;
  end if;

  update public.inventarios set status = v_novo where id = p_inventario_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'STATUS_' || v_novo,
    jsonb_build_object('de', v_inv.status, 'para', v_novo, 'justificativa', btrim(p_justificativa),
                       'bloqueios_liberados', v_lib));
  return jsonb_build_object('status', v_novo, 'bloqueios_liberados', v_lib);
end;
$$;

-- CANCELADO não retoma: trava no banco, independentemente de RPC.
create or replace function private.inventario_status_terminal()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.status = 'CANCELADO' and new.status <> 'CANCELADO' then
    raise exception 'Inventário cancelado não pode ser retomado' using errcode = '55000';
  end if;
  return new;
end;
$$;
create trigger trg_inventarios_status_terminal
  before update on public.inventarios
  for each row execute function private.inventario_status_terminal();

-- =============================================================================
-- 6. Grants
-- =============================================================================
revoke all on function public.ativar_bloqueio_inventario(uuid, text, text) from public, anon;
grant execute on function public.ativar_bloqueio_inventario(uuid, text, text) to authenticated;
revoke all on function public.suspender_bloqueio_inventario(uuid, text) from public, anon;
grant execute on function public.suspender_bloqueio_inventario(uuid, text) to authenticated;
revoke all on function public.registrar_excecao_bloqueio(uuid, text, integer) from public, anon;
grant execute on function public.registrar_excecao_bloqueio(uuid, text, integer) to authenticated;
revoke all on function public.alterar_status_inventario(uuid, text, text) from public, anon;
grant execute on function public.alterar_status_inventario(uuid, text, text) to authenticated;
