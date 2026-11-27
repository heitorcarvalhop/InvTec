-- InvTec — importação geral de patrimônios em lote: RPC
-- `cadastrar_patrimonio_lote` (continuação de
-- `20261023150000_add_patrimonio_importacao_lote_schema.sql`, aplicada
-- antes, em arquivo/transação separada).
--
-- Esta função é NOVA e INDEPENDENTE de `public.cadastrar_patrimonio`: ela
-- NÃO chama, nem é chamada por, nem altera de qualquer forma o texto ou o
-- comportamento de `cadastrar_patrimonio` (migration
-- 20261006120000_migrate_business_authorization_to_permissions.sql,
-- usada pelo cadastro manual comum de GESTOR/OPERADOR). Toda a validação
-- de negócio (tipo ativo, destino ativo, localização pertence ao setor,
-- origem diferente do destino, normalização de número/responsável) é
-- DUPLICADA aqui deliberadamente — reproduz exatamente o mesmo
-- comportamento, mas como código próprio, para não correr nenhum risco de
-- regressão na função existente.
--
-- Diferenças desta função em relação a `cadastrar_patrimonio`:
--   * exige `private.has_permission('patrimonio.import_lote')`, nunca
--     `patrimonio.create` — operação administrativa distinta, ver catálogo
--     na migration anterior;
--   * é IDEMPOTENTE por `operacao_id`, no mesmo padrão de
--     `aplicar_decisao_comparacao_patrimonio`/`retificar_unidade_patrimonio`:
--     advisory lock por operação, canonicalização jsonb dos parâmetros de
--     negócio, retry idêntico devolve o resultado congelado
--     (`ja_executado := true`) sem nova escrita, retry com payload ou
--     usuário diferente é rejeitado com `P0041`;
--   * grava as 3 colunas de rastreabilidade de origem (lote/arquivo/linha)
--     junto com o INSERT do patrimônio;
--   * retorna jsonb (não `public.patrimonios`), para incluir a flag
--     `ja_executado` junto com o patrimônio criado.
create or replace function public.cadastrar_patrimonio_lote(
  p_tipo_id uuid,
  p_destino_id uuid,
  p_operacao_id uuid,
  p_lote_id uuid,
  p_numero_patrimonio text default null,
  p_numero_serie text default null,
  p_marca text default null,
  p_modelo text default null,
  p_descricao text default null,
  p_observacao text default null,
  p_data_aquisicao date default null,
  p_origem_id uuid default null,
  p_responsavel_origem text default null,
  p_responsavel_destino text default null,
  p_motivo text default null,
  p_observacao_movimentacao text default null,
  p_data_movimentacao timestamptz default null,
  p_localizacao_destino_id uuid default null,
  p_localizacao_origem_id uuid default null,
  p_origem_arquivo text default null,
  p_origem_linha integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_numero text := upper(public.normalize_text(p_numero_patrimonio));
  v_responsavel_destino text := public.normalize_text(p_responsavel_destino);
  v_data timestamptz := coalesce(p_data_movimentacao, now());
  v_tipo_ativo boolean;
  v_destino_ativo boolean;
  v_localizacao_destino_setor uuid;
  v_localizacao_destino_ativo boolean;
  v_localizacao_origem_setor uuid;
  v_patrimonio public.patrimonios;
  v_campos jsonb;
  v_existente record;
  v_resultado jsonb;
begin
  if private.has_permission('patrimonio.import_lote') is not true then
    raise exception 'Usuário sem permissão para importar patrimônios em lote'
      using errcode = '42501';
  end if;

  if p_operacao_id is null or p_lote_id is null then
    raise exception 'operacao_id e lote_id são obrigatórios'
      using errcode = 'P0001';
  end if;

  if p_tipo_id is null or p_destino_id is null then
    raise exception 'tipo_id e destino_id são obrigatórios'
      using errcode = 'P0001';
  end if;

  -- Trava pelo operacao_id ANTES de ler/escrever: serializa duas chamadas
  -- concorrentes com o mesmo id, mesmo padrão de
  -- aplicar_decisao_comparacao_patrimonio/retificar_unidade_patrimonio.
  perform pg_advisory_xact_lock(hashtextextended('cadastro_lote:' || p_operacao_id::text, 0));

  -- Forma canônica de TODOS os parâmetros de negócio, usada só para a
  -- checagem de identidade de um retry (nunca para decidir o que gravar).
  v_campos := jsonb_strip_nulls(jsonb_build_object(
    'tipo_id', p_tipo_id,
    'destino_id', p_destino_id,
    'numero_patrimonio', p_numero_patrimonio,
    'numero_serie', p_numero_serie,
    'marca', p_marca,
    'modelo', p_modelo,
    'descricao', p_descricao,
    'observacao', p_observacao,
    'data_aquisicao', p_data_aquisicao,
    'origem_id', p_origem_id,
    'responsavel_origem', p_responsavel_origem,
    'responsavel_destino', p_responsavel_destino,
    'motivo', p_motivo,
    'observacao_movimentacao', p_observacao_movimentacao,
    'data_movimentacao', p_data_movimentacao,
    'localizacao_destino_id', p_localizacao_destino_id,
    'localizacao_origem_id', p_localizacao_origem_id,
    'origem_arquivo', p_origem_arquivo,
    'origem_linha', p_origem_linha
  ));

  -- Idempotência: mesmo operacao_id já processado antes — nenhuma nova
  -- escrita, devolve exatamente o que foi gravado da primeira vez.
  select e.lote_id, e.campos_solicitados, e.criado_por, e.resultado
    into v_existente
  from public.patrimonio_importacao_execucoes e
  where e.operacao_id = p_operacao_id;

  if found then
    if v_existente.lote_id <> p_lote_id
       or v_existente.campos_solicitados <> v_campos
       or v_existente.criado_por <> auth.uid() then
      raise exception 'operacao_id já foi utilizado com parâmetros ou usuário diferentes'
        using errcode = 'P0041';
    end if;
    return v_existente.resultado || jsonb_build_object('ja_executado', true);
  end if;

  -- tolerância de 5 min para diferença de relógio do dispositivo; dentro da
  -- tolerância a data é limitada ao relógio do servidor — mesma regra de
  -- cadastrar_patrimonio.
  if v_data > now() + interval '5 minutes' then
    raise exception 'data_movimentacao não pode estar no futuro'
      using errcode = 'P0001';
  end if;
  v_data := least(v_data, now());

  -- FOR SHARE: o tipo não pode ser desativado até este cadastro terminar
  select t.ativo into v_tipo_ativo
  from public.tipos_patrimonio t
  where t.id = p_tipo_id
  for share;

  if v_tipo_ativo is not true then
    raise exception 'Tipo de patrimônio inexistente ou inativo'
      using errcode = 'P0001';
  end if;

  -- FOR SHARE: o destino não pode ser desativado até este cadastro terminar
  select s.ativo into v_destino_ativo
  from public.setores s
  where s.id = p_destino_id
  for share;

  if v_destino_ativo is not true then
    raise exception 'Setor de destino inexistente ou inativo'
      using errcode = 'P0001';
  end if;

  -- Localização de destino: opcional, mas quando informada precisa estar
  -- ativa e pertencer ao MESMO setor de destino — nunca uma localização
  -- "solta" de outra gerência. FOR SHARE trava contra desativação
  -- concorrente, igual ao setor.
  if p_localizacao_destino_id is not null then
    select l.setor_id, l.ativo into v_localizacao_destino_setor, v_localizacao_destino_ativo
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
    if v_localizacao_destino_setor <> p_destino_id then
      raise exception 'A localização de destino informada não pertence ao setor de destino'
        using errcode = 'P0001';
    end if;
  end if;

  if p_origem_id is not null then
    if p_origem_id = p_destino_id then
      raise exception 'Origem e destino não podem ser o mesmo setor em uma ENTRADA'
        using errcode = 'P0001';
    end if;
    -- origem é referência histórica: pode estar inativa, mas precisa existir
    if not exists (select 1 from public.setores s where s.id = p_origem_id) then
      raise exception 'Setor de origem não encontrado'
        using errcode = 'P0002';
    end if;
  end if;

  -- Localização de origem: também histórica (pode estar inativa), mas só
  -- faz sentido junto de uma origem, e precisa pertencer a ELA.
  if p_localizacao_origem_id is not null then
    if p_origem_id is null then
      raise exception 'localizacao_origem_id informado sem origem_id'
        using errcode = 'P0001';
    end if;
    select l.setor_id into v_localizacao_origem_setor
    from public.localizacoes l
    where l.id = p_localizacao_origem_id;

    if v_localizacao_origem_setor is null then
      raise exception 'Localização de origem não encontrada'
        using errcode = 'P0002';
    end if;
    if v_localizacao_origem_setor <> p_origem_id then
      raise exception 'A localização de origem informada não pertence ao setor de origem'
        using errcode = 'P0001';
    end if;
  end if;

  -- checagem amigável; o índice único é a defesa real contra corrida
  if v_numero is not null and exists (
    select 1 from public.patrimonios p where p.numero_patrimonio = v_numero
  ) then
    raise exception 'Já existe um patrimônio com o número %', v_numero
      using errcode = '23505';
  end if;

  -- setor = destino, responsável = responsável de destino. Mesmo INSERT de
  -- cadastrar_patrimonio, mais as 3 colunas de rastreabilidade de origem.
  insert into public.patrimonios (
    numero_patrimonio, numero_serie, tipo_id, marca, modelo, descricao,
    observacao, status, setor_atual_id, localizacao_atual_id, responsavel_atual,
    data_aquisicao, criado_por,
    origem_lote_importacao_id, origem_arquivo_importacao, origem_linha_importacao
  ) values (
    v_numero, p_numero_serie, p_tipo_id, p_marca, p_modelo, p_descricao,
    p_observacao,
    (case when v_responsavel_destino is null then 'DISPONIVEL' else 'EM_USO' end)::public.patrimonio_status,
    p_destino_id, p_localizacao_destino_id, v_responsavel_destino, p_data_aquisicao,
    auth.uid(),
    p_lote_id, p_origem_arquivo, p_origem_linha
  )
  returning * into v_patrimonio;

  -- movimentação inicial — idêntica a cadastrar_patrimonio.
  insert into public.movimentacoes (
    patrimonio_id, tipo, origem_id, localizacao_origem_id, responsavel_origem,
    destino_id, localizacao_destino_id, responsavel_destino, motivo, observacao,
    realizado_por, data_movimentacao
  ) values (
    v_patrimonio.id, 'ENTRADA', p_origem_id, p_localizacao_origem_id, public.normalize_text(p_responsavel_origem),
    p_destino_id, p_localizacao_destino_id, v_responsavel_destino, p_motivo, p_observacao_movimentacao,
    auth.uid(), v_data
  );

  v_resultado := jsonb_build_object(
    'patrimonio', to_jsonb(v_patrimonio),
    'ja_executado', false
  );

  insert into public.patrimonio_importacao_execucoes (
    operacao_id, lote_id, criado_por, campos_solicitados, patrimonio_id, resultado
  ) values (
    p_operacao_id, p_lote_id, auth.uid(), v_campos, v_patrimonio.id, v_resultado
  );

  return v_resultado;
end;
$$;

comment on function public.cadastrar_patrimonio_lote(
  uuid, uuid, uuid, uuid, text, text, text, text, text, text, date, uuid, text, text, text, text, timestamptz, uuid, uuid, text, integer
) is
  'Cadastra UM patrimônio dentro de uma importação em lote multi-unidade. '
  'SECURITY DEFINER com search_path fixo. Exige patrimonio.import_lote '
  '(ADMIN por padrão) — nunca patrimonio.create. Idempotente por '
  'operacao_id (advisory lock + canonicalização jsonb dos parâmetros de '
  'negócio); reenvio idêntico devolve o resultado congelado sem nova '
  'escrita; reenvio com parâmetros ou usuário diferentes falha com P0041. '
  'Duplica deliberadamente a validação de cadastrar_patrimonio — nunca a '
  'chama nem é chamada por ela, para não arriscar regressão no cadastro '
  'manual comum.';

revoke all on function public.cadastrar_patrimonio_lote(
  uuid, uuid, uuid, uuid, text, text, text, text, text, text, date, uuid, text, text, text, text, timestamptz, uuid, uuid, text, integer
) from public, anon, authenticated;
grant execute on function public.cadastrar_patrimonio_lote(
  uuid, uuid, uuid, uuid, text, text, text, text, text, text, date, uuid, text, text, text, text, timestamptz, uuid, uuid, text, integer
) to authenticated;

-- =============================================================================
-- NOTA — erros desta RPC (para o mapeamento de mensagens no Flutter)
-- =============================================================================
-- `42501` sem permissão patrimonio.import_lote; `P0001` parâmetro
-- obrigatório ausente/inválido (inclui data no futuro); `P0002` setor/
-- localização de origem ou destino não encontrada; `23505` número de
-- patrimônio já existente (checagem amigável — o índice único de
-- patrimonios é a defesa real); `P0041` operacao_id reaproveitado com
-- parâmetros ou usuário diferentes. Mesma família de códigos de
-- aplicar_decisao_comparacao_patrimonio/retificar_unidade_patrimonio.
