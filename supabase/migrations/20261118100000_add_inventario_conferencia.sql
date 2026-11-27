-- InvTec — Módulo de Inventário Patrimonial, FASE 3: CONFERÊNCIA (banco).
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Depende das
-- migrations 20261117100000 (fundação) e 20261117110000 (bloqueio).
--
-- Modelo:
--   * O SERVIDOR só conhece leituras ENVIADAS. Lista reservada e fila offline
--     vivem no dispositivo; enquanto não chegam aqui NÃO existem para o
--     progresso. Envio parcial = o cliente envia um subconjunto; o restante
--     continua local (nada a fazer no servidor além de aceitar lotes).
--   * Cada leitura tem id (uuid gerado no dispositivo) = chave de idempotência.
--     Reenvio do mesmo id devolve o resultado original, sem duplicar.
--   * Toda leitura enviada fica no histórico (imutável). A contagem de bens
--     encontrados é por patrimônio ÚNICO (inventario_encontrados, PK por
--     campanha+patrimônio) e só vale para bens no escopo VIGENTE.
--   * Conferir NUNCA altera patrimonios nem movimentacoes.
--   * Tombamento: comparação exata do texto normalizado (trim + maiúsculas),
--     preservando zeros à esquerda e alfanuméricos ("00045872" ≠ "45872").
--     Busca por tombamento HISTÓRICO fica para etapa posterior.
--   * Fotos: NÃO implementadas. Contrato futuro: tabela própria referenciando
--     inventario_leituras.id (sem colunas fictícias aqui).
--
-- Resultado da leitura: ENCONTRADO | DIVERGENTE_LOCALIZACAO | OUTRA_GERENCIA |
--   NAO_IDENTIFICADO | FORA_DO_ESCOPO.
-- Aceite: CONTABILIZAVEL (campanha EM_ANDAMENTO/EM_CONSOLIDACAO) ou
--   EVIDENCIA_POSTERIOR (campanha FINALIZADO/APROVADO/DEVOLVIDO/CANCELADO —
--   preservada, nunca altera resultado). Campanha SUSPENSA recusa o envio
--   (o cliente mantém os dados localmente e reenvia depois).

-- =============================================================================
-- 1. Tabelas
-- =============================================================================
create table public.inventario_sessoes (
  id uuid primary key,                       -- gerado no dispositivo (idempotente)
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  user_id uuid not null references public.profiles (id) on delete restrict,
  dispositivo text,
  setor_observado_id uuid not null references public.setores (id) on delete restrict,
  localizacao_observada_id uuid references public.localizacoes (id) on delete restrict,
  modo_pesquisa text not null,
  modo_envio text not null,
  status text not null default 'ABERTA',
  iniciada_em timestamptz not null default now(),
  encerrada_em timestamptz,
  observacao_encerramento text,
  criado_em timestamptz not null default now(),
  constraint inventario_sessoes_modo_pesquisa check (modo_pesquisa in ('SOMENTE_GERENCIA', 'GERAL')),
  constraint inventario_sessoes_modo_envio check (modo_envio in ('AUTOMATICO', 'RESERVADO')),
  constraint inventario_sessoes_status check (status in ('ABERTA', 'ENCERRADA')),
  constraint inventario_sessoes_encerramento check (
    (status = 'ABERTA' and encerrada_em is null) or (status = 'ENCERRADA' and encerrada_em is not null))
);
create index inventario_sessoes_inv_idx on public.inventario_sessoes (inventario_id, status);
create index inventario_sessoes_user_idx on public.inventario_sessoes (user_id);

create table public.inventario_leituras (
  id uuid primary key,                       -- idempotência
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  sessao_id uuid not null references public.inventario_sessoes (id) on delete restrict,
  user_id uuid not null references public.profiles (id) on delete restrict,
  tombamento_lido text not null,             -- exatamente como lido (trim)
  tombamento_normalizado text not null,
  patrimonio_id uuid references public.patrimonios (id) on delete restrict,
  metodo text not null,
  lido_em timestamptz not null,              -- horário ORIGINAL no dispositivo
  recebido_em timestamptz not null default now(),   -- horário do servidor
  versao_escopo_dispositivo integer,
  versao_escopo_recebimento integer not null,
  setor_observado_id uuid not null references public.setores (id) on delete restrict,
  localizacao_observada_id uuid references public.localizacoes (id) on delete restrict,
  -- cadastro no momento do recebimento (separado do observado)
  nome_equipamento text,
  setor_cadastral_id uuid,
  localizacao_cadastral_id uuid,
  responsavel_cadastral text,
  posse_cadastral text,
  resultado text not null,
  aceite text not null,
  inventario_relacionado_id uuid references public.inventarios (id) on delete restrict,
  estado_conservacao text,
  justificativa_conservacao text,
  observacao text,
  constraint inventario_leituras_metodo check (metodo in ('CODIGO_BARRAS', 'OCR', 'MANUAL')),
  constraint inventario_leituras_resultado check (resultado in (
    'ENCONTRADO', 'DIVERGENTE_LOCALIZACAO', 'OUTRA_GERENCIA', 'NAO_IDENTIFICADO', 'FORA_DO_ESCOPO')),
  constraint inventario_leituras_aceite check (aceite in ('CONTABILIZAVEL', 'EVIDENCIA_POSTERIOR')),
  constraint inventario_leituras_conservacao check (estado_conservacao is null or estado_conservacao in (
    'BOM', 'REGULAR', 'RUIM', 'POSSIVELMENTE_INSERVIVEL', 'NAO_AVALIADO')),
  constraint inventario_leituras_patrimonio_coerente check (
    (resultado = 'NAO_IDENTIFICADO') = (patrimonio_id is null))
);
create index inventario_leituras_pat_idx on public.inventario_leituras (inventario_id, patrimonio_id);
create index inventario_leituras_sessao_idx on public.inventario_leituras (sessao_id);
create index inventario_leituras_resultado_idx on public.inventario_leituras (inventario_id, resultado);

