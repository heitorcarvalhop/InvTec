-- InvTec — Módulo de Inventário Patrimonial, FASE 1: FUNDAÇÃO.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção — aplicar só com
-- autorização explícita (ver docs/inventario-patrimonial.md).
--
-- Aditiva: não altera nenhuma tabela/função/policy existente. Cria:
--   * permissões granulares inventario.*;
--   * campanhas (inventarios), versões de escopo, itens de escopo (vigência por
--     versão), fotografia inicial imutável, equipe e trilha de eventos;
--   * RPCs: inventario_previa_escopo, abrir_inventario, revisar_escopo_inventario,
--     definir_equipe_inventario.
-- A gerência é identificada por public.setores.id (nunca por texto).
-- Toda escrita é feita só por RPC SECURITY DEFINER; `authenticated` só tem SELECT.

-- =============================================================================
-- 1. Permissões
-- =============================================================================
insert into public.permissions (permission_key, modulo, descricao) values
  ('inventario.view', 'inventario', 'Visualizar campanhas de inventário, progresso e relatórios'),
  ('inventario.manage', 'inventario', 'Abrir campanha, configurar equipe, revisar divergências e finalizar (ADMIN/GESTOR)'),
  ('inventario.conferir', 'inventario', 'Realizar conferências (sessões de scanner) e enviar leituras, se integrante da campanha'),
  ('inventario.bloqueio_global', 'inventario', 'Ativar bloqueio global de movimentações por inventário (ADMIN; concedível por override explícito)');

insert into public.role_permissions (perfil, permission_key) values
  ('ADMIN', 'inventario.view'), ('GESTOR', 'inventario.view'),
  ('OPERADOR', 'inventario.view'), ('CONSULTA', 'inventario.view'),
  ('ADMIN', 'inventario.manage'), ('GESTOR', 'inventario.manage'),
  ('ADMIN', 'inventario.conferir'), ('GESTOR', 'inventario.conferir'),
  ('OPERADOR', 'inventario.conferir'),
  ('ADMIN', 'inventario.bloqueio_global');

-- =============================================================================
-- 2. Campanha
-- =============================================================================
create table public.inventarios (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  exercicio integer not null,
  identificacao text not null,
  descricao text,
  setor_id uuid not null references public.setores (id) on delete restrict,
  periodo_inicio date not null,
  periodo_fim date not null,
  data_referencia date not null,
  status text not null default 'EM_ANDAMENTO',
  -- critério de inclusão vigente (status reais de patrimonio_status)
  criterios_status public.patrimonio_status[] not null,
  versao_escopo_atual integer not null default 1,
  politica_fotos text not null default 'OPCIONAIS',
  politica_conservacao text not null default 'OPCIONAL',
  politica_aprovacao text not null default 'EXIGE_OUTRO_APROVADOR',
  criado_por uuid not null references public.profiles (id) on delete restrict,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  constraint inventarios_nome_len check (char_length(btrim(nome)) between 3 and 200),
  constraint inventarios_identificacao_len check (char_length(btrim(identificacao)) between 1 and 80),
  constraint inventarios_exercicio check (exercicio between 2000 and 2200),
  constraint inventarios_periodo check (periodo_fim >= periodo_inicio),
  constraint inventarios_status check (status in (
    'EM_ANDAMENTO', 'SUSPENSO', 'EM_CONSOLIDACAO', 'FINALIZADO',
    'APROVADO', 'DEVOLVIDO', 'CANCELADO')),
  constraint inventarios_criterios_nao_vazio check (cardinality(criterios_status) > 0),
  constraint inventarios_politica_fotos check (politica_fotos in (
    'OPCIONAIS', 'OBRIGATORIAS_SITUACAO_PROBLEMATICA', 'OBRIGATORIAS_TODOS')),
  constraint inventarios_politica_conservacao check (politica_conservacao in (
    'OBRIGATORIA', 'NAO_AVALIADO_COM_JUSTIFICATIVA', 'OPCIONAL')),
  constraint inventarios_politica_aprovacao check (politica_aprovacao in (
    'PERMITE_AUTOAPROVACAO', 'EXIGE_OUTRO_APROVADOR'))
);
create unique index inventarios_identificacao_key
  on public.inventarios (exercicio, setor_id, lower(btrim(identificacao)));
create index inventarios_setor_status_idx on public.inventarios (setor_id, status);

