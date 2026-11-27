-- InvTec — Módulo de Inventário, FASE 6C.2: DADOS DO RELATÓRIO INSTITUCIONAL.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Aditiva.
--
-- RPCs de LEITURA que alimentam o Relatório Técnico, o caderno de evidências e as
-- exportações. FONTE: o resultado CONGELADO da Fase 5 (inventario_resultados /
-- inventario_resultado_itens) e a FOTOGRAFIA INICIAL da campanha — nunca o estado
-- atual de `patrimonios` (que pode ter mudado depois). Só funcionam para campanha
-- FINALIZADA/APROVADA/DEVOLVIDA, exigem `inventario.view` e são paginadas por cursor
-- (≤ 1000 linhas). Movimentações e posse exigem também `movimentacao.view` /
-- `patrimonio.view` (não abrem tabelas internas indiscriminadamente).

create or replace function private.inventario_exige_congelado(p_inventario_id uuid)
returns public.inventarios
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select * into v from public.inventarios where id = p_inventario_id;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  if v.status not in ('FINALIZADO', 'APROVADO', 'DEVOLVIDO') then
    raise exception 'O relatório só é gerado a partir do resultado congelado (atual: %)', v.status
      using errcode = '55000', hint = 'RESULTADO_NAO_CONGELADO';
  end if;
  return v;
end;
$$;
revoke all on function private.inventario_exige_congelado(uuid) from public, anon, authenticated;

