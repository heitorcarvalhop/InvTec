-- InvTec — Módulo de Inventário Patrimonial, FASE 4: ACOMPANHAMENTO (banco).
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Depende das
-- migrations das Fases 1–3. Sem interface: só estruturas e RPCs de leitura
-- para o futuro painel Flutter.
--
-- Princípios:
--   * UMA regra de contagem: a view interna private.v_inventario_encontrados_vigentes
--     (patrimônio único, no escopo VIGENTE, com ≥1 leitura contabilizável não
--     anulada, + marca de divergência). Indicadores, progresso por localização
--     e listagens usam essa mesma fonte — nada de cálculo duplicado.
--   * Duplicadas (contam 1x), anuladas, evidências posteriores, fora do escopo,
--     outras gerências e não identificadas NUNCA entram em "encontrados".
--     Leituras reservadas/offline não chegaram ao servidor, logo não existem aqui.
--   * Listagens são paginadas (keyset), com teto de 200 linhas por chamada.
--   * Listagens em SECURITY INVOKER: valem as policies RLS (inventario.view).
--     Listas de pendentes usam a FOTOGRAFIA da campanha (não tocam patrimonios),
--     então não exigem patrimonio.view nem varrem o cadastro.
--   * Tempo real: tabelas de baixo volume entram na publicação supabase_realtime;
--     o Realtime avalia o RLS (inventario.view) por assinante.

-- =============================================================================
-- 1. Índices (somente os que as consultas novas usam)
-- =============================================================================
create index inventario_leituras_cursor_idx
  on public.inventario_leituras (inventario_id, recebido_em desc, id desc);
create index inventario_leituras_user_idx
  on public.inventario_leituras (inventario_id, user_id);
create index inventario_leituras_tomb_idx
  on public.inventario_leituras (inventario_id, tombamento_normalizado text_pattern_ops);
create index inventario_fotografia_loc_idx
  on public.inventario_fotografia_itens (inventario_id, localizacao_id);
create index inventario_fotografia_num_idx
  on public.inventario_fotografia_itens (inventario_id, numero_patrimonio text_pattern_ops, patrimonio_id);
create index inventario_divergencias_cursor_idx
  on public.inventario_divergencias (inventario_id, criado_em desc, id desc);

-- =============================================================================
-- 2. Fonte única da contagem (interna)
-- =============================================================================
create view private.v_inventario_encontrados_vigentes as
select en.inventario_id, en.patrimonio_id, en.qtd_conferencias, en.primeira_lido_em,
       en.ultima_lido_em, en.resultado_vigente,
       exists (
         select 1 from public.inventario_divergencias d
          where d.inventario_id = en.inventario_id and d.patrimonio_id = en.patrimonio_id
            and d.tipo in ('LOCALIZACAO_DIVERGENTE', 'CONFLITO_ENTRE_CONFERENCIAS')
            and d.status <> 'DESCARTADA'
            and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)
       ) as com_divergencia
  from public.inventario_encontrados en
 where en.qtd_conferencias > 0
   and exists (select 1 from public.inventario_escopo_itens e
                where e.inventario_id = en.inventario_id and e.patrimonio_id = en.patrimonio_id
                  and e.versao_saida is null);
revoke all on private.v_inventario_encontrados_vigentes from public, anon, authenticated;