create trigger trg_inventarios_updated_at
  before update on public.inventarios
  for each row execute function public.set_updated_at();

-- =============================================================================
-- 3. Versões de escopo + itens com vigência por versão
-- =============================================================================
create table public.inventario_escopo_versoes (
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  versao integer not null,
  criterios_status public.patrimonio_status[] not null,
  justificativa text,
  qtd_previstos integer not null,
  qtd_adicionados integer not null default 0,
  qtd_retirados integer not null default 0,
  criado_por uuid not null references public.profiles (id) on delete restrict,
  criado_em timestamptz not null default now(),
  primary key (inventario_id, versao),
  constraint inventario_escopo_versoes_justif check (
    versao = 1 or char_length(btrim(coalesce(justificativa, ''))) >= 10)
);

-- Um item "vigente" tem versao_saida NULL. Leituras de bens retirados ficam
-- auditáveis (linha preservada com versao_saida preenchida).
create table public.inventario_escopo_itens (
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,
  versao_entrada integer not null,
  versao_saida integer,
  primary key (inventario_id, patrimonio_id, versao_entrada),
  constraint inventario_escopo_itens_versoes check (
    versao_saida is null or versao_saida > versao_entrada)
);
create index inventario_escopo_itens_vigentes_idx
  on public.inventario_escopo_itens (inventario_id, patrimonio_id)
  where versao_saida is null;
create unique index inventario_escopo_itens_um_vigente_key
  on public.inventario_escopo_itens (inventario_id, patrimonio_id)
  where versao_saida is null;

-- =============================================================================
-- 4. Fotografia inicial (imutável)
-- =============================================================================
-- Guarda o estado cadastral NO MOMENTO em que o bem entrou no escopo
-- (versao_origem = 1 na abertura; >1 se entrou por revisão — nesse caso é a
-- fotografia daquele instante, nunca uma reconstrução do passado).
create table public.inventario_fotografia_itens (
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,
  versao_origem integer not null,
  capturado_em timestamptz not null default now(),
  numero_patrimonio text,          -- texto: preserva zeros à esquerda
  numero_serie text,
  tipo_nome text,
  marca text,
  modelo text,
  descricao text,
  observacao text,
  status public.patrimonio_status not null,
  setor_id uuid not null,
  setor_nome text,
  localizacao_id uuid,
  localizacao_nome text,
  responsavel_atual text,
  posse_atual_nome text,
  data_aquisicao date,
  ultima_movimentacao_id uuid,
  ultima_movimentacao_em timestamptz,
  primary key (inventario_id, patrimonio_id)
);

-- =============================================================================
-- 5. Equipe
-- =============================================================================
create table public.inventario_equipe (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  user_id uuid not null references public.profiles (id) on delete restrict,
  funcao text not null,
  ativo boolean not null default true,
  adicionado_por uuid not null references public.profiles (id) on delete restrict,
  adicionado_em timestamptz not null default now(),
  removido_por uuid references public.profiles (id) on delete restrict,
  removido_em timestamptz,
  constraint inventario_equipe_funcao check (
    funcao in ('COORDENADOR', 'CONFERENTE', 'REVISOR', 'APROVADOR'))
);
create unique index inventario_equipe_ativa_key
  on public.inventario_equipe (inventario_id, user_id, funcao) where ativo;

-- =============================================================================
-- 6. Trilha de eventos (append-only)
-- =============================================================================
create table public.inventario_eventos (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  tipo text not null,
  detalhes jsonb not null default '{}'::jsonb,
  realizado_por uuid references public.profiles (id) on delete restrict,
  realizado_em timestamptz not null default now()
);
create index inventario_eventos_idx on public.inventario_eventos (inventario_id, realizado_em);

-- Imutabilidade das tabelas históricas/auditoria.
create or replace function private.inventario_bloquear_alteracao()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception '% é imutável (% bloqueado)', tg_table_name, tg_op using errcode = '42501';
end;
$$;

create trigger trg_inventario_eventos_imutavel
  before update or delete on public.inventario_eventos
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inventario_eventos_imutavel_trunc
  before truncate on public.inventario_eventos
  for each statement execute function private.inventario_bloquear_alteracao();
create trigger trg_inventario_fotografia_imutavel
  before update or delete on public.inventario_fotografia_itens
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inventario_fotografia_imutavel_trunc
  before truncate on public.inventario_fotografia_itens
  for each statement execute function private.inventario_bloquear_alteracao();