-- Anulação = correção auditável (a leitura original permanece).
create table public.inventario_leitura_anulacoes (
  leitura_id uuid primary key references public.inventario_leituras (id) on delete restrict,
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  motivo text not null,
  anulado_por uuid not null references public.profiles (id) on delete restrict,
  anulado_em timestamptz not null default now(),
  constraint inventario_leitura_anulacoes_motivo check (char_length(btrim(motivo)) >= 10)
);

-- Derivada: 1 linha por patrimônio único. Só funções SECURITY DEFINER gravam.
create table public.inventario_encontrados (
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,
  qtd_conferencias integer not null default 0,
  primeira_leitura_id uuid references public.inventario_leituras (id) on delete restrict,
  primeira_lido_em timestamptz,
  ultima_leitura_id uuid references public.inventario_leituras (id) on delete restrict,
  ultima_lido_em timestamptz,
  resultado_vigente text,
  setor_observado_id uuid,
  localizacao_observada_id uuid,
  atualizado_em timestamptz not null default now(),
  primary key (inventario_id, patrimonio_id)
);

create table public.inventario_divergencias (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  tipo text not null,
  patrimonio_id uuid references public.patrimonios (id) on delete restrict,
  leitura_id uuid not null references public.inventario_leituras (id) on delete restrict,
  leitura_conflitante_id uuid references public.inventario_leituras (id) on delete restrict,
  status text not null default 'PENDENTE',
  detalhes jsonb not null default '{}'::jsonb,
  criado_em timestamptz not null default now(),
  revisada_por uuid references public.profiles (id) on delete restrict,
  revisada_em timestamptz,
  constraint inventario_divergencias_tipo check (tipo in (
    'LOCALIZACAO_DIVERGENTE', 'OUTRA_GERENCIA', 'NAO_IDENTIFICADO',
    'FORA_DO_ESCOPO', 'CONFLITO_ENTRE_CONFERENCIAS')),
  constraint inventario_divergencias_status check (status in (
    'PENDENTE', 'CONFIRMADA', 'DESCARTADA', 'ENCAMINHADA'))
);
create index inventario_divergencias_inv_idx on public.inventario_divergencias (inventario_id, status);
create index inventario_divergencias_pat_idx on public.inventario_divergencias (inventario_id, patrimonio_id);

create table public.inventario_divergencia_revisoes (
  id uuid primary key default gen_random_uuid(),
  divergencia_id uuid not null references public.inventario_divergencias (id) on delete restrict,
  decisao text not null,
  observacao text not null,
  revisado_por uuid not null references public.profiles (id) on delete restrict,
  revisado_em timestamptz not null default now(),
  constraint inventario_divergencia_revisoes_decisao check (decisao in ('CONFIRMADA', 'DESCARTADA', 'ENCAMINHADA')),
  constraint inventario_divergencia_revisoes_obs check (char_length(btrim(observacao)) >= 5)
);

-- =============================================================================
-- 2. Imutabilidade
-- =============================================================================
create trigger trg_inv_leituras_imutavel before update or delete on public.inventario_leituras
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_leituras_imutavel_t before truncate on public.inventario_leituras
  for each statement execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_anulacoes_imutavel before update or delete on public.inventario_leitura_anulacoes
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_revisoes_imutavel before update or delete on public.inventario_divergencia_revisoes
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_sessoes_sem_delete before delete on public.inventario_sessoes
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_divergencias_sem_delete before delete on public.inventario_divergencias
  for each row execute function private.inventario_bloquear_alteracao();

create or replace function private.inventario_sessao_protege()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id is distinct from old.id or new.inventario_id is distinct from old.inventario_id
     or new.user_id is distinct from old.user_id or new.modo_pesquisa is distinct from old.modo_pesquisa
     or new.modo_envio is distinct from old.modo_envio or new.iniciada_em is distinct from old.iniciada_em
     or new.setor_observado_id is distinct from old.setor_observado_id
     or new.localizacao_observada_id is distinct from old.localizacao_observada_id
     or (old.status = 'ENCERRADA' and new.status <> 'ENCERRADA') then
    raise exception 'Sessão de conferência só pode ser encerrada; demais campos são imutáveis' using errcode = '42501';
  end if;
  return new;
end;
$$;
create trigger trg_inv_sessoes_protege before update on public.inventario_sessoes
  for each row execute function private.inventario_sessao_protege();

