-- InvTec — Módulo de Inventário Patrimonial, FASE 5 (parte A): CONSOLIDAÇÃO,
-- FINALIZAÇÃO TÉCNICA E HISTÓRICO "DA ÉPOCA" × "REPROCESSADO".
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Depende das Fases 1–4.
--
-- Máquina de estados (trigger no banco, além das RPCs):
--   EM_ANDAMENTO → SUSPENSO | EM_CONSOLIDACAO | CANCELADO
--   SUSPENSO     → EM_ANDAMENTO | CANCELADO
--   EM_CONSOLIDACAO → FINALIZADO | EM_ANDAMENTO (só ADMIN, reverter) | CANCELADO
--   FINALIZADO   → APROVADO | DEVOLVIDO        (parte B: aprovação)
--   DEVOLVIDO    → FINALIZADO (nova revisão documental) | CANCELADO
--   APROVADO, CANCELADO: terminais.
--
-- Concorrência: envio de leituras toma FOR SHARE na linha do inventário;
-- finalizar/iniciar consolidação tomam FOR UPDATE. Logo, uma leitura em curso
-- é aceita INTEIRA antes do congelamento, ou espera e vira EVIDENCIA_POSTERIOR.
--
-- O servidor só conhece o que foi ENVIADO. "Sem pendências no banco" NUNCA
-- significa "todos os dispositivos sincronizados"; sessões podem declarar
-- pendências locais (declaração do dispositivo, não verificável).
--
-- Fotos: não há armazenamento real; campanha com política de fotos diferente
-- de OPCIONAIS não pode ser aberta nem finalizada (restrição TEMPORÁRIA).
-- Para liberar no futuro, basta uma migration que faça
-- private.inventario_fotos_suportadas() devolver true E implemente a verificação.

-- =============================================================================
-- 1. Permissão de aprovação e restrição temporária de fotos
-- =============================================================================
insert into public.permissions (permission_key, modulo, descricao) values
  ('inventario.aprovar', 'inventario', 'Aprovar ou devolver internamente o relatório de inventário (ADMIN/GESTOR). Não é assinatura nem homologação externa');
insert into public.role_permissions (perfil, permission_key) values
  ('ADMIN', 'inventario.aprovar'), ('GESTOR', 'inventario.aprovar');

create or replace function private.inventario_fotos_suportadas()
returns boolean
language sql
immutable
set search_path = ''
as $$ select false; $$;
revoke all on function private.inventario_fotos_suportadas() from public, anon, authenticated;

create or replace function private.inventario_bloqueia_politica_fotos()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.politica_fotos <> 'OPCIONAIS' and not private.inventario_fotos_suportadas() then
    raise exception 'Política de fotografias "%" indisponível: o armazenamento de evidências fotográficas ainda não existe', new.politica_fotos
      using errcode = '55000', hint = 'EVIDENCIA_FOTOGRAFICA_INDISPONIVEL';
  end if;
  return new;
end;
$$;
create trigger trg_inventarios_politica_fotos
  before insert on public.inventarios
  for each row execute function private.inventario_bloqueia_politica_fotos();

-- =============================================================================
-- 2. Máquina de estados + proteção dos dados congelados
-- =============================================================================
create or replace function private.inventario_status_terminal()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status is distinct from old.status and not (
       (old.status = 'EM_ANDAMENTO' and new.status in ('SUSPENSO', 'EM_CONSOLIDACAO', 'CANCELADO'))
    or (old.status = 'SUSPENSO' and new.status in ('EM_ANDAMENTO', 'CANCELADO'))
    or (old.status = 'EM_CONSOLIDACAO' and new.status in ('FINALIZADO', 'EM_ANDAMENTO', 'CANCELADO'))
    or (old.status = 'FINALIZADO' and new.status in ('APROVADO', 'DEVOLVIDO'))
    or (old.status = 'DEVOLVIDO' and new.status in ('FINALIZADO', 'CANCELADO'))) then
    raise exception 'Transição de estado inválida: % → %', old.status, new.status using errcode = '55000';
  end if;
  return new;