create trigger trg_inventario_versoes_imutavel
  before update or delete on public.inventario_escopo_versoes
  for each row execute function private.inventario_bloquear_alteracao();

-- =============================================================================
-- 7. RLS — somente leitura para authenticated
-- =============================================================================
alter table public.inventarios enable row level security;
alter table public.inventario_escopo_versoes enable row level security;
alter table public.inventario_escopo_itens enable row level security;
alter table public.inventario_fotografia_itens enable row level security;
alter table public.inventario_equipe enable row level security;
alter table public.inventario_eventos enable row level security;

create policy inventarios_select on public.inventarios
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_escopo_versoes_select on public.inventario_escopo_versoes
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_escopo_itens_select on public.inventario_escopo_itens
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_fotografia_itens_select on public.inventario_fotografia_itens
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_equipe_select on public.inventario_equipe
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_eventos_select on public.inventario_eventos
  for select to authenticated using ((select private.has_permission('inventario.view')));

revoke all on table
  public.inventarios, public.inventario_escopo_versoes, public.inventario_escopo_itens,
  public.inventario_fotografia_itens, public.inventario_equipe, public.inventario_eventos
  from public, anon, authenticated;
grant select on table
  public.inventarios, public.inventario_escopo_versoes, public.inventario_escopo_itens,
  public.inventario_fotografia_itens, public.inventario_equipe, public.inventario_eventos
  to authenticated;

-- =============================================================================
-- 8. Helpers internos
-- =============================================================================
create or replace function private.inventario_registrar_evento(
  p_inventario_id uuid, p_tipo text, p_detalhes jsonb default '{}'::jsonb)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.inventario_eventos (inventario_id, tipo, detalhes, realizado_por)
  values (p_inventario_id, p_tipo, coalesce(p_detalhes, '{}'::jsonb), auth.uid());
$$;
revoke all on function private.inventario_registrar_evento(uuid, text, jsonb)
  from public, anon, authenticated;

