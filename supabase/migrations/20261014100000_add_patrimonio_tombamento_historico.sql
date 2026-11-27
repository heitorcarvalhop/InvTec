-- InvTec 4.0 — Fase 3A (revisão 3A.2, correção final do mecanismo de
-- auditoria): histórico de tombamentos de patrimônio.
--
-- CONTEXTO (auditoria das Fases 1/2 — ver Planilha_Comparação/, fora do
-- Git): hoje `patrimonios.numero_patrimonio` pode ser alterado diretamente
-- por `PatrimonioRepositorySupabase.atualizar()` (um `UPDATE` comum, sem
-- passar por nenhuma RPC) porque o cliente `authenticated` sempre teve
-- GRANT de UPDATE nessa coluna junto com marca/modelo/descricao/etc. — ver
-- `grant update (numero_patrimonio, numero_serie, tipo_id, marca, modelo,
-- descricao, observacao, data_aquisicao) on public.patrimonios to
-- authenticated;` em 20260910120000_initial_schema.sql. Essa RLS já exige
-- `patrimonio.edit` (policy `patrimonios_update`,
-- 20261006120000_migrate_business_authorization_to_permissions.sql) — ou
-- seja, a edição direta JÁ exige `patrimonio.edit` hoje, independente
-- desta migration (auditoria confirmada, seção 10 do relatório de
-- entrega).
--
-- Esta migration NÃO remove a capacidade de editar `numero_patrimonio`
-- direto (o formulário de edição em produção no Windows 1.0.1 ainda a usa
-- — ver seção 7 sobre compatibilidade) — ela garante que NENHUMA
-- alteração EFETIVA de `numero_patrimonio`, por QUALQUER caminho, fique
-- sem histórico.
--
-- HISTÓRICO DE REVISÕES:
--   3A    — primeira versão: RPC inseria o histórico e usava um
--           `set_config` de sessão para a trigger de segurança não
--           duplicar.
--   3A.1  — eliminou duplicidade adicionando detecção "já existe uma
--           linha com estas chaves + registrado_em = now()" — mas
--           `now()` é CONSTANTE durante toda a transação, então uma
--           sequência de trocas que REPETE um par (antigo, novo) dentro
--           da MESMA transação (ex.: 123456→654321→123456→654321)
--           suprimia incorretamente o 3º evento, tratando-o como
--           duplicata do 1º.
--   3A.2  — Arquitetura nova: a trigger de UPDATE em `patrimonios` é a
--           ÚNICA responsável por inserir histórico — ela SEMPRE insere
--           exatamente uma linha por alteração efetiva, sem NENHUMA
--           heurística de "já registrado" (então não há mais nada para o
--           `now()` confundir). A RPC não insere histórico nunca; ela só
--           sinaliza, através de DUAS colunas novas em `patrimonios`
--           (nunca através de uma variável de sessão), que a troca é
--           'MANUAL' e qual observação usar — essas colunas só podem ser
--           escritas por uma função SECURITY DEFINER (o cliente não tem
--           GRANT nelas, ver seção 9), nunca por um cliente comum, e a
--           trigger as CONSOME e LIMPA na mesma operação (nunca
--           persistem). Também corrige a data efetiva (só 'MANUAL' pode
--           assumir "agora"; 'ALTERACAO_DIRETA' e 'ADMINISTRATIVA' nunca
--           inventam quando a troca física aconteceu) e adiciona um CHECK
--           que impede "somente zeros" já no INSERT de patrimônio (gap
--           encontrado na auditoria — `cadastrar_patrimonio` nunca
--           validava isso).
--   3A.3  — Três correções adicionais encontradas na revisão de 3A.2:
--           (a) o CHECK/índice únicos da 3A.2 só protegiam o CADASTRO
--               (`cadastrar_patrimonio`, único caminho de INSERT) contra
--               colidir com o tombamento ATUAL de outro patrimônio — nunca
--               contra o HISTÓRICO de outro patrimônio. Um bem baixado e
--               re-cadastrado por engano com um número que já foi
--               tombamento ANTERIOR de outro bem passava sem ser detectado.
--               Nova trigger `trg_patrimonios_validar_tombamento_historico_insert`
--               (seção 6-bis) fecha essa brecha reusando as MESMAS funções
--               de trava/validação de conflito já usadas pela seção 7 —
--               nenhum histórico "de chegada" é criado (cadastro não é
--               troca), e a trava de concorrência (advisory lock) também
--               se aplica ao cadastro.
--           (b) `registrado_em = now()` é constante dentro de uma mesma
--               transação — várias trocas na mesma transação podem empatar
--               no timestamp. Adicionada a coluna `sequencia` (identity,
--               estritamente crescente, nunca sobrescrita pelo cliente) só
--               para ORDENAR os eventos de um mesmo patrimônio — não
--               substitui `registrado_em`, que continua sendo "quando foi
--               registrado" (ver seção 5).
--           (c) revisão de concorrência (seção 6, comentário ampliado):
--               documenta a ordem real de aquisição de locks (lock de
--               linha sempre antes de advisory lock) e os limites
--               genuínos dessa garantia — não afirma eliminar deadlocks em
--               qualquer cenário hipotético, só nos fluxos que o InvTec
--               realmente executa hoje.
--   3A.4  — ESTA VERSÃO. Duas correções de precisão encontradas na revisão
--           de 3A.3 (arquitetura já aprovada, nada refeito):
--           (a) a trigger de cadastro da seção 6-bis (`private.
--               validar_tombamento_historico_no_cadastro`) passou a ser
--               SECURITY DEFINER — auditoria confirmou que, hoje,
--               `cadastrar_patrimonio` (único INSERT possível) já é
--               SECURITY DEFINER e roda como o mesmo dono de banco que
--               criou os helpers de `private.` (nenhuma migration usa
--               `ALTER ... OWNER TO`), então a chamada já funcionaria
--               mesmo como INVOKER — mas marcar SECURITY DEFINER
--               (consistente com a seção 7) remove a dependência de QUEM
--               chama já ter os privilégios certos, sem exigir nenhum
--               GRANT novo.
--           (b) a mesma trigger agora limpa incondicionalmente
--               `tombamento_origem_solicitada`/`tombamento_observacao_
--               solicitada` também no INSERT (antes só a seção 7, no
--               UPDATE, fazia isso) — garante que um cadastro novo nunca
--               persista esses sinalizadores, mesmo que um processo
--               privilegiado tente informá-los.
--           Também documenta (comentário, sem código novo) a estratégia de
--           concorrência/locks para a futura importação dos 122
--           candidatos — seção 11, NÃO implementada nesta migration.
--
-- Esta migration só é criada localmente. NENHUM SQL foi executado contra
-- o Supabase — isso é responsabilidade do responsável pelo sistema,
-- manualmente, após revisão.

