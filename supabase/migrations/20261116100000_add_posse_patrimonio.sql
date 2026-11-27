-- InvTec — Controle de Posse do Patrimônio.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção — aplicar só com
-- autorização explícita (ver docs/posse-patrimonio.md, "Plano de implantação").
--
-- Registro OPERACIONAL de quem está fisicamente com o equipamento, por nome
-- digitado livremente. NÃO substitui termo de responsabilidade/guarda
-- oficial, NÃO é movimentação, NÃO muda gerência/localização/situação, NÃO
-- gera SEI. Independente de `responsavel_atual` (esse é institucional: está
-- amarrado ao status EM_USO/EMPRESTADO e só muda por `registrar_movimentacao`
-- — por isso NÃO foi reaproveitado).
--
-- Contém: (1) coluna `patrimonios.posse_atual_nome`; (2) permissão granular
-- `patrimonio.alterar_posse`; (3) tabela imutável `patrimonio_historico_posse`;
-- (4) RPC `alterar_posse_patrimonio`. Nenhuma função existente é alterada.
-- Reimportação/atualização cadastral NÃO tocam a coluna: todas as RPCs
-- existentes (cadastrar_patrimonio[_lote], aplicar_decisao_comparacao_
-- patrimonio, retificar_*, ajustar_*) usam listas explícitas de colunas.

-- =============================================================================
-- 1. Posse atual — coluna nullable, sem default, sem backfill
-- =============================================================================
-- NULL = "Posse não informada". Adicionar coluna nullable sem default é
-- operação só de catálogo (não reescreve a tabela; dados atuais intactos).
alter table public.patrimonios
  add column posse_atual_nome text;

alter table public.patrimonios
  add constraint patrimonios_posse_atual_nome_formato check (
    posse_atual_nome is null
    or (
      char_length(posse_atual_nome) between 1 and 150
      and posse_atual_nome = btrim(posse_atual_nome)
    )
  );

comment on column public.patrimonios.posse_atual_nome is
  'Nome (texto livre, já normalizado) de quem está com o equipamento. NULL = posse não informada. Registro operacional, não substitui termo de responsabilidade. Só muda por public.alterar_posse_patrimonio.';

-- Defesa em profundidade: `authenticated` já não tem GRANT UPDATE nesta
-- coluna (a lista de colunas liberadas é explícita e esta não entra), mas
-- um GRANT futuro por engano não pode abrir a porta.
create or replace function private.protect_posse_atual_nome()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('anon', 'authenticated')
     and (tg_op = 'INSERT' and new.posse_atual_nome is not null
          or tg_op = 'UPDATE' and new.posse_atual_nome is distinct from old.posse_atual_nome) then
    raise exception 'posse_atual_nome só pode mudar por alterar_posse_patrimonio'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger trg_patrimonios_protect_posse
  before insert or update on public.patrimonios
  for each row execute function private.protect_posse_atual_nome();

-- =============================================================================
-- 2. Permissão granular — patrimonio.alterar_posse
-- =============================================================================
-- Distinta de `patrimonio.ajuste_direto` (ADMIN-only, gerência/localização) e
-- de `patrimonio.edit`. Preset: ADMIN, GESTOR, OPERADOR. CONSULTA nunca.
insert into public.permissions (permission_key, modulo, descricao) values
  (
    'patrimonio.alterar_posse',
    'patrimonio',
    'Atribuir, alterar ou retirar a posse (nome de quem está com o equipamento) '
    'de um patrimônio. Registro operacional: não é movimentação, não altera '
    'gerência/localização/situação e não gera SEI. Perfis: ADMIN, GESTOR, OPERADOR.'
  );

insert into public.role_permissions (perfil, permission_key) values
  ('ADMIN', 'patrimonio.alterar_posse'),
  ('GESTOR', 'patrimonio.alterar_posse'),
  ('OPERADOR', 'patrimonio.alterar_posse');

