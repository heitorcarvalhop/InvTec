-- InvTec 4.0 — Fase 4/5: RPC de registro de tombamento histórico
-- (preparação da importação dos 121 candidatos aprovados individualmente
-- na Fase 2 — ver Planilha_Comparação/Fase5_ImportacaoHistorico/, fora do
-- Git). Implementa exatamente o que a migration 20261014100000 (3A.4,
-- seção 11) já previa e deliberadamente NÃO implementava: "Caminho
-- recomendado: uma RPC dedicada SECURITY DEFINER... chamada UMA VEZ POR
-- CANDIDATO (nunca um INSERT em massa direto do cliente)".
--
-- ESTA MIGRATION É LOCAL, NÃO APLICADA. Depende de:
--   - 20261014100000 (patrimonio_tombamentos_historico,
--     normalizar_tombamento_chave, private.travar_chaves_tombamento,
--     private.validar_conflito_tombamento, trigger
--     trg_patrimonio_tombamentos_historico_normalize) — TAMBÉM ainda não
--     aplicada. Esta migration só pode ser aplicada DEPOIS da 3A.4.
--   - 20261006100000/20261006110000 (catálogo de permissões +
--     private.has_permission) — já aplicadas em produção.
--
-- NENHUM SQL foi executado contra o Supabase por esta tarefa. NENHUM
-- histórico foi registrado. NENHUM patrimônio foi alterado.