-- Valida os critérios (status reais) e devolve o array tipado.
create or replace function private.inventario_criterios(p_criterios text[])
returns public.patrimonio_status[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  v public.patrimonio_status[];
begin
  if p_criterios is null or cardinality(p_criterios) = 0 then
    raise exception 'Informe ao menos um status como critério de inclusão' using errcode = '22023';
  end if;
  begin
    select array_agg(distinct s::public.patrimonio_status) into v from unnest(p_criterios) s;
  exception when invalid_text_representation then
    raise exception 'Critério de inclusão contém status inexistente' using errcode = '22023';
  end;
  return v;
end;
$$;
revoke all on function private.inventario_criterios(text[]) from public, anon, authenticated;

-- =============================================================================
-- 9. RPC — prévia do escopo (somente leitura)
-- =============================================================================
create or replace function public.inventario_previa_escopo(
  p_setor_id uuid, p_criterios_status text[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_crit public.patrimonio_status[];
  v_total integer;
  v_por_status jsonb;
  v_total_gerencia integer;
begin
  if not (select private.has_permission('inventario.manage')) then
    raise exception 'Sem permissão para configurar inventário' using errcode = '42501';
  end if;
  if not exists (select 1 from public.setores s where s.id = p_setor_id and s.ativo) then
    raise exception 'Gerência inexistente ou inativa' using errcode = '22023';
  end if;
  v_crit := private.inventario_criterios(p_criterios_status);

  select count(*) into v_total_gerencia from public.patrimonios p where p.setor_atual_id = p_setor_id;
  select count(*) into v_total from public.patrimonios p
    where p.setor_atual_id = p_setor_id and p.status = any (v_crit);
  select coalesce(jsonb_object_agg(status, qtd), '{}'::jsonb) into v_por_status
    from (select p.status::text as status, count(*) as qtd from public.patrimonios p
          where p.setor_atual_id = p_setor_id group by p.status) x;

  return jsonb_build_object(
    'setor_id', p_setor_id,
    'criterios_status', to_jsonb(v_crit),
    'total_gerencia', v_total_gerencia,
    'total_no_escopo', v_total,
    'total_fora_do_escopo', v_total_gerencia - v_total,
    'por_status_na_gerencia', v_por_status);
end;
$$;
revoke all on function public.inventario_previa_escopo(uuid, text[]) from public, anon;
grant execute on function public.inventario_previa_escopo(uuid, text[]) to authenticated;

-- =============================================================================
-- 10. Captura de fotografia (interna)
-- =============================================================================
create or replace function private.inventario_capturar_fotografia(
  p_inventario_id uuid, p_versao integer, p_patrimonio_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  insert into public.inventario_fotografia_itens (
    inventario_id, patrimonio_id, versao_origem, numero_patrimonio, numero_serie,
    tipo_nome, marca, modelo, descricao, observacao, status, setor_id, setor_nome,
    localizacao_id, localizacao_nome, responsavel_atual, posse_atual_nome,
    data_aquisicao, ultima_movimentacao_id, ultima_movimentacao_em)
  select p_inventario_id, p.id, p_versao, p.numero_patrimonio, p.numero_serie,
         t.nome, p.marca, p.modelo, p.descricao, p.observacao, p.status, p.setor_atual_id, s.nome,
         p.localizacao_atual_id, l.nome, p.responsavel_atual, p.posse_atual_nome,
         p.data_aquisicao, m.id, m.data_movimentacao
  from public.patrimonios p
  join public.tipos_patrimonio t on t.id = p.tipo_id
  join public.setores s on s.id = p.setor_atual_id
  left join public.localizacoes l on l.id = p.localizacao_atual_id
  left join lateral (
    select mv.id, mv.data_movimentacao from public.movimentacoes mv
    where mv.patrimonio_id = p.id order by mv.data_movimentacao desc, mv.criado_em desc limit 1
  ) m on true
  where p.id = any (p_patrimonio_ids)
  on conflict (inventario_id, patrimonio_id) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
revoke all on function private.inventario_capturar_fotografia(uuid, integer, uuid[])
  from public, anon, authenticated;

-- =============================================================================
-- 11. RPC — abrir inventário
-- =============================================================================
-- p_equipe: jsonb [{"user_id": "...", "funcao": "COORDENADOR|CONFERENTE|REVISOR|APROVADOR"}]
create or replace function public.abrir_inventario(
  p_nome text,
  p_exercicio integer,
  p_identificacao text,
  p_descricao text,
  p_setor_id uuid,
  p_periodo_inicio date,
  p_periodo_fim date,
  p_data_referencia date,
  p_criterios_status text[],
  p_politica_fotos text,
  p_politica_conservacao text,
  p_politica_aprovacao text,
  p_equipe jsonb default '[]'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_crit public.patrimonio_status[];
  v_id uuid;
  v_ids uuid[];
  v_item jsonb;
  v_user uuid;
  v_funcao text;
begin
  if not (select private.has_permission('inventario.manage'))
     or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para abrir inventário' using errcode = '42501';
  end if;
  if not exists (select 1 from public.setores s where s.id = p_setor_id and s.ativo) then
    raise exception 'Gerência inexistente ou inativa' using errcode = '22023';
  end if;
  v_crit := private.inventario_criterios(p_criterios_status);

  -- trava a gerência: duas aberturas concorrentes serializam aqui
  perform 1 from public.setores s where s.id = p_setor_id for update;

  if exists (
    select 1 from public.inventarios i
    where i.setor_id = p_setor_id
      and i.status in ('EM_ANDAMENTO', 'SUSPENSO', 'EM_CONSOLIDACAO')
      and daterange(i.periodo_inicio, i.periodo_fim, '[]') && daterange(p_periodo_inicio, p_periodo_fim, '[]')
  ) then
    raise exception 'Já existe inventário ativo conflitante para esta gerência no período informado'
      using errcode = '23P01';
  end if;

  insert into public.inventarios (
    nome, exercicio, identificacao, descricao, setor_id, periodo_inicio, periodo_fim,
    data_referencia, criterios_status, politica_fotos, politica_conservacao,
    politica_aprovacao, criado_por)
  values (
    btrim(p_nome), p_exercicio, btrim(p_identificacao), nullif(btrim(coalesce(p_descricao, '')), ''),
    p_setor_id, p_periodo_inicio, p_periodo_fim, p_data_referencia, v_crit,
    p_politica_fotos, p_politica_conservacao, p_politica_aprovacao, auth.uid())
  returning id into v_id;

  select array_agg(p.id) into v_ids from public.patrimonios p
    where p.setor_atual_id = p_setor_id and p.status = any (v_crit);
  v_ids := coalesce(v_ids, array[]::uuid[]);

  insert into public.inventario_escopo_itens (inventario_id, patrimonio_id, versao_entrada)
    select v_id, x, 1 from unnest(v_ids) x;
  perform private.inventario_capturar_fotografia(v_id, 1, v_ids);

  insert into public.inventario_escopo_versoes (
    inventario_id, versao, criterios_status, justificativa, qtd_previstos,
    qtd_adicionados, qtd_retirados, criado_por)
  values (v_id, 1, v_crit, null, cardinality(v_ids), cardinality(v_ids), 0, auth.uid());

  for v_item in select * from jsonb_array_elements(coalesce(p_equipe, '[]'::jsonb)) loop
    v_user := (v_item ->> 'user_id')::uuid;
    v_funcao := v_item ->> 'funcao';
    perform private.inventario_equipe_adicionar(v_id, v_user, v_funcao);
  end loop;

  perform private.inventario_registrar_evento(v_id, 'INVENTARIO_ABERTO', jsonb_build_object(
    'setor_id', p_setor_id, 'criterios_status', to_jsonb(v_crit),
    'qtd_previstos', cardinality(v_ids), 'data_referencia', p_data_referencia));

  return jsonb_build_object('inventario_id', v_id, 'qtd_previstos', cardinality(v_ids),
                            'versao_escopo', 1);
end;
$$;

-- =============================================================================
-- 12. Equipe — helper interno + RPC
-- =============================================================================
create or replace function private.inventario_equipe_adicionar(
  p_inventario_id uuid, p_user_id uuid, p_funcao text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_funcao is null or p_funcao not in ('COORDENADOR', 'CONFERENTE', 'REVISOR', 'APROVADOR') then
    raise exception 'Função inválida na equipe do inventário' using errcode = '22023';
  end if;
  if not exists (select 1 from public.profiles pr
                 where pr.id = p_user_id and pr.ativo is true and pr.access_status = 'ACTIVE') then
    raise exception 'Usuário inexistente, inativo ou bloqueado' using errcode = '22023';
  end if;
  -- Revisor/aprovador precisam ser ADMIN/GESTOR (ser da equipe não concede poder).
  if p_funcao in ('REVISOR', 'APROVADOR') and not exists (
       select 1 from public.profiles pr where pr.id = p_user_id and pr.perfil in ('ADMIN', 'GESTOR')) then
    raise exception 'Revisor e aprovador devem ter perfil ADMIN ou GESTOR' using errcode = '22023';
  end if;
  insert into public.inventario_equipe (inventario_id, user_id, funcao, adicionado_por)
  values (p_inventario_id, p_user_id, p_funcao, auth.uid())
  on conflict (inventario_id, user_id, funcao) where ativo do nothing;
end;
$$;
revoke all on function private.inventario_equipe_adicionar(uuid, uuid, text)
  from public, anon, authenticated;

create or replace function public.definir_equipe_inventario(
  p_inventario_id uuid, p_user_id uuid, p_funcao text, p_ativo boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_n integer;
begin
  if not (select private.has_permission('inventario.manage'))
     or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para alterar a equipe do inventário' using errcode = '42501';
  end if;
  select status into v_status from public.inventarios where id = p_inventario_id for update;
  if v_status is null then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_status in ('FINALIZADO', 'APROVADO', 'CANCELADO') then
    raise exception 'Inventário % não permite alterar a equipe', v_status using errcode = '55000';
  end if;

  if p_ativo then
    perform private.inventario_equipe_adicionar(p_inventario_id, p_user_id, p_funcao);
  else
    update public.inventario_equipe
       set ativo = false, removido_por = auth.uid(), removido_em = now()
     where inventario_id = p_inventario_id and user_id = p_user_id
       and funcao = p_funcao and ativo;
    get diagnostics v_n = row_count;
    if v_n = 0 then
      raise exception 'Integrante não encontrado nessa função' using errcode = 'P0002';
    end if;
  end if;
  perform private.inventario_registrar_evento(p_inventario_id,
    case when p_ativo then 'EQUIPE_ADICIONADA' else 'EQUIPE_REMOVIDA' end,
    jsonb_build_object('user_id', p_user_id, 'funcao', p_funcao));
  return jsonb_build_object('ok', true);
end;
$$;

-- =============================================================================
-- 13. RPC — revisar critérios de inclusão (somente ADMIN)
-- =============================================================================
-- p_confirmar = false  → só devolve a prévia de impacto (nada é gravado).
-- p_confirmar = true   → grava nova versão, exige justificativa (>= 10 chars).
create or replace function public.revisar_escopo_inventario(
  p_inventario_id uuid, p_criterios_status text[], p_justificativa text, p_confirmar boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_crit public.patrimonio_status[];
  v_novos uuid[];
  v_add uuid[];
  v_rem uuid[];
  v_versao integer;
begin
  if not (select private.has_perfil('ADMIN')) or not (select private.has_permission('inventario.manage')) then
    raise exception 'Somente ADMIN pode revisar os critérios de inclusão' using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status not in ('EM_ANDAMENTO', 'SUSPENSO') then
    raise exception 'Inventário % não permite revisão de escopo', v_inv.status using errcode = '55000';
  end if;
  v_crit := private.inventario_criterios(p_criterios_status);

  select coalesce(array_agg(p.id), array[]::uuid[]) into v_novos from public.patrimonios p
    where p.setor_atual_id = v_inv.setor_id and p.status = any (v_crit);
  select coalesce(array_agg(n), array[]::uuid[]) into v_add from unnest(v_novos) n
    where not exists (select 1 from public.inventario_escopo_itens e
      where e.inventario_id = p_inventario_id and e.patrimonio_id = n and e.versao_saida is null);
  select coalesce(array_agg(e.patrimonio_id), array[]::uuid[]) into v_rem
    from public.inventario_escopo_itens e
    where e.inventario_id = p_inventario_id and e.versao_saida is null
      and not (e.patrimonio_id = any (v_novos));

  if not coalesce(p_confirmar, false) then
    return jsonb_build_object('confirmado', false,
      'versao_atual', v_inv.versao_escopo_atual,
      'adicionados', cardinality(v_add), 'retirados', cardinality(v_rem),
      'previstos_apos', cardinality(v_novos),
      'ids_adicionados', to_jsonb(v_add), 'ids_retirados', to_jsonb(v_rem));
  end if;

  if char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
    raise exception 'Justificativa obrigatória (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  if cardinality(v_add) = 0 and cardinality(v_rem) = 0 and v_crit = v_inv.criterios_status then
    raise exception 'A revisão não altera o escopo vigente' using errcode = '22023';
  end if;

  v_versao := v_inv.versao_escopo_atual + 1;
  update public.inventario_escopo_itens set versao_saida = v_versao
    where inventario_id = p_inventario_id and versao_saida is null and patrimonio_id = any (v_rem);
  insert into public.inventario_escopo_itens (inventario_id, patrimonio_id, versao_entrada)
    select p_inventario_id, x, v_versao from unnest(v_add) x;
  perform private.inventario_capturar_fotografia(p_inventario_id, v_versao, v_add);

  insert into public.inventario_escopo_versoes (
    inventario_id, versao, criterios_status, justificativa, qtd_previstos,
    qtd_adicionados, qtd_retirados, criado_por)
  values (p_inventario_id, v_versao, v_crit, btrim(p_justificativa), cardinality(v_novos),
          cardinality(v_add), cardinality(v_rem), auth.uid());
  update public.inventarios set criterios_status = v_crit, versao_escopo_atual = v_versao
    where id = p_inventario_id;

  perform private.inventario_registrar_evento(p_inventario_id, 'ESCOPO_REVISADO', jsonb_build_object(
    'versao', v_versao, 'adicionados', cardinality(v_add), 'retirados', cardinality(v_rem),
    'criterios_status', to_jsonb(v_crit), 'justificativa', btrim(p_justificativa)));

  return jsonb_build_object('confirmado', true, 'versao', v_versao,
    'adicionados', cardinality(v_add), 'retirados', cardinality(v_rem),
    'previstos_apos', cardinality(v_novos));
end;
$$;

-- =============================================================================
-- 14. Grants das RPCs públicas
-- =============================================================================
revoke all on function public.abrir_inventario(text, integer, text, text, uuid, date, date, date, text[], text, text, text, jsonb) from public, anon;
grant execute on function public.abrir_inventario(text, integer, text, text, uuid, date, date, date, text[], text, text, text, jsonb) to authenticated;
revoke all on function public.definir_equipe_inventario(uuid, uuid, text, boolean) from public, anon;
grant execute on function public.definir_equipe_inventario(uuid, uuid, text, boolean) to authenticated;
revoke all on function public.revisar_escopo_inventario(uuid, text[], text, boolean) from public, anon;
grant execute on function public.revisar_escopo_inventario(uuid, text[], text, boolean) to authenticated;