-- =============================================================================
-- 3. Histórico — public.patrimonio_historico_posse (imutável)
-- =============================================================================
create table public.patrimonio_historico_posse (
  id uuid primary key default gen_random_uuid(),
  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,
  numero_patrimonio_snapshot text,
  tipo_operacao text not null,
  posse_anterior_nome text,
  posse_nova_nome text,
  realizado_por uuid not null references public.profiles (id) on delete restrict,
  realizado_em timestamptz not null default now(),
  constraint patrimonio_historico_posse_tipo check (
    tipo_operacao in ('ATRIBUICAO', 'ALTERACAO', 'REMOCAO')
  ),
  -- Coerência tipo x valores: impede linha "sem mudança" e tipo mentiroso.
  constraint patrimonio_historico_posse_coerencia check (
    (tipo_operacao = 'ATRIBUICAO' and posse_anterior_nome is null and posse_nova_nome is not null)
    or (tipo_operacao = 'ALTERACAO' and posse_anterior_nome is not null and posse_nova_nome is not null
        and posse_anterior_nome is distinct from posse_nova_nome)
    or (tipo_operacao = 'REMOCAO' and posse_anterior_nome is not null and posse_nova_nome is null)
  )
);

-- Consulta por patrimônio, mais recente primeiro.
create index patrimonio_historico_posse_patrimonio_idx
  on public.patrimonio_historico_posse (patrimonio_id, realizado_em desc);

alter table public.patrimonio_historico_posse enable row level security;

-- Leitura: mesma permissão que já controla a visibilidade do patrimônio (e
-- portanto da própria posse atual em `patrimonios`).
create policy patrimonio_historico_posse_select
  on public.patrimonio_historico_posse
  for select to authenticated
  using ((select private.has_permission('patrimonio.view')));

-- Nenhuma policy/grant de escrita: só a RPC (SECURITY DEFINER) grava.
revoke all on table public.patrimonio_historico_posse from public, anon, authenticated;
grant select on table public.patrimonio_historico_posse to authenticated;

-- Imutabilidade: nem o dono grava UPDATE/DELETE/TRUNCATE por engano.
create or replace function private.bloquear_alteracao_historico_posse()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'patrimonio_historico_posse é imutável (% bloqueado)', tg_op
    using errcode = '42501';
end;
$$;

create trigger trg_historico_posse_imutavel_row
  before update or delete on public.patrimonio_historico_posse
  for each row execute function private.bloquear_alteracao_historico_posse();

create trigger trg_historico_posse_imutavel_truncate
  before truncate on public.patrimonio_historico_posse
  for each statement execute function private.bloquear_alteracao_historico_posse();

-- =============================================================================
-- 4. Normalização do nome (espelhada no Flutter: posse_nome.dart)
-- =============================================================================
-- trim + colapsa qualquer sequência de espaços/tabs/quebras/NBSP em 1 espaço.
-- Em branco vira NULL. Preserva caixa e acentos.
create or replace function private.normalizar_nome_posse(p_valor text)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(btrim(regexp_replace(p_valor, '[\s ]+', ' ', 'g')), '');
$$;

