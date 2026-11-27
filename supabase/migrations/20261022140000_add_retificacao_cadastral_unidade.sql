-- InvTec 4.0 — Retificação cadastral de unidade responsável (plano de
-- reclassificação SEMAD, 104 patrimônios vinculados à GETEC que pertencem
-- a outras gerências — InvTec_plano_reclassificacao_104.csv, fora do Git).
--
-- ESTA MIGRATION É LOCAL, NÃO APLICADA. Nenhum SQL foi executado contra o
-- Supabase por esta tarefa. Nenhum patrimônio foi alterado. Nenhuma das
-- 104 retificações foi executada — esta migration só PREPARA o mecanismo.
--
-- SEPARADA EM DUAS MIGRATIONS (correção da segunda rodada de auditoria):
-- este arquivo adiciona SÓ o novo valor de enum; a permissão, a tabela de
-- auditoria e as funções (que referenciam o literal 'RETIFICACAO_CADASTRAL')
-- ficam em `20261022140100_add_retificacao_cadastral_rpc.sql`, aplicada
-- DEPOIS, em arquivo/transação separada. Isso é estritamente mais seguro que
-- um único arquivo, embora não fosse estritamente necessário: `ALTER TYPE
-- ... ADD VALUE` é transacional desde o PostgreSQL 12, e a única restrição
-- real do Postgres é não USAR o valor novo dentro da MESMA transação em que
-- foi adicionado (ex.: numa comparação avaliada imediatamente) — as funções
-- da segunda migration só referenciam o literal dentro de corpos `plpgsql`,
-- cuja resolução acontece na PRIMEIRA EXECUÇÃO da função, nunca no momento de
-- `CREATE FUNCTION`, então não haveria conflito real mesmo num único arquivo.
-- Ainda assim, dividir em dois arquivos elimina esse caso de borda por
-- completo, sem custo algum (migration administrativa, não um caminho
-- quente) — pedido explícito da tarefa de revisão ("Se necessário, prepare
-- migrations separadas, preservando a ordem correta").
--
-- Decisão de projeto (confirmada explicitamente antes de escrever este
-- arquivo): classificação própria no histórico — novo valor de enum
-- 'RETIFICACAO_CADASTRAL' em movimentacao_tipo — nunca confundido com
-- TRANSFERENCIA (deslocamento físico) nem reaproveitando AJUSTE_INVENTARIO
-- (que tem semântica própria: preservar o estado físico registrado numa
-- contagem de inventário). Fica filtrável/reportável como categoria própria
-- no histórico de movimentações.

-- =============================================================================
-- Novo valor de enum — RETIFICACAO_CADASTRAL
-- =============================================================================
alter type public.movimentacao_tipo add value if not exists 'RETIFICACAO_CADASTRAL';

comment on type public.movimentacao_tipo is
  'RETIFICACAO_CADASTRAL: correção administrativa de um vínculo de unidade '
  '(setor) registrado incorretamente — nunca um deslocamento físico (ver '
  'TRANSFERENCIA) nem um ajuste de inventário físico (ver AJUSTE_INVENTARIO). '
  'Responsável e status nunca mudam; localização SEMPRE é limpa quando o '
  'setor muda, a menos que uma nova localização (já pertencente ao setor de '
  'destino) seja explicitamente informada.';