-- =============================================================================
-- 1. Normalização de tombamento para COMPARAÇÃO — mesma semântica de
--    `normalizarTombamentoParaComparacao` em
--    lib/features/patrimonios/domain/tombamento_normalizacao.dart (Fase 1):
--    zeros à ESQUERDA de um valor exclusivamente numérico não fazem parte
--    da identidade do bem; "000123456" e "123456" são o MESMO número.
--    Vazio e "somente zeros" NUNCA produzem uma chave válida (retornam
--    NULL, que nunca é igual a outro NULL em comparação SQL — a mesma
--    garantia de "nunca combina com nada" do lado Dart). Valores não
--    numéricos (ex.: um código legado alfanumérico) não têm zeros
--    removidos, só são comparados em maiúsculas.
--
--    IMMUTABLE (não STABLE): depende só do argumento, nunca de tabela/
--    sessão — necessário para ser usada em um índice por expressão
--    (seção 2) e num CHECK (seção 3).
-- =============================================================================
create or replace function public.normalizar_tombamento_chave(p_valor text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_valor text;
  v_sem_zeros text;
begin
  if p_valor is null then
    return null;
  end if;

  v_valor := trim(p_valor);
  if v_valor = '' then
    return null;
  end if;

  if v_valor !~ '^[0-9]+$' then
    return upper(v_valor);
  end if;

  v_sem_zeros := regexp_replace(v_valor, '^0+', '');
  if v_sem_zeros = '' then
    -- "0", "00", "000000" etc. — nunca uma chave válida (regra 9 do
    -- pedido original: nunca permitir correspondência indiscriminada).
    return null;
  end if;

  return v_sem_zeros;
end;
$$;

comment on function public.normalizar_tombamento_chave(text) is
  'Chave de comparação de tombamento (zeros à esquerda removidos só para valores '
  '100% numéricos; vazio/só-zeros = NULL, nunca combina com nada) — espelha '
  'normalizarTombamentoParaComparacao em tombamento_normalizacao.dart (Fase 1). '
  'Nunca usar para exibição nem para regravar o valor armazenado.';

-- =============================================================================
-- 2. Garantia de unicidade NORMALIZADA em patrimonios — o índice único
--    existente (`patrimonios_numero_patrimonio_key`) protege o valor BRUTO
--    ("123456" e "0123456" passam os dois, por serem strings diferentes).
--    Este índice por expressão fecha exatamente essa brecha: nenhum par de
--    patrimônios pode ter o MESMO número depois de normalizar, mesmo que
--    os valores brutos sejam diferentes. Auditoria da Fase 2 confirmou 0
--    colisões nos 1.446 patrimônios atuais — este índice pode ser criado
--    sem falhar contra os dados reais de hoje. Esta é a proteção
--    DEFINITIVA contra duas linhas concorrentes conseguirem o mesmo
--    número: mesmo que a validação em aplicação (seção 5) falhe por
--    algum motivo, o Postgres rejeita no COMMIT.
--
--    NULL (valores "vazio"/"somente zeros") nunca conflita com outro NULL
--    (semântica padrão de índice único) — por isso o CHECK abaixo
--    (seção 3) é necessário para fechar a brecha de "somente zeros" que
--    este índice sozinho NÃO cobre.
-- =============================================================================
create unique index patrimonios_numero_patrimonio_normalizado_key
  on public.patrimonios (public.normalizar_tombamento_chave(numero_patrimonio))
  where numero_patrimonio is not null;

comment on index public.patrimonios_numero_patrimonio_normalizado_key is
  'Garante que dois patrimônios nunca tenham o mesmo tombamento depois de remover '
  'zeros à esquerda — complementa patrimonios_numero_patrimonio_key (que só protege '
  'o valor bruto). Ver normalizar_tombamento_chave.';

-- =============================================================================
-- 3. CHECK em patrimonios — fecha o gap encontrado na auditoria (seção 10
--    do relatório de entrega): `cadastrar_patrimonio` (ÚNICO caminho de
--    INSERT) nunca validou "somente zeros", e o índice único da seção 2
--    não ajuda aqui (NULL nunca conflita com NULL). Isso bloqueia tanto
--    o INSERT (cadastro de patrimônio novo) quanto qualquer UPDATE
--    (inclusive os protegidos pela trigger da seção 7, como uma segunda
--    camada) — útil especialmente antes da futura importação dos 122
--    candidatos da Fase 2 (nenhuma linha errada entra por nenhum caminho).
-- =============================================================================
alter table public.patrimonios
  add constraint patrimonios_numero_patrimonio_nao_so_zeros check (
    numero_patrimonio is null or public.normalizar_tombamento_chave(numero_patrimonio) is not null
  );

-- =============================================================================
-- 4. Duas colunas de SINALIZAÇÃO — SEMPRE NULL em repouso. Único jeito de
--    a RPC (seção 6) comunicar "esta troca é MANUAL, com esta observação"
--    para a trigger (seção 7) SEM uma variável de sessão: são colunas
--    REAIS da própria linha sendo atualizada, lidas e IMEDIATAMENTE
--    limpas (voltam a NULL) dentro da mesma trigger, nunca persistem.
--
--    Por que isso é seguro e NUNCA pode ser usado por um cliente comum
--    para burlar a auditoria:
--    - `authenticated` NÃO tem GRANT de UPDATE nestas duas colunas (ver
--      seção 8 — o GRANT existente é por LISTA EXPLÍCITA de colunas, que
--      nunca inclui as novas automaticamente). Uma tentativa de incluir
--      estas colunas num UPDATE via PostgREST falha com erro de
--      permissão — o Postgres recusa o UPDATE inteiro, não ignora
--      silenciosamente.
--    - mesmo que um cliente pudesse escrever aqui, o único valor aceito
--      para `tombamento_origem_solicitada` é 'MANUAL' (CHECK abaixo) —
--      não existe um valor que SUPRIMA o registro; o pior que o
--      sinalizador pode fazer é pedir para ser tratado como MANUAL, nunca
--      pedir "não registre nada".
-- =============================================================================
alter table public.patrimonios
  add column tombamento_origem_solicitada text,
  add column tombamento_observacao_solicitada text,
  add constraint patrimonios_tombamento_origem_solicitada_valida check (
    tombamento_origem_solicitada is null or tombamento_origem_solicitada = 'MANUAL'
  );

comment on column public.patrimonios.tombamento_origem_solicitada is
  'Sinalizador transitório para a trigger trg_patrimonios_track_numero_patrimonio_historico '
  '— só a função alterar_tombamento_patrimonio escreve aqui (sem GRANT para '
  'authenticated/anon); a trigger consome e limpa na mesma operação, nunca persiste.';

-- =============================================================================
-- 5. Tabela de histórico — nunca substitui `patrimonios.numero_patrimonio`
--    (que continua sendo o tombamento ATUAL); só registra cada troca.
--    Suporta quantas trocas forem necessárias (sem limite de 1).
--
--    `registrado_por` é NULLABLE: alterações administrativas feitas
--    diretamente no banco (sem uma sessão autenticada do aplicativo —
--    `auth.uid()` indisponível) NUNCA inventam um usuário responsável. A
--    origem 'ADMINISTRATIVA' é EXATAMENTE a marca dessa situação — o
--    CHECK abaixo torna isso uma garantia do banco, não uma convenção.
--
--    `data_efetiva_alteracao`: só 'MANUAL' pode valer "agora" (é uma
--    troca deliberada acontecendo ao vivo, pela tela "Alterar
--    tombamento"). 'ALTERACAO_DIRETA' e 'ADMINISTRATIVA' NUNCA — uma
--    edição do campo "Número patrimonial" no formulário comum, ou uma
--    correção administrativa direta no banco, pode ser só um ajuste de
--    digitação, nunca uma prova de QUANDO a troca física/administrativa
--    de fato ocorreu.
-- =============================================================================
create table public.patrimonio_tombamentos_historico (
  id uuid primary key default gen_random_uuid(),

  -- Ordem de registro REAL dos eventos — nunca calculável a partir de
  -- `registrado_em` (que usa `now()`, CONSTANTE durante toda a transação:
  -- 3 trocas na mesma transação têm o MESMO `registrado_em`) nem de `id`
  -- (UUID aleatório, sem relação com ordem de criação). `GENERATED ALWAYS
  -- AS IDENTITY` garante um inteiro estritamente crescente, atribuído na
  -- ordem real em que cada INSERT é executado (mesmo vários na mesma
  -- transação), e que o cliente NUNCA pode sobrescrever (precisaria de
  -- `OVERRIDING SYSTEM VALUE`, que nenhum código desta migration usa) —
  -- correção 3A.3, item 2.
  sequencia bigint generated always as identity,

  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,

  -- Valores BRUTOS (como estavam/ficaram em patrimonios.numero_patrimonio)
  -- — nunca alterados depois de gravados, sempre preservando o original
  -- para exibição/relatório. `numero_anterior` pode ser NULL (o patrimônio
  -- nunca teve um tombamento antes); `numero_novo` também pode ser NULL
  -- (ex.: alguém limpa o campo via edição direta — permitido de propósito,
  -- ver seção 7).
  numero_anterior text,
  numero_novo text,

  -- Chaves de comparação — calculadas automaticamente (trigger da seção
  -- 6), nunca enviadas por quem insere. Mantidas como coluna (em vez de
  -- recalculadas a cada consulta) para os índices abaixo e para a
  -- verificação de conflito (seção 7/6) não precisarem reaplicar a função
  -- a cada linha.
  numero_anterior_normalizado text,
  numero_novo_normalizado text,

  data_efetiva_alteracao timestamptz,
  registrado_em timestamptz not null default now(),

  -- Quem REGISTROU o evento no InvTec — nunca apresentado como quem
  -- EXECUTOU a troca física/administrativa original. NULL exatamente
  -- quando origem = 'ADMINISTRATIVA' (ver CHECK abaixo) — nunca inventado.
  registrado_por uuid references public.profiles (id) on delete restrict,

  -- 'MANUAL': via alterar_tombamento_patrimonio, com auth.uid() presente
  --   (permissão patrimonio.edit já exige isso) — fluxo deliberado, Fase 5.
  -- 'ALTERACAO_DIRETA': capturada pela trigger de segurança porque algum
  --   caminho (hoje, a edição normal de patrimônio via PostgREST) alterou
  --   o campo sem passar pela função acima, MAS com auth.uid() presente
  --   (é uma sessão de app real, só não passou pela RPC dedicada).
  -- 'ADMINISTRATIVA': capturada pela trigger de segurança, mas SEM
  --   auth.uid() — uma alteração feita fora do aplicativo (SQL Editor,
  --   acesso direto ao banco por um papel sem JWT de usuário).
  -- 'IMPORTACAO_PLANILHA': reservada para a futura importação dos 122
  --   candidatos da Fase 2 — NENHUM INSERT com esta origem é feito por
  --   esta migration.
  origem text not null,
  observacao text,

  constraint patrimonio_tombamentos_historico_origem_valida check (
    origem in ('MANUAL', 'ALTERACAO_DIRETA', 'ADMINISTRATIVA', 'IMPORTACAO_PLANILHA')
  ),

  -- Distingue, a nível de banco (não só de convenção), alteração do
  -- APLICATIVO (sempre tem um usuário real) de alteração ADMINISTRATIVA
  -- (nunca tem, por definição).
  constraint patrimonio_tombamentos_historico_registrado_por_coerente check (
    (origem = 'ADMINISTRATIVA' and registrado_por is null)
    or (origem <> 'ADMINISTRATIVA' and registrado_por is not null)
  ),

  -- Só 'MANUAL' pode afirmar saber a data efetiva (ver seção 6 acima) —
  -- as outras três origens nunca gravam data_efetiva_alteracao.
  constraint patrimonio_tombamentos_historico_data_efetiva_coerente check (
    (origem = 'MANUAL') or (data_efetiva_alteracao is null)
  )
);

comment on table public.patrimonio_tombamentos_historico is
  'Histórico de alterações de patrimonios.numero_patrimonio — nunca editado/apagado '
  'por usuários comuns (ver RLS na seção 10); todo INSERT passa por uma função '
  'SECURITY DEFINER (a trigger de segurança da seção 7 — ÚNICA inseridora), nunca '
  'por um GRANT direto de INSERT.';

comment on column public.patrimonio_tombamentos_historico.sequencia is
  'Ordem real de inserção dos eventos — usar esta coluna (nunca registrado_em '
  'isolado) para reconstruir a sequência cronológica de trocas de um patrimônio, '
  'porque registrado_em pode empatar entre eventos da mesma transação.';

-- Índice de consulta: toda tela/relatório que lista o histórico de UM
-- patrimônio ordena por `sequencia` (ordem real de inserção), nunca só por
-- `registrado_em` (correção 3A.3, item 2).
create index patrimonio_tombamentos_historico_patrimonio_idx
  on public.patrimonio_tombamentos_historico (patrimonio_id, sequencia);

create index patrimonio_tombamentos_historico_novo_norm_idx
  on public.patrimonio_tombamentos_historico (numero_novo_normalizado)
  where numero_novo_normalizado is not null;

create index patrimonio_tombamentos_historico_anterior_norm_idx
  on public.patrimonio_tombamentos_historico (numero_anterior_normalizado)
  where numero_anterior_normalizado is not null;

-- =============================================================================
-- 6. Proteção de concorrência + validação de conflito — funções
--    compartilhadas por QUALQUER caminho que grave histórico: a trigger
--    de UPDATE em patrimonios (seção 7, caminho normal) E a própria
--    trigger de INSERT nesta tabela (seção 7-bis abaixo, rede de
--    segurança para uma futura importação em lote ou qualquer outro
--    INSERT direto — auditoria, pergunta 4 do pedido 3A.2).
--
--    `private.travar_chaves_tombamento`: trava, via advisory lock de
--    TRANSAÇÃO (`pg_advisory_xact_lock` — libera automaticamente no
--    commit/rollback, nunca precisa de "unlock" manual, nunca sobrevive
--    além da transação atual, e é REENTRANTE: a mesma transação pode
--    travar a mesma chave várias vezes sem travar a si mesma), as DUAS
--    chaves normalizadas envolvidas numa troca. Sempre na mesma ORDEM
--    determinística (a menor primeiro) — se toda transação que toca
--    tombamento respeitar essa ordem (todas as chamadoras aqui
--    respeitam), é IMPOSSÍVEL haver deadlock entre elas.
--    Não precisa de GRANT especial (advisory lock está disponível a
--    qualquer role) — por isso esta função NÃO é SECURITY DEFINER (nunca
--    ampliar privilégio que a tarefa não precisa).
--
--    `private.validar_conflito_tombamento`: só LEITURA — compara contra o
--    tombamento ATUAL de outros patrimônios e contra TODO o histórico de
--    outros patrimônios. SECURITY DEFINER (precisa ver o quadro completo
--    independente de RLS futura — defesa em profundidade). Chamada
--    DEPOIS de travar_chaves_tombamento, sempre.
--
--    REVISÃO DE CONCORRÊNCIA (correção 3A.3, item 3) — ordem REAL de
--    aquisição de locks em cada caminho que existe hoje:
--      RPC (alterar_tombamento_patrimonio): 1) lock de LINHA via
--        `select ... for update` no patrimônio-alvo; 2) advisory lock(s)
--        (chave menor primeiro) via travar_chaves_tombamento, disparado
--        pela trigger da seção 7 quando o UPDATE roda.
--      Edição direta (UPDATE comum, sem a RPC): 1) lock de LINHA
--        implícito do próprio UPDATE (o Postgres já o detém antes de
--        disparar qualquer trigger BEFORE ROW daquela linha);
--        2) advisory lock(s), mesma ordem, mesma trigger da seção 7.
--      Cadastro (cadastrar_patrimonio → INSERT): não existe lock de LINHA
--        prévio (a linha é nova); só advisory lock na chave nova, via a
--        trigger da seção 6-bis.
--      INSERT direto na própria tabela de histórico (seção 7-bis, rede de
--        segurança para uma futura importação): mesmo padrão — advisory
--        lock(s) nas chaves da linha sendo inserida, antes de validar.
--    Em TODOS os caminhos, a ordem é sempre "lock de linha (se houver)
--    primeiro, depois advisory lock" — nenhum caminho faz o inverso
--    (nenhum adquire advisory lock e só depois busca lock de linha de
--    OUTRO patrimônio). Combinado com a ordem determinística das chaves
--    (chave lexicograficamente menor primeiro, sempre), isso impede
--    deadlock entre quaisquer dois dos caminhos acima — mas é uma garantia
--    sobre os fluxos que o InvTec realmente executa hoje (cada ação do
--    usuário = uma RPC = uma linha por transação), NÃO uma prova geral de
--    ausência de deadlock para qualquer transação hipotética futura.
--    Limitações que esta migration NÃO elimina (documentadas, não
--    resolvidas, porque resolvê-las exigiria mudar o fluxo atual):
--      - Se uma futura transação viesse a alterar o tombamento de DOIS OU
--        MAIS patrimônios diferentes dentro da MESMA transação, em ordens
--        de lock de linha inconsistentes entre transações concorrentes,
--        um deadlock entre locks de LINHA (não de advisory lock) voltaria
--        a ser possível — o Postgres detectaria e abortaria uma das
--        transações (nunca corrompe dados), mas a operação falharia. Hoje
--        nenhum código do InvTec faz isso (uma tela = uma troca = uma
--        transação), então não é um risco ativo, só um limite estrutural.
--      - `hashtext()` produz um inteiro de 32 bits; duas chaves
--        normalizadas DIFERENTES podem colidir no mesmo hash (risco
--        teórico, preexistente a esta migration, não alterado por ela).
--        Isso causaria apenas serialização desnecessária entre chaves não
--        relacionadas — NUNCA uma falha de integridade, porque o índice
--        único (seção 2) e as validações de conflito (acima) são a
--        garantia real; o advisory lock só reduz a janela de corrida.
--      - A garantia inteira depende de UPDATE/INSERT e o INSERT de
--        histórico que eles disparam permanecerem na MESMA transação — o
--        que o Postgres garante estruturalmente (uma trigger sempre roda
--        na transação da instrução que a disparou), então não é um gap
--        hoje, só a razão pela qual a arquitetura funciona.
-- =============================================================================
create or replace function private.travar_chaves_tombamento(
  p_chave_a text,
  p_chave_b text
)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_menor text;
  v_maior text;