-- =============================================================================
-- 1. Nova permissão no catálogo — patrimonio.import_historico
-- =============================================================================
-- Operação administrativa CRÍTICA e RARA (importação em lote de histórico
-- documental, uma única vez por candidato aprovado), nunca uma edição de
-- rotina — mesmo padrão de patrimonio.compare_update (a outra "operação
-- crítica" já existente no catálogo, migration 20261006100000): só ADMIN
-- por padrão. GESTOR administra o dia a dia (cadastro/edição/movimentação),
-- mas nunca decide sozinho sobre a integridade do histórico de tombamentos
-- — a mesma justificativa já usada para manter compare_update fora do
-- preset de GESTOR.
insert into public.permissions (permission_key, modulo, descricao) values
  (
    'patrimonio.import_historico',
    'patrimonio',
    'Registrar tombamentos anteriores históricos previamente validados (importação em lote de candidatos aprovados individualmente, Fase 4/5+) — operação administrativa crítica e rara, nunca uma edição de rotina. Nunca permite alterar o tombamento ATUAL de um patrimônio.'
  );

insert into public.role_permissions (perfil, permission_key) values
  ('ADMIN', 'patrimonio.import_historico');

-- =============================================================================
-- 2. importar_historico_tombamento — registra UM candidato aprovado
-- =============================================================================
-- Design deliberadamente FINO: toda a proteção de concorrência/conflito já
-- existe na migration 3A.4 (seção 6/7-bis) e é reutilizada 100% através do
-- INSERT normal em patrimonio_tombamentos_historico, que dispara
-- trg_patrimonio_tombamentos_historico_normalize — esta função NUNCA
-- reimplementa travar_chaves_tombamento/validar_conflito_tombamento.
--
-- O que esta função faz, que a trigger não faz por si só:
--   (a) exige autenticação + permissão específica (patrimonio.import_historico);
--   (b) trava a LINHA do patrimônio-alvo (FOR UPDATE) antes de validar —
--       serializa contra uma troca concorrente de numero_patrimonio via
--       alterar_tombamento_patrimonio/edição direta enquanto este candidato
--       está sendo processado (mesma ordem já documentada na 3A.4: lock de
--       linha antes de advisory lock);
--   (c) NUNCA presume que o numero_patrimonio atual em produção ainda é o
--       mesmo da exportação local usada na Fase 2 — exige
--       [p_numero_atual_esperado] e compara contra o valor REAL, lido agora,
--       dentro do lock; aborta esse candidato específico (nunca a transação
--       de outro) se divergir;
--   (d) é IDEMPOTENTE: reenviar o MESMO candidato (mesmo patrimonio_id +
--       mesma chave anterior normalizada + origem IMPORTACAO_PLANILHA) nunca
--       duplica — devolve a linha já existente;
--   (e) NUNCA escreve em patrimonios — não existe, neste arquivo, nenhum
--       UPDATE/INSERT/DELETE em public.patrimonios. Impossível alterar o
--       tombamento ATUAL de qualquer bem através desta função.
--
-- Erros sempre com errcode explícito, nunca mensagem genérica; qualquer
-- falha desfaz a transação inteira (nenhuma escrita parcial) — mesmo
-- contrato de alterar_tombamento_patrimonio/aplicar_decisao_comparacao_patrimonio.
create or replace function public.importar_historico_tombamento(
  p_patrimonio_id uuid,
  p_numero_atual_esperado text,
  p_numero_anterior text,
  p_observacao text
)
returns public.patrimonio_tombamentos_historico
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_patrimonio public.patrimonios;
  v_chave_atual_esperada text;
  v_chave_atual_real text;
  v_chave_anterior text;
  v_uid uuid;
  v_existente public.patrimonio_tombamentos_historico;
  v_resultado public.patrimonio_tombamentos_historico;
begin
  -- (a) Autenticação + permissão específica. Nunca reaproveita
  -- patrimonio.edit/patrimonio.create às cegas — são operações
  -- semanticamente diferentes (ver nota da 3A.4, seção 11).
  if private.has_permission('patrimonio.import_historico') is not true then
    raise exception 'Usuário sem permissão para importar histórico de tombamento'
      using errcode = '42501';
  end if;

  v_uid := auth.uid();
  if v_uid is null then
    -- Nunca deveria acontecer (has_permission já exige profile ACTIVE
    -- vinculado a auth.uid()) — guarda explícita, mesmo padrão de
    -- alterar_tombamento_patrimonio: histórico IMPORTACAO_PLANILHA exige
    -- registrado_por not null (CHECK da 3A.4), nunca inventamos um.
    raise exception 'Importação de histórico exige uma sessão autenticada'
      using errcode = '42501';
  end if;

  if p_patrimonio_id is null then
    raise exception 'patrimonio_id é obrigatório' using errcode = 'P0001';
  end if;
  if p_numero_atual_esperado is null or trim(p_numero_atual_esperado) = '' then
    raise exception 'numero_atual_esperado é obrigatório (defesa contra importar sem conferir o valor real)'
      using errcode = 'P0001';
  end if;
  if p_observacao is null or trim(p_observacao) = '' then
    -- Rastreabilidade da aprovação INDIVIDUAL (revisão explícita): nunca
    -- aceitar um texto genérico/auto-preenchido aqui — cada chamada precisa
    -- declarar, na própria observação, a evidência/referência da aprovação
    -- específica deste candidato (ex.: "Aprovado por <nome>, Fase 2, linha
    -- N do CSV"). Sem isso, 121 linhas de histórico ficariam indistinguíveis
    -- entre si quanto a QUEM/O QUE foi revisado, mesmo tendo cada uma seu
    -- próprio registrado_por/registrado_em.
    raise exception 'observacao é obrigatória — deve referenciar a aprovação individual deste candidato (nunca um texto genérico)'
      using errcode = 'P0001';
  end if;

  -- (b) Lock de LINHA do patrimônio-alvo — ANTES de qualquer validação,
  -- mesma ordem (lock de linha, depois advisory lock via trigger) já
  -- documentada na revisão de concorrência da 3A.4.
  select p.* into v_patrimonio
  from public.patrimonios p
  where p.id = p_patrimonio_id
  for update;

  if not found then
    raise exception 'Patrimônio % não encontrado', p_patrimonio_id
      using errcode = 'P0002';
  end if;

  -- (c) Validação do patrimônio de destino contra o valor REAL atual —
  -- nunca contra a exportação local. Se produção já mudou desde a Fase 2
  -- (ex.: alguém corrigiu o tombamento deste bem nesse meio-tempo), este
  -- candidato específico é rejeitado (a transação do chamador decide o que
  -- fazer — nunca importamos contra um alvo que já não corresponde ao
  -- candidato aprovado).
  v_chave_atual_esperada := public.normalizar_tombamento_chave(p_numero_atual_esperado);
  v_chave_atual_real := public.normalizar_tombamento_chave(v_patrimonio.numero_patrimonio);
  if v_chave_atual_esperada is null or v_chave_atual_esperada is distinct from v_chave_atual_real then
    raise exception
      'Tombamento atual esperado (%) não corresponde ao valor real do patrimônio % (%) — dados desatualizados em relação à exportação local, importação abortada para este candidato',
      p_numero_atual_esperado, p_patrimonio_id, v_patrimonio.numero_patrimonio
      using errcode = 'P0001';
  end if;

  v_chave_anterior := public.normalizar_tombamento_chave(p_numero_anterior);
  if v_chave_anterior is null then
    raise exception 'Tombamento anterior inválido (vazio ou somente zeros): "%"', p_numero_anterior
      using errcode = 'P0001';
  end if;

  if v_chave_anterior = v_chave_atual_real then
    raise exception
      'O tombamento anterior (%) é equivalente ao atual (%) só pelos zeros iniciais — não é um histórico válido',
      p_numero_anterior, v_patrimonio.numero_patrimonio
      using errcode = 'P0001';
  end if;

  -- (d) Idempotência — caminho comum (sem corrida): candidato já importado
  -- antes (reenvio seguro, ex. depois de uma falha de rede no meio do
  -- lote) devolve a linha existente, nunca duplica. O índice único da
  -- seção 3 abaixo é a garantia DEFINITIVA contra corrida (ver bloco
  -- exception); esta consulta aqui só evita um erro desnecessário no
  -- caminho feliz.
  select h.* into v_existente
  from public.patrimonio_tombamentos_historico h
  where h.patrimonio_id = p_patrimonio_id
    and h.numero_anterior_normalizado = v_chave_anterior
    and h.origem = 'IMPORTACAO_PLANILHA'
  limit 1;

  if found then
    return v_existente;
  end if;

  -- (e) INSERT — nunca toca em public.patrimonios. Dispara
  -- trg_patrimonio_tombamentos_historico_normalize (3A.4, seção 7-bis),
  -- que chama private.travar_chaves_tombamento +
  -- private.validar_conflito_tombamento para as chaves anterior E nova
  -- desta linha — toda a proteção de conflito/concorrência entre
  -- patrimônios DIFERENTES vem de lá, reutilizada sem duplicação.
  begin
    insert into public.patrimonio_tombamentos_historico
      (patrimonio_id, numero_anterior, numero_novo, data_efetiva_alteracao, registrado_por, origem, observacao)
    values (
      p_patrimonio_id,
      p_numero_anterior,
      v_patrimonio.numero_patrimonio,
      null, -- só 'MANUAL' pode assumir "agora" (ver 3A.4, seção 5) — nunca aqui.
      v_uid,
      'IMPORTACAO_PLANILHA',
      p_observacao
    )
    returning * into v_resultado;
  exception
    when unique_violation then
      -- Corrida genuína: outra sessão inseriu o MESMO candidato entre
      -- nosso SELECT de idempotência (d) e este INSERT — o índice único
      -- da seção 3 é quem garante isso, nunca confiamos só na consulta
      -- acima. Recupera a linha gravada pela outra sessão.
      --
      -- IMPORTANTE: private.validar_conflito_tombamento (chamada pela
      -- trigger) também usa errcode 23505 para um conflito REAL contra
      -- OUTRO patrimônio — por isso, se a consulta abaixo não encontrar
      -- nada, este NÃO era uma corrida de reimportação, e sim um conflito
      -- genuíno: relançamos a exceção original (RAISE sem argumentos
      -- preserva a mensagem/errcode originais), nunca escondemos esse
      -- erro.
      select h.* into v_existente
      from public.patrimonio_tombamentos_historico h
      where h.patrimonio_id = p_patrimonio_id
        and h.numero_anterior_normalizado = v_chave_anterior
        and h.origem = 'IMPORTACAO_PLANILHA'
      limit 1;

      if found then
        return v_existente;
      end if;
      raise;
  end;

  return v_resultado;
end;
$$;

comment on function public.importar_historico_tombamento(uuid, text, text, text) is
  'Registra UM candidato de tombamento histórico (origem IMPORTACAO_PLANILHA), '
  'previamente aprovado fora do banco. SECURITY DEFINER com search_path fixo. '
  'Nunca altera patrimonios.numero_patrimonio. Idempotente (reenviar o mesmo '
  'candidato nunca duplica — ver índice único na mesma migration). Toda '
  'validação de conflito/concorrência entre patrimônios diferentes é herdada '
  'de trg_patrimonio_tombamentos_historico_normalize (migration 20261014100000), '
  'nunca duplicada aqui. Chamar UMA VEZ POR CANDIDATO — nunca um INSERT em '
  'massa direto do cliente.';

-- =============================================================================
-- 3. Índice único — proteção DEFINITIVA contra registro repetido
-- =============================================================================
-- Mesma filosofia do índice único da 3A.4 (seção 2): a checagem em
-- PL/pgSQL (passo "d" acima) cobre o caminho comum, mas só o Postgres pode
-- garantir isto sob concorrência real. Parcial (`where origem =
-- 'IMPORTACAO_PLANILHA'`): só este caminho de escrita (o único feito em
-- lote, pela RPC acima) precisa da garantia de "nunca duas vezes o mesmo
-- par"; os demais caminhos (MANUAL/ALTERACAO_DIRETA/ADMINISTRATIVA)
-- continuam podendo acumular múltiplos eventos para o mesmo par ao longo
-- do tempo (ex.: uma troca que vai e volta — ver 3A.4, seção 7), o que é
-- comportamento correto e intencional para esses três, não um bug a
-- bloquear aqui.
create unique index patrimonio_tombamentos_historico_import_unico
  on public.patrimonio_tombamentos_historico (patrimonio_id, numero_anterior_normalizado)
  where origem = 'IMPORTACAO_PLANILHA';

comment on index public.patrimonio_tombamentos_historico_import_unico is
  'Garante que a RPC importar_historico_tombamento nunca grave o mesmo par '
  '(patrimonio, tombamento anterior) duas vezes, mesmo sob chamadas '
  'concorrentes — complementa a checagem de idempotência em PL/pgSQL (que só '
  'cobre o caminho sem corrida). Parcial: não se aplica aos outros 3 valores '
  'de origem, onde múltiplos eventos para o mesmo par são esperados.';

-- =============================================================================
-- 4. GRANTS
-- =============================================================================
-- Mesmo padrão de toda RPC de negócio do projeto: GRANT EXECUTE amplo para
-- `authenticated`, autorização REAL decidida dentro da função por
-- private.has_permission — nunca uma restrição de GRANT por papel do
-- Postgres (que não existe aqui; perfil/permissão é dado de APLICAÇÃO,
-- resolvido via public.profiles/public.role_permissions/
-- public.user_permissions, não via roles nativos do Postgres). Isso NÃO
-- amplia superfície de ataque: sem patrimonio.import_historico concedido
-- (hoje, só ADMIN — seção 1), toda chamada falha com 42501 antes de
-- qualquer leitura/escrita.
revoke all on function public.importar_historico_tombamento(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.importar_historico_tombamento(uuid, text, text, text) to authenticated;