end;
$$;

-- Resultados congelados: nenhuma revisão de divergência / anulação depois da finalização.
create or replace function private.inventario_exige_nao_congelado(p_inventario_id uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_status text;
begin
  select i.status into v_status from public.inventarios i where i.id = p_inventario_id;
  if v_status in ('FINALIZADO', 'APROVADO', 'DEVOLVIDO', 'CANCELADO') then
    raise exception 'Resultados do inventário (%) estão congelados; registre uma correção posterior', v_status
      using errcode = '55000', hint = 'RESULTADO_CONGELADO';
  end if;
end;
$$;

create or replace function private.trg_inventario_congelado_por_inventario()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform private.inventario_exige_nao_congelado(new.inventario_id);
  return new;
end;
$$;
create trigger trg_inv_anulacoes_congelado before insert on public.inventario_leitura_anulacoes
  for each row execute function private.trg_inventario_congelado_por_inventario();

create or replace function private.trg_inventario_congelado_revisoes()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_inv uuid;
begin
  select d.inventario_id into v_inv from public.inventario_divergencias d where d.id = new.divergencia_id;
  perform private.inventario_exige_nao_congelado(v_inv);
  return new;
end;
$$;
create trigger trg_inv_revisoes_congelado before insert on public.inventario_divergencia_revisoes
  for each row execute function private.trg_inventario_congelado_revisoes();
create trigger trg_inv_divergencias_congelado before update on public.inventario_divergencias
  for each row execute function private.trg_inventario_congelado_por_inventario();

-- =============================================================================
-- 3. Pendências declaradas pelos dispositivos
-- =============================================================================
alter table public.inventario_sessoes
  add column pendentes_declarados integer not null default 0,
  add column pendentes_declarados_em timestamptz,
  add constraint inventario_sessoes_pendentes_nao_negativo check (pendentes_declarados >= 0);

create or replace function public.declarar_pendencias_sessao(
  p_sessao_id uuid, p_qtd integer, p_motivo text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_s public.inventario_sessoes%rowtype;
  v_inv public.inventarios%rowtype;
  v_gestor boolean;
begin
  if p_qtd is null or p_qtd < 0 or p_qtd > 100000 then
    raise exception 'Quantidade inválida' using errcode = '22023';
  end if;
  select * into v_s from public.inventario_sessoes where id = p_sessao_id;
  if not found then
    raise exception 'Sessão inexistente' using errcode = 'P0002';
  end if;
  v_gestor := (select private.has_permission('inventario.manage')) and (select private.has_perfil('ADMIN', 'GESTOR'));
  if v_s.user_id = auth.uid() then
    if not (select private.inventario_pode_conferir(v_s.inventario_id)) then
      raise exception 'Sem permissão para conferir neste inventário' using errcode = '42501';
    end if;
  elsif v_gestor then
    -- gestão só pode DESCARTAR a pendência (zerar), com motivo
    if p_qtd <> 0 or char_length(btrim(coalesce(p_motivo, ''))) < 10 then
      raise exception 'A gestão só pode zerar a pendência declarada, com motivo (mín. 10 caracteres)' using errcode = '22023';
    end if;
  else
    raise exception 'Sem permissão para esta sessão' using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = v_s.inventario_id for share;
  if v_inv.status in ('FINALIZADO', 'APROVADO', 'DEVOLVIDO', 'CANCELADO') then
    raise exception 'Inventário % encerrado: pendências não podem mais ser declaradas', v_inv.status
      using errcode = '55000';
  end if;
  update public.inventario_sessoes set pendentes_declarados = p_qtd, pendentes_declarados_em = now()
   where id = p_sessao_id;
  perform private.inventario_registrar_evento(v_s.inventario_id, 'PENDENCIA_SESSAO_DECLARADA',
    jsonb_build_object('sessao_id', p_sessao_id, 'qtd', p_qtd, 'anterior', v_s.pendentes_declarados,
                       'por_gestao', v_s.user_id <> auth.uid(), 'motivo', nullif(btrim(coalesce(p_motivo, '')), '')));
  return jsonb_build_object('sessao_id', p_sessao_id, 'pendentes_declarados', p_qtd);
end;
$$;

-- Pendências conhecidas pelo SERVIDOR (interno; reutilizado por prontidão e finalização)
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
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)));
$$;
revoke all on function private.inventario_pendencias(uuid) from public, anon, authenticated;

