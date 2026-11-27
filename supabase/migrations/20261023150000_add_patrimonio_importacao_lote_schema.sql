-- InvTec — importação geral de patrimônios em lote: schema de suporte.
--
-- Gap identificado na análise de importação geral (
-- Planilha_Comparação/Relatorios_Fase2B_tipos/analise_gap_importacao_geral.md,
-- seção 3.1/3.5): a RPC existente `cadastrar_patrimonio` (cadastro unitário,
-- usada por GESTOR/OPERADOR) não é idempotente e não tem rastreabilidade
-- estruturada de origem — inviável para reenviar milhares de linhas com
-- segurança quando um lote é interrompido no meio (timeout, queda de rede).
--
-- Este arquivo prepara só o SCHEMA (tabela de controle + colunas de
-- rastreabilidade + permissão). A RPC `cadastrar_patrimonio_lote` fica em
-- `20261023150100_add_cadastrar_patrimonio_lote_rpc.sql`, aplicada depois —
-- mesma divisão schema/RPC já usada para a retificação cadastral de unidade
-- (20261022140000/20261022140100).
--
-- `cadastrar_patrimonio` NÃO é tocada por esta migration nem pela seguinte:
-- continua exatamente como está, usada pelo cadastro manual comum.

-- =============================================================================
-- 1. Colunas de rastreabilidade de origem — public.patrimonios
-- =============================================================================
-- Aditivas e nullable; nenhum backfill dos registros existentes nem dos
-- cadastrados pela via unitária (`cadastrar_patrimonio`) — permanecem null
-- para todo patrimônio que não vier da importação em lote.
alter table public.patrimonios
  add column origem_lote_importacao_id uuid,
  add column origem_arquivo_importacao text,
  add column origem_linha_importacao integer;

comment on column public.patrimonios.origem_lote_importacao_id is
  'Tag de agrupamento opaca gerada no cliente para uma rodada de importação em lote (cadastrar_patrimonio_lote). Null para cadastro unitário comum ou para patrimônios anteriores a este recurso. Sem FK: não existe tabela de lotes.';
comment on column public.patrimonios.origem_arquivo_importacao is
  'Nome do arquivo de origem informado na importação em lote. Null fora desse fluxo.';
comment on column public.patrimonios.origem_linha_importacao is
  'Número da linha no arquivo de origem informado na importação em lote. Null fora desse fluxo.';

-- =============================================================================
-- 2. Tabela de controle — public.patrimonio_importacao_execucoes
-- =============================================================================
-- Mesmo espírito de patrimonio_comparacao_execucoes/patrimonio_retificacao_execucoes:
-- uma linha por operação (chamada bem-sucedida de cadastrar_patrimonio_lote
-- para um patrimônio), idempotente por operacao_id, resposta congelada
-- devolvida sem nova escrita em qualquer retry com o mesmo id.
create table public.patrimonio_importacao_execucoes (
  operacao_id uuid primary key,
  -- agrupa todos os itens de uma mesma rodada de importação — só para
  -- consulta/relatório, nunca usado para decidir idempotência (que é
  -- inteiramente por operacao_id).
  lote_id uuid not null,
  criado_por uuid not null references public.profiles (id) on delete restrict,
  -- forma canônica de TODOS os parâmetros de negócio da chamada — usada,
  -- junto com lote_id/criado_por, para a checagem de identidade de um retry:
  -- mesmo operacao_id, parâmetros diferentes nunca é aceito silenciosamente.
  campos_solicitados jsonb not null,
  -- nullable só estruturalmente: na prática sempre preenchida, porque esta
  -- linha só é inserida DEPOIS do INSERT em patrimonios ter sido concluído,
  -- na mesma transação (nunca uma linha "pendente" sem patrimônio).
  patrimonio_id uuid references public.patrimonios (id) on delete restrict,
  -- resposta EXATA devolvida na primeira execução — replicada sem nenhuma
  -- nova escrita em qualquer retry com o mesmo operacao_id.
  resultado jsonb not null,
  criado_em timestamptz not null default now(),
  constraint patrimonio_importacao_execucoes_campos_objeto
    check (jsonb_typeof(campos_solicitados) = 'object')
);

create index patrimonio_importacao_execucoes_lote_idx
  on public.patrimonio_importacao_execucoes (lote_id);
create index patrimonio_importacao_execucoes_patrimonio_idx
  on public.patrimonio_importacao_execucoes (patrimonio_id);

alter table public.patrimonio_importacao_execucoes enable row level security;

-- Só ADMIN lê (mesmo perfil exigido para executar) — nenhuma escrita
-- concedida a `authenticated`: a única forma de inserir uma linha é a
-- função SECURITY DEFINER da próxima migration. Mesmo padrão de
-- patrimonio_comparacao_execucoes_select.
create policy patrimonio_importacao_execucoes_select
  on public.patrimonio_importacao_execucoes
  for select
  to authenticated
  using ((select private.has_perfil('ADMIN')));

revoke all on table public.patrimonio_importacao_execucoes from public, anon, authenticated;
grant select on table public.patrimonio_importacao_execucoes to authenticated;

-- =============================================================================
-- 3. Nova permissão — patrimonio.import_lote
-- =============================================================================
-- Operação administrativa crítica e rara (importação em lote multi-unidade
-- de milhares de patrimônios, de uma só vez, por um administrador
-- autorizado), nunca uma edição de rotina — distinta de patrimonio.create
-- (cadastro unitário comum, que continua disponível para GESTOR/OPERADOR
-- sem nenhuma mudança). Mesma justificativa já usada para
-- patrimonio.compare_update/patrimonio.import_historico: só ADMIN por
-- padrão.
insert into public.permissions (permission_key, modulo, descricao) values
  (
    'patrimonio.import_lote',
    'patrimonio',
    'Cadastrar patrimônios via importação em lote multi-unidade, administrada por administrador autorizado (cadastrar_patrimonio_lote) — operação crítica e rara, nunca uma edição de rotina. Distinta de patrimonio.create (cadastro unitário comum, inalterado para GESTOR/OPERADOR).'
  );

insert into public.role_permissions (perfil, permission_key) values
  ('ADMIN', 'patrimonio.import_lote');