create or replace function private.inventario_divergencia_protege()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id is distinct from old.id or new.inventario_id is distinct from old.inventario_id
     or new.tipo is distinct from old.tipo or new.patrimonio_id is distinct from old.patrimonio_id
     or new.leitura_id is distinct from old.leitura_id
     or new.leitura_conflitante_id is distinct from old.leitura_conflitante_id
     or new.detalhes is distinct from old.detalhes or new.criado_em is distinct from old.criado_em then
    raise exception 'Divergência só pode mudar de status por revisão' using errcode = '42501';
  end if;
  return new;
end;
$$;
create trigger trg_inv_divergencias_protege before update on public.inventario_divergencias
  for each row execute function private.inventario_divergencia_protege();

-- =============================================================================
-- 3. RLS (somente leitura) — inventario.view
-- =============================================================================
alter table public.inventario_sessoes enable row level security;
alter table public.inventario_leituras enable row level security;
alter table public.inventario_leitura_anulacoes enable row level security;
alter table public.inventario_encontrados enable row level security;
alter table public.inventario_divergencias enable row level security;
alter table public.inventario_divergencia_revisoes enable row level security;

create policy inventario_sessoes_select on public.inventario_sessoes
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_leituras_select on public.inventario_leituras
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_leitura_anulacoes_select on public.inventario_leitura_anulacoes
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_encontrados_select on public.inventario_encontrados
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_divergencias_select on public.inventario_divergencias
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_divergencia_revisoes_select on public.inventario_divergencia_revisoes
  for select to authenticated using ((select private.has_permission('inventario.view')));

revoke all on table public.inventario_sessoes, public.inventario_leituras,
  public.inventario_leitura_anulacoes, public.inventario_encontrados,
  public.inventario_divergencias, public.inventario_divergencia_revisoes
  from public, anon, authenticated;
grant select on table public.inventario_sessoes, public.inventario_leituras,
  public.inventario_leitura_anulacoes, public.inventario_encontrados,
  public.inventario_divergencias, public.inventario_divergencia_revisoes
  to authenticated;

-- =============================================================================
-- 4. Helpers internos
-- =============================================================================
-- Pode conferir nesta campanha: permissão + (ADMIN/GESTOR ou integrante ativo
-- como CONFERENTE/COORDENADOR). Integrar a equipe não concede mais nada.
create or replace function private.inventario_pode_conferir(p_inventario_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.has_permission('inventario.conferir')
     and (private.has_perfil('ADMIN', 'GESTOR')
          or exists (select 1 from public.inventario_equipe e
                     where e.inventario_id = p_inventario_id and e.user_id = auth.uid()
                       and e.ativo and e.funcao in ('CONFERENTE', 'COORDENADOR')));
$$;
revoke all on function private.inventario_pode_conferir(uuid) from public, anon, authenticated;

create or replace function private.inventario_erro(p_msg text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  raise exception '%', p_msg using errcode = 'IV001';
end;
$$;
revoke all on function private.inventario_erro(text) from public, anon, authenticated;

-- Recalcula a linha derivada de um patrimônio a partir das leituras vigentes
-- (contabilizáveis, de resultado "encontrado", não anuladas).
create or replace function private.inventario_recalcular_encontrado(
  p_inventario_id uuid, p_patrimonio_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_qtd integer;
  v_prim public.inventario_leituras%rowtype;
  v_ult public.inventario_leituras%rowtype;
begin
  select count(*) into v_qtd from public.inventario_leituras l
   where l.inventario_id = p_inventario_id and l.patrimonio_id = p_patrimonio_id
     and l.aceite = 'CONTABILIZAVEL' and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
     and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id);

  select l.* into v_prim from public.inventario_leituras l
   where l.inventario_id = p_inventario_id and l.patrimonio_id = p_patrimonio_id
     and l.aceite = 'CONTABILIZAVEL' and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
     and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)
   order by l.lido_em, l.recebido_em, l.id limit 1;
  select l.* into v_ult from public.inventario_leituras l
   where l.inventario_id = p_inventario_id and l.patrimonio_id = p_patrimonio_id
     and l.aceite = 'CONTABILIZAVEL' and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
     and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)
   order by l.lido_em desc, l.recebido_em desc, l.id desc limit 1;

  insert into public.inventario_encontrados (inventario_id, patrimonio_id) values (p_inventario_id, p_patrimonio_id)
    on conflict (inventario_id, patrimonio_id) do nothing;
  update public.inventario_encontrados set
    qtd_conferencias = v_qtd,
    primeira_leitura_id = v_prim.id, primeira_lido_em = v_prim.lido_em,
    ultima_leitura_id = v_ult.id, ultima_lido_em = v_ult.lido_em,
    resultado_vigente = v_ult.resultado,
    setor_observado_id = v_ult.setor_observado_id,
    localizacao_observada_id = v_ult.localizacao_observada_id,
    atualizado_em = now()
  where inventario_id = p_inventario_id and patrimonio_id = p_patrimonio_id;
end;
$$;
revoke all on function private.inventario_recalcular_encontrado(uuid, uuid) from public, anon, authenticated;