-- =============================================================================
-- 1. Cabeçalho e agregados
-- =============================================================================
create or replace function public.inventario_relatorio_cabecalho(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  r public.inventario_resultados%rowtype;
  j jsonb;
begin
  v := private.inventario_exige_congelado(p_inventario_id);
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  select jsonb_build_object(
    'campanha', jsonb_build_object(
      'id', v.id, 'nome', v.nome, 'exercicio', v.exercicio, 'identificacao', v.identificacao,
      'descricao', v.descricao, 'status', v.status, 'setor_id', v.setor_id,
      'gerencia_nome', (select s.nome from public.setores s where s.id = v.setor_id),
      'gerencia_sigla', (select s.sigla from public.setores s where s.id = v.setor_id),
      'periodo_inicio', v.periodo_inicio, 'periodo_fim', v.periodo_fim, 'data_referencia', v.data_referencia,
      'criterios_status', v.criterios_status, 'versao_escopo_atual', v.versao_escopo_atual,
      'politica_fotos', v.politica_fotos, 'politica_conservacao', v.politica_conservacao,
      'politica_aprovacao', v.politica_aprovacao, 'criado_em', v.criado_em,
      'criado_por_nome', (select p.nome from public.profiles p where p.id = v.criado_por)),
    'resultado', jsonb_build_object(
      'versao_escopo', r.versao_escopo, 'tipo_finalizacao', r.tipo_finalizacao,
      'finalizado_por_nome', (select p.nome from public.profiles p where p.id = r.finalizado_por),
      'finalizado_em', r.finalizado_em, 'justificativa', r.justificativa, 'ressalvas', r.ressalvas,
      'pendencias_na_finalizacao', r.pendencias_na_finalizacao, 'indicadores', r.indicadores,
      'bloqueios_liberados', r.bloqueios_liberados, 'hash_resultado', r.hash_resultado,
      'ressalva_sincronizacao', r.ressalva_sincronizacao),
    'equipe', coalesce((select jsonb_agg(jsonb_build_object('nome', p.nome, 'perfil', p.perfil, 'funcao', e.funcao,
        'ativo', e.ativo, 'adicionado_em', e.adicionado_em, 'removido_em', e.removido_em) order by e.funcao, p.nome)
        from public.inventario_equipe e join public.profiles p on p.id = e.user_id
       where e.inventario_id = v.id), '[]'::jsonb),
    'versoes_escopo', coalesce((select jsonb_agg(jsonb_build_object('versao', sv.versao, 'criterios_status', sv.criterios_status,
        'justificativa', sv.justificativa, 'qtd_previstos', sv.qtd_previstos, 'qtd_adicionados', sv.qtd_adicionados,
        'qtd_retirados', sv.qtd_retirados, 'criado_em', sv.criado_em,
        'criado_por_nome', (select p.nome from public.profiles p where p.id = sv.criado_por)) order by sv.versao)
        from public.inventario_escopo_versoes sv where sv.inventario_id = v.id), '[]'::jsonb),
    'bloqueios', coalesce((select jsonb_agg(jsonb_build_object('escopo', b.escopo, 'ativo', b.ativo, 'justificativa', b.justificativa,
        'ativado_em', b.ativado_em, 'ativado_por_nome', (select p.nome from public.profiles p where p.id = b.ativado_por),
        'suspenso_em', b.suspenso_em, 'motivo_suspensao', b.motivo_suspensao) order by b.ativado_em)
        from public.inventario_bloqueios b where b.inventario_id = v.id), '[]'::jsonb),
    'excecoes_bloqueio', coalesce((select jsonb_agg(jsonb_build_object('justificativa', x.justificativa, 'criado_em', x.criado_em,
        'valido_ate', x.valido_ate, 'admin_nome', (select p.nome from public.profiles p where p.id = x.admin_id),
        'usos', (select count(*) from public.inventario_excecoes_uso u where u.excecao_id = x.id)) order by x.criado_em)
        from public.inventario_excecoes_bloqueio x where x.inventario_id = v.id), '[]'::jsonb),
    'eventos', coalesce((select jsonb_agg(jsonb_build_object('tipo', ev.tipo, 'realizado_em', ev.realizado_em,
        'realizado_por_nome', (select p.nome from public.profiles p where p.id = ev.realizado_por), 'detalhes', ev.detalhes)
        order by ev.realizado_em) from (select * from public.inventario_eventos where inventario_id = v.id
          and tipo not in ('SESSAO_ABERTA', 'SESSAO_ENCERRADA') order by realizado_em limit 1000) ev), '[]'::jsonb),
    'datas', jsonb_build_object(
      'abertura', v.criado_em,
      'primeira_leitura', (select min(l.recebido_em) from public.inventario_leituras l where l.inventario_id = v.id),
      'ultima_leitura_contabilizada', (select max(l.recebido_em) from public.inventario_leituras l
          where l.inventario_id = v.id and l.aceite = 'CONTABILIZAVEL'),
      'consolidacao_iniciada', (select min(ev.realizado_em) from public.inventario_eventos ev
          where ev.inventario_id = v.id and ev.tipo = 'CONSOLIDACAO_INICIADA'),
      'finalizacao', r.finalizado_em),
    'sessoes', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'usuario_nome', p.nome, 'status', s.status,
        'iniciada_em', s.iniciada_em, 'encerrada_em', s.encerrada_em, 'modo_envio', s.modo_envio, 'modo_pesquisa', s.modo_pesquisa,
        'localizacao', (select lo.nome from public.localizacoes lo where lo.id = s.localizacao_observada_id),
        'leituras_enviadas', (select count(*) from public.inventario_leituras l where l.sessao_id = s.id),
        'leituras_validas', (select count(*) from public.inventario_leituras l where l.sessao_id = s.id
            and l.aceite = 'CONTABILIZAVEL' and l.resultado in ('ENCONTRADO', 'DIVERGENTE_LOCALIZACAO')
            and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)),
        'pendentes_declarados', s.pendentes_declarados) order by s.iniciada_em)
        from public.inventario_sessoes s join public.profiles p on p.id = s.user_id where s.inventario_id = v.id), '[]'::jsonb),
    'conservacao', coalesce((select jsonb_object_agg(coalesce(x.estado, 'NAO_INFORMADO'), x.qtd)
        from (select l.estado_conservacao as estado, count(*) as qtd from public.inventario_resultado_itens ri
              left join public.inventario_leituras l on l.id = ri.ultima_leitura_id
              where ri.inventario_id = v.id and ri.resultado_final <> 'NAO_ENCONTRADO' group by l.estado_conservacao) x), '{}'::jsonb),
    'leituras_por_resultado', coalesce((select jsonb_object_agg(x.resultado || '/' || x.aceite, x.qtd)
        from (select l.resultado, l.aceite, count(*) as qtd from public.inventario_leituras l
              where l.inventario_id = v.id and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id)
              group by l.resultado, l.aceite) x), '{}'::jsonb),
    'leituras_anuladas', (select count(*) from public.inventario_leitura_anulacoes a where a.inventario_id = v.id),
    'divergencias_por_status', coalesce((select jsonb_object_agg(x.tipo || '/' || x.status, x.qtd)
        from (select d.tipo, d.status, count(*) as qtd from public.inventario_divergencias d
              where d.inventario_id = v.id and not exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id)
              group by d.tipo, d.status) x), '{}'::jsonb),
    'evidencias', jsonb_build_object(
      'total', (select count(*) from public.inventario_evidencias e where e.inventario_id = v.id),
      'posteriores', (select count(*) from public.inventario_evidencias e where e.inventario_id = v.id and e.posterior),
      'por_tipo', coalesce((select jsonb_object_agg(x.tipo, x.qtd) from (select e.tipo, count(*) as qtd
          from public.inventario_evidencias e where e.inventario_id = v.id and not e.posterior group by e.tipo) x), '{}'::jsonb)),
    'documentos', coalesce((select jsonb_agg(jsonb_build_object('tipo', d.tipo, 'revisao', d.revisao, 'status', d.status,
        'sha256', d.sha256, 'registrado_em', d.registrado_em, 'integridade_confirmada', d.integridade_confirmada_em is not null)
        order by d.tipo, d.revisao) from public.inventario_documentos d where d.inventario_id = v.id), '[]'::jsonb),
    'aprovacoes', coalesce((select jsonb_agg(jsonb_build_object('decisao', a.decisao, 'decidido_em', a.decidido_em,
        'decidido_por_nome', (select p.nome from public.profiles p where p.id = a.decidido_por), 'documento_revisao', a.documento_revisao,
        'observacao', a.observacao, 'politica', a.politica_aprovacao) order by a.decidido_em)
        from public.inventario_aprovacoes a where a.inventario_id = v.id), '[]'::jsonb)
  ) into j;
  return j;