-- =============================================================================
-- 4. Consolidação
-- =============================================================================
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

create or replace function public.iniciar_consolidacao_inventario(
  p_inventario_id uuid, p_observacao text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para iniciar a consolidação' using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status = 'EM_CONSOLIDACAO' then
    return jsonb_build_object('status', 'EM_CONSOLIDACAO', 'repetida', true,
                              'prontidao', public.inventario_prontidao_finalizacao(p_inventario_id));
  end if;
  if v_inv.status <> 'EM_ANDAMENTO' then
    raise exception 'Só é possível consolidar um inventário em andamento (atual: %)', v_inv.status using errcode = '55000';
  end if;
  update public.inventarios set status = 'EM_CONSOLIDACAO' where id = p_inventario_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'CONSOLIDACAO_INICIADA',
    jsonb_build_object('observacao', nullif(btrim(coalesce(p_observacao, '')), ''),
                       'pendencias', private.inventario_pendencias(p_inventario_id)));
  return jsonb_build_object('status', 'EM_CONSOLIDACAO', 'repetida', false,
                            'prontidao', public.inventario_prontidao_finalizacao(p_inventario_id));
end;
$$;

create or replace function public.reverter_consolidacao_inventario(p_inventario_id uuid, p_justificativa text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
begin
  if not (select private.has_perfil('ADMIN')) or not (select private.has_permission('inventario.manage')) then
    raise exception 'Somente ADMIN pode reverter a consolidação' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
    raise exception 'Justificativa obrigatória (mínimo 10 caracteres)' using errcode = '22023';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_inv.status = 'EM_ANDAMENTO' then
    return jsonb_build_object('status', 'EM_ANDAMENTO', 'repetida', true);
  end if;
  if v_inv.status <> 'EM_CONSOLIDACAO' then
    raise exception 'Só é possível reverter uma consolidação em curso (atual: %)', v_inv.status using errcode = '55000';
  end if;
  update public.inventarios set status = 'EM_ANDAMENTO' where id = p_inventario_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'CONSOLIDACAO_REVERTIDA',
    jsonb_build_object('justificativa', btrim(p_justificativa)));
  return jsonb_build_object('status', 'EM_ANDAMENTO', 'repetida', false);
end;
$$;

-- =============================================================================
-- 5. Resultados congelados
-- =============================================================================
create table public.inventario_resultados (
  inventario_id uuid primary key references public.inventarios (id) on delete restrict,
  versao_escopo integer not null,
  tipo_finalizacao text not null,
  finalizado_por uuid not null references public.profiles (id) on delete restrict,
  finalizado_em timestamptz not null default now(),
  justificativa text,
  ressalvas text,
  pendencias_na_finalizacao jsonb not null,
  indicadores jsonb not null,
  bloqueios_liberados integer not null default 0,
  sessoes_encerradas_na_finalizacao integer not null default 0,
  hash_resultado text not null,
  ressalva_sincronizacao text not null default
    'O servidor registra apenas leituras enviadas. Leituras armazenadas exclusivamente em dispositivos desconectados não podem ser verificadas.',
  constraint inventario_resultados_tipo check (tipo_finalizacao in ('NORMAL', 'EXCEPCIONAL')),
  constraint inventario_resultados_excepcional check (
    tipo_finalizacao = 'NORMAL' or char_length(btrim(coalesce(justificativa, ''))) >= 20),
  constraint inventario_resultados_hash check (hash_resultado ~ '^[0-9a-f]{64}$')
);