begin
  if p_chave_a is null and p_chave_b is null then
    return;
  elsif p_chave_a is null then
    perform pg_advisory_xact_lock(hashtext('patrimonio_tombamento:' || p_chave_b)::bigint);
    return;
  elsif p_chave_b is null then
    perform pg_advisory_xact_lock(hashtext('patrimonio_tombamento:' || p_chave_a)::bigint);
    return;
  elsif p_chave_a = p_chave_b then
    perform pg_advisory_xact_lock(hashtext('patrimonio_tombamento:' || p_chave_a)::bigint);
    return;
  end if;

  if p_chave_a < p_chave_b then
    v_menor := p_chave_a;
    v_maior := p_chave_b;
  else
    v_menor := p_chave_b;
    v_maior := p_chave_a;
  end if;
  perform pg_advisory_xact_lock(hashtext('patrimonio_tombamento:' || v_menor)::bigint);
  perform pg_advisory_xact_lock(hashtext('patrimonio_tombamento:' || v_maior)::bigint);
end;
$$;

comment on function private.travar_chaves_tombamento(text, text) is
  'Trava, em ordem determinística (nunca deadlock), as chaves de tombamento '
  'envolvidas numa troca — SEM pg_advisory_xact_lock aqui, duas transações '
  'concorrentes poderiam ambas validar "sem conflito" antes de qualquer uma '
  'commitar. Libera automaticamente no fim da transação. Reentrante.';