-- =============================================================================
-- 3. Indicadores (substitui a versão da Fase 3; mesma assinatura, chaves antigas mantidas)
-- =============================================================================
create or replace function public.inventario_indicadores(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_previstos integer;
  v_enc integer;
  v_div integer;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select * into v_inv from public.inventarios where id = p_inventario_id;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select count(*) into v_previstos from public.inventario_escopo_itens
    where inventario_id = p_inventario_id and versao_saida is null;
  select count(*), count(*) filter (where v.com_divergencia) into v_enc, v_div
    from private.v_inventario_encontrados_vigentes v where v.inventario_id = p_inventario_id;
  return jsonb_build_object(
    'inventario_id', p_inventario_id,
    'status', v_inv.status,
    'versao_escopo', v_inv.versao_escopo_atual,
    'previstos', v_previstos,
    'encontrados_unicos', v_enc,
    'encontrados_sem_divergencia', v_enc - v_div,
    'encontrados_com_divergencia', v_div,
    'pendentes_conferencia', v_previstos - v_enc,
    'percentual_conferido', case when v_previstos > 0 then round(100.0 * v_enc / v_previstos, 2) end,
    'divergencias_pendentes_revisao', (select count(*) from public.inventario_divergencias d
        where d.inventario_id = p_inventario_id and d.status = 'PENDENTE'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)),
    'divergencias_em_analise', (select count(*) from public.inventario_divergencias d
        where d.inventario_id = p_inventario_id and d.status = 'ENCAMINHADA'
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)),
    'divergencias_confirmadas', (select count(*) from public.inventario_divergencias d
        where d.inventario_id = p_inventario_id and d.status = 'CONFIRMADA'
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
    'leituras_validas', (select count(*) from public.inventario_leituras l
        where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL'
          and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)),
    'leituras_anuladas', (select count(*) from public.inventario_leitura_anulacoes a
        where a.inventario_id = p_inventario_id),
    'sessoes_abertas', (select count(*) from public.inventario_sessoes s
        where s.inventario_id = p_inventario_id and s.status = 'ABERTA'),
    'sessoes_encerradas', (select count(*) from public.inventario_sessoes s
        where s.inventario_id = p_inventario_id and s.status = 'ENCERRADA'));
end;
$$;

-- =============================================================================
-- 4. Progresso por localização cadastral (da fotografia: estável durante a campanha)
-- =============================================================================
create or replace function public.inventario_progresso_por_localizacao(p_inventario_id uuid)
returns table (
  localizacao_id uuid, localizacao_nome text, previstos bigint,
  encontrados bigint, com_divergencia bigint, pendentes bigint)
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
  select f.localizacao_id, coalesce(f.localizacao_nome, 'Sem localização'),
         count(*), count(v.patrimonio_id),
         count(*) filter (where v.com_divergencia),
         count(*) - count(v.patrimonio_id)
    from public.inventario_escopo_itens e
    join public.inventario_fotografia_itens f
      on f.inventario_id = e.inventario_id and f.patrimonio_id = e.patrimonio_id
    left join private.v_inventario_encontrados_vigentes v
      on v.inventario_id = e.inventario_id and v.patrimonio_id = e.patrimonio_id
   where e.inventario_id = p_inventario_id and e.versao_saida is null
   group by f.localizacao_id, f.localizacao_nome
   order by 2;
end;
$$;

-- =============================================================================
-- 5. Sessões e produtividade
-- =============================================================================
create or replace function public.inventario_sessoes_resumo(
  p_inventario_id uuid, p_status text default null, p_user_id uuid default null,
  p_limite integer default 50, p_offset integer default 0)
