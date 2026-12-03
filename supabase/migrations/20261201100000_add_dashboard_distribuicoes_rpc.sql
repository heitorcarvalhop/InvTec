-- InvTec - Dashboard: RPC `dashboard_distribuicoes` (agregacao no servidor).
--
-- PREPARADA, NAO APLICADA. Motivo (medido em producao, somente leitura):
-- hoje o app baixa TODAS as linhas de `patrimonios` (11.446 linhas, ~4,78 MB de JSON,
-- ~12 requisicoes paginadas por `max_rows = 1000`) apenas para contar por setor/tipo/local.
-- O mesmo agrupamento no servidor leva ~6,7 ms e devolve ~672 linhas.
--
-- Contrato (identico ao calculo cliente `agregarDistribuicoes` em
-- lib/features/dashboard/data/dashboard_repository_supabase.dart):
--   * porSetor          TODOS os setores com >= 1 patrimonio; nome = coalesce(sigla, nome).
--   * porTipo           top 8 tipos de patrimonio.
--   * topLocalizacoes   top 5 localizacoes; subtitulo = sigla do setor-pai (ou o nome, sem sigla).
--   * totalConsiderado  soma de porSetor (patrimonios com setor atual).
-- Agrupamento sempre por ID (o mesmo nome de local pode existir em dois setores).
-- Ordem: quantidade desc; empate por nome e depois id (o cliente hoje desempata pela
-- ordem de leitura, que nao e estavel - aqui o desempate passa a ser deterministico).
--
-- Seguranca: `security invoker` -> a RLS de `patrimonios` (`patrimonio.view`) e a das tabelas de
-- apoio continuam valendo para quem chama; nada e escalado. Falta de permissao e recusada com
-- 42501 (o app ja so chama com `patrimonio.view`). Somente leitura (`stable`), sem efeitos
-- colaterais, sem tocar em inventario, movimentacoes ou auditoria.
--
-- Nao exige indice novo: usa varredura unica de `patrimonios` (agregacao hash); medida em 6,7 ms.
--
-- RLS e invoker: alem de `patrimonio.view` (policy de `patrimonios`), as tabelas de apoio tem policies
-- proprias (`setor.view`, `tipo_patrimonio.view`, `localizacao.view`). Quem tiver `patrimonio.view` SEM
-- `setor.view` recebe `porSetor` vazio e total 0 - exatamente o que o app ja recebia com os embeds
-- (embed nulo = linha ignorada). Hoje os 4 perfis tem as 4 permissoes e nao ha overrides.
--
-- Idempotente: `create or replace` + revoke/grant repetiveis; nao altera dados, tabelas, indices nem
-- outras funcoes; nao depende de nenhuma migration do Inventario (usa so patrimonios, setores,
-- tipos_patrimonio, localizacoes e private.has_permission).
--
-- Reversao: `drop function public.dashboard_distribuicoes();`
create or replace function public.dashboard_distribuicoes()
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  c_top_tipos constant integer := 8;
  c_top_localizacoes constant integer := 5;
  v_resultado jsonb;
begin
  -- `is not true`: NULL (qualquer retorno inesperado) também nega — nunca "passa por omissão".
  if (select private.has_permission('patrimonio.view')) is not true then
    raise exception 'Sem permissão para ver patrimônios' using errcode = '42501';
  end if;

  with por_setor as (
    select s.id::text as id, coalesce(s.sigla, s.nome) as nome, count(*)::integer as quantidade
      from public.patrimonios p
      join public.setores s on s.id = p.setor_atual_id
     group by s.id, s.sigla, s.nome
  ),
  por_tipo as (
    select t.id::text as id, t.nome as nome, count(*)::integer as quantidade
      from public.patrimonios p
      join public.tipos_patrimonio t on t.id = p.tipo_id
     group by t.id, t.nome
     order by count(*) desc, t.nome, t.id
     limit c_top_tipos
  ),
  por_localizacao as (
    select l.id::text as id, l.nome as nome, coalesce(sp.sigla, sp.nome) as subtitulo,
           count(*)::integer as quantidade
      from public.patrimonios p
      join public.localizacoes l on l.id = p.localizacao_atual_id
      left join public.setores sp on sp.id = l.setor_id
     group by l.id, l.nome, sp.sigla, sp.nome
     order by count(*) desc, l.nome, l.id
     limit c_top_localizacoes
  )
  select jsonb_build_object(
    'porSetor', coalesce((
      select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'quantidade', quantidade)
                       order by quantidade desc, nome, id)
        from por_setor), '[]'::jsonb),
    'porTipo', coalesce((
      select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'quantidade', quantidade)
                       order by quantidade desc, nome, id)
        from por_tipo), '[]'::jsonb),
    'topLocalizacoes', coalesce((
      select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'subtitulo', subtitulo,
                                          'quantidade', quantidade)
                       order by quantidade desc, nome, id)
        from por_localizacao), '[]'::jsonb),
    'totalConsiderado', coalesce((select sum(quantidade) from por_setor), 0)::integer
  )
  into v_resultado;

  return v_resultado;
end;
$$;

revoke all on function public.dashboard_distribuicoes() from public, anon, authenticated;
grant execute on function public.dashboard_distribuicoes() to authenticated;