create or replace function private.validar_conflito_tombamento(
  p_patrimonio_id uuid,
  p_chave_normalizada text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_outro_id uuid;
begin
  if p_chave_normalizada is null then
    return; -- nada a verificar (chamador decide se vazio/só-zeros é aceitável)
  end if;

  select p.id into v_outro_id
  from public.patrimonios p
  where p.id <> p_patrimonio_id
    and public.normalizar_tombamento_chave(p.numero_patrimonio) = p_chave_normalizada
  limit 1;

  if v_outro_id is not null then
    raise exception 'Tombamento % já pertence a outro patrimônio (id %)',
      p_chave_normalizada, v_outro_id
      using errcode = '23505';
  end if;

  select h.patrimonio_id into v_outro_id
  from public.patrimonio_tombamentos_historico h
  where h.patrimonio_id <> p_patrimonio_id
    and (
      h.numero_anterior_normalizado = p_chave_normalizada
      or h.numero_novo_normalizado = p_chave_normalizada
    )
  limit 1;

  if v_outro_id is not null then
    raise exception
      'Tombamento % já esteve associado a outro patrimônio no histórico (id %) — '
      'requer revisão administrativa antes de reutilizar (nunca associado automaticamente)',
      p_chave_normalizada, v_outro_id
      using errcode = '23505';
  end if;
end;
$$;

revoke all on function private.travar_chaves_tombamento(text, text) from public, anon, authenticated;
revoke all on function private.validar_conflito_tombamento(uuid, text) from public, anon, authenticated;

-- =============================================================================
-- 6-bis. Proteção do CADASTRO (INSERT) — gap encontrado na revisão 3A.3,
--    item 1: o índice único da seção 2 e o CHECK da seção 3 só protegem
--    um novo patrimônio contra colidir com o tombamento ATUAL de outro
--    patrimônio (ou com "somente zeros") — nenhum dos dois olha para o
--    HISTÓRICO de outros patrimônios. Exemplo real do pedido: patrimônio A
--    tem numero_anterior=123456, numero_atual=654321; um cadastro NOVO com
--    "000123456" normaliza para a mesma chave do tombamento ANTERIOR de A
--    e passava sem detecção.
--
--    Reusa EXATAMENTE as mesmas duas funções da seção 6 (nenhuma lógica
--    nova de comparação/trava) — mesma trava determinística, mesma
--    validação contra atual-de-outro E histórico-de-outro. Roda DEPOIS de
--    trg_patrimonios_normalize (ordem alfabética: "normalize" <
--    "validar_tombamento_historico_insert"), então NEW.numero_patrimonio
--    já chega trim+maiúsculo, igual à seção 7.
--
--    NUNCA cria uma linha de histórico aqui — um cadastro novo não é uma
--    "troca", é a PRIMEIRA atribuição; só valida e trava. Patrimônio
--    legitimamente sem número (NULL, permitido pelo schema) não passa por
--    nenhuma trava/validação (chave normalizada é NULL → retorna
--    imediatamente), igual ao comportamento já existente na seção 7.
--
--    NÃO precisa de lock de LINHA prévio (não existe linha anterior para
--    um INSERT) — só o advisory lock da chave nova, antes de validar,
--    protegendo contra um cadastro concorrente (ou uma troca via RPC/
--    edição direta concorrente) reivindicando a MESMA chave histórica ao
--    mesmo tempo (ver revisão de concorrência, seção 6).
--
--    SECURITY DEFINER (correção 3A.4, item 1 — auditoria de permissões):
--    `private.travar_chaves_tombamento`/`private.validar_conflito_tombamento`
--    tiveram EXECUTE revogado de `public/anon/authenticated` (seção 6). Hoje
--    o ÚNICO caminho de INSERT em `patrimonios` é `cadastrar_patrimonio`
--    (sem GRANT de INSERT para `authenticated` — seção 9 do grant original,
--    `initial_schema.sql:980-987`), que já é `security definer` — então,
--    tecnicamente, quando o INSERT dele dispara esta trigger, `current_user`
--    já seria o dono do banco (mesmo dono de `travar_chaves_tombamento`/
--    `validar_conflito_tombamento`, já que nenhuma migration usa `ALTER
--    FUNCTION/SCHEMA ... OWNER TO` — confirmado por busca em todo
--    `supabase/migrations/`), e a chamada funcionaria mesmo como INVOKER
--    (o mesmo mecanismo documentado em `protect_patrimonio_columns`/
--    `protect_profile_columns`: "no SQL Editor ou dentro de uma RPC
--    SECURITY DEFINER, o current_user é o dono do banco").
--    Ainda assim, marcar esta função como SECURITY DEFINER (igual à seção
--    7 — `historicizar_alteracao_numero_patrimonio` — e à seção 7-bis já
--    ser uma rede de segurança) é a correção mais robusta: ela deixa de
--    depender de QUEM está chamando já ter os privilégios certos (uma
--    presunção sobre o contexto de execução) e passa a GARANTIR acesso aos
--    helpers de `private.` sempre, inclusive para um futuro caminho de
--    INSERT que não seja `cadastrar_patrimonio` (ex.: uma rotina de
--    importação da Fase 4/5+ rodando como um papel diferente). Não exige
--    NENHUM GRANT novo para `authenticated`/`anon` — funções que retornam
--    `trigger` continuam impossíveis de chamar fora do mecanismo de
--    trigger (mesma garantia já documentada na seção 9), então marcar esta
--    como SECURITY DEFINER não amplia superfície de ataque nenhuma, só
--    remove uma dependência implícita do contexto de chamada.
-- =============================================================================
create or replace function private.validar_tombamento_historico_no_cadastro()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_chave_nova text;
begin
  -- Sinalizadores de pedido (seção 4) nunca têm sentido num cadastro NOVO
  -- (não existe "troca" a sinalizar, só uma primeira atribuição) — limpos
  -- INCONDICIONALMENTE, mesmo que um processo privilegiado (ex.: uma
  -- futura rotina de importação rodando como um papel com bypass de RLS)
  -- tente informá-los no próprio INSERT. Mesma garantia que a trigger da
  -- seção 7 já dá para UPDATE — correção 3A.4, item 2.
  new.tombamento_origem_solicitada := null;
  new.tombamento_observacao_solicitada := null;

  v_chave_nova := public.normalizar_tombamento_chave(new.numero_patrimonio);

  if new.numero_patrimonio is not null and v_chave_nova is null then
    -- "0", "00", "0000" etc. — o CHECK da seção 3 bloquearia de qualquer
    -- forma; esta checagem só dá um erro mais claro, mais cedo (mesmo
    -- padrão da seção 7).
    raise exception 'Tombamento inválido (somente zeros): "%"', new.numero_patrimonio
      using errcode = 'P0001';
  end if;

  if v_chave_nova is null then
    return new; -- patrimônio legitimamente sem número — nada a verificar
  end if;

  perform private.travar_chaves_tombamento(null, v_chave_nova);
  perform private.validar_conflito_tombamento(new.id, v_chave_nova);

  return new;
end;
$$;

comment on function private.validar_tombamento_historico_no_cadastro() is
  'Bloqueia o cadastro de um patrimônio novo com um tombamento que já '
  'pertence (atual OU histórico) a outro patrimônio — fecha o gap que o '
  'índice único/CHECK (seções 2-3) não cobrem. Nunca cria histórico (cadastro '
  'não é troca). Limpa incondicionalmente os sinalizadores transitórios da '
  'seção 4 (nunca fazem sentido num INSERT). SECURITY DEFINER: garante acesso '
  'aos helpers de private. independente de quem realiza o INSERT (hoje, '
  'sempre cadastrar_patrimonio). Correção 3A.3 (proteção de cadastro) + 3A.4 '
  '(permissões e limpeza no INSERT).';

create trigger trg_patrimonios_validar_tombamento_historico_insert
  before insert on public.patrimonios
  for each row execute function private.validar_tombamento_historico_no_cadastro();

-- =============================================================================
-- 7. Trigger ÚNICA responsável por gravar histórico de
--    patrimonios.numero_patrimonio — roda para QUALQUER UPDATE que mude a
--    coluna, seja pela RPC deliberada (seção 8) ou pela edição direta de
--    hoje (PatrimonioRepositorySupabase.atualizar()). Nunca duplica, nunca
--    é suprimida por um sinalizador manipulável: ela SEMPRE insere
--    exatamente uma linha por alteração EFETIVA (chave normalizada
--    realmente diferente), sem absolutamente nenhuma checagem de "já
--    existe uma linha parecida" — por isso uma sequência de trocas que
--    REPETE um par (antigo, novo) na mesma transação (ex.:
--    123456→654321→123456→654321) gera as 4 linhas esperadas, nunca
--    menos (correção da revisão 3A.1 → 3A.2).
--
--    Roda DEPOIS de trg_patrimonios_normalize (ordem alfabética de
--    trigger: "normalize" < "track_..." para o mesmo evento/tabela), então
--    NEW.numero_patrimonio já chega aqui trim+maiúsculo — em particular,
--    se a entrada era vazia/só espaços, já chega como NULL genuíno (nunca
--    string vazia), então "numero_patrimonio is not null" aqui SEMPRE
--    significa um valor realmente preenchido.
--
--    Os sinalizadores (tombamento_origem_solicitada/_observacao_
--    solicitada, seção 4) são lidos e LIMPOS incondicionalmente, mesmo
--    quando numero_patrimonio não mudou — nunca escapam desta função.
-- =============================================================================
create or replace function private.historicizar_alteracao_numero_patrimonio()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_chave_atual text;
  v_chave_nova text;
  v_uid uuid;
  v_origem text;
  v_observacao text;
  v_data_efetiva timestamptz;
begin
  -- Consome e limpa os sinalizadores de pedido ANTES de decidir qualquer
  -- coisa — mesmo que numero_patrimonio não tenha mudado, eles NUNCA
  -- devem sobreviver na linha persistida (ver seção 4: sempre NULL em
  -- repouso).
  v_origem := new.tombamento_origem_solicitada;
  v_observacao := new.tombamento_observacao_solicitada;
  new.tombamento_origem_solicitada := null;
  new.tombamento_observacao_solicitada := null;

  if new.numero_patrimonio is distinct from old.numero_patrimonio then
    v_chave_atual := public.normalizar_tombamento_chave(old.numero_patrimonio);
    v_chave_nova := public.normalizar_tombamento_chave(new.numero_patrimonio);

    if new.numero_patrimonio is not null and v_chave_nova is null then
      -- "0", "00", "0000" etc. — nunca um tombamento válido, mesmo na
      -- edição direta (limpar para NULL continua permitido: ver schema,
      -- patrimônios legitimamente sem número). O CHECK da seção 3
      -- bloquearia de qualquer forma no fim do UPDATE — esta checagem
      -- aqui só dá um erro mais claro, mais cedo.
      raise exception 'Tombamento inválido (somente zeros): "%"', new.numero_patrimonio
        using errcode = 'P0001';
    end if;

    if v_chave_nova is not null and v_chave_nova = v_chave_atual then
      -- Mudança só de FORMATO (ex.: "123456" -> "0123456"), não de
      -- IDENTIDADE — não é uma "alteração efetiva" (pedido 3A.2, item 2),
      -- então não gera histórico. O UPDATE em si segue normalmente (não
      -- bloqueamos uma reformatação cosmética via edição direta).
      return new;
    end if;

    perform private.travar_chaves_tombamento(v_chave_atual, v_chave_nova);
    if v_chave_nova is not null then
      perform private.validar_conflito_tombamento(new.id, v_chave_nova);
    end if;

    v_uid := auth.uid();

    if v_origem = 'MANUAL' then
      -- Só é honrado quando sinalizado pela própria RPC (única capaz de
      -- escrever na coluna de sinalização — seção 8) E com auth.uid()
      -- de verdade; sem isso, nunca inventamos "MANUAL" por conta própria.
      if v_uid is null then
        v_origem := 'ADMINISTRATIVA';
        v_observacao := null;
      end if;
    else
      v_origem := case when v_uid is null then 'ADMINISTRATIVA' else 'ALTERACAO_DIRETA' end;
      v_observacao := null; -- nunca aceita observação fora do caminho MANUAL
    end if;

    -- Data efetiva: só 'MANUAL' pode valer "agora" (troca deliberada
    -- acontecendo ao vivo) — 'ALTERACAO_DIRETA'/'ADMINISTRATIVA' nunca
    -- inventam quando a troca física realmente ocorreu (pedido 3A.2,
    -- item 3).
    v_data_efetiva := case when v_origem = 'MANUAL' then now() else null end;

    insert into public.patrimonio_tombamentos_historico
      (patrimonio_id, numero_anterior, numero_novo, data_efetiva_alteracao, registrado_por, origem, observacao)
    values (
      new.id,
      old.numero_patrimonio,
      new.numero_patrimonio,
      v_data_efetiva,
      v_uid,
      v_origem,
      coalesce(
        v_observacao,
        case
          when v_origem = 'ADMINISTRATIVA' then
            'Alteração administrativa direta no banco (sem sessão autenticada do aplicativo) — capturada automaticamente.'
          when v_origem = 'ALTERACAO_DIRETA' then
            'Capturado automaticamente — alteração feita fora do fluxo "Alterar tombamento" (ex.: edição normal de patrimônio).'
          else null
        end
      )
    );
  end if;

  return new;
end;
$$;

create trigger trg_patrimonios_track_numero_patrimonio_historico
  before update on public.patrimonios
  for each row execute function private.historicizar_alteracao_numero_patrimonio();

-- =============================================================================
-- 7-bis. Rede de segurança no PRÓPRIO insert do histórico — nunca confia
--    só em quem chama (a trigger da seção 7 hoje, uma futura função de
--    importação da Fase 4/5+ depois). Qualquer INSERT direto em
--    patrimonio_tombamentos_historico (ainda que feito por um papel com
--    bypass de RLS, como a importação dos 122 candidatos vai precisar)
--    passa pela MESMA trava + validação. Redundante com a seção 7 quando
--    quem insere já validou (custo desprezível, uma consulta extra) —
--    mas vira a ÚNICA proteção real para qualquer caminho futuro que
--    esqueça de chamar a validação por conta própria (auditoria, pergunta
--    4 do pedido 3A.2: "garantias adicionais antes da importação").
-- =============================================================================
create or replace function public.normalize_patrimonio_tombamento_historico()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.numero_anterior := trim(new.numero_anterior);
  new.numero_novo := trim(new.numero_novo);
  if new.numero_anterior = '' then
    new.numero_anterior := null;
  end if;
  if new.numero_novo = '' then
    new.numero_novo := null;
  end if;
  new.numero_anterior_normalizado := public.normalizar_tombamento_chave(new.numero_anterior);
  new.numero_novo_normalizado := public.normalizar_tombamento_chave(new.numero_novo);

  perform private.travar_chaves_tombamento(new.numero_anterior_normalizado, new.numero_novo_normalizado);
  if new.numero_novo_normalizado is not null then
    perform private.validar_conflito_tombamento(new.patrimonio_id, new.numero_novo_normalizado);
  end if;
  if new.numero_anterior_normalizado is not null then
    perform private.validar_conflito_tombamento(new.patrimonio_id, new.numero_anterior_normalizado);
  end if;

  return new;
end;
$$;

create trigger trg_patrimonio_tombamentos_historico_normalize
  before insert on public.patrimonio_tombamentos_historico
  for each row execute function public.normalize_patrimonio_tombamento_historico();

-- =============================================================================
-- 8. alterar_tombamento_patrimonio — caminho DELIBERADO (futura tela
--    "Alterar tombamento", Fase 5 — este RPC já fica pronto e testável,
--    mas NENHUM código Flutter o chama ainda).
--
--    Mesmo padrão de registrar_movimentacao: SECURITY DEFINER, trava a
--    linha com FOR UPDATE antes de decidir (concorrência serializada),
--    valida permissão primeiro, erro com errcode explícito.
--
--    Revisão 3A.2: a RPC NÃO insere histórico nem valida conflito —
--    isso é 100% responsabilidade da trigger da seção 7, que dispara
--    quando o UPDATE abaixo roda. A RPC só faz sua própria validação de
--    ENTRADA (permissão, patrimônio existe, novo número não é vazio/só-
--    zeros, não é igual ao atual só pelos zeros — esses são guard clauses
--    de UX da ação deliberada, não proteção de integridade — essa vem só
--    da trigger) e sinaliza 'MANUAL' + a observação através das colunas
--    da seção 4.
-- =============================================================================
create or replace function public.alterar_tombamento_patrimonio(
  p_patrimonio_id uuid,
  p_novo_numero text,
  p_observacao text default null
)
returns public.patrimonios
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_patrimonio public.patrimonios;
  v_numero_anterior_bruto text;
  v_novo_normalizado_grafia text;
  v_chave_nova text;
  v_chave_atual text;
  v_uid uuid;
begin
  -- Autenticação + perfil ativo + permissão de negócio, tudo em uma
  -- checagem (has_permission já nega se o profile não existir, não
  -- estiver `ativo` ou não estiver `access_status = 'ACTIVE'`).
  if private.has_permission('patrimonio.edit') is not true then
    raise exception 'Usuário sem permissão para alterar tombamento'
      using errcode = '42501';
  end if;

  v_uid := auth.uid();
  if v_uid is null then
    -- Nunca deveria acontecer (has_permission já exige um profile ACTIVE
    -- vinculado a auth.uid()) — mas por garantia explícita: o caminho
    -- MANUAL nunca grava histórico sem usuário; se chegou aqui sem
    -- sessão, falha em vez de inventar um responsável.
    raise exception 'Alteração manual exige uma sessão autenticada'
      using errcode = '42501';
  end if;

  if p_patrimonio_id is null then
    raise exception 'patrimonio_id é obrigatório' using errcode = 'P0001';
  end if;

  select p.* into v_patrimonio
  from public.patrimonios p
  where p.id = p_patrimonio_id
  for update;

  if not found then
    raise exception 'Patrimônio % não encontrado', p_patrimonio_id
      using errcode = 'P0002';
  end if;

  v_numero_anterior_bruto := v_patrimonio.numero_patrimonio;

  -- Mesma normalização de IDENTIDADE já usada pelo banco (trim +
  -- maiúsculas) para decidir o que efetivamente grava — nunca a chave de
  -- comparação (que perde os zeros) é usada aqui como valor armazenado.
  v_novo_normalizado_grafia := upper(public.normalize_text(p_novo_numero));
  v_chave_nova := public.normalizar_tombamento_chave(v_novo_normalizado_grafia);
  v_chave_atual := public.normalizar_tombamento_chave(v_numero_anterior_bruto);

  if v_chave_nova is null then
    raise exception 'Novo tombamento inválido (vazio ou somente zeros)'
      using errcode = 'P0001';
  end if;

  if v_chave_nova = v_chave_atual then
    raise exception
      'O novo tombamento (%) é equivalente ao atual (%) só pelos zeros iniciais — nenhuma troca necessária',
      p_novo_numero, v_numero_anterior_bruto
      using errcode = 'P0001';
  end if;

  -- A validação de conflito/concorrência acontece DENTRO da trigger
  -- (seção 7) quando este UPDATE dispara — nunca duplicada aqui. Só
  -- sinalizamos, pelas duas colunas abaixo (que SÓ esta função SECURITY
  -- DEFINER consegue escrever — authenticated não tem GRANT nelas, seção
  -- 9), que esta troca é MANUAL e qual observação usar. A trigger lê e
  -- LIMPA essas colunas na mesma operação — nunca persistem.
  update public.patrimonios
  set
    numero_patrimonio = v_novo_normalizado_grafia,
    tombamento_origem_solicitada = 'MANUAL',
    tombamento_observacao_solicitada = p_observacao
  where id = p_patrimonio_id
  returning * into v_patrimonio;

  return v_patrimonio;
end;
$$;

comment on function public.alterar_tombamento_patrimonio(uuid, text, text) is
  'Troca o tombamento ATUAL de um patrimônio. Toda validação de conflito/'
  'concorrência e todo o INSERT de histórico acontecem dentro da trigger '
  'trg_patrimonios_track_numero_patrimonio_historico — esta função só valida '
  'entrada e sinaliza origem MANUAL. Falha de qualquer validação desfaz a '
  'transação inteira (nenhuma alteração parcial). Ainda não chamado por nenhum '
  'código Flutter (Fase 5).';

-- =============================================================================
-- 9. GRANTS
-- =============================================================================
-- Mesmo padrão de documentos_sei/notifications: revoga tudo primeiro, só
-- SELECT na tabela nova (toda escrita é via SECURITY DEFINER — a trigger
-- de segurança é a ÚNICA inseridora, nunca um GRANT direto de
-- INSERT/UPDATE/DELETE). Nenhuma função desta migration ganha EXECUTE
-- além do estritamente necessário: travar_chaves_tombamento e
-- validar_conflito_tombamento ficam só em `private.`, chamáveis apenas de
-- dentro de outra função SECURITY DEFINER (mesmo padrão de
-- private.validate_tipo_patrimonio_ativo) — nunca expostas como RPC.
--
-- As duas colunas novas em patrimonios (seção 4) NÃO entram em nenhum
-- GRANT de UPDATE — o GRANT existente (initial_schema.sql) já é uma lista
-- EXPLÍCITA de colunas que nunca inclui as novas automaticamente, então
-- nenhuma ação é necessária aqui para mantê-las fora do alcance do
-- cliente; só documentando essa garantia.
revoke all on table public.patrimonio_tombamentos_historico from public, anon, authenticated;
grant select on public.patrimonio_tombamentos_historico to authenticated;

revoke all on function public.alterar_tombamento_patrimonio(uuid, text, text) from public, anon, authenticated;
grant execute on function public.alterar_tombamento_patrimonio(uuid, text, text) to authenticated;

-- normalizar_tombamento_chave é inofensiva (só manipula o texto recebido,
-- nunca consulta nada) — liberada para quem quiser usá-la em uma consulta
-- própria (ex.: futura busca da Fase 4), mesmo padrão de normalize_text.
grant execute on function public.normalizar_tombamento_chave(text) to authenticated;

-- =============================================================================
-- 10. ROW LEVEL SECURITY — histórico é IMUTÁVEL para qualquer papel do
--    cliente: nenhuma policy de INSERT/UPDATE/DELETE é criada (nem
--    precisaria, já que não há GRANT para isso), só SELECT.
-- =============================================================================
alter table public.patrimonio_tombamentos_historico enable row level security;

create policy patrimonio_tombamentos_historico_select on public.patrimonio_tombamentos_historico
  for select to authenticated
  using ((select private.has_permission('patrimonio.view')));

-- Sem policy de INSERT/UPDATE/DELETE: toda escrita roda como SECURITY
-- DEFINER (a trigger de segurança), que não é limitada por RLS — mesma
-- técnica já usada por registrar_movimentacao.

-- =============================================================================
-- 11. NOTA DE PROJETO (correção 3A.4, item 3) — concorrência/bloqueios para
--    a FUTURA importação dos 122 candidatos (Planilha_Comparação/
--    candidatos_historico_tombamento.csv, fora do Git). NÃO implementada
--    nesta migration — nenhuma função de importação é criada aqui, nenhum
--    dado é inserido. Só a estratégia, para quando a Fase 4/5+ existir.
--
--    O QUE JÁ FUNCIONA SEM MUDANÇA NENHUMA: um INSERT comum em
--    patrimonio_tombamentos_historico (origem='IMPORTACAO_PLANILHA') já
--    dispara trg_patrimonio_tombamentos_historico_normalize (seção 7-bis),
--    que chama as MESMAS travar_chaves_tombamento/validar_conflito_tombamento
--    da seção 6 para as chaves anterior E nova daquela linha — qualquer
--    processo de importação que insira linha-a-linha (via INSERT direto ou
--    via COPY — ambos disparam triggers BEFORE ROW no Postgres) já herda
--    toda a proteção existente, sem precisar reimplementar nada disso.
--
--    DECISÕES DE DESIGN QUE A FASE 4/5+ AINDA PRECISA TOMAR:
--      - Caminho recomendado: uma RPC dedicada SECURITY DEFINER (padrão de
--        alterar_tombamento_patrimonio), ex. importar_historico_tombamento,
--        chamada UMA VEZ POR CANDIDATO (nunca um INSERT em massa direto do
--        cliente — não há GRANT de INSERT na tabela, nem deveria haver).
--        Isso permite checar uma permissão PRÓPRIA (ex. "patrimonio.import",
--        NUNCA reaproveitar "patrimonio.edit" às cegas — são operações
--        semanticamente diferentes) e registrar registrado_por de forma
--        coerente com o CHECK já existente (origem <> 'ADMINISTRATIVA'
--        exige registrado_por not null — 'IMPORTACAO_PLANILHA' também
--        precisa de um responsável humano pela importação, mesmo que o
--        dado em si seja antigo).
--      - Conflitos JÁ detectados pela auditoria da Fase 2 (candidatos com
--        avisos_conflitos preenchido em candidatos_historico_tombamento.csv)
--        precisam ser excluídos do lote automático e resolvidos
--        manualmente ANTES — a trigger da seção 7-bis vai rejeitá-los de
--        qualquer forma (defesa em profundidade), mas filtrar antes evita
--        que o lote inteiro falhe por causa de poucos casos.
--      - Transação única vs. lotes menores: como os candidatos
--        conflito-livres têm chaves normalizadas DISTINTAS entre si
--        (confirmado pela auditoria da Fase 2 — nenhuma colisão entre os
--        122), inseri-los todos numa ÚNICA transação não cria risco de
--        deadlock entre eles (advisory locks de chaves diferentes nunca
--        competem) — mas SEGURAR 122 advisory locks (até o commit) por uma
--        transação longa aumenta a chance de bloquear, por mais tempo,
--        uma troca via RPC/edição direta concorrente que precise de uma
--        dessas MESMAS chaves nesse intervalo. Preferir lotes menores
--        (ex.: 10-20 por transação) reduz essa janela, ao custo de a
--        importação não ser mais 100% atômica (uma falha no meio deixa
--        parte já commitada) — decisão de produto, não técnica, a ser
--        tomada na Fase 4/5+.
--      - Dry-run (já exigido pela tarefa mestre): pode reusar
--        normalizar_tombamento_chave (IMMUTABLE, sem GRANT especial
--        necessário) e um SELECT equivalente ao de
--        validar_conflito_tombamento para simular, SEM travar nem inserir
--        nada — relatório de "o que aconteceria" antes do lote real.
--      - Interação com a seção 6 (revisão de concorrência): a importação
--        NÃO adquire lock de LINHA em patrimonios (só insere na tabela de
--        histórico) — seguindo a mesma ordem já documentada ("lock de
--        linha, se houver, antes de advisory lock"), ela nunca inverte essa
--        ordem, então não introduz uma categoria NOVA de deadlock além das
--        já descritas na seção 6 — mas herda a MESMA limitação já
--        documentada lá (múltiplos patrimônios numa única transação ainda
--        dependem de ordenação consistente entre transações concorrentes).
-- =============================================================================