returns table (
  sessao_id uuid, user_id uuid, funcionario text, status text, modo_envio text, modo_pesquisa text,
  localizacao_id uuid, iniciada_em timestamptz, encerrada_em timestamptz,
  leituras_enviadas bigint, leituras_validas bigint, patrimonios_distintos bigint,
  ocorrencias bigint, ultima_leitura_em timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  if p_status is not null and p_status not in ('ABERTA', 'ENCERRADA') then
    raise exception 'Status de sessão inválido' using errcode = '22023';
  end if;
  return query
  select s.id, s.user_id, pr.nome, s.status, s.modo_envio, s.modo_pesquisa,
         s.localizacao_observada_id, s.iniciada_em, s.encerrada_em,
         coalesce(a.enviadas, 0), coalesce(a.validas, 0), coalesce(a.distintos, 0),
         coalesce(a.ocorrencias, 0), a.ultima
    from (select * from public.inventario_sessoes x
           where x.inventario_id = p_inventario_id
             and (p_status is null or x.status = p_status)
             and (p_user_id is null or x.user_id = p_user_id)
           order by x.iniciada_em desc, x.id
           limit least(greatest(coalesce(p_limite, 50), 1), 100)
           offset greatest(coalesce(p_offset, 0), 0)) s
    left join public.profiles pr on pr.id = s.user_id
    left join lateral (
      select count(*) as enviadas,
             count(*) filter (where l.aceite = 'CONTABILIZAVEL' and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
                                and an.leitura_id is null) as validas,
             count(distinct l.patrimonio_id) filter (where l.aceite = 'CONTABILIZAVEL'
                                and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
                                and an.leitura_id is null) as distintos,
             count(*) filter (where l.resultado in ('OUTRA_GERENCIA', 'NAO_IDENTIFICADO', 'FORA_DO_ESCOPO')
                                and an.leitura_id is null) as ocorrencias,
             max(l.recebido_em) as ultima
        from public.inventario_leituras l
        left join public.inventario_leitura_anulacoes an on an.leitura_id = l.id
       where l.sessao_id = s.id) a on true
   order by s.iniciada_em desc, s.id;
end;
$$;

-- Série temporal (por hora ou dia) do que o SERVIDOR recebeu e aceitou.
create or replace function public.inventario_evolucao_conferencia(
  p_inventario_id uuid, p_intervalo text default 'dia',
  p_de timestamptz default null, p_ate timestamptz default null)
returns table (
  periodo timestamptz, leituras_validas bigint, novos_encontrados bigint, acumulado_encontrados bigint)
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
    into v_ini, v_fim
    from public.inventario_leituras l where l.inventario_id = p_inventario_id;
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
    select l.patrimonio_id, l.recebido_em
      from public.inventario_leituras l
     where l.inventario_id = p_inventario_id and l.aceite = 'CONTABILIZAVEL'
       and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
       and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)),
  primeiras as (
    select vv.patrimonio_id, min(vv.recebido_em) as em
      from validas vv
     where exists (select 1 from public.inventario_escopo_itens e
                    where e.inventario_id = p_inventario_id and e.patrimonio_id = vv.patrimonio_id
                      and e.versao_saida is null)
     group by vv.patrimonio_id),
  base as (
    select g as periodo,
           (select count(*) from validas vv where date_trunc(v_un, vv.recebido_em) = g) as lv,
           (select count(*) from primeiras pp where date_trunc(v_un, pp.em) = g) as ne
      from generate_series(date_trunc(v_un, (select min(l2.recebido_em) from public.inventario_leituras l2 where l2.inventario_id = p_inventario_id)),
                           v_fim, v_passo) g)
  select b.periodo, b.lv, b.ne, sum(b.ne) over (order by b.periodo)::bigint
    from base b where b.periodo >= v_ini order by b.periodo;
end;
$$;

-- =============================================================================
-- 6. Evolução do escopo (cada versão isolada — nunca mistura versões)
-- =============================================================================
-- Para a versão v: previstos(v) = itens vigentes NAQUELA versão; encontrados =
-- únicos desse conjunto com leitura contabilizável não anulada recebida até o
-- fim da janela da versão (início da seguinte; agora, para a vigente).
create or replace function public.inventario_evolucao_escopo(p_inventario_id uuid)
returns table (
  versao integer, vigente boolean, criado_em timestamptz, criado_por uuid, justificativa text,
  criterios_status text[], adicionados integer, retirados integer, previstos bigint,
  encontrados_ate_fim_da_versao bigint, percentual numeric)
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
          and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)
          and exists (select 1 from public.inventario_escopo_itens e
                       where e.inventario_id = p_inventario_id and e.patrimonio_id = l.patrimonio_id
                         and e.versao_entrada <= v.ver and (e.versao_saida is null or e.versao_saida > v.ver))) as enc
      from v)
  select c.ver, c.fim is null, c.ini, c.por, c.just, c.crit::text[], c.ad, c.ret, c.prev, c.enc,
         case when c.prev > 0 then round(100.0 * c.enc / c.prev, 2) end
    from calc c order by c.ver;
end;
$$;