-- =============================================================================
-- 5. Processamento de UMA leitura (interno)
-- =============================================================================
create or replace function private.inventario_processar_leitura(
  p_sessao public.inventario_sessoes, p_inv public.inventarios, p_item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_lido text;
  v_norm text;
  v_metodo text;
  v_lido_em timestamptz;
  v_versao_disp integer;
  v_set uuid;
  v_loc uuid;
  v_estado text;
  v_justif text;
  v_obs text;
  v_ex public.inventario_leituras%rowtype;
  v_pat public.patrimonios%rowtype;
  v_pat_achado boolean := false;
  v_no_escopo boolean := false;
  v_resultado text;
  v_aceite text;
  v_rel uuid;
  v_nome text;
  v_conf uuid;
  v_n integer;
  v_div_tipo text;
begin
  begin
    v_id := nullif(p_item ->> 'id', '')::uuid;
    v_lido_em := nullif(p_item ->> 'lido_em', '')::timestamptz;
    v_versao_disp := nullif(p_item ->> 'versao_escopo', '')::integer;
    v_set := coalesce(nullif(p_item ->> 'setor_observado_id', '')::uuid, p_sessao.setor_observado_id);
    v_loc := case when p_item ? 'localizacao_observada_id'
                  then nullif(p_item ->> 'localizacao_observada_id', '')::uuid
                  else p_sessao.localizacao_observada_id end;
  exception when others then
    perform private.inventario_erro('Campos da leitura em formato inválido');
  end;
  if v_id is null then perform private.inventario_erro('ID_AUSENTE'); end if;
  v_lido := btrim(coalesce(p_item ->> 'tombamento', ''));
  if v_lido = '' then perform private.inventario_erro('TOMBAMENTO_AUSENTE'); end if;
  if char_length(v_lido) > 100 then perform private.inventario_erro('TOMBAMENTO_LONGO'); end if;
  v_norm := upper(public.normalize_text(v_lido));
  v_metodo := coalesce(p_item ->> 'metodo', '');
  if v_metodo not in ('CODIGO_BARRAS', 'OCR', 'MANUAL') then perform private.inventario_erro('METODO_INVALIDO'); end if;
  if v_lido_em is null or v_lido_em > now() + interval '5 minutes' then
    perform private.inventario_erro('DATA_LEITURA_INVALIDA');
  end if;
  v_estado := nullif(p_item ->> 'estado_conservacao', '');
  v_justif := nullif(btrim(coalesce(p_item ->> 'justificativa_conservacao', '')), '');
  v_obs := nullif(btrim(coalesce(p_item ->> 'observacao', '')), '');
  if v_estado is not null and v_estado not in ('BOM', 'REGULAR', 'RUIM', 'POSSIVELMENTE_INSERVIVEL', 'NAO_AVALIADO') then
    perform private.inventario_erro('CONSERVACAO_INVALIDA');
  end if;
  if not exists (select 1 from public.setores s where s.id = v_set) then
    perform private.inventario_erro('SETOR_OBSERVADO_INVALIDO');
  end if;
  if v_loc is not null and not exists (
       select 1 from public.localizacoes l where l.id = v_loc and l.setor_id = v_set) then
    perform private.inventario_erro('LOCALIZACAO_OBSERVADA_INVALIDA');
  end if;

  -- idempotência
  select * into v_ex from public.inventario_leituras where id = v_id;
  if found then
    if v_ex.sessao_id = p_sessao.id and v_ex.tombamento_lido = v_lido then
      return jsonb_build_object('id', v_id, 'status', 'DUPLICADA', 'resultado', v_ex.resultado,
        'aceite', v_ex.aceite, 'patrimonio_id', v_ex.patrimonio_id);
    end if;
    perform private.inventario_erro('ID_CONFLITANTE');
  end if;

  -- classificação
  select * into v_pat from public.patrimonios p where p.numero_patrimonio = v_norm;
  v_pat_achado := found;
  if not v_pat_achado then
    v_resultado := 'NAO_IDENTIFICADO';
  else
    v_no_escopo := exists (select 1 from public.inventario_escopo_itens e
                           where e.inventario_id = p_inv.id and e.patrimonio_id = v_pat.id
                             and e.versao_saida is null);
    if v_no_escopo then
      v_resultado := case
        when v_set is distinct from v_pat.setor_atual_id
          or (v_loc is not null and v_loc is distinct from v_pat.localizacao_atual_id)
        then 'DIVERGENTE_LOCALIZACAO' else 'ENCONTRADO' end;
    elsif v_pat.setor_atual_id = p_inv.setor_id then
      v_resultado := 'FORA_DO_ESCOPO';
    else
      v_resultado := 'OUTRA_GERENCIA';
    end if;
  end if;

  v_aceite := case when p_inv.status in ('EM_ANDAMENTO', 'EM_CONSOLIDACAO')
                   then 'CONTABILIZAVEL' else 'EVIDENCIA_POSTERIOR' end;

  -- política de conservação (só para bens do escopo que contariam)
  if v_resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO') and v_aceite = 'CONTABILIZAVEL' then
    if p_inv.politica_conservacao = 'OBRIGATORIA' and (v_estado is null or v_estado = 'NAO_AVALIADO') then
      perform private.inventario_erro('CONSERVACAO_OBRIGATORIA');
    end if;
    if p_inv.politica_conservacao = 'NAO_AVALIADO_COM_JUSTIFICATIVA'
       and (v_estado is null or (v_estado = 'NAO_AVALIADO' and char_length(coalesce(v_justif, '')) < 5)) then
      perform private.inventario_erro('CONSERVACAO_OU_JUSTIFICATIVA_OBRIGATORIA');
    end if;
  end if;

  -- relação com outra campanha ativa (pesquisa geral)
  if p_sessao.modo_pesquisa = 'GERAL' and v_pat_achado and v_resultado in ('OUTRA_GERENCIA', 'FORA_DO_ESCOPO') then
    select e.inventario_id into v_rel from public.inventario_escopo_itens e
      join public.inventarios i2 on i2.id = e.inventario_id
     where e.patrimonio_id = v_pat.id and e.versao_saida is null and e.inventario_id <> p_inv.id
       and i2.status in ('EM_ANDAMENTO', 'SUSPENSO', 'EM_CONSOLIDACAO')
     order by i2.criado_em limit 1;
  end if;

  -- trava o patrimônio único ANTES de inserir (serializa sessões concorrentes)
  if v_resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO') and v_aceite = 'CONTABILIZAVEL' then
    insert into public.inventario_encontrados (inventario_id, patrimonio_id)
      values (p_inv.id, v_pat.id) on conflict (inventario_id, patrimonio_id) do nothing;
    perform 1 from public.inventario_encontrados
      where inventario_id = p_inv.id and patrimonio_id = v_pat.id for update;
  end if;

  if v_pat_achado then
    v_nome := nullif(btrim(concat_ws(' ', v_pat.marca, v_pat.modelo, v_pat.descricao)), '');
  end if;

  insert into public.inventario_leituras (
    id, inventario_id, sessao_id, user_id, tombamento_lido, tombamento_normalizado, patrimonio_id,
    metodo, lido_em, versao_escopo_dispositivo, versao_escopo_recebimento, setor_observado_id,
    localizacao_observada_id, nome_equipamento, setor_cadastral_id, localizacao_cadastral_id,
    responsavel_cadastral, posse_cadastral, resultado, aceite, inventario_relacionado_id,
    estado_conservacao, justificativa_conservacao, observacao)
  values (
    v_id, p_inv.id, p_sessao.id, p_sessao.user_id, v_lido, v_norm, case when v_pat_achado then v_pat.id end,
    v_metodo, v_lido_em, v_versao_disp, p_inv.versao_escopo_atual, v_set,
    v_loc, v_nome, case when v_pat_achado then v_pat.setor_atual_id end,
    case when v_pat_achado then v_pat.localizacao_atual_id end,
    case when v_pat_achado then v_pat.responsavel_atual end,
    case when v_pat_achado then v_pat.posse_atual_nome end,
    v_resultado, v_aceite, v_rel, v_estado, v_justif, v_obs)
  on conflict (id) do nothing;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return jsonb_build_object('id', v_id, 'status', 'DUPLICADA');
  end if;

  if v_aceite = 'CONTABILIZAVEL' then
    v_div_tipo := case v_resultado
      when 'DIVERGENTE_LOCALIZACAO' then 'LOCALIZACAO_DIVERGENTE'
      when 'OUTRA_GERENCIA' then 'OUTRA_GERENCIA'
      when 'NAO_IDENTIFICADO' then 'NAO_IDENTIFICADO'
      when 'FORA_DO_ESCOPO' then 'FORA_DO_ESCOPO' end;
    if v_div_tipo is not null then
      insert into public.inventario_divergencias (inventario_id, tipo, patrimonio_id, leitura_id, detalhes)
      values (p_inv.id, v_div_tipo, case when v_pat_achado then v_pat.id end, v_id,
        jsonb_build_object('tombamento_lido', v_lido,
          'setor_observado_id', v_set, 'localizacao_observada_id', v_loc,
          'setor_cadastral_id', case when v_pat_achado then v_pat.setor_atual_id end,
          'localizacao_cadastral_id', case when v_pat_achado then v_pat.localizacao_atual_id end,
          'inventario_relacionado_id', v_rel));
    end if;

    if v_resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO') then
      -- conflito entre conferências: observações diferentes do mesmo bem
      select l.id into v_conf from public.inventario_leituras l
       where l.inventario_id = p_inv.id and l.patrimonio_id = v_pat.id and l.id <> v_id
         and l.aceite = 'CONTABILIZAVEL' and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
         and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)
         and (l.setor_observado_id is distinct from v_set
              or (l.localizacao_observada_id is not null and v_loc is not null
                  and l.localizacao_observada_id is distinct from v_loc))
       order by l.lido_em desc, l.recebido_em desc limit 1;
      if v_conf is not null then
        insert into public.inventario_divergencias (
          inventario_id, tipo, patrimonio_id, leitura_id, leitura_conflitante_id, detalhes)
        values (p_inv.id, 'CONFLITO_ENTRE_CONFERENCIAS', v_pat.id, v_id, v_conf,
          jsonb_build_object('tombamento', v_norm));
      end if;
      perform private.inventario_recalcular_encontrado(p_inv.id, v_pat.id);
    end if;
  end if;

  return jsonb_build_object('id', v_id, 'status', 'ACEITA', 'resultado', v_resultado,
    'aceite', v_aceite, 'patrimonio_id', case when v_pat_achado then v_pat.id end,
    'versao_escopo_recebimento', p_inv.versao_escopo_atual,
    'versao_defasada', coalesce(v_versao_disp < p_inv.versao_escopo_atual, false),
    'conflito', v_conf is not null);