create table public.inventario_resultado_itens (
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,
  versao_escopo integer not null,
  resultado_final text not null,
  qtd_conferencias integer not null,
  primeira_lido_em timestamptz,
  ultima_lido_em timestamptz,
  ultima_leitura_id uuid references public.inventario_leituras (id) on delete restrict,
  setor_observado_id uuid,
  localizacao_observada_id uuid,
  estado_conservacao text,
  primary key (inventario_id, patrimonio_id),
  constraint inventario_resultado_itens_resultado check (resultado_final in (
    'ENCONTRADO_SEM_DIVERGENCIA', 'ENCONTRADO_COM_DIVERGENCIA', 'NAO_ENCONTRADO'))
);
create index inventario_resultado_itens_res_idx on public.inventario_resultado_itens (inventario_id, resultado_final);

create table public.inventario_correcoes_posteriores (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.inventarios (id) on delete restrict,
  tipo text not null,
  descricao text not null,
  patrimonio_id uuid references public.patrimonios (id) on delete restrict,
  leitura_id uuid references public.inventario_leituras (id) on delete restrict,
  registrado_por uuid not null references public.profiles (id) on delete restrict,
  registrado_em timestamptz not null default now(),
  constraint inventario_correcoes_tipo check (tipo in ('ANULACAO_LEITURA', 'REVISAO_DIVERGENCIA', 'CORRECAO_CADASTRAL', 'OUTRA')),
  constraint inventario_correcoes_desc check (char_length(btrim(descricao)) >= 10)
);

create trigger trg_inv_resultados_imutavel before update or delete on public.inventario_resultados
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_resultados_imutavel_t before truncate on public.inventario_resultados
  for each statement execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_resultado_itens_imutavel before update or delete on public.inventario_resultado_itens
  for each row execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_resultado_itens_imutavel_t before truncate on public.inventario_resultado_itens
  for each statement execute function private.inventario_bloquear_alteracao();
create trigger trg_inv_correcoes_imutavel before update or delete on public.inventario_correcoes_posteriores
  for each row execute function private.inventario_bloquear_alteracao();

alter table public.inventario_resultados enable row level security;
alter table public.inventario_resultado_itens enable row level security;
alter table public.inventario_correcoes_posteriores enable row level security;
create policy inventario_resultados_select on public.inventario_resultados
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_resultado_itens_select on public.inventario_resultado_itens
  for select to authenticated using ((select private.has_permission('inventario.view')));
create policy inventario_correcoes_select on public.inventario_correcoes_posteriores
  for select to authenticated using ((select private.has_permission('inventario.view')));
revoke all on table public.inventario_resultados, public.inventario_resultado_itens,
  public.inventario_correcoes_posteriores from public, anon, authenticated;
grant select on table public.inventario_resultados, public.inventario_resultado_itens,
  public.inventario_correcoes_posteriores to authenticated;

-- =============================================================================
-- 6. Finalização técnica
-- =============================================================================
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

  v_pend := private.inventario_pendencias(p_inventario_id);
  v_bloqueada := (v_pend ->> 'sessoes_abertas')::int > 0
              or (v_pend ->> 'sessoes_com_pendencia_declarada')::int > 0
              or (v_pend ->> 'divergencias_pendentes_revisao')::int > 0;
  if v_bloqueada and not p_excepcional then
    raise exception 'Finalização normal bloqueada: % sessão(ões) aberta(s), % com envio pendente declarado, % divergência(s) pendente(s) de revisão',
      v_pend ->> 'sessoes_abertas', v_pend ->> 'sessoes_com_pendencia_declarada', v_pend ->> 'divergencias_pendentes_revisao'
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

