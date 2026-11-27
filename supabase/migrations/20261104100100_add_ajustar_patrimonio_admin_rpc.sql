-- InvTec — Ajuste Direto de Patrimônio: RPC `ajustar_patrimonio_admin`.
-- Continuação de `20261104100000_add_ajuste_direto_patrimonio_schema.sql`
-- (permissão `patrimonio.ajuste_direto` + tabela de auditoria
-- `public.patrimonio_ajustes_diretos`, aplicadas ANTES, em migration
-- separada).
--
-- Dupla trava de autorização, mesmo padrão de
-- `aplicar_decisao_comparacao_patrimonio`
-- (`20261006120000_migrate_business_authorization_to_permissions.sql`):
-- `private.has_perfil('ADMIN')` E `private.has_permission('patrimonio.ajuste_direto')`,
-- nessa ordem, sem exceção. Fecha o vetor de escalação via override
-- individual: um ADMIN não pode mais, concedendo a permissão
-- `patrimonio.ajuste_direto` a um GESTOR/OPERADOR via
-- `definir_permissao_usuario`, dar a eles a capacidade de ajustar
-- patrimônio.
--
-- Esta função NUNCA chama `registrar_movimentacao` nem insere em
-- `public.movimentacoes` — o ajuste direto é deliberadamente um caminho
-- fora do sistema de movimentação/aceite (sem destino "diferente do atual"
-- obrigatório, sem matriz de transição de status, sem justificativa
-- obrigatória). Mesmo espírito do guard explícito já aplicado a
-- RETIFICACAO_CADASTRAL dentro de `registrar_movimentacao`
-- (`20261022140100_add_retificacao_cadastral_rpc.sql`, seção 3): cada
-- caminho de escrita tem sua própria RPC dedicada, nunca reaproveitando o
-- enum de movimentação para um fluxo que não é movimentação.
create or replace function public.ajustar_patrimonio_admin(
  p_patrimonio_id uuid,
  p_setor_destino_id uuid,
  p_localizacao_destino_id uuid default null,
  p_observacao text default null
)
returns public.patrimonios
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_patrimonio public.patrimonios;
  v_destino_ativo boolean;
  v_setor_novo_nome text;
  v_localizacao_destino_setor uuid;
  v_localizacao_destino_ativo boolean;
  v_localizacao_novo_nome text;
  v_setor_anterior_id uuid;
  v_setor_anterior_nome text;
  v_localizacao_anterior_id uuid;
  v_localizacao_anterior_nome text;
  v_mudou boolean;
begin
  if private.has_perfil('ADMIN') is not true then
    raise exception 'Somente administradores podem executar ajuste direto de patrimônio'
      using errcode = '42501';
  end if;
  if private.has_permission('patrimonio.ajuste_direto') is not true then
    raise exception 'Usuário sem permissão para ajuste direto de patrimônio'
      using errcode = '42501';
  end if;

  if p_patrimonio_id is null or p_setor_destino_id is null then
    raise exception 'patrimonio_id e setor_destino_id são obrigatórios'
      using errcode = 'P0001';
  end if;

  -- trava a linha do patrimônio: mesmo padrão de registrar_movimentacao/
  -- cadastrar_patrimonio.
  select p.* into v_patrimonio
  from public.patrimonios p
  where p.id = p_patrimonio_id
  for update;

  if not found then
    raise exception 'Patrimônio % não encontrado', p_patrimonio_id
      using errcode = 'P0002';
  end if;

  -- Setor destino: precisa existir e estar ativo — mesmo padrão de
  -- cadastrar_patrimonio. FOR SHARE impede desativação concorrente até esta
  -- transação terminar.
  select s.ativo, s.nome into v_destino_ativo, v_setor_novo_nome
  from public.setores s
  where s.id = p_setor_destino_id
  for share;

  if v_destino_ativo is not true then
    raise exception 'Setor de destino inexistente ou inativo'
      using errcode = 'P0001';
  end if;

  -- Localização de destino (quando informada): precisa estar ativa e
  -- pertencer ao MESMO setor de destino — mesmo padrão de
  -- cadastrar_patrimonio/retificar_unidade_patrimonio. FOR SHARE trava
  -- contra desativação concorrente.
  if p_localizacao_destino_id is not null then
    select l.setor_id, l.ativo, l.nome
      into v_localizacao_destino_setor, v_localizacao_destino_ativo, v_localizacao_novo_nome
    from public.localizacoes l
    where l.id = p_localizacao_destino_id
    for share;

    if v_localizacao_destino_setor is null then
      raise exception 'Localização de destino não encontrada'
        using errcode = 'P0002';
    end if;
    if v_localizacao_destino_ativo is not true then
      raise exception 'Localização de destino inativa'
        using errcode = 'P0001';
    end if;
    if v_localizacao_destino_setor <> p_setor_destino_id then
      raise exception 'A localização de destino informada não pertence ao setor de destino'
        using errcode = 'P0001';
    end if;
  end if;

  -- Sem exigência de origem≠destino (ao contrário de cadastrar_patrimonio/
  -- ENTRADA e de retificar_unidade_patrimonio): aqui é permitido "ajustar"
  -- mesmo que setor/localização informados sejam IGUAIS aos atuais.
  v_mudou := p_setor_destino_id is distinct from v_patrimonio.setor_atual_id
    or p_localizacao_destino_id is distinct from v_patrimonio.localizacao_atual_id;

  if not v_mudou then
    -- No-op silencioso: nenhuma mudança real, nenhuma linha de auditoria
    -- nova (evita ruído), mas ainda assim sucesso — retorna o patrimônio
    -- atual sem erro, exatamente como um ajuste "aplicado".
    return v_patrimonio;
  end if;

  -- Snapshot ANTERIOR capturado ANTES do update (v_patrimonio ainda reflete
  -- o estado pré-ajuste aqui), para a linha de auditoria.
  v_setor_anterior_id := v_patrimonio.setor_atual_id;
  v_localizacao_anterior_id := v_patrimonio.localizacao_atual_id;

  select s.nome into v_setor_anterior_nome
  from public.setores s
  where s.id = v_setor_anterior_id;

  if v_localizacao_anterior_id is not null then
    select l.nome into v_localizacao_anterior_nome
    from public.localizacoes l
    where l.id = v_localizacao_anterior_id;
  end if;

  update public.patrimonios
  set setor_atual_id = p_setor_destino_id,
      localizacao_atual_id = p_localizacao_destino_id
  where id = v_patrimonio.id
  returning * into v_patrimonio;

  insert into public.patrimonio_ajustes_diretos (
    patrimonio_id, numero_patrimonio_snapshot, realizado_por,
    setor_anterior_id, setor_anterior_nome, setor_novo_id, setor_novo_nome,
    localizacao_anterior_id, localizacao_anterior_nome,
    localizacao_novo_id, localizacao_novo_nome, observacao
  ) values (
    v_patrimonio.id, v_patrimonio.numero_patrimonio, auth.uid(),
    v_setor_anterior_id, v_setor_anterior_nome, p_setor_destino_id, v_setor_novo_nome,
    v_localizacao_anterior_id, v_localizacao_anterior_nome,
    p_localizacao_destino_id, v_localizacao_novo_nome, p_observacao
  );

  return v_patrimonio;
end;
$$;

revoke all on function public.ajustar_patrimonio_admin from public, anon, authenticated;
grant execute on function public.ajustar_patrimonio_admin to authenticated;