end;
$$;
revoke all on function private.inventario_processar_leitura(public.inventario_sessoes, public.inventarios, jsonb)
  from public, anon, authenticated;

-- =============================================================================
-- 6. RPCs de sessão
-- =============================================================================
create or replace function public.abrir_sessao_inventario(
  p_sessao_id uuid, p_inventario_id uuid, p_dispositivo text, p_localizacao_id uuid,
  p_modo_pesquisa text, p_modo_envio text, p_iniciada_em timestamptz default null,
  p_setor_observado_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_ex public.inventario_sessoes%rowtype;
  v_set uuid;
begin
  if p_sessao_id is null then
    raise exception 'ID da sessão obrigatório' using errcode = '22023';
  end if;
  if p_modo_pesquisa not in ('SOMENTE_GERENCIA', 'GERAL') or p_modo_envio not in ('AUTOMATICO', 'RESERVADO') then
    raise exception 'Modo de pesquisa/envio inválido' using errcode = '22023';
  end if;
  if not (select private.inventario_pode_conferir(p_inventario_id)) then
    raise exception 'Sem permissão para conferir neste inventário' using errcode = '42501';
  end if;

  select * into v_ex from public.inventario_sessoes where id = p_sessao_id;
  if found then
    if v_ex.user_id <> auth.uid() or v_ex.inventario_id <> p_inventario_id then
      raise exception 'Identificador de sessão já utilizado' using errcode = '23505';
    end if;
    return jsonb_build_object('sessao_id', v_ex.id, 'status', v_ex.status, 'repetida', true);
  end if;

  select * into v_inv from public.inventarios where id = p_inventario_id for share;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status <> 'EM_ANDAMENTO' then
    raise exception 'Inventário % não aceita novas sessões', v_inv.status using errcode = '55000';
  end if;

  v_set := coalesce(p_setor_observado_id, v_inv.setor_id);
  if not exists (select 1 from public.setores s where s.id = v_set) then
    raise exception 'Gerência observada inexistente' using errcode = '22023';
  end if;
  if p_localizacao_id is not null and not exists (
       select 1 from public.localizacoes l where l.id = p_localizacao_id and l.setor_id = v_set) then
    raise exception 'Localização não pertence à gerência observada' using errcode = '22023';
  end if;

  insert into public.inventario_sessoes (
    id, inventario_id, user_id, dispositivo, setor_observado_id, localizacao_observada_id,
    modo_pesquisa, modo_envio, iniciada_em)
  values (p_sessao_id, p_inventario_id, auth.uid(), nullif(btrim(coalesce(p_dispositivo, '')), ''),
          v_set, p_localizacao_id, p_modo_pesquisa, p_modo_envio,
          least(coalesce(p_iniciada_em, now()), now()));
  perform private.inventario_registrar_evento(p_inventario_id, 'SESSAO_ABERTA', jsonb_build_object(
    'sessao_id', p_sessao_id, 'modo_pesquisa', p_modo_pesquisa, 'modo_envio', p_modo_envio,
    'localizacao_id', p_localizacao_id));
  return jsonb_build_object('sessao_id', p_sessao_id, 'status', 'ABERTA', 'repetida', false);
end;
$$;

create or replace function public.encerrar_sessao_inventario(
  p_sessao_id uuid, p_observacao text default null, p_encerrada_em timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_s public.inventario_sessoes%rowtype;
begin
  select * into v_s from public.inventario_sessoes where id = p_sessao_id for update;
  if not found then
    raise exception 'Sessão inexistente' using errcode = 'P0002';
  end if;
  if v_s.user_id <> auth.uid()
     and not ((select private.has_permission('inventario.manage')) and (select private.has_perfil('ADMIN', 'GESTOR'))) then
    raise exception 'Sem permissão para encerrar esta sessão' using errcode = '42501';
  end if;
  if v_s.status = 'ENCERRADA' then
    return jsonb_build_object('sessao_id', p_sessao_id, 'status', 'ENCERRADA', 'repetida', true);
  end if;
  update public.inventario_sessoes
     set status = 'ENCERRADA', encerrada_em = greatest(least(coalesce(p_encerrada_em, now()), now()), v_s.iniciada_em),
         observacao_encerramento = nullif(btrim(coalesce(p_observacao, '')), '')
   where id = p_sessao_id;
  perform private.inventario_registrar_evento(v_s.inventario_id, 'SESSAO_ENCERRADA',
    jsonb_build_object('sessao_id', p_sessao_id));
  return jsonb_build_object('sessao_id', p_sessao_id, 'status', 'ENCERRADA', 'repetida', false);
end;
$$;

-- =============================================================================
-- 7. RPC — envio de leituras (automático, reservado total/parcial ou offline)
-- =============================================================================
-- p_leituras: jsonb array (máx. 500) de objetos:
--   { id, tombamento, metodo, lido_em, versao_escopo?, setor_observado_id?,
--     localizacao_observada_id?, estado_conservacao?, justificativa_conservacao?, observacao? }
-- Cada item é independente: um item inválido não impede os demais.
create or replace function public.enviar_leituras_inventario(p_sessao_id uuid, p_leituras jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_s public.inventario_sessoes%rowtype;
  v_inv public.inventarios%rowtype;
  v_item jsonb;
  v_res jsonb;
  v_resultados jsonb := '[]'::jsonb;
  v_ok integer := 0;
  v_dup integer := 0;
  v_rej integer := 0;
  v_state text;
  v_msg text;
begin
  if p_leituras is null or jsonb_typeof(p_leituras) <> 'array' then
    raise exception 'p_leituras deve ser um array' using errcode = '22023';
  end if;
  if jsonb_array_length(p_leituras) > 500 then
    raise exception 'Máximo de 500 leituras por envio' using errcode = '22023';
  end if;

  select * into v_s from public.inventario_sessoes where id = p_sessao_id;
  if not found then
    raise exception 'Sessão inexistente' using errcode = 'P0002';
  end if;
  if v_s.user_id <> auth.uid() then
    raise exception 'Sessão pertence a outro usuário' using errcode = '42501';
  end if;
  if not (select private.inventario_pode_conferir(v_s.inventario_id)) then
    raise exception 'Sem permissão para conferir neste inventário' using errcode = '42501';
  end if;

  -- share: suspensão/cancelamento/finalização (for update) serializam com o envio
  select * into v_inv from public.inventarios where id = v_s.inventario_id for share;
  if v_inv.status = 'SUSPENSO' then
    raise exception 'Inventário suspenso: mantenha as leituras no dispositivo e envie depois'
      using errcode = '55000', hint = 'INVENTARIO_SUSPENSO';
  end if;

  for v_item in select * from jsonb_array_elements(p_leituras) loop
    begin
      v_res := private.inventario_processar_leitura(v_s, v_inv, v_item);
    exception when others then
      get stacked diagnostics v_msg = message_text;
      v_state := sqlstate;
      if v_state in ('40001', '40P01') then
        raise;
      end if;
      v_res := jsonb_build_object('id', v_item ->> 'id', 'status', 'REJEITADA',
        'motivo', case when v_state = 'IV001' then v_msg else 'ERRO_INTERNO' end);
    end;
    v_resultados := v_resultados || jsonb_build_array(v_res);
    case v_res ->> 'status'
      when 'ACEITA' then v_ok := v_ok + 1;
      when 'DUPLICADA' then v_dup := v_dup + 1;
      else v_rej := v_rej + 1;
    end case;
  end loop;

  return jsonb_build_object('sessao_id', p_sessao_id, 'recebidas', jsonb_array_length(p_leituras),
    'aceitas', v_ok, 'duplicadas', v_dup, 'rejeitadas', v_rej,
    'versao_escopo', v_inv.versao_escopo_atual, 'status_inventario', v_inv.status,
    'resultados', v_resultados);
end;
$$;

-- =============================================================================
-- 8. RPCs administrativas — revisão e correção (ADMIN/GESTOR com inventario.manage)
-- =============================================================================
create or replace function public.revisar_divergencia_inventario(
  p_divergencia_id uuid, p_decisao text, p_observacao text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.inventario_divergencias%rowtype;
  v_status text;
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para revisar divergências' using errcode = '42501';
  end if;
  if p_decisao is null or p_decisao not in ('CONFIRMADA', 'DESCARTADA', 'ENCAMINHADA') then
    raise exception 'Decisão inválida' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_observacao, ''))) < 5 then
    raise exception 'Observação obrigatória (mínimo 5 caracteres)' using errcode = '22023';
  end if;
  select * into v_d from public.inventario_divergencias where id = p_divergencia_id for update;
  if not found then
    raise exception 'Divergência inexistente' using errcode = 'P0002';
  end if;
  select i.status into v_status from public.inventarios i where i.id = v_d.inventario_id for share;
  if v_status in ('FINALIZADO', 'APROVADO', 'CANCELADO') then
    raise exception 'Inventário % não permite revisão', v_status using errcode = '55000';
  end if;
  insert into public.inventario_divergencia_revisoes (divergencia_id, decisao, observacao, revisado_por)
  values (p_divergencia_id, p_decisao, btrim(p_observacao), auth.uid());
  update public.inventario_divergencias
     set status = p_decisao, revisada_por = auth.uid(), revisada_em = now()
   where id = p_divergencia_id;
  perform private.inventario_registrar_evento(v_d.inventario_id, 'DIVERGENCIA_REVISADA',
    jsonb_build_object('divergencia_id', p_divergencia_id, 'decisao', p_decisao));
  return jsonb_build_object('divergencia_id', p_divergencia_id, 'status', p_decisao);
end;
$$;

create or replace function public.anular_leitura_inventario(p_leitura_id uuid, p_motivo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_l public.inventario_leituras%rowtype;
  v_status text;
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para anular leituras' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_motivo, ''))) < 10 then
    raise exception 'Motivo obrigatório (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  select * into v_l from public.inventario_leituras where id = p_leitura_id;
  if not found then
    raise exception 'Leitura inexistente' using errcode = 'P0002';
  end if;
  select i.status into v_status from public.inventarios i where i.id = v_l.inventario_id for share;
  if v_status in ('FINALIZADO', 'APROVADO', 'CANCELADO') then
    raise exception 'Inventário % não permite anular leituras', v_status using errcode = '55000';
  end if;
  if v_l.patrimonio_id is not null then
    perform 1 from public.inventario_encontrados
      where inventario_id = v_l.inventario_id and patrimonio_id = v_l.patrimonio_id for update;
  end if;
  insert into public.inventario_leitura_anulacoes (leitura_id, inventario_id, motivo, anulado_por)
  values (p_leitura_id, v_l.inventario_id, btrim(p_motivo), auth.uid())
  on conflict (leitura_id) do nothing;
  if v_l.patrimonio_id is not null then
    perform private.inventario_recalcular_encontrado(v_l.inventario_id, v_l.patrimonio_id);
  end if;
  perform private.inventario_registrar_evento(v_l.inventario_id, 'LEITURA_ANULADA',
    jsonb_build_object('leitura_id', p_leitura_id, 'motivo', btrim(p_motivo)));
  return jsonb_build_object('leitura_id', p_leitura_id, 'anulada', true);
end;
$$;

-- =============================================================================
-- 9. Indicadores-base (contrato de contagem; painel e filtros ficam na Fase 4)
-- =============================================================================
-- Conta SOMENTE leituras enviadas e aceitas. Divergência encontrada conta em
-- "encontrados" e NUNCA é somada de novo.
create or replace function public.inventario_indicadores(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_previstos integer;
  v_enc integer;
  v_div integer;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  if not exists (select 1 from public.inventarios where id = p_inventario_id) then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select count(*) into v_previstos from public.inventario_escopo_itens
    where inventario_id = p_inventario_id and versao_saida is null;
  select count(*) into v_enc from public.inventario_encontrados en
    where en.inventario_id = p_inventario_id and en.qtd_conferencias > 0
      and exists (select 1 from public.inventario_escopo_itens e
                  where e.inventario_id = en.inventario_id and e.patrimonio_id = en.patrimonio_id
                    and e.versao_saida is null);
  select count(*) into v_div from public.inventario_encontrados en
    where en.inventario_id = p_inventario_id and en.qtd_conferencias > 0
      and exists (select 1 from public.inventario_escopo_itens e
                  where e.inventario_id = en.inventario_id and e.patrimonio_id = en.patrimonio_id
                    and e.versao_saida is null)
      and exists (select 1 from public.inventario_divergencias d
                  where d.inventario_id = en.inventario_id and d.patrimonio_id = en.patrimonio_id
                    and d.tipo in ('LOCALIZACAO_DIVERGENTE', 'CONFLITO_ENTRE_CONFERENCIAS')
                    and d.status <> 'DESCARTADA'
                    and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id));
  return jsonb_build_object(
    'inventario_id', p_inventario_id,
    'previstos', v_previstos,
    'encontrados_unicos', v_enc,
    'encontrados_sem_divergencia', v_enc - v_div,
    'encontrados_com_divergencia', v_div,
    'pendentes_conferencia', v_previstos - v_enc,
    'divergencias_pendentes_revisao', (select count(*) from public.inventario_divergencias d
        where d.inventario_id = p_inventario_id and d.status = 'PENDENTE'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)),
    'ocorrencias_outra_gerencia', (select count(*) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL' and l.resultado = 'OUTRA_GERENCIA'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)),
    'ocorrencias_fora_do_escopo', (select count(*) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL' and l.resultado = 'FORA_DO_ESCOPO'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)),
    'nao_identificados', (select count(*) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL' and l.resultado = 'NAO_IDENTIFICADO'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)),
    'evidencias_posteriores', (select count(*) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'EVIDENCIA_POSTERIOR'),
    'sessoes_abertas', (select count(*) from public.inventario_sessoes s
        where s.inventario_id = p_inventario_id and s.status = 'ABERTA'),
    'sessoes_encerradas', (select count(*) from public.inventario_sessoes s
        where s.inventario_id = p_inventario_id and s.status = 'ENCERRADA'));
end;
$$;

-- =============================================================================
-- 10. Grants
-- =============================================================================
revoke all on function public.abrir_sessao_inventario(uuid, uuid, text, uuid, text, text, timestamptz, uuid) from public, anon;
grant execute on function public.abrir_sessao_inventario(uuid, uuid, text, uuid, text, text, timestamptz, uuid) to authenticated;
revoke all on function public.encerrar_sessao_inventario(uuid, text, timestamptz) from public, anon;
grant execute on function public.encerrar_sessao_inventario(uuid, text, timestamptz) to authenticated;
revoke all on function public.enviar_leituras_inventario(uuid, jsonb) from public, anon;
grant execute on function public.enviar_leituras_inventario(uuid, jsonb) to authenticated;
revoke all on function public.revisar_divergencia_inventario(uuid, text, text) from public, anon;
grant execute on function public.revisar_divergencia_inventario(uuid, text, text) to authenticated;
revoke all on function public.anular_leitura_inventario(uuid, text) from public, anon;
grant execute on function public.anular_leitura_inventario(uuid, text) to authenticated;
revoke all on function public.inventario_indicadores(uuid) from public, anon;
grant execute on function public.inventario_indicadores(uuid) to authenticated;