-- =============================================================================
-- 7. Listagens paginadas (SECURITY INVOKER: RLS vale; teto de 200 linhas)
-- =============================================================================
create or replace function private.inventario_like_prefixo(p_texto text)
returns text
language sql
immutable
set search_path = ''
as $$
  select replace(replace(replace(upper(btrim(p_texto)), '\', '\\'), '%', '\%'), '_', '\_') || '%';
$$;
revoke all on function private.inventario_like_prefixo(text) from public, anon;
grant execute on function private.inventario_like_prefixo(text) to authenticated;

create or replace function public.inventario_listar_leituras(
  p_inventario_id uuid,
  p_localizacao_id uuid default null,
  p_patrimonio_id uuid default null,
  p_tombamento_prefixo text default null,
  p_user_id uuid default null,
  p_resultado text default null,
  p_aceite text default null,
  p_de timestamptz default null,
  p_ate timestamptz default null,
  p_incluir_anuladas boolean default false,
  p_limite integer default 50,
  p_cursor_recebido_em timestamptz default null,
  p_cursor_id uuid default null)
returns table (
  id uuid, sessao_id uuid, user_id uuid, tombamento_lido text, patrimonio_id uuid,
  resultado text, aceite text, metodo text, lido_em timestamptz, recebido_em timestamptz,
  setor_observado_id uuid, localizacao_observada_id uuid, estado_conservacao text,
  versao_escopo_dispositivo integer, versao_escopo_recebimento integer, anulada boolean)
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
  select l.id, l.sessao_id, l.user_id, l.tombamento_lido, l.patrimonio_id, l.resultado, l.aceite,
         l.metodo, l.lido_em, l.recebido_em, l.setor_observado_id, l.localizacao_observada_id,
         l.estado_conservacao, l.versao_escopo_dispositivo, l.versao_escopo_recebimento,
         an.leitura_id is not null
    from public.inventario_leituras l
    left join public.inventario_leitura_anulacoes an on an.leitura_id = l.id
   where l.inventario_id = p_inventario_id
     and (p_localizacao_id is null or l.localizacao_observada_id = p_localizacao_id)
     and (p_patrimonio_id is null or l.patrimonio_id = p_patrimonio_id)
     and (p_tombamento_prefixo is null or btrim(p_tombamento_prefixo) = ''
          or l.tombamento_normalizado like private.inventario_like_prefixo(p_tombamento_prefixo))
     and (p_user_id is null or l.user_id = p_user_id)
     and (p_resultado is null or l.resultado = p_resultado)
     and (p_aceite is null or l.aceite = p_aceite)
     and (p_de is null or l.recebido_em >= p_de)
     and (p_ate is null or l.recebido_em < p_ate)
     and (coalesce(p_incluir_anuladas, false) or an.leitura_id is null)
     and (p_cursor_recebido_em is null or (l.recebido_em, l.id) < (p_cursor_recebido_em, p_cursor_id))
   order by l.recebido_em desc, l.id desc
   limit least(greatest(coalesce(p_limite, 50), 1), 200);
end;
$$;

-- Pendentes de conferência = escopo VIGENTE sem encontrado. Dados da fotografia.
create or replace function public.inventario_listar_pendentes(
  p_inventario_id uuid,
  p_localizacao_id uuid default null,
  p_status text default null,
  p_tombamento_prefixo text default null,
  p_limite integer default 50,
  p_cursor_numero text default null,
  p_cursor_patrimonio_id uuid default null)
returns table (
  patrimonio_id uuid, numero_patrimonio text, descricao text, tipo_nome text, marca text, modelo text,
  status public.patrimonio_status, localizacao_id uuid, localizacao_nome text, responsavel_atual text,
  posse_atual_nome text)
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
  select f.patrimonio_id, f.numero_patrimonio, f.descricao, f.tipo_nome, f.marca, f.modelo, f.status,
         f.localizacao_id, f.localizacao_nome, f.responsavel_atual, f.posse_atual_nome
    from public.inventario_escopo_itens e
    join public.inventario_fotografia_itens f
      on f.inventario_id = e.inventario_id and f.patrimonio_id = e.patrimonio_id
   where e.inventario_id = p_inventario_id and e.versao_saida is null
     and not exists (select 1 from public.inventario_encontrados en
                      where en.inventario_id = e.inventario_id and en.patrimonio_id = e.patrimonio_id
                        and en.qtd_conferencias > 0)
     and (p_localizacao_id is null or f.localizacao_id = p_localizacao_id)
     and (p_status is null or f.status::text = p_status)
     and (p_tombamento_prefixo is null or btrim(p_tombamento_prefixo) = ''
          or upper(f.numero_patrimonio) like private.inventario_like_prefixo(p_tombamento_prefixo))
     and (p_cursor_patrimonio_id is null
          or (coalesce(f.numero_patrimonio, ''), f.patrimonio_id) > (coalesce(p_cursor_numero, ''), p_cursor_patrimonio_id))
   order by coalesce(f.numero_patrimonio, ''), f.patrimonio_id
   limit least(greatest(coalesce(p_limite, 50), 1), 200);
end;
$$;

create or replace function public.inventario_listar_divergencias(
  p_inventario_id uuid,
  p_tipo text default null,
  p_status text default null,
  p_patrimonio_id uuid default null,
  p_limite integer default 50,
  p_cursor_criado_em timestamptz default null,
  p_cursor_id uuid default null)
returns table (
  id uuid, tipo text, status text, patrimonio_id uuid, leitura_id uuid,
  leitura_conflitante_id uuid, detalhes jsonb, criado_em timestamptz,
  revisada_por uuid, revisada_em timestamptz, leitura_anulada boolean)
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
  select d.id, d.tipo, d.status, d.patrimonio_id, d.leitura_id, d.leitura_conflitante_id,
         d.detalhes, d.criado_em, d.revisada_por, d.revisada_em,
         exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)
    from public.inventario_divergencias d
   where d.inventario_id = p_inventario_id
     and (p_tipo is null or d.tipo = p_tipo)
     and (p_status is null or d.status = p_status)
     and (p_patrimonio_id is null or d.patrimonio_id = p_patrimonio_id)
     and (p_cursor_criado_em is null or (d.criado_em, d.id) < (p_cursor_criado_em, p_cursor_id))
   order by d.criado_em desc, d.id desc
   limit least(greatest(coalesce(p_limite, 50), 1), 200);
end;
$$;

-- =============================================================================
-- 8. Grants
-- =============================================================================
revoke all on function public.inventario_progresso_por_localizacao(uuid) from public, anon;
grant execute on function public.inventario_progresso_por_localizacao(uuid) to authenticated;
revoke all on function public.inventario_sessoes_resumo(uuid, text, uuid, integer, integer) from public, anon;
grant execute on function public.inventario_sessoes_resumo(uuid, text, uuid, integer, integer) to authenticated;
revoke all on function public.inventario_evolucao_conferencia(uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function public.inventario_evolucao_conferencia(uuid, text, timestamptz, timestamptz) to authenticated;
revoke all on function public.inventario_evolucao_escopo(uuid) from public, anon;
grant execute on function public.inventario_evolucao_escopo(uuid) to authenticated;
revoke all on function public.inventario_listar_leituras(uuid, uuid, uuid, text, uuid, text, text, timestamptz, timestamptz, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function public.inventario_listar_leituras(uuid, uuid, uuid, text, uuid, text, text, timestamptz, timestamptz, boolean, integer, timestamptz, uuid) to authenticated;
revoke all on function public.inventario_listar_pendentes(uuid, uuid, text, text, integer, text, uuid) from public, anon;
grant execute on function public.inventario_listar_pendentes(uuid, uuid, text, text, integer, text, uuid) to authenticated;
revoke all on function public.inventario_listar_divergencias(uuid, text, text, uuid, integer, timestamptz, uuid) from public, anon;
grant execute on function public.inventario_listar_divergencias(uuid, text, text, uuid, integer, timestamptz, uuid) to authenticated;
revoke all on function public.inventario_indicadores(uuid) from public, anon;
grant execute on function public.inventario_indicadores(uuid) to authenticated;

-- =============================================================================
-- 9. Tempo real — publicação das tabelas de baixo volume
-- =============================================================================
-- NÃO publicamos inventario_leituras (alto volume, contém tombamentos lidos);
-- o painel assina estas tabelas filtrando por inventario_id e refaz a consulta
-- de indicadores (com debounce). O Realtime aplica o RLS (inventario.view) por
-- assinante: sem a permissão, nenhum evento é entregue.
do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['inventarios', 'inventario_encontrados', 'inventario_sessoes',
                             'inventario_divergencias', 'inventario_bloqueios'] loop
      if not exists (select 1 from pg_publication_tables
                      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;