create or replace function public.inventario_resultado_final(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.inventario_resultados%rowtype;
  v_status text;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select * into v_r from public.inventario_resultados where inventario_id = p_inventario_id;
  if not found then
    raise exception 'Inventário ainda não finalizado' using errcode = 'P0002';
  end if;
  select i.status into v_status from public.inventarios i where i.id = p_inventario_id;
  return jsonb_build_object('visao', 'CONGELADO_NA_FINALIZACAO', 'status_atual', v_status,
    'versao_escopo', v_r.versao_escopo, 'tipo_finalizacao', v_r.tipo_finalizacao,
    'finalizado_por', v_r.finalizado_por, 'finalizado_em', v_r.finalizado_em,
    'justificativa', v_r.justificativa, 'ressalvas', v_r.ressalvas,
    'pendencias_na_finalizacao', v_r.pendencias_na_finalizacao, 'indicadores', v_r.indicadores,
    'bloqueios_liberados', v_r.bloqueios_liberados, 'hash_resultado', v_r.hash_resultado,
    'ressalva_sincronizacao', v_r.ressalva_sincronizacao,
    'evidencias_posteriores_atuais', (select count(*) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'EVIDENCIA_POSTERIOR'));
end;
$$;

create or replace function public.inventario_listar_resultado_itens(
  p_inventario_id uuid, p_resultado text default null, p_limite integer default 50,
  p_cursor_numero text default null, p_cursor_patrimonio_id uuid default null)
returns table (
  patrimonio_id uuid, numero_patrimonio text, descricao text, localizacao_cadastral text,
  resultado_final text, qtd_conferencias integer, primeira_lido_em timestamptz, ultima_lido_em timestamptz,
  localizacao_observada_id uuid, estado_conservacao text)
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  return query
  select ri.patrimonio_id, f.numero_patrimonio, f.descricao, f.localizacao_nome, ri.resultado_final,
         ri.qtd_conferencias, ri.primeira_lido_em, ri.ultima_lido_em, ri.localizacao_observada_id, ri.estado_conservacao
    from public.inventario_resultado_itens ri
    join public.inventario_fotografia_itens f on f.inventario_id = ri.inventario_id and f.patrimonio_id = ri.patrimonio_id
   where ri.inventario_id = p_inventario_id
     and (p_resultado is null or ri.resultado_final = p_resultado)
     and (p_cursor_patrimonio_id is null
          or (coalesce(f.numero_patrimonio, ''), ri.patrimonio_id) > (coalesce(p_cursor_numero, ''), p_cursor_patrimonio_id))
   order by coalesce(f.numero_patrimonio, ''), ri.patrimonio_id
   limit least(greatest(coalesce(p_limite, 50), 1), 200);
end;
$$;

create or replace function public.registrar_correcao_posterior_inventario(
  p_inventario_id uuid, p_tipo text, p_descricao text,
  p_patrimonio_id uuid default null, p_leitura_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_id uuid;
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para registrar correção posterior' using errcode = '42501';
  end if;
  select status into v_status from public.inventarios where id = p_inventario_id for share;
  if v_status is null then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v_status not in ('FINALIZADO', 'DEVOLVIDO', 'APROVADO') then
    raise exception 'Correções posteriores só se aplicam a inventário finalizado (atual: %)', v_status using errcode = '55000';
  end if;
  insert into public.inventario_correcoes_posteriores (inventario_id, tipo, descricao, patrimonio_id, leitura_id, registrado_por)
  values (p_inventario_id, p_tipo, btrim(p_descricao), p_patrimonio_id, p_leitura_id, auth.uid())
  returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'CORRECAO_POSTERIOR_REGISTRADA',
    jsonb_build_object('correcao_id', v_id, 'tipo', p_tipo));
  return jsonb_build_object('correcao_id', v_id, 'altera_resultado_congelado', false);
end;
$$;

-- =============================================================================
-- 7. Histórico "da época" × "reprocessado" (substitui as funções da Fase 4)
-- =============================================================================
-- ÉPOCA: só considera anulações registradas ATÉ o fim da janela (o que o sistema
-- sabia naquele momento). REPROCESSADO: aplica todas as anulações de hoje.
-- Contratos substituídos (colunas renomeadas): não há consumidor nem produção.
drop function public.inventario_evolucao_escopo(uuid);
create function public.inventario_evolucao_escopo(p_inventario_id uuid)
returns table (
  versao integer, vigente boolean, criado_em timestamptz, criado_por uuid, justificativa text,
  criterios_status text[], adicionados integer, retirados integer, previstos bigint,
  encontrados_epoca bigint, percentual_epoca numeric,
  encontrados_reprocessado bigint, percentual_reprocessado numeric)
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
  with v as (
    select sv.versao as ver, sv.criado_em as ini, sv.criado_por as por, sv.justificativa as just,
           sv.criterios_status as crit, sv.qtd_adicionados as ad, sv.qtd_retirados as ret,
           lead(sv.criado_em) over (order by sv.versao) as fim
      from public.inventario_escopo_versoes sv where sv.inventario_id = p_inventario_id),
  calc as (
    select v.*,
      (select count(*) from public.inventario_escopo_itens e
        where e.inventario_id = p_inventario_id and e.versao_entrada <= v.ver
          and (e.versao_saida is null or e.versao_saida > v.ver)) as prev,
      (select count(distinct l.patrimonio_id) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL'
          and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
          and (v.fim is null or l.recebido_em < v.fim)
          and not exists (select 1 from public.inventario_leitura_anulacoes a
                           where a.leitura_id = l.id and (v.fim is null or a.anulado_em < v.fim) and a.anulado_em <= now())
          and exists (select 1 from public.inventario_escopo_itens e
                       where e.inventario_id = p_inventario_id and e.patrimonio_id = l.patrimonio_id
                         and e.versao_entrada <= v.ver and (e.versao_saida is null or e.versao_saida > v.ver))) as enc_e,
      (select count(distinct l.patrimonio_id) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL'
          and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
          and (v.fim is null or l.recebido_em < v.fim)
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)
          and exists (select 1 from public.inventario_escopo_itens e
                       where e.inventario_id = p_inventario_id and e.patrimonio_id = l.patrimonio_id
                         and e.versao_entrada <= v.ver and (e.versao_saida is null or e.versao_saida > v.ver))) as enc_r
      from v)
  select c.ver, c.fim is null, c.ini, c.por, c.just, c.crit::text[], c.ad, c.ret, c.prev,
         c.enc_e, case when c.prev > 0 then round(100.0 * c.enc_e / c.prev, 2) end,
         c.enc_r, case when c.prev > 0 then round(100.0 * c.enc_r / c.prev, 2) end
    from calc c order by c.ver;