-- =============================================================================
-- 5. RPC — public.alterar_posse_patrimonio
-- =============================================================================
-- p_nova_posse  : nome novo; NULL = RETIRAR a posse. String só de espaços é
--                 ERRO (nunca vira remoção silenciosa).
-- p_posse_esperada: posse que o usuário VIU ao abrir a edição (NULL = nenhuma).
--                 Controle otimista: se a posse real já for outra, recusa.
-- Retorno jsonb: { alterado, tipo_operacao, patrimonio_id, posse_anterior,
--                  posse_atual, historico_id, atualizado_em }.
create or replace function public.alterar_posse_patrimonio(
  p_patrimonio_id uuid,
  p_nova_posse text,
  p_posse_esperada text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_patrimonio public.patrimonios;
  v_nova text;
  v_esperada text;
  v_anterior text;
  v_tipo text;
  v_historico_id uuid;
begin
  -- Autorização (fail closed), na ordem: sessão -> perfil ativo permitido ->
  -- permissão granular -> visibilidade do patrimônio. A trava de PERFIL vem
  -- ANTES e é independente de user_permissions: override individual concedido
  -- a CONSULTA nunca passa (mesmo padrão dupla-trava de ajustar_patrimonio_admin).
  if auth.uid() is null then
    raise exception 'Sessão não autenticada' using errcode = '42501';
  end if;
  if private.has_perfil('ADMIN', 'GESTOR', 'OPERADOR') is not true then
    raise exception 'Seu perfil não permite alterar a posse de patrimônio'
      using errcode = '42501';
  end if;
  if private.has_permission('patrimonio.alterar_posse') is not true then
    raise exception 'Usuário sem permissão para alterar a posse de patrimônio'
      using errcode = '42501';
  end if;
  -- Escopo: hoje o InvTec NÃO restringe patrimônio por gerência — a RLS de
  -- patrimonios é global por permissão. "Escopo que o usuário já pode
  -- gerenciar" = quem pode VER o patrimônio (mesma regra de patrimonios_select).
  if private.has_permission('patrimonio.view') is not true then
    raise exception 'Usuário sem acesso a este patrimônio' using errcode = '42501';
  end if;

  if p_patrimonio_id is null then
    raise exception 'patrimonio_id é obrigatório' using errcode = 'P0001';
  end if;

  -- Validação do nome (mesmas regras do Flutter).
  if p_nova_posse is not null then
    v_nova := private.normalizar_nome_posse(p_nova_posse);
    if v_nova is null then
      raise exception 'Informe o nome do possuidor (ou use "Retirar posse")'
        using errcode = 'P0001';
    end if;
    if char_length(v_nova) > 150 then
      raise exception 'O nome do possuidor pode ter no máximo 150 caracteres'
        using errcode = 'P0001';
    end if;
    if v_nova ~ '[[:cntrl:]]' then
      raise exception 'O nome do possuidor contém caracteres inválidos'
        using errcode = 'P0001';
    end if;
    -- precisa ter ao menos um caractere que não seja espaço/pontuação/dígito
    -- (rejeita "123", "---"); acentuados contam como letra em qualquer locale.
    if v_nova !~ '[^\s[:punct:][:digit:]]' then
      raise exception 'O nome do possuidor deve conter letras'
        using errcode = 'P0001';
    end if;
  end if;
  v_esperada := private.normalizar_nome_posse(p_posse_esperada);

  -- Trava a linha: serializa edições concorrentes do mesmo patrimônio.
  select p.* into v_patrimonio
  from public.patrimonios p
  where p.id = p_patrimonio_id
  for update;

  if not found then
    raise exception 'Patrimônio % não encontrado', p_patrimonio_id
      using errcode = 'P0002';
  end if;

  -- Sem mudança efetiva: sucesso silencioso, SEM linha de histórico, SEM
  -- tocar a linha (atualizado_em preservado).
  if v_nova is not distinct from v_patrimonio.posse_atual_nome then
    return jsonb_build_object(
      'alterado', false,
      'tipo_operacao', null,
      'patrimonio_id', v_patrimonio.id,
      'posse_anterior', v_patrimonio.posse_atual_nome,
      'posse_atual', v_patrimonio.posse_atual_nome,
      'historico_id', null,
      'atualizado_em', v_patrimonio.atualizado_em
    );
  end if;

  -- Controle otimista: a posse mudou desde que o usuário abriu a edição.
  if v_esperada is distinct from v_patrimonio.posse_atual_nome then
    raise exception 'A posse deste patrimônio foi alterada por outra operação. Recarregue e tente novamente.'
      using errcode = 'P0001';
  end if;

  -- Patrimônio baixado não pode receber (novo) possuidor; retirar é permitido.
  if v_nova is not null and v_patrimonio.status = 'BAIXADO' then
    raise exception 'Patrimônio baixado não pode ter posse atribuída'
      using errcode = 'P0001';
  end if;

  v_anterior := v_patrimonio.posse_atual_nome;
  v_tipo := case
    when v_patrimonio.posse_atual_nome is null then 'ATRIBUICAO'
    when v_nova is null then 'REMOCAO'
    else 'ALTERACAO'
  end;

  -- Atualiza SOMENTE a posse. (Efeito colateral conhecido e aceito: o
  -- trigger genérico set_updated_at atualiza `atualizado_em`.)
  update public.patrimonios
  set posse_atual_nome = v_nova
  where id = v_patrimonio.id
  returning * into v_patrimonio;

  -- Auditoria na MESMA transação: se falhar, o UPDATE acima é desfeito.
  insert into public.patrimonio_historico_posse (
    patrimonio_id, numero_patrimonio_snapshot, tipo_operacao,
    posse_anterior_nome, posse_nova_nome, realizado_por
  ) values (
    v_patrimonio.id, v_patrimonio.numero_patrimonio, v_tipo,
    v_anterior, v_nova, auth.uid()
  ) returning id into v_historico_id;

  return jsonb_build_object(
    'alterado', true,
    'tipo_operacao', v_tipo,
    'patrimonio_id', v_patrimonio.id,
    'posse_anterior', v_anterior,
    'posse_atual', v_patrimonio.posse_atual_nome,
    'historico_id', v_historico_id,
    'atualizado_em', v_patrimonio.atualizado_em
  );
end;
$$;

revoke all on function public.alterar_posse_patrimonio(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.alterar_posse_patrimonio(uuid, text, text)
  to authenticated;