end;
$$;

-- =============================================================================
-- 2. Itens do escopo congelado (resultado + fotografia inicial + última conferência)
-- =============================================================================
create or replace function public.inventario_relatorio_itens(
  p_inventario_id uuid, p_limite integer default 500, p_cursor_numero text default null, p_cursor_id uuid default null)
returns table (
  patrimonio_id uuid, numero_patrimonio text, descricao text, observacao_cadastral text, tipo_nome text,
  marca text, modelo text, numero_serie text, status_cadastral text, gerencia_nome text,
  localizacao_cadastral text, responsavel_atual text, posse_atual_nome text, data_aquisicao date,
  ultima_movimentacao_em timestamptz, versao_origem integer,
  resultado_final text, qtd_conferencias integer, primeira_lido_em timestamptz, ultima_lido_em timestamptz,
  localizacao_observada text, estado_conservacao text, observacao_leitura text,
  conferente_nome text, sessao_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
begin
  v := private.inventario_exige_congelado(p_inventario_id);
  return query
  select ri.patrimonio_id, f.numero_patrimonio, f.descricao, f.observacao, f.tipo_nome, f.marca, f.modelo, f.numero_serie,
         f.status::text, f.setor_nome, f.localizacao_nome, f.responsavel_atual, f.posse_atual_nome, f.data_aquisicao,
         f.ultima_movimentacao_em, f.versao_origem,
         ri.resultado_final, ri.qtd_conferencias, ri.primeira_lido_em, ri.ultima_lido_em,
         (select lo.nome from public.localizacoes lo where lo.id = ri.localizacao_observada_id),
         ri.estado_conservacao, l.observacao, p.nome, l.sessao_id
    from public.inventario_resultado_itens ri
    join public.inventario_fotografia_itens f on f.inventario_id = ri.inventario_id and f.patrimonio_id = ri.patrimonio_id
    left join public.inventario_leituras l on l.id = ri.ultima_leitura_id
    left join public.profiles p on p.id = l.user_id
   where ri.inventario_id = p_inventario_id
     and (p_cursor_id is null or (coalesce(f.numero_patrimonio, ''), ri.patrimonio_id) > (coalesce(p_cursor_numero, ''), p_cursor_id))
   order by coalesce(f.numero_patrimonio, ''), ri.patrimonio_id
   limit least(greatest(coalesce(p_limite, 500), 1), 1000);
end;
$$;

-- =============================================================================
-- 3. Leituras (histórico completo, inclusive duplicadas, anuladas e posteriores)
-- =============================================================================
create or replace function public.inventario_relatorio_leituras(
  p_inventario_id uuid, p_limite integer default 500, p_cursor_recebido_em timestamptz default null, p_cursor_id uuid default null)
returns table (
  id uuid, sessao_id uuid, usuario_nome text, tombamento_lido text, patrimonio_id uuid, metodo text,
  lido_em timestamptz, recebido_em timestamptz, resultado text, aceite text, localizacao_observada text,
  estado_conservacao text, observacao text, anulada boolean, versao_escopo_recebimento integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
begin
  v := private.inventario_exige_congelado(p_inventario_id);
  return query
  select l.id, l.sessao_id, p.nome, l.tombamento_lido, l.patrimonio_id, l.metodo, l.lido_em, l.recebido_em,
         l.resultado, l.aceite, (select lo.nome from public.localizacoes lo where lo.id = l.localizacao_observada_id),
         l.estado_conservacao, l.observacao,
         exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id), l.versao_escopo_recebimento
    from public.inventario_leituras l
    join public.profiles p on p.id = l.user_id
   where l.inventario_id = p_inventario_id
     and (p_cursor_id is null or (l.recebido_em, l.id) > (p_cursor_recebido_em, p_cursor_id))
   order by l.recebido_em, l.id
   limit least(greatest(coalesce(p_limite, 500), 1), 1000);
end;
$$;

-- =============================================================================
-- 4. Divergências com a última decisão de revisão
-- =============================================================================
create or replace function public.inventario_relatorio_divergencias(
  p_inventario_id uuid, p_limite integer default 500, p_cursor_criado_em timestamptz default null, p_cursor_id uuid default null)
returns table (
  id uuid, tipo text, status text, patrimonio_id uuid, numero_patrimonio text, tombamento_lido text,
  leitura_id uuid, leitura_conflitante_id uuid, leitura_anulada boolean, detalhes jsonb, criado_em timestamptz,
  decisao text, observacao_revisao text, revisado_por_nome text, revisado_em timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
begin
  v := private.inventario_exige_congelado(p_inventario_id);
  return query
  select d.id, d.tipo, d.status, d.patrimonio_id, f.numero_patrimonio, l.tombamento_lido, d.leitura_id, d.leitura_conflitante_id,
         exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = d.leitura_id),
         d.detalhes, d.criado_em, rv.decisao, rv.observacao, (select p.nome from public.profiles p where p.id = rv.revisado_por), rv.revisado_em
    from public.inventario_divergencias d
    join public.inventario_leituras l on l.id = d.leitura_id
    left join public.inventario_fotografia_itens f on f.inventario_id = d.inventario_id and f.patrimonio_id = d.patrimonio_id
    left join lateral (select x.decisao, x.observacao, x.revisado_por, x.revisado_em from public.inventario_divergencia_revisoes x
                        where x.divergencia_id = d.id order by x.revisado_em desc limit 1) rv on true
   where d.inventario_id = p_inventario_id
     and (p_cursor_id is null or (d.criado_em, d.id) > (p_cursor_criado_em, p_cursor_id))
   order by d.criado_em, d.id
   limit least(greatest(coalesce(p_limite, 500), 1), 1000);
end;
$$;

-- =============================================================================
-- 5. Movimentações dos bens do escopo (exige movimentacao.view)
-- =============================================================================
-- fase: ANTERIOR_AO_INVENTARIO (antes da abertura) | DURANTE_CAMPANHA | POSTERIOR_A_FINALIZACAO.
-- excepcional: a movimentação foi feita sob exceção administrativa ao bloqueio (mesma
-- transação que um registro em inventario_excecoes_uso). Sem dados históricos
-- além dos existentes: nenhuma linha é inferida.
create or replace function public.inventario_relatorio_movimentacoes(
  p_inventario_id uuid, p_limite integer default 500, p_cursor_data timestamptz default null, p_cursor_id uuid default null)
returns table (
  id uuid, patrimonio_id uuid, numero_patrimonio text, tipo text, data_movimentacao timestamptz,
  origem_nome text, origem_localizacao text, destino_nome text, destino_localizacao text,
  responsavel_origem text, responsavel_destino text, motivo text, observacao text,
  numero_documento text, numero_chamado text, realizado_por_nome text, fase text, excepcional boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  r public.inventario_resultados%rowtype;
begin
  v := private.inventario_exige_congelado(p_inventario_id);
  if not (select private.has_permission('movimentacao.view')) then
    raise exception 'Sem permissão para ver movimentações' using errcode = '42501';
  end if;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  return query
  select m.id, m.patrimonio_id, f.numero_patrimonio, m.tipo::text, m.data_movimentacao,
         so.nome, lo.nome, sd.nome, ld.nome, m.responsavel_origem, m.responsavel_destino, m.motivo, m.observacao,
         m.numero_documento, m.numero_chamado, p.nome,
         case when m.data_movimentacao < v.criado_em then 'ANTERIOR_AO_INVENTARIO'
              when m.data_movimentacao <= r.finalizado_em then 'DURANTE_CAMPANHA'
              else 'POSTERIOR_A_FINALIZACAO' end,
         exists (select 1 from public.inventario_excecoes_uso u
                  join public.inventario_excecoes_bloqueio x on x.id = u.excecao_id
                 where x.inventario_id = v.id and u.tabela = 'movimentacoes' and u.patrimonio_id = m.patrimonio_id
                   and u.usado_em = m.criado_em)
    from public.movimentacoes m
    join public.inventario_resultado_itens ri on ri.inventario_id = v.id and ri.patrimonio_id = m.patrimonio_id
    join public.inventario_fotografia_itens f on f.inventario_id = v.id and f.patrimonio_id = m.patrimonio_id
    left join public.setores so on so.id = m.origem_id
    left join public.setores sd on sd.id = m.destino_id
    left join public.localizacoes lo on lo.id = m.localizacao_origem_id
    left join public.localizacoes ld on ld.id = m.localizacao_destino_id
    left join public.profiles p on p.id = m.realizado_por
   where (p_cursor_id is null or (m.data_movimentacao, m.id) > (p_cursor_data, p_cursor_id))
   order by m.data_movimentacao, m.id
   limit least(greatest(coalesce(p_limite, 500), 1), 1000);
end;
$$;

-- =============================================================================
-- 6. Histórico de posse dos bens do escopo (exige patrimonio.view)
-- =============================================================================
create or replace function public.inventario_relatorio_posse(
  p_inventario_id uuid, p_limite integer default 500, p_cursor_em timestamptz default null, p_cursor_id uuid default null)
returns table (
  id uuid, patrimonio_id uuid, numero_patrimonio text, tipo_operacao text, posse_anterior_nome text,
  posse_nova_nome text, realizado_por_nome text, realizado_em timestamptz, durante_campanha boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  r public.inventario_resultados%rowtype;
begin
  v := private.inventario_exige_congelado(p_inventario_id);
  if not (select private.has_permission('patrimonio.view')) then
    raise exception 'Sem permissão para ver patrimônios' using errcode = '42501';
  end if;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  return query
  select h.id, h.patrimonio_id, f.numero_patrimonio, h.tipo_operacao, h.posse_anterior_nome, h.posse_nova_nome,
         (select p.nome from public.profiles p where p.id = h.realizado_por), h.realizado_em,
         h.realizado_em >= v.criado_em and h.realizado_em <= r.finalizado_em
    from public.patrimonio_historico_posse h
    join public.inventario_resultado_itens ri on ri.inventario_id = v.id and ri.patrimonio_id = h.patrimonio_id
    join public.inventario_fotografia_itens f on f.inventario_id = v.id and f.patrimonio_id = h.patrimonio_id
   where (p_cursor_id is null or (h.realizado_em, h.id) > (p_cursor_em, p_cursor_id))
   order by h.realizado_em, h.id
   limit least(greatest(coalesce(p_limite, 500), 1), 1000);
end;
$$;

-- =============================================================================
-- 7. Grants
-- =============================================================================
revoke all on function public.inventario_relatorio_cabecalho(uuid) from public, anon;
grant execute on function public.inventario_relatorio_cabecalho(uuid) to authenticated;
revoke all on function public.inventario_relatorio_itens(uuid, integer, text, uuid) from public, anon;
grant execute on function public.inventario_relatorio_itens(uuid, integer, text, uuid) to authenticated;
revoke all on function public.inventario_relatorio_leituras(uuid, integer, timestamptz, uuid) from public, anon;
grant execute on function public.inventario_relatorio_leituras(uuid, integer, timestamptz, uuid) to authenticated;
revoke all on function public.inventario_relatorio_divergencias(uuid, integer, timestamptz, uuid) from public, anon;
grant execute on function public.inventario_relatorio_divergencias(uuid, integer, timestamptz, uuid) to authenticated;
revoke all on function public.inventario_relatorio_movimentacoes(uuid, integer, timestamptz, uuid) from public, anon;
grant execute on function public.inventario_relatorio_movimentacoes(uuid, integer, timestamptz, uuid) to authenticated;
revoke all on function public.inventario_relatorio_posse(uuid, integer, timestamptz, uuid) from public, anon;
grant execute on function public.inventario_relatorio_posse(uuid, integer, timestamptz, uuid) to authenticated;
