-- InvTec 4.0 — Retificação cadastral de unidade responsável (continuação de
-- `20261022140000_add_retificacao_cadastral_unidade.sql`, aplicada ANTES,
-- em arquivo/transação separada — ver o comentário daquele arquivo sobre
-- por que o enum foi isolado). Plano de reclassificação SEMAD, 104
-- patrimônios vinculados à GETEC que pertencem a outras gerências
-- (InvTec_plano_reclassificacao_104.csv, fora do Git).
--
-- ESTA MIGRATION É LOCAL, NÃO APLICADA. Nenhum SQL foi executado contra o
-- Supabase por esta tarefa. Nenhum patrimônio foi alterado. Nenhuma das
-- 104 retificações foi executada — esta migration só PREPARA o mecanismo.
--
-- Decisão de projeto (confirmada explicitamente antes de escrever este
-- arquivo): auditoria dedicada — tabela e RPC próprias desta campanha
-- (patrimonio_retificacao_execucoes / retificar_unidade_patrimonio), nunca
-- misturadas com a trilha de patrimonio_comparacao_execucoes (que é do
-- recurso geral "Comparar e Atualizar").
--
-- Depende de objetos JÁ APLICADOS em produção: o patrimonios/setores/
-- localizacoes/movimentacoes de 20260910120000+20260914140000, o catálogo de
-- permissões e private.has_permission de 20261006100000/20261006110000, e
-- public.normalizar_tombamento_chave de 20261014100000 — CONFIRMADO aplicado
-- (ver `historicoTombamentosDisponivel = true` em
-- lib/features/patrimonios/domain/patrimonio_repository.dart, "a partir de
-- 2026-10-20"). Depende também do novo valor de enum adicionado pela
-- migration anterior (20261022140000). NÃO depende de 20261019120000
-- (importar_historico_tombamento) nem de patrimonio_comparacao_execucoes —
-- nenhum dos dois é referenciado aqui.

-- =============================================================================
-- 1. Nova permissão — patrimonio.rectify_unit
-- =============================================================================
-- Correção de auditoria: ADMIN e GESTOR (nunca OPERADOR/CONSULTA) — a tarefa
-- que originou esta migration exige explicitamente que ambos os perfis
-- administrativos possam retificar patrimônios de QUALQUER unidade (nenhum
-- profile tem `setor_id` próprio — ver `public.profiles` — então não existe,
-- em nenhum lugar do schema, o conceito de "unidade do usuário" que pudesse
-- restringir isso a uma unidade específica; a capacidade já nasce válida
-- para qualquer setor de origem/destino). Diferente de
-- patrimonio.compare_update/patrimonio.import_historico (ADMIN-exclusivos,
-- por serem operações de integridade de dados ainda mais sensíveis — trocar
-- metadados em massa ou histórico de tombamento), esta operação é uma
-- correção de vínculo administrativo de rotina para GESTOR também assumir.
-- Gate único via has_permission (nunca a dupla trava has_perfil+has_permission
-- que aplicar_decisao_comparacao_patrimonio usa só por razão histórica de
-- compatibilidade — esta RPC é nova, sem essa bagagem).
insert into public.permissions (permission_key, modulo, descricao) values
  (
    'patrimonio.rectify_unit',
    'patrimonio',
    'Retificar a unidade (setor) responsável de um patrimônio por uma correção '
    'cadastral administrativa supervisionada — nunca uma transferência física. '
    'Operação crítica e rara (campanhas de regularização, ex.: plano de '
    'reclassificação SEMAD), nunca uma edição de rotina. ADMIN e GESTOR podem '
    'retificar patrimônios de qualquer unidade — não há conceito de "unidade '
    'do usuário" no InvTec.'
  );

insert into public.role_permissions (perfil, permission_key) values
  ('ADMIN', 'patrimonio.rectify_unit'),
  ('GESTOR', 'patrimonio.rectify_unit');

-- =============================================================================
-- 2. Tabela de auditoria dedicada — patrimonio_retificacao_execucoes
-- =============================================================================
-- Mesmo espírito de patrimonio_comparacao_execucoes (idempotência por
-- operacao_id, resposta congelada), mas com colunas PRÓPRIAS desta campanha
-- — nunca reaproveita a tabela do recurso geral "Comparar e Atualizar".
-- `tombamento_esperado` e `versao_esperada` são o "snapshot" exportado no
-- CSV local: a RPC (seção 4) recusa a execução se o estado REAL do
-- patrimônio, lido agora, não bater com nenhum dos dois.
create table public.patrimonio_retificacao_execucoes (
  operacao_id uuid primary key,
  -- agrupa todas as retificações de uma mesma "rodada" (ex.: os 104 de uma
  -- vez) — só para consulta/relatório, nunca usado para decidir idempotência.
  lote_id uuid not null,
  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,
  tombamento_esperado text not null,
  versao_esperada timestamptz not null,
  setor_origem_id uuid not null references public.setores (id) on delete restrict,
  setor_destino_id uuid not null references public.setores (id) on delete restrict,
  localizacao_destino_id uuid references public.localizacoes (id) on delete restrict,
  -- sempre obrigatória nesta campanha (diferente de
  -- aplicar_decisao_comparacao_patrimonio, onde só é exigida quando a
  -- decisão muda setor/localização) — toda retificação de unidade por
  -- definição muda o setor, então a justificativa nunca é opcional aqui.
  justificativa text not null,
  criado_por uuid not null references public.profiles (id) on delete restrict,
  criado_em timestamptz not null default now(),
  movimentacao_id uuid references public.movimentacoes (id) on delete restrict,
  -- resposta EXATA devolvida na primeira execução — replicada sem nenhuma
  -- nova escrita em qualquer retry com o mesmo operacao_id.
  resultado jsonb not null,
  constraint patrimonio_retificacao_execucoes_justificativa_preenchida
    check (btrim(justificativa) <> '')
);

create index patrimonio_retificacao_execucoes_lote_idx
  on public.patrimonio_retificacao_execucoes (lote_id);
create index patrimonio_retificacao_execucoes_patrimonio_idx
  on public.patrimonio_retificacao_execucoes (patrimonio_id);

alter table public.patrimonio_retificacao_execucoes enable row level security;

-- Correção de auditoria: ADMIN E GESTOR (não só ADMIN) — já que GESTOR
-- também pode EXECUTAR esta RPC (seção 1), seria incoerente deixá-lo sem
-- conseguir consultar depois o que ele mesmo (ou outro GESTOR/ADMIN)
-- executou. Diferente de patrimonio_comparacao_execucoes (ADMIN-exclusivo,
-- porque patrimonio.compare_update também é ADMIN-exclusivo).
create policy patrimonio_retificacao_execucoes_select
  on public.patrimonio_retificacao_execucoes
  for select to authenticated
  using ((select private.has_perfil('ADMIN', 'GESTOR')));

revoke all on table public.patrimonio_retificacao_execucoes from public, anon, authenticated;
grant select on table public.patrimonio_retificacao_execucoes to authenticated;

-- =============================================================================
-- 3. registrar_movimentacao — NENHUMA mudança de negócio, só um guard de rejeição
-- =============================================================================
-- CORREÇÃO DE AUDITORIA (terceira rodada de revisão): a versão anterior desta
-- migration dava a RETIFICACAO_CADASTRAL um ramo de negócio completo dentro
-- desta função (matriz de transição, regras de destino/localização, estado
-- resultante) — e, mesmo depois de adicionar a checagem extra de
-- `patrimonio.rectify_unit` (ver histórico abaixo), um ADMIN/GESTOR que
-- POSSUI essa permissão ainda conseguia chamar `registrar_movimentacao`
-- DIRETAMENTE, contornando por completo `retificar_unidade_patrimonio`
-- (seção 4) — ou seja, sem a validação do snapshot (tombamento/unidade
-- atual/versão), sem a checagem de pendência SEI, sem idempotência por
-- `operacao_id` e sem a linha de auditoria dedicada. A permissão certa não
-- bastava: o CAMINHO certo também precisa ser obrigatório.
--
-- Correção estrutural (não uma variável de sessão, que o cliente poderia
-- manipular, mas o próprio sistema de GRANT/REVOKE do Postgres, que o
-- cliente não controla): esta função agora REJEITA RETIFICACAO_CADASTRAL
-- incondicionalmente, não importa quem chama. A lógica de negócio real
-- (checagens de destino/localização, insert em movimentacoes, update em
-- patrimonios) foi movida para `private.aplicar_retificacao_cadastral`
-- (seção 3.1) — uma função no schema `private`, SEM grant para
-- `authenticated` e SEM exposição via PostgREST (o schema `private` nunca é
-- exposto pela API do Supabase), só alcançável de dentro de outra função
-- SECURITY DEFINER (`retificar_unidade_patrimonio`), que executa com o
-- dono da função, não com o papel do chamador original — exatamente o
-- mesmo padrão já usado por `private.has_permission`/`private.
-- handle_new_user` no resto do schema: nunca pensado para ser chamável
-- pelo cliente, só internamente.
--
-- Com essa mudança, o corpo abaixo volta a ser 100% IDÊNTICO à versão real
-- em produção (20261006120000_migrate_business_authorization_to_permissions.sql)
-- — a ÚNICA diferença é o guard de rejeição logo no início do `begin`,
-- antes de qualquer outra lógica. Isso reduz a área de risco ao mínimo
-- possível: nenhuma regra de negócio dos outros 10 tipos de movimentação
-- foi tocada por esta migration.
create or replace function public.registrar_movimentacao(
  p_patrimonio_id uuid,
  p_tipo public.movimentacao_tipo,
  p_destino_id uuid default null,
  p_responsavel_destino text default null,
  p_motivo text default null,
  p_observacao text default null,
  p_numero_documento text default null,
  p_numero_chamado text default null,
  p_data_movimentacao timestamptz default null,
  p_localizacao_destino_id uuid default null,
  -- null NÃO significa "limpar" — significa "preservar o valor atual"
  -- (semântica já usada pelos outros campos opcionais). Para "limpar a
  -- localização sem mudar de setor" é preciso um sinal explícito, daí este
  -- booleano em vez de sobrecarregar p_localizacao_destino_id.
  p_limpar_localizacao boolean default false
)
returns public.movimentacoes
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_responsavel_destino text := public.normalize_text(p_responsavel_destino);
  v_agora timestamptz;
  v_data timestamptz;
  v_patrimonio public.patrimonios;
  v_movimentacao public.movimentacoes;
  v_ultima_data timestamptz;
  v_transicao_permitida boolean;
  v_destino_ativo boolean;
  v_setor_para_localizacao uuid;
  v_localizacao_destino_setor uuid;
  v_localizacao_destino_ativo boolean;
  v_novo_setor uuid;
  v_novo_localizacao uuid;
  v_novo_responsavel text;
  v_novo_status public.patrimonio_status;
begin
  -- Guard INCONDICIONAL — ver comentário de seção acima. Roda antes de
  -- qualquer checagem de permissão (não importa se o chamador tem
  -- `movimentacao.create`, `patrimonio.rectify_unit`, ou é ADMIN): este
  -- tipo nunca é processado aqui, ponto. A lógica real está em
  -- `private.aplicar_retificacao_cadastral` (seção 3.1), só alcançável via
  -- `retificar_unidade_patrimonio` (seção 4).
  if p_tipo = 'RETIFICACAO_CADASTRAL' then
    raise exception 'RETIFICACAO_CADASTRAL só pode ser executada através da RPC supervisionada retificar_unidade_patrimonio'
      using errcode = '42501';
  end if;

  -- CORREÇÃO DE AUDITORIA (revisão anterior): a reprodução original deste
  -- corpo, por engano, copiou a checagem de autorização da versão ANTIGA
  -- de `registrar_movimentacao` (20260914140000_add_localizacoes.sql —
  -- `has_perfil('ADMIN', 'GESTOR', 'OPERADOR')`), em vez da versão
  -- REALMENTE em produção
  -- (20261006120000_migrate_business_authorization_to_permissions.sql —
  -- `has_permission('movimentacao.create')`). Se aplicada como estava, essa
  -- troca teria REGREDIDO toda a autorização de `registrar_movimentacao`
  -- (todos os tipos, não só o novo) de volta ao modelo por perfil fixo,
  -- ignorando qualquer override individual de `movimentacao.create`
  -- concedido ou revogado via o catálogo de permissões.
  if private.has_permission('movimentacao.create') is not true then
    raise exception 'Usuário sem permissão para registrar movimentações'
      using errcode = '42501';
  end if;

  if p_patrimonio_id is null or p_tipo is null then
    raise exception 'patrimonio_id e tipo são obrigatórios'
      using errcode = 'P0001';
  end if;

  -- p_limpar_localizacao só existe para AJUSTE_INVENTARIO; checagem
  -- independente de setor/patrimônio, então roda antes de travar a linha.
  if p_limpar_localizacao is true and p_tipo <> 'AJUSTE_INVENTARIO' then
    raise exception 'limpar_localizacao só é permitido em AJUSTE_INVENTARIO'
      using errcode = 'P0001';
  end if;

  if p_limpar_localizacao is true and p_localizacao_destino_id is not null then
    raise exception 'limpar_localizacao e localizacao_destino_id não podem ser usados juntos'
      using errcode = 'P0001';
  end if;

  -- trava o patrimônio: movimentações concorrentes sobre o mesmo item são
  -- serializadas, e a segunda enxerga o estado já atualizado pela primeira
  select p.* into v_patrimonio
  from public.patrimonios p
  where p.id = p_patrimonio_id
  for update;

  if not found then
    raise exception 'Patrimônio % não encontrado', p_patrimonio_id
      using errcode = 'P0002';
  end if;

  -- setor contra o qual a localização de destino (se informada) precisa
  -- ser validada: o próprio destino quando existe, senão o setor atual do
  -- patrimônio (AJUSTE_INVENTARIO pode mudar só a localização, sem mudar
  -- de setor — nesse caso p_destino_id vem null).
  v_setor_para_localizacao := coalesce(p_destino_id, v_patrimonio.setor_atual_id);

  -- data resolvida DEPOIS da trava e com clock_timestamp(): now() é o início
  -- da transação, então uma movimentação que esperou outra terminar poderia
  -- ficar datada antes dela e ser rejeitada pela checagem cronológica abaixo
  v_agora := clock_timestamp();

  if p_data_movimentacao is not null
     and p_data_movimentacao > v_agora + interval '5 minutes' then
    raise exception 'data_movimentacao não pode estar no futuro'
      using errcode = 'P0001';
  end if;
  v_data := least(coalesce(p_data_movimentacao, v_agora), v_agora);

  -- -------------------------------------------------------------------------
  -- Matriz de transição (status atual → tipos permitidos)
  -- -------------------------------------------------------------------------
  v_transicao_permitida := case
    when p_tipo in (
      'ENTRADA', 'SAIDA', 'TRANSFERENCIA', 'EMPRESTIMO', 'MANUTENCAO',
      'ALTERACAO_RESPONSAVEL'
    )
      then v_patrimonio.status in ('DISPONIVEL', 'EM_USO')
    when p_tipo = 'DEVOLUCAO'
      then v_patrimonio.status = 'EMPRESTADO'
    when p_tipo = 'RETORNO_MANUTENCAO'
      then v_patrimonio.status = 'EM_MANUTENCAO'
    when p_tipo = 'BAIXA'
      then v_patrimonio.status <> 'BAIXADO'
    when p_tipo = 'AJUSTE_INVENTARIO'
      then true
    else false
  end;

  if v_transicao_permitida is not true then
    raise exception 'Movimentação % não é permitida para patrimônio com status %',
      p_tipo, v_patrimonio.status
      using errcode = 'P0001';
  end if;

  -- histórico em ordem cronológica: como a origem é o estado atual, uma
  -- movimentação datada antes da última produziria um histórico impossível
  select max(m.data_movimentacao) into v_ultima_data
  from public.movimentacoes m
  where m.patrimonio_id = v_patrimonio.id;

  if v_ultima_data is not null and v_data < v_ultima_data then
    raise exception 'data_movimentacao (%) é anterior à última movimentação do patrimônio (%)',
      v_data, v_ultima_data
      using errcode = 'P0001';
  end if;

  -- -------------------------------------------------------------------------
  -- Regras de destino/responsável/localização por tipo
  -- -------------------------------------------------------------------------
  if p_tipo in (
    'ENTRADA', 'SAIDA', 'EMPRESTIMO', 'DEVOLUCAO', 'MANUTENCAO', 'RETORNO_MANUTENCAO'
  ) then
    -- deslocamento físico entre setores: destino obrigatório e diferente
    -- do setor atual (estes tipos não têm o conceito de "movimentação
    -- interna"; só TRANSFERENCIA, abaixo).
    if p_destino_id is null then
      raise exception 'O tipo % exige destino_id', p_tipo
        using errcode = 'P0001';
    end if;
    if p_destino_id = v_patrimonio.setor_atual_id then
      raise exception 'Destino igual ao setor atual do patrimônio não é permitido para %', p_tipo
        using errcode = 'P0001';
    end if;
  elsif p_tipo = 'TRANSFERENCIA' then
    -- TRANSFERENCIA cobre dois cenários sem novo enum: destino_id é sempre
    -- obrigatório, e para "movimentação interna" o cliente envia
    -- explicitamente o MESMO setor atual (nunca null), deixando a intenção
    -- inequívoca — quem decide o rótulo é a UI, comparando origem/destino.
    if p_destino_id is null then
      raise exception 'TRANSFERENCIA exige destino_id (o mesmo setor atual para movimentação interna, ou outro setor para transferência entre gerências)'
        using errcode = 'P0001';
    end if;

    if p_destino_id = v_patrimonio.setor_atual_id then
      -- movimentação interna: setor não muda, então TEM que mudar a
      -- localização — senão a "transferência" não faz nada.
      if p_localizacao_destino_id is null then
        raise exception 'Movimentação interna (mesmo setor) exige localizacao_destino_id'
          using errcode = 'P0001';
      end if;
      if p_localizacao_destino_id is not distinct from v_patrimonio.localizacao_atual_id then
        raise exception 'A localização de destino precisa ser diferente da localização atual'
          using errcode = 'P0001';
      end if;
    end if;
    -- quando o setor muda (transferência entre gerências), localização de
    -- destino é opcional — validada abaixo, junto com os demais tipos.
  elsif p_tipo = 'BAIXA' then
    -- não há destino: último setor, localização e responsável são preservados
    if p_destino_id is not null or v_responsavel_destino is not null or p_localizacao_destino_id is not null then
      raise exception 'BAIXA não aceita destino_id, localizacao_destino_id nem responsavel_destino'
        using errcode = 'P0001';
    end if;
  elsif p_tipo = 'AJUSTE_INVENTARIO' then
    if v_responsavel_destino is not null then
      raise exception 'AJUSTE_INVENTARIO não altera o responsável'
        using errcode = 'P0001';
    end if;
    -- BAIXADO pode registrar AJUSTE_INVENTARIO (ex.: só para documentar
    -- motivo/observação), mas o ajuste NUNCA pode alterar o estado
    -- operacional preservado pela BAIXA — nem setor, nem localização.
    if v_patrimonio.status = 'BAIXADO' then
      if p_destino_id is not null and p_destino_id <> v_patrimonio.setor_atual_id then
        raise exception 'Patrimônio baixado não pode mudar de setor'
          using errcode = 'P0001';
      end if;
      if p_localizacao_destino_id is not null
         and p_localizacao_destino_id is distinct from v_patrimonio.localizacao_atual_id then
        raise exception 'Patrimônio baixado não pode mudar de localização'
          using errcode = 'P0001';
      end if;
      if p_limpar_localizacao is true then
        raise exception 'Patrimônio baixado não pode limpar a localização'
          using errcode = 'P0001';
      end if;
    end if;
  elsif p_tipo = 'ALTERACAO_RESPONSAVEL' then
    -- não representa deslocamento físico: setor e localização permanecem
    -- os mesmos, então nenhum dos dois é aceito como parâmetro.
    if p_destino_id is not null then
      raise exception 'ALTERACAO_RESPONSAVEL não aceita destino_id — o setor não muda'
        using errcode = 'P0001';
    end if;
    if p_localizacao_destino_id is not null then
      raise exception 'ALTERACAO_RESPONSAVEL não aceita localizacao_destino_id — a localização não muda'
        using errcode = 'P0001';
    end if;
    if v_responsavel_destino is null then
      raise exception 'ALTERACAO_RESPONSAVEL exige responsavel_destino'
        using errcode = 'P0001';
    end if;
    if v_responsavel_destino = v_patrimonio.responsavel_atual then
      raise exception 'O novo responsável deve ser diferente do responsável atual'
        using errcode = 'P0001';
    end if;
  end if;

  if p_tipo = 'EMPRESTIMO' and v_responsavel_destino is null then
    raise exception 'EMPRESTIMO exige responsavel_destino'
      using errcode = 'P0001';
  end if;

  -- destino novo precisa estar ativo; FOR SHARE impede desativação
  -- concorrente até esta transação terminar
  if p_destino_id is not null and p_destino_id <> v_patrimonio.setor_atual_id then
    select s.ativo into v_destino_ativo
    from public.setores s
    where s.id = p_destino_id
    for share;

    if v_destino_ativo is not true then
      raise exception 'Setor de destino inexistente ou inativo'
        using errcode = 'P0001';
    end if;
  end if;

  -- Localização de destino (quando informada): precisa estar ativa e
  -- pertencer ao setor-alvo calculado acima. BAIXA/ALTERACAO_RESPONSAVEL já
  -- garantiram acima que este parâmetro chega null. FOR SHARE: mesma
  -- proteção de concorrência do setor.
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
    if v_localizacao_destino_setor <> v_setor_para_localizacao then
      raise exception 'A localização de destino informada não pertence ao setor de destino'
        using errcode = 'P0001';
    end if;
  end if;

  -- -------------------------------------------------------------------------
  -- Estado resultante
  -- -------------------------------------------------------------------------
  case p_tipo
    when 'ENTRADA', 'SAIDA', 'TRANSFERENCIA', 'DEVOLUCAO', 'RETORNO_MANUTENCAO' then
      v_novo_setor := p_destino_id;
      v_novo_localizacao := p_localizacao_destino_id;
      v_novo_responsavel := v_responsavel_destino;
      v_novo_status := (case when v_responsavel_destino is null then 'DISPONIVEL' else 'EM_USO' end)::public.patrimonio_status;
    when 'EMPRESTIMO' then
      v_novo_setor := p_destino_id;
      v_novo_localizacao := p_localizacao_destino_id;
      v_novo_responsavel := v_responsavel_destino;
      v_novo_status := 'EMPRESTADO';
    when 'MANUTENCAO' then
      v_novo_setor := p_destino_id;
      v_novo_localizacao := p_localizacao_destino_id;
      v_novo_responsavel := v_responsavel_destino;
      v_novo_status := 'EM_MANUTENCAO';
    when 'ALTERACAO_RESPONSAVEL' then
      -- setor e localização inalterados por definição
      v_novo_setor := v_patrimonio.setor_atual_id;
      v_novo_localizacao := v_patrimonio.localizacao_atual_id;
      v_novo_responsavel := v_responsavel_destino;
      v_novo_status := 'EM_USO';
    when 'BAIXA' then
      v_novo_setor := v_patrimonio.setor_atual_id;
      v_novo_localizacao := v_patrimonio.localizacao_atual_id;
      v_novo_responsavel := v_patrimonio.responsavel_atual;
      v_novo_status := 'BAIXADO';
    when 'AJUSTE_INVENTARIO' then
      -- em BAIXADO, destino só pode ser nulo ou o próprio setor atual
      -- (validado acima), então setor nunca muda nesse caso; status nunca
      -- muda (sem reativação por ajuste).
      v_novo_setor := coalesce(p_destino_id, v_patrimonio.setor_atual_id);
      -- ordem de prioridade: localização nova explícita > limpeza explícita
      -- > setor mudou sem localização nova (limpa, para não deixar
      -- referência órfã de outra gerência) > nada mudou (preserva).
      v_novo_localizacao := case
        when p_localizacao_destino_id is not null then p_localizacao_destino_id
        when p_limpar_localizacao is true then null
        when p_destino_id is not null and p_destino_id <> v_patrimonio.setor_atual_id then null
        else v_patrimonio.localizacao_atual_id
      end;
      v_novo_responsavel := v_patrimonio.responsavel_atual;
      v_novo_status := v_patrimonio.status;
  end case;

  insert into public.movimentacoes (
    patrimonio_id, tipo, origem_id, localizacao_origem_id, responsavel_origem,
    destino_id, localizacao_destino_id, responsavel_destino, motivo, observacao,
    numero_documento, numero_chamado, realizado_por, data_movimentacao
  ) values (
    v_patrimonio.id, p_tipo, v_patrimonio.setor_atual_id, v_patrimonio.localizacao_atual_id, v_patrimonio.responsavel_atual,
    case when p_tipo = 'BAIXA' then null else v_novo_setor end,
    case when p_tipo = 'BAIXA' then null else v_novo_localizacao end,
    case when p_tipo = 'BAIXA' then null else v_novo_responsavel end,
    p_motivo, p_observacao,
    p_numero_documento, p_numero_chamado, auth.uid(), v_data
  )
  returning * into v_movimentacao;

  update public.patrimonios
  set setor_atual_id = v_novo_setor,
      localizacao_atual_id = v_novo_localizacao,
      responsavel_atual = v_novo_responsavel,
      status = v_novo_status
  where id = v_patrimonio.id;

  return v_movimentacao;
end;
$$;

-- CREATE OR REPLACE preserva GRANTs existentes — reafirmado aqui só por
-- clareza/idempotência do arquivo, nenhuma mudança de fato necessária.
revoke all on function public.registrar_movimentacao from public, anon, authenticated;
grant execute on function public.registrar_movimentacao to authenticated;

-- =============================================================================
-- 3.1 private.aplicar_retificacao_cadastral — ÚNICO lugar que executa a escrita
-- =============================================================================
-- Contém a lógica de negócio que antes vivia dentro do ramo RETIFICACAO_CADASTRAL
-- de `registrar_movimentacao` (destino obrigatório e diferente do atual,
-- responsável/status preservados, localização limpa salvo informada
-- explicitamente e validada contra o setor de destino). Vive no schema
-- `private` — NUNCA exposto via PostgREST/API do Supabase (o Supabase só
-- expõe RPCs do schema `public`) e SEM grant para `authenticated` (ver
-- REVOKE abaixo) — então não existe NENHUM caminho para um cliente chamar
-- esta função diretamente, com qualquer permissão que seja. O único jeito
-- de chegar aqui é de DENTRO de `retificar_unidade_patrimonio` (seção 4),
-- que já validou snapshot (tombamento/unidade/versão), pendência SEI,
-- autorização e idempotência ANTES de chamar esta função — nunca depois.
-- Essa é a barreira estrutural pedida: o sistema de GRANT/REVOKE do
-- Postgres, não uma variável de sessão que o cliente poderia manipular.
create or replace function private.aplicar_retificacao_cadastral(
  p_patrimonio_id uuid,
  p_destino_id uuid,
  p_localizacao_destino_id uuid,
  p_motivo text,
  p_observacao text
)
returns public.movimentacoes
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_patrimonio public.patrimonios;
  v_movimentacao public.movimentacoes;
  v_destino_ativo boolean;
  v_localizacao_destino_setor uuid;
  v_localizacao_destino_ativo boolean;
begin
  -- trava o patrimônio: mesma semântica de registrar_movimentacao — uma
  -- segunda chamada concorrente (ex.: outro item do mesmo lote, se algum
  -- dia referenciar o mesmo patrimônio) enxerga o estado já atualizado.
  select p.* into v_patrimonio
  from public.patrimonios p
  where p.id = p_patrimonio_id
  for update;

  if not found then
    raise exception 'Patrimônio % não encontrado', p_patrimonio_id
      using errcode = 'P0002';
  end if;

  -- destino SEMPRE obrigatório e SEMPRE diferente do atual — não existe
  -- "retificar para a mesma unidade". `retificar_unidade_patrimonio` já
  -- fez essa mesma checagem (P0045) antes de chegar aqui; repetida aqui
  -- como defesa em profundidade, nunca presumindo o chamador validou.
  if p_destino_id is null or p_destino_id = v_patrimonio.setor_atual_id then
    raise exception 'Destino inválido para retificação cadastral'
      using errcode = 'P0001';
  end if;

  -- destino precisa estar ativo; FOR SHARE impede desativação concorrente
  -- até esta transação terminar — mesmo padrão de registrar_movimentacao.
  select s.ativo into v_destino_ativo
  from public.setores s
  where s.id = p_destino_id
  for share;

  if v_destino_ativo is not true then
    raise exception 'Setor de destino inexistente ou inativo'
      using errcode = 'P0001';
  end if;

  -- Localização de destino (quando informada): precisa estar ativa e
  -- pertencer ao setor de destino.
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

  -- setor SEMPRE muda; localização limpa salvo informada explicitamente
  -- (já validada contra o setor de destino acima) — nunca deixa uma
  -- localização da unidade ANTERIOR presa a um patrimônio que já não
  -- pertence mais a ela. Responsável e status NUNCA mudam por este tipo.
  insert into public.movimentacoes (
    patrimonio_id, tipo, origem_id, localizacao_origem_id, responsavel_origem,
    destino_id, localizacao_destino_id, responsavel_destino, motivo, observacao,
    realizado_por, data_movimentacao
  ) values (
    v_patrimonio.id, 'RETIFICACAO_CADASTRAL', v_patrimonio.setor_atual_id, v_patrimonio.localizacao_atual_id, v_patrimonio.responsavel_atual,
    p_destino_id, p_localizacao_destino_id, v_patrimonio.responsavel_atual, p_motivo, p_observacao,
    auth.uid(), clock_timestamp()
  )
  returning * into v_movimentacao;

  update public.patrimonios
  set setor_atual_id = p_destino_id,
      localizacao_atual_id = p_localizacao_destino_id
  where id = v_patrimonio.id;

  return v_movimentacao;
end;
$$;

-- SEM grant para authenticated/anon — ver comentário acima. Esta é a
-- barreira real.
revoke all on function private.aplicar_retificacao_cadastral from public, anon, authenticated;

-- =============================================================================
-- 4. RPC — retificar_unidade_patrimonio
-- =============================================================================
-- Design deliberadamente fino, no mesmo espírito de importar_historico_tombamento
-- (migration local 20261019120000): a função SÓ valida entrada e o snapshot
-- exportado — toda regra de setor/localização/concorrência já existe dentro
-- de registrar_movimentacao (seção 3), reaproveitada 100%, nunca duplicada.
--
-- p_tombamento_esperado e p_versao_esperada são o "snapshot" exportado no
-- CSV local no momento em que o plano de reclassificação foi gerado — lidos
-- do banco AGORA, dentro do lock, e comparados contra o valor REAL. Qualquer
-- divergência aborta ESTE candidato especificamente (nunca a transação de
-- outro item do lote), nunca presumindo que o snapshot local ainda reflete
-- a produção.
create or replace function public.retificar_unidade_patrimonio(
  p_operacao_id uuid,
  p_lote_id uuid,
  p_patrimonio_id uuid,
  p_tombamento_esperado text,
  p_versao_esperada timestamptz,
  -- Correção de auditoria: a "unidade atual" do plano exportado NÃO era
  -- validada de forma independente — só implicitamente, via
  -- `p_versao_esperada` (se o setor tivesse mudado, `atualizado_em`
  -- também teria mudado). Isso cobre o caso real, mas produz um erro
  -- genérico de "conflito de versão" mesmo quando o setor não mudou (ex.:
  -- uma edição de metadado, que também atualiza `atualizado_em`, tocou o
  -- patrimônio depois do snapshot). Este parâmetro valida a unidade atual
  -- EXPLICITAMENTE, com um erro específico (P0046), nunca dependendo só
  -- do efeito colateral de outra checagem.
  p_setor_origem_esperado uuid,
  p_setor_destino_id uuid,
  p_justificativa text,
  p_localizacao_destino_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_justificativa text := nullif(btrim(p_justificativa), '');
  v_patrimonio public.patrimonios;
  v_existente record;
  v_resultado jsonb;
  v_movimentacao public.movimentacoes;
  v_tombamento_esperado_chave text;
  v_tombamento_real_chave text;
  v_pendencia_sei boolean;
begin
  if private.has_permission('patrimonio.rectify_unit') is not true then
    raise exception 'Usuário sem permissão patrimonio.rectify_unit'
      using errcode = '42501';
  end if;

  if p_operacao_id is null or p_lote_id is null or p_patrimonio_id is null
     or p_tombamento_esperado is null or p_versao_esperada is null
     or p_setor_origem_esperado is null or p_setor_destino_id is null then
    raise exception 'operacao_id, lote_id, patrimonio_id, tombamento_esperado, '
      'versao_esperada, setor_origem_esperado e setor_destino_id são obrigatórios'
      using errcode = 'P0001';
  end if;

  if v_justificativa is null then
    raise exception 'Retificação cadastral exige justificativa'
      using errcode = 'P0001';
  end if;

  -- Trava pelo operacao_id ANTES de ler/escrever: serializa duas chamadas
  -- concorrentes com o mesmo id, mesmo padrão de
  -- aplicar_decisao_comparacao_patrimonio.
  perform pg_advisory_xact_lock(hashtextextended('retificacao_unidade:' || p_operacao_id::text, 0));

  -- Idempotência: mesmo operacao_id já processado — devolve exatamente o
  -- resultado gravado da primeira vez, nenhuma nova escrita.
  select e.lote_id, e.patrimonio_id, e.tombamento_esperado, e.versao_esperada,
         e.setor_origem_id, e.setor_destino_id, e.localizacao_destino_id, e.justificativa,
         e.criado_por, e.resultado
    into v_existente
  from public.patrimonio_retificacao_execucoes e
  where e.operacao_id = p_operacao_id;

  if found then
    if v_existente.lote_id <> p_lote_id
       or v_existente.patrimonio_id <> p_patrimonio_id
       or v_existente.tombamento_esperado <> p_tombamento_esperado
       or v_existente.versao_esperada <> p_versao_esperada
       or v_existente.setor_origem_id <> p_setor_origem_esperado
       or v_existente.setor_destino_id <> p_setor_destino_id
       or v_existente.localizacao_destino_id is distinct from p_localizacao_destino_id
       or v_existente.justificativa <> v_justificativa
       or v_existente.criado_por <> auth.uid() then
      raise exception 'operacao_id já foi utilizado com parâmetros ou usuário diferentes'
        using errcode = 'P0041';
    end if;
    return v_existente.resultado || jsonb_build_object('ja_executado', true);
  end if;

  -- Trava a linha do patrimônio: lida AGORA, dentro do lock — nunca
  -- presumida a partir do snapshot local do CSV.
  select p.* into v_patrimonio
  from public.patrimonios p
  where p.id = p_patrimonio_id
  for update;

  if not found then
    raise exception 'Patrimônio % não encontrado', p_patrimonio_id
      using errcode = 'P0002';
  end if;

  -- Revalidação de concorrência otimista (mesma semântica de
  -- aplicar_decisao_comparacao_patrimonio): o patrimônio mudou desde que o
  -- snapshot local foi gerado.
  if v_patrimonio.atualizado_em is distinct from p_versao_esperada then
    raise exception 'O patrimônio foi alterado por outra operação desde a exportação do plano — revise antes de aplicar'
      using errcode = 'P0040';
  end if;

  -- Validação do TOMBAMENTO esperado contra o valor REAL — normalizado
  -- (zeros à esquerda não fazem parte da identidade, mesma função já usada
  -- pelo resto do app). Nunca presume que o tombamento do CSV local ainda é
  -- o mesmo em produção (requisito 2 da Fase 2 do pedido).
  v_tombamento_esperado_chave := public.normalizar_tombamento_chave(p_tombamento_esperado);
  v_tombamento_real_chave := public.normalizar_tombamento_chave(v_patrimonio.numero_patrimonio);
  if v_tombamento_esperado_chave is distinct from v_tombamento_real_chave then
    raise exception
      'Tombamento divergente do plano exportado: esperado %, encontrado % — revise este '
      'patrimônio individualmente antes de retificar',
      p_tombamento_esperado, v_patrimonio.numero_patrimonio
      using errcode = 'P0044';
  end if;

  -- Validação EXPLÍCITA da unidade atual — nunca só implícita via
  -- `atualizado_em` (ver comentário do parâmetro). Checada ANTES de
  -- "já está correto" para que uma unidade atual errada produza um erro
  -- específico (P0046), nunca confundida com "nada a fazer" (P0045).
  if v_patrimonio.setor_atual_id <> p_setor_origem_esperado then
    raise exception
      'Unidade atual divergente do plano exportado para este patrimônio — revise antes de retificar'
      using errcode = 'P0046';
  end if;

  if p_setor_destino_id = v_patrimonio.setor_atual_id then
    raise exception 'Patrimônio já pertence à unidade de destino informada — nada para retificar'
      using errcode = 'P0045';
  end if;

  -- Pendência SEI bloqueia a mudança de unidade, mesmo padrão de
  -- aplicar_decisao_comparacao_patrimonio.
  select exists (
    select 1
    from public.documentos_sei_itens i
    where i.patrimonio_id = p_patrimonio_id
      and i.status = 'PENDENTE'
  ) into v_pendencia_sei;

  if v_pendencia_sei then
    raise exception 'Patrimônio possui pendência SEI aberta — resolva ou cancele o item SEI antes de retificar a unidade'
      using errcode = 'P0042';
  end if;

  -- Chama private.aplicar_retificacao_cadastral (seção 3.1) — NUNCA
  -- registrar_movimentacao diretamente. Esta é a ÚNICA chamada que existe
  -- no sistema para essa função: como ela não tem grant para
  -- `authenticated` nem exposição via PostgREST, este é também o ÚNICO
  -- caminho pelo qual uma retificação cadastral pode, de fato, escrever —
  -- depois de toda a validação acima (snapshot, SEI, idempotência,
  -- autorização) já ter passado.
  v_movimentacao := private.aplicar_retificacao_cadastral(
    p_patrimonio_id := p_patrimonio_id,
    p_destino_id := p_setor_destino_id,
    p_localizacao_destino_id := p_localizacao_destino_id,
    p_motivo := v_justificativa,
    p_observacao := 'Retificação cadastral — plano de reclassificação SEMAD (lote ' || p_lote_id::text || ').'
  );

  v_resultado := jsonb_build_object(
    'patrimonio_id', p_patrimonio_id,
    'setor_origem_id', v_patrimonio.setor_atual_id,
    'setor_destino_id', p_setor_destino_id,
    'movimentacao_id', v_movimentacao.id,
    'concluido_em', clock_timestamp(),
    'ja_executado', false
  );

  insert into public.patrimonio_retificacao_execucoes (
    operacao_id, lote_id, patrimonio_id, tombamento_esperado, versao_esperada,
    setor_origem_id, setor_destino_id, localizacao_destino_id, justificativa,
    criado_por, movimentacao_id, resultado
  ) values (
    p_operacao_id, p_lote_id, p_patrimonio_id, p_tombamento_esperado, p_versao_esperada,
    v_patrimonio.setor_atual_id, p_setor_destino_id, p_localizacao_destino_id, v_justificativa,
    auth.uid(), v_movimentacao.id, v_resultado
  );

  return v_resultado;
end;
$$;

revoke all on function public.retificar_unidade_patrimonio from public, anon, authenticated;
grant execute on function public.retificar_unidade_patrimonio to authenticated;

-- =============================================================================
-- 5. NOTA — erros desta RPC (para o mapeamento de mensagens no Flutter)
-- =============================================================================
-- `42501` sem permissão `patrimonio.rectify_unit` nesta RPC (uma tentativa de
-- chamar `registrar_movimentacao` diretamente com RETIFICACAO_CADASTRAL
-- também devolve `42501`, mas incondicionalmente — ver seção 3 — nunca chega
-- a executar nada, não importa a permissão do chamador); `P0001` parâmetro
-- obrigatório ausente/inválido; `P0002`
-- patrimônio não encontrado; `P0040` conflito de versão (snapshot
-- desatualizado); `P0041` operacao_id reaproveitado com parâmetros
-- diferentes; `P0042` pendência SEI aberta; `P0044` tombamento divergente
-- do plano exportado; `P0045` destino igual à unidade atual; `P0046`
-- unidade ATUAL divergente do plano exportado (checagem explícita,
-- independente da checagem genérica de versão em `P0040`). Mesma família
-- de códigos de aplicar_decisao_comparacao_patrimonio/
-- importar_historico_tombamento — o mapeador Dart pode seguir o mesmo
-- padrão de `mensagemErroExecucaoComparacao` (comparacao_execucao.dart).