end;
$$;
revoke all on function public.inventario_evolucao_escopo(uuid) from public, anon;
grant execute on function public.inventario_evolucao_escopo(uuid) to authenticated;

drop function public.inventario_evolucao_conferencia(uuid, text, timestamptz, timestamptz);
create function public.inventario_evolucao_conferencia(
  p_inventario_id uuid, p_intervalo text default 'dia',
  p_de timestamptz default null, p_ate timestamptz default null)
returns table (
  periodo timestamptz,
  leituras_validas_epoca bigint, acumulado_encontrados_epoca bigint,
  leituras_validas_reprocessado bigint, novos_encontrados_reprocessado bigint,
  acumulado_encontrados_reprocessado bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ini timestamptz;
  v_fim timestamptz;
  v_passo interval;
  v_un text;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  if p_intervalo not in ('hora', 'dia') then
    raise exception 'Intervalo deve ser hora ou dia' using errcode = '22023';
  end if;
  v_un := case p_intervalo when 'hora' then 'hour' else 'day' end;
  v_passo := case p_intervalo when 'hora' then interval '1 hour' else interval '1 day' end;
  select date_trunc(v_un, min(l.recebido_em)), date_trunc(v_un, max(l.recebido_em))
    into v_ini, v_fim from public.inventario_leituras l where l.inventario_id = p_inventario_id;
  if v_ini is null then
    return;
  end if;
  v_ini := greatest(v_ini, coalesce(date_trunc(v_un, p_de), v_ini));
  v_fim := least(v_fim, coalesce(date_trunc(v_un, p_ate), v_fim));
  if v_fim < v_ini then
    return;
  end if;
  if (extract(epoch from (v_fim - v_ini)) / extract(epoch from v_passo)) > 1000 then
    raise exception 'Intervalo muito grande (máx. 1000 períodos)' using errcode = '22023';
  end if;

  return query
  with validas as (
    select l.id as lid, l.patrimonio_id as pid, l.recebido_em as em, an.anulado_em as anul
      from public.inventario_leituras l
      left join public.inventario_leitura_anulacoes an on an.leitura_id = l.id
     where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL'
       and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')),
  primeiras as (
    select vv.pid, min(vv.em) as em from validas vv
     where vv.anul is null
       and exists (select 1 from public.inventario_escopo_itens e
                    where e.inventario_id = p_inventario_id and e.patrimonio_id = vv.pid and e.versao_saida is null)
     group by vv.pid),
  base as (
    select g as periodo, g + v_passo as fim_g,
           (select coalesce(max(sv.versao), 1) from public.inventario_escopo_versoes sv
             where sv.inventario_id = p_inventario_id and sv.criado_em < g + v_passo) as vt
      from generate_series(date_trunc(v_un, (select min(l2.recebido_em) from public.inventario_leituras l2
                                              where l2.inventario_id = p_inventario_id)), v_fim, v_passo) g),
  calc as (
    select b.periodo,
      (select count(*) from validas vv where vv.em >= b.periodo and vv.em < b.fim_g
          and (vv.anul is null or vv.anul >= b.fim_g)) as lv_e,
      (select count(distinct vv.pid) from validas vv
        where vv.em < b.fim_g and (vv.anul is null or vv.anul >= b.fim_g)
          and exists (select 1 from public.inventario_escopo_itens e
                       where e.inventario_id = p_inventario_id and e.patrimonio_id = vv.pid
                         and e.versao_entrada <= b.vt and (e.versao_saida is null or e.versao_saida > b.vt))) as ac_e,
      (select count(*) from validas vv where vv.em >= b.periodo and vv.em < b.fim_g and vv.anul is null) as lv_r,
      (select count(*) from primeiras pp where pp.em >= b.periodo and pp.em < b.fim_g) as ne_r
      from base b)
  select c.periodo, c.lv_e, c.ac_e, c.lv_r, c.ne_r, sum(c.ne_r) over (order by c.periodo)::bigint
    from calc c where c.periodo >= v_ini order by c.periodo;
end;
$$;
revoke all on function public.inventario_evolucao_conferencia(uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function public.inventario_evolucao_conferencia(uuid, text, timestamptz, timestamptz) to authenticated;

-- =============================================================================
-- 8. Grants
-- =============================================================================
revoke all on function public.declarar_pendencias_sessao(uuid, integer, text) from public, anon;
grant execute on function public.declarar_pendencias_sessao(uuid, integer, text) to authenticated;
revoke all on function public.inventario_prontidao_finalizacao(uuid) from public, anon;
grant execute on function public.inventario_prontidao_finalizacao(uuid) to authenticated;
revoke all on function public.iniciar_consolidacao_inventario(uuid, text) from public, anon;
grant execute on function public.iniciar_consolidacao_inventario(uuid, text) to authenticated;
revoke all on function public.reverter_consolidacao_inventario(uuid, text) from public, anon;
grant execute on function public.reverter_consolidacao_inventario(uuid, text) to authenticated;
revoke all on function public.finalizar_inventario(uuid, boolean, text, text) from public, anon;
grant execute on function public.finalizar_inventario(uuid, boolean, text, text) to authenticated;
revoke all on function public.inventario_resultado_final(uuid) from public, anon;
grant execute on function public.inventario_resultado_final(uuid) to authenticated;
revoke all on function public.inventario_listar_resultado_itens(uuid, text, integer, text, uuid) from public, anon;
grant execute on function public.inventario_listar_resultado_itens(uuid, text, integer, text, uuid) to authenticated;
revoke all on function public.registrar_correcao_posterior_inventario(uuid, text, text, uuid, uuid) from public, anon;
grant execute on function public.registrar_correcao_posterior_inventario(uuid, text, text, uuid, uuid) to authenticated;

-- Realtime: a mudança de estado já é publicada por public.inventarios.
