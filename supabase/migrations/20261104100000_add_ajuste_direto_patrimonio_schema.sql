-- InvTec — Ajuste Direto de Patrimônio: permissão + tabela de auditoria.
-- Feature nova, independente da importação SEMAD (pausada): ADMIN altera
-- diretamente setor e/ou localização de QUALQUER patrimônio, com efeito
-- imediato, SEM passar pelo fluxo de movimentação/transferência/aceite/SEI e
-- SEM justificativa obrigatória (diferente de RETIFICACAO_CADASTRAL, que
-- exige justificativa e é supervisionada por `retificar_unidade_patrimonio`).
-- Única exigência de negócio: registrar automaticamente em auditoria — esta
-- migration cria essa auditoria; a RPC que escreve nela vem na próxima
-- migration (20261104100100_add_ajustar_patrimonio_admin_rpc.sql), com
-- dupla trava de autorização: `private.has_perfil('ADMIN')` E
-- `private.has_permission('patrimonio.ajuste_direto')`. Isso fecha o vetor
-- de escalação via override individual: um ADMIN não pode mais,
-- concedendo a permissão a um GESTOR/OPERADOR via
-- `definir_permissao_usuario`, dar a eles a capacidade de ajustar
-- patrimônio.

-- =============================================================================
-- 1. Nova permissão — patrimonio.ajuste_direto
-- =============================================================================
-- Operação administrativa crítica: contorna deliberadamente o fluxo normal
-- de movimentação (sem aceite, sem SEI, sem justificativa). Concedida SÓ a
-- ADMIN — nunca GESTOR/OPERADOR/CONSULTA — diferente de
-- `patrimonio.rectify_unit` (ADMIN+GESTOR), porque aqui não há nenhuma
-- supervisão de snapshot/pendência SEI como na retificação cadastral.
insert into public.permissions (permission_key, modulo, descricao) values
  (
    'patrimonio.ajuste_direto',
    'patrimonio',
    'Ajustar diretamente o setor e/ou a localização de qualquer patrimônio, '
    'com efeito imediato, sem passar pelo fluxo de movimentação/transferência/'
    'aceite/SEI e sem justificativa obrigatória. Operação administrativa '
    'crítica — restrita a ADMIN.'
  );

insert into public.role_permissions (perfil, permission_key) values
  ('ADMIN', 'patrimonio.ajuste_direto');

-- =============================================================================
-- 2. Tabela de auditoria — public.patrimonio_ajustes_diretos
-- =============================================================================
-- Snapshot textual de setor/localização ANTERIOR e NOVO, capturado pela RPC
-- antes/depois do UPDATE em public.patrimonios (mesmo espírito do gap
-- documentado em `supabase/notas_internas/NOTA_gap_snapshot_textual_movimentacoes.md`,
-- aplicado aqui só para este fluxo novo — nenhuma mudança em
-- `public.movimentacoes`).
create table public.patrimonio_ajustes_diretos (
  id uuid primary key default gen_random_uuid(),
  patrimonio_id uuid not null references public.patrimonios (id) on delete restrict,
  numero_patrimonio_snapshot text,
  realizado_por uuid not null references public.profiles (id) on delete restrict,
  realizado_em timestamptz not null default now(),
  setor_anterior_id uuid references public.setores (id) on delete restrict,
  setor_anterior_nome text not null,
  setor_novo_id uuid not null references public.setores (id) on delete restrict,
  setor_novo_nome text not null,
  localizacao_anterior_id uuid references public.localizacoes (id) on delete restrict,
  localizacao_anterior_nome text,
  localizacao_novo_id uuid references public.localizacoes (id) on delete restrict,
  localizacao_novo_nome text,
  observacao text
);

create index patrimonio_ajustes_diretos_patrimonio_idx
  on public.patrimonio_ajustes_diretos (patrimonio_id);

alter table public.patrimonio_ajustes_diretos enable row level security;

-- Decisão de RLS DIFERENTE do padrão ADMIN-only usado em
-- `patrimonio_comparacao_execucoes`/`patrimonio_retificacao_execucoes`: este
-- evento precisa aparecer no HISTÓRICO GERAL do patrimônio, junto com
-- `movimentacoes`, visível para qualquer um que já possa ver esse histórico
-- hoje — não só ADMIN (só a EXECUÇÃO do ajuste é ADMIN-only, com dupla
-- trava — `private.has_perfil('ADMIN')` E `private.has_permission('patrimonio.ajuste_direto')`
-- — aplicada dentro de `ajustar_patrimonio_admin`; a LEITURA é a mesma de
-- sempre). Por isso a policy abaixo replica EXATAMENTE a condição real de
-- `movimentacoes_select` (`20261006120000_migrate_business_authorization_to_permissions.sql`,
-- seção 6: `using ((select private.has_permission('movimentacao.view')))`),
-- em vez de `private.has_perfil('ADMIN')`.
create policy patrimonio_ajustes_diretos_select
  on public.patrimonio_ajustes_diretos
  for select to authenticated
  using ((select private.has_permission('movimentacao.view')));

-- Sem INSERT/UPDATE/DELETE policy: toda escrita acontece de dentro de
-- `public.ajustar_patrimonio_admin` (próxima migration), SECURITY DEFINER,
-- nunca via grant direto a `authenticated`.
revoke all on table public.patrimonio_ajustes_diretos from public, anon, authenticated;
grant select on table public.patrimonio_ajustes_diretos to authenticated;
