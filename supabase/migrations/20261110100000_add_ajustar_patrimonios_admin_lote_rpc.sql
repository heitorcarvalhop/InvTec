-- InvTec - Ajuste Direto EM LOTE de patrimonios: RPC `ajustar_patrimonios_admin_lote`.
-- Continuacao de `20261104100000_add_ajuste_direto_patrimonio_schema.sql`
-- (permissao `patrimonio.ajuste_direto` + tabela de auditoria
-- `public.patrimonio_ajustes_diretos`) e `20261104100100_add_ajustar_patrimonio_admin_rpc.sql`
-- (versao individual, cujo padrao de seguranca/auditoria esta funcao repete).
--
-- Dupla trava de autorizacao (identica a individual, dentro do banco):
-- `private.has_perfil('ADMIN')` E `private.has_permission('patrimonio.ajuste_direto')`.
-- Um override individual da permissao para GESTOR/OPERADOR/CONSULTA NAO
-- contorna a trava de perfil.
--
-- Semantica dos parametros:
--   p_itens                 jsonb array de objetos {"id": uuid, "atualizado_em": timestamptz opcional}.
--                           Quando "atualizado_em" e informado, e a versao ESPERADA do
--                           patrimonio: se divergir da atual, o lote inteiro e recusado.
--   p_alterar_setor         true = definir o setor de todos os itens como p_setor_destino_id.
--                           false = setor NAO e alterado (p_setor_destino_id deve ser null).
--   p_alterar_localizacao   true = definir a localizacao como p_localizacao_destino_id
--                           (NULL = "Nao informada"). false = localizacao NAO e alterada,
--                           EXCETO quando p_alterar_setor = true: nesse caso, a localizacao
--                           atual de cada item so e mantida se pertencer ao setor de destino;
--                           caso contrario e limpa (NULL), para nunca deixar uma localizacao
--                           de outra gerencia.
--
-- Tudo-ou-nada: qualquer falha de validacao aborta a funcao inteira (nenhum
-- UPDATE/INSERT e feito). Itens que ja estao iguais ao destino nao geram
-- UPDATE nem auditoria. Nunca chama `registrar_movimentacao`, nunca insere em
-- `public.movimentacoes`, nao gera aceite/SEI e nao toca em inventario --
-- so altera `setor_atual_id`/`localizacao_atual_id` dos ids do lote.
create or replace function public.ajustar_patrimonios_admin_lote(
  p_itens jsonb,
  p_alterar_setor boolean,
  p_setor_destino_id uuid default null,
  p_alterar_localizacao boolean default false,
  p_localizacao_destino_id uuid default null,
  p_observacao text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_limite constant integer := 500;
  v_total integer;
  v_distintos integer;
  v_ids uuid[];
  v_encontrados integer;
  v_setor_ativo boolean;
  v_loc_setor uuid;
  v_loc_ativo boolean;
  v_fora_do_setor integer;
  v_desatualizados integer;
  v_obs text;
  v_itens_alterados jsonb;
  v_qtd_alterados integer;
  v_qtd_auditados integer;
begin
  if private.has_perfil('ADMIN') is not true then
    raise exception 'Somente administradores podem executar ajuste direto de patrimônio'
      using errcode = '42501';
  end if;
  if private.has_permission('patrimonio.ajuste_direto') is not true then
    raise exception 'Usuário sem permissão para ajuste direto de patrimônio'
      using errcode = '42501';
  end if;

  if p_itens is null or jsonb_typeof(p_itens) <> 'array' then
    raise exception 'A lista de patrimônios é obrigatória' using errcode = 'P0001';
  end if;
  v_total := jsonb_array_length(p_itens);
  if v_total = 0 then
    raise exception 'Nenhum patrimônio informado para o lote' using errcode = 'P0001';
  end if;
  if v_total > c_limite then
    raise exception 'O lote excede o limite de % patrimônios', c_limite
      using errcode = 'P0001';
  end if;

  if coalesce(p_alterar_setor, false) is false
     and coalesce(p_alterar_localizacao, false) is false then
    raise exception 'Informe ao menos um campo a alterar (gerência ou localização)'
      using errcode = 'P0001';
  end if;
  if coalesce(p_alterar_setor, false) and p_setor_destino_id is null then
    raise exception 'setor_destino_id é obrigatório quando a gerência é alterada'
      using errcode = 'P0001';
  end if;
  if coalesce(p_alterar_setor, false) is false and p_setor_destino_id is not null then
    raise exception 'setor_destino_id só pode ser informado com alterar_setor'
      using errcode = 'P0001';
  end if;
  if coalesce(p_alterar_localizacao, false) is false
     and p_localizacao_destino_id is not null then
    raise exception 'localizacao_destino_id só pode ser informado com alterar_localizacao'
      using errcode = 'P0001';
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_itens) e
    where jsonb_typeof(e) <> 'object' or e->>'id' is null
  ) then
    raise exception 'Cada item do lote precisa de um id' using errcode = 'P0001';
  end if;

  begin
    select array_agg((e->>'id')::uuid)
      into v_ids
    from jsonb_array_elements(p_itens) e;
  exception when invalid_text_representation then
    raise exception 'O lote contém um id de patrimônio inválido' using errcode = 'P0001';
  end;

  select count(distinct x) into v_distintos from unnest(v_ids) x;
  if v_distintos <> v_total then
    raise exception 'O lote contém patrimônios duplicados' using errcode = 'P0001';
  end if;

  -- Trava TODAS as linhas do lote em ordem deterministica de id (evita
  -- deadlock entre dois lotes concorrentes) antes de qualquer validacao
  -- que dependa do estado atual.
  perform 1
  from public.patrimonios p
  where p.id = any (v_ids)
  order by p.id
  for update;

  select count(*) into v_encontrados
  from public.patrimonios p
  where p.id = any (v_ids);
  if v_encontrados <> v_total then
    raise exception 'Um ou mais patrimônios do lote não foram encontrados (% de %)',
      v_encontrados, v_total
      using errcode = 'P0002';
  end if;

  if coalesce(p_alterar_setor, false) then
    select s.ativo into v_setor_ativo
    from public.setores s
    where s.id = p_setor_destino_id
    for share;
    if v_setor_ativo is not true then
      raise exception 'Setor de destino inexistente ou inativo' using errcode = 'P0001';
    end if;
  end if;

  if coalesce(p_alterar_localizacao, false) and p_localizacao_destino_id is not null then
    select l.setor_id, l.ativo into v_loc_setor, v_loc_ativo
    from public.localizacoes l
    where l.id = p_localizacao_destino_id
    for share;
    if v_loc_setor is null then
      raise exception 'Localização de destino não encontrada' using errcode = 'P0002';
    end if;
    if v_loc_ativo is not true then
      raise exception 'Localização de destino inativa' using errcode = 'P0001';
    end if;

    if coalesce(p_alterar_setor, false) then
      if v_loc_setor <> p_setor_destino_id then
        raise exception 'A localização de destino informada não pertence ao setor de destino'
          using errcode = 'P0001';
      end if;
    else
      -- So a localizacao muda: ela precisa pertencer ao setor ATUAL de cada item.
      select count(*) into v_fora_do_setor
      from public.patrimonios p
      where p.id = any (v_ids) and p.setor_atual_id <> v_loc_setor;
      if v_fora_do_setor > 0 then
        raise exception 'A localização de destino não pertence ao setor atual de % patrimônio(s) do lote',
          v_fora_do_setor
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  -- Controle de concorrencia otimista (opcional por item): a versao que o
  -- cliente viu precisa ser a atual, senao o lote inteiro e recusado.
  begin
    select count(*) into v_desatualizados
    from jsonb_array_elements(p_itens) e
    join public.patrimonios p on p.id = (e->>'id')::uuid
    where e->>'atualizado_em' is not null
      and p.atualizado_em is distinct from (e->>'atualizado_em')::timestamptz;
  exception when invalid_datetime_format or datetime_field_overflow then
    raise exception 'O lote contém uma versão (atualizado_em) inválida' using errcode = 'P0001';
  end;
  if v_desatualizados > 0 then
    raise exception '% patrimônio(s) do lote foram alterados por outra operação. Recarregue e tente novamente.',
      v_desatualizados
      using errcode = 'P0001';
  end if;

  v_obs := 'Ajuste em lote (' || v_total || ' patrimônios)'
    || coalesce(' — ' || nullif(btrim(p_observacao), ''), '');

  with alvo as (
    select
      p.id,
      p.numero_patrimonio,
      p.setor_atual_id as setor_ant,
      p.localizacao_atual_id as loc_ant,
      case when coalesce(p_alterar_setor, false)
           then p_setor_destino_id else p.setor_atual_id end as setor_novo,
      case
        when coalesce(p_alterar_localizacao, false) then p_localizacao_destino_id
        when coalesce(p_alterar_setor, false) then (
          select l.id from public.localizacoes l
          where l.id = p.localizacao_atual_id and l.setor_id = p_setor_destino_id
        )
        else p.localizacao_atual_id
      end as loc_novo
    from public.patrimonios p
    where p.id = any (v_ids)
  ),
  mudou as (
    select * from alvo
    where setor_novo is distinct from setor_ant
       or loc_novo is distinct from loc_ant
  ),
  upd as (
    update public.patrimonios p
    set setor_atual_id = m.setor_novo,
        localizacao_atual_id = m.loc_novo
    from mudou m
    where p.id = m.id
    returning p.id, p.atualizado_em, p.setor_atual_id, p.localizacao_atual_id
  ),
  aud as (
    insert into public.patrimonio_ajustes_diretos (
      patrimonio_id, numero_patrimonio_snapshot, realizado_por,
      setor_anterior_id, setor_anterior_nome, setor_novo_id, setor_novo_nome,
      localizacao_anterior_id, localizacao_anterior_nome,
      localizacao_novo_id, localizacao_novo_nome, observacao
    )
    select
      m.id, m.numero_patrimonio, auth.uid(),
      m.setor_ant, s_ant.nome, m.setor_novo, s_novo.nome,
      m.loc_ant, l_ant.nome, m.loc_novo, l_novo.nome, v_obs
    from mudou m
    join public.setores s_ant on s_ant.id = m.setor_ant
    join public.setores s_novo on s_novo.id = m.setor_novo
    left join public.localizacoes l_ant on l_ant.id = m.loc_ant
    left join public.localizacoes l_novo on l_novo.id = m.loc_novo
    returning patrimonio_id
  )
  select
    (select count(*) from aud),
    (select count(*) from upd),
    (select jsonb_agg(
        jsonb_build_object(
          'id', u.id,
          'atualizado_em', u.atualizado_em,
          'setor_atual_id', u.setor_atual_id,
          'localizacao_atual_id', u.localizacao_atual_id
        ) order by u.id
      ) from upd u)
  into v_qtd_auditados, v_qtd_alterados, v_itens_alterados;

  if v_qtd_auditados <> v_qtd_alterados then
    raise exception 'Inconsistência entre patrimônios alterados e auditoria; operação abortada'
      using errcode = 'P0001';
  end if;

  return jsonb_build_object(
    'total', v_total,
    'alterados', v_qtd_alterados,
    'ignorados_ja_iguais', v_total - v_qtd_alterados,
    'ids', coalesce(
      (select jsonb_agg(i->'id') from jsonb_array_elements(v_itens_alterados) i),
      '[]'::jsonb
    ),
    'itens', coalesce(v_itens_alterados, '[]'::jsonb)
  );
end;
$$;

revoke all on function public.ajustar_patrimonios_admin_lote(jsonb, boolean, uuid, boolean, uuid, text)
  from public, anon, authenticated;
grant execute on function public.ajustar_patrimonios_admin_lote(jsonb, boolean, uuid, boolean, uuid, text)
  to authenticated;
