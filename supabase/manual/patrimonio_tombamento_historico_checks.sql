-- InvTec 4.0 — Fase 3A (revisão 3A.3): checklist de verificação para
-- 20261014100000_add_patrimonio_tombamento_historico.sql
--
-- NUNCA aplicado automaticamente. NENHUM destes blocos foi executado por
-- mim — o responsável pelo sistema decide quando e onde rodar cada um.
-- Todos os cenários abaixo são CONCEITUAIS (verificados por leitura
-- cuidadosa do código da migration, nunca por execução real contra um
-- Postgres) — nenhum destes blocos tem registro de ter sido efetivamente
-- executado nesta revisão.
--
-- PARTE A (blocos 1-2): só SELECT, seguro em produção, roda ANTES de
-- aplicar a migration — confirma que os dados reais de hoje não violam o
-- novo índice único por expressão nem o novo CHECK de "somente zeros"
-- (a auditoria da Fase 2 já confirmou isso contra a exportação de 1.446
-- patrimônios, mas aqui é a MESMA verificação direto no banco).
--
-- PARTE B (blocos 3-13): cenários de comportamento do pedido 3A/3A.1/3A.2
-- — cada bloco cria e DESFAZ seus próprios dados dentro de uma transação
-- (`begin`/`rollback`), então mesmo rodado por engano não deixa nada
-- gravado. Ainda assim: só rode em um projeto Supabase de TESTE, nunca no
-- de produção — mesmo com rollback, qualquer bloco que trave no meio
-- (erro de rede, timeout) pode deixar locks momentâneos em
-- `patrimonios`/`profiles` reais. Os advisory locks são de TRANSAÇÃO
-- (`pg_advisory_xact_lock`) — liberam sozinhos no ROLLBACK, nunca
-- precisam de unlock manual.

-- =============================================================================
-- 1. Confirma que NENHUM par de patrimônios colide depois de normalizar
--    (precisa retornar ZERO linhas para o índice único poder ser criado
--    sem erro)
-- =============================================================================
select
  public.normalizar_tombamento_chave(numero_patrimonio) as chave,
  count(*) as qtd,
  array_agg(id) as ids
from public.patrimonios
where numero_patrimonio is not null
group by public.normalizar_tombamento_chave(numero_patrimonio)
having count(*) > 1;

-- =============================================================================
-- 2. Total de patrimônios com numero_patrimonio preenchido — baseline, e
--    confirma que nenhum já é "somente zeros" (precisa dar 0 linhas no
--    segundo select, senão o novo CHECK falha ao aplicar a migration)
-- =============================================================================
select count(*) as total_com_numero
from public.patrimonios
where numero_patrimonio is not null;

select id, numero_patrimonio
from public.patrimonios
where numero_patrimonio is not null
  and numero_patrimonio ~ '^0+$';

-- =============================================================================
-- 3. (projeto de TESTE apenas) Uma troca simples via alterar_tombamento_patrimonio
-- =============================================================================
-- begin;
--   select alterar_tombamento_patrimonio(
--     p_patrimonio_id := '<uuid de teste>',
--     p_novo_numero := '999999',
--     p_observacao := 'teste manual — bloco 3'
--   );
--   select * from patrimonio_tombamentos_historico where patrimonio_id = '<uuid de teste>';
--   -- esperado: EXATAMENTE 1 linha nova, origem='MANUAL', registrado_por = seu
--   -- uuid de usuário, data_efetiva_alteracao = agora, observacao = 'teste
--   -- manual — bloco 3', numero_anterior = valor antigo, numero_novo = '999999'.
--   select tombamento_origem_solicitada, tombamento_observacao_solicitada
--   from patrimonios where id = '<uuid de teste>';
--   -- esperado: as duas colunas voltaram a NULL (nunca persistem).
-- rollback;

-- =============================================================================
-- 4. (projeto de TESTE apenas) SEQUÊNCIA QUE VAI E VOLTA, na MESMA
--    transação — teste conceitual exigido pela revisão 3A.2: nenhum
--    evento pode ser suprimido mesmo repetindo um par (antigo, novo)
-- =============================================================================
-- begin;
--   -- supondo que '<uuid>' começa com numero_patrimonio = '123456'
--   select alterar_tombamento_patrimonio('<uuid>', '654321');  -- 123456 -> 654321
--   select alterar_tombamento_patrimonio('<uuid>', '123456');  -- 654321 -> 123456
--   select alterar_tombamento_patrimonio('<uuid>', '654321');  -- 123456 -> 654321 (REPETE o 1º par)
--   select numero_anterior, numero_novo, origem, registrado_em, sequencia
--   from patrimonio_tombamentos_historico
--   where patrimonio_id = '<uuid>'
--   order by sequencia;
--   -- esperado: EXATAMENTE 3 linhas (nunca 2 — o 3º evento repete o par do
--   -- 1º, mas é um evento novo e distinto, precisa aparecer mesmo assim),
--   -- em ordem CORRETA mesmo que registrado_em empate entre as 3 (mesma
--   -- transação -> now() constante) — é exatamente por isso que o ORDER BY
--   -- usa `sequencia`, nunca `registrado_em` isolado (correção 3A.3).
-- rollback;

-- =============================================================================
-- 5. (projeto de TESTE apenas) Tombamentos equivalentes só pelos zeros —
--    rejeitado pela RPC (ação deliberada), mas o UPDATE direto do MESMO
--    valor reformatado passa (sem gerar histórico, por não ser mudança
--    de identidade)
-- =============================================================================
-- begin;
--   -- supondo que '<uuid>' já tem numero_patrimonio = '504797'
--   select alterar_tombamento_patrimonio('<uuid>', '000504797');
--   -- esperado: erro "equivalente ao atual" (errcode P0001).
-- rollback;
-- begin;
--   update patrimonios set numero_patrimonio = '000504797' where id = '<uuid>';
--   select count(*) from patrimonio_tombamentos_historico where patrimonio_id = '<uuid>';
--   -- esperado: UPDATE bem-sucedido (reformatação cosmética permitida),
--   -- mas 0 linhas novas de histórico (não é uma troca de identidade).
-- rollback;

-- =============================================================================
-- 6. (projeto de TESTE apenas) Conflito entre patrimônios diferentes
-- =============================================================================
-- begin;
--   -- supondo que '<uuid_B>' já tem numero_patrimonio = '700000'
--   select alterar_tombamento_patrimonio('<uuid_A>', '0700000');
--   -- esperado: erro "já pertence a outro patrimônio" (errcode 23505).
-- rollback;

-- =============================================================================
-- 7. (projeto de TESTE apenas) Usuário sem permissão patrimonio.edit
-- =============================================================================
-- -- autenticar como um usuário CONSULTA (só tem patrimonio.view) e rodar:
-- select alterar_tombamento_patrimonio('<uuid>', '555555');
-- -- esperado: erro "Usuário sem permissão" (errcode 42501).

-- =============================================================================
-- 8. (projeto de TESTE apenas) Alteração DIRETA (fora da RPC) ainda gera
--    histórico, com usuário real (sessão autenticada do app), SEM data
--    efetiva (revisão 3A.2, item 3 — nunca inventa quando a troca física
--    aconteceu)
-- =============================================================================
-- begin;
--   update patrimonios set numero_patrimonio = '888888' where id = '<uuid>';
--   select origem, registrado_por, data_efetiva_alteracao, registrado_em
--   from patrimonio_tombamentos_historico
--   where patrimonio_id = '<uuid>' order by registrado_em desc limit 1;
--   -- esperado: origem='ALTERACAO_DIRETA', registrado_por = auth.uid() da
--   -- sessão (NUNCA null aqui — para observar isso de fato, rode via uma
--   -- chamada PostgREST autenticada, não direto no SQL Editor comum),
--   -- data_efetiva_alteracao = NULL, registrado_em = agora.
-- rollback;

-- =============================================================================
-- 9. (projeto de TESTE apenas) Alteração DIRETA com somente-zeros —
--    deve ser REJEITADA mesmo fora da RPC
-- =============================================================================
-- begin;
--   update patrimonios set numero_patrimonio = '0000' where id = '<uuid>';
--   -- esperado: erro "Tombamento inválido (somente zeros)" (errcode P0001).
-- rollback;

-- =============================================================================
-- 10. (projeto de TESTE apenas) Alteração DIRETA limpando o campo (NULL) —
--     deve CONTINUAR permitida (patrimônio legitimamente sem número)
-- =============================================================================
-- begin;
--   update patrimonios set numero_patrimonio = null where id = '<uuid>';
--   select * from patrimonio_tombamentos_historico
--   where patrimonio_id = '<uuid>' order by registrado_em desc limit 1;
--   -- esperado: UPDATE bem-sucedido, 1 linha nova com numero_novo = null.
-- rollback;

-- =============================================================================
-- 11. (projeto de TESTE apenas) Compatibilidade — editar SÓ metadados
--     (marca/modelo/descricao), sem tocar numero_patrimonio, NÃO deve gerar
--     nenhuma linha de histórico (mesmo comportamento de hoje, intacto)
-- =============================================================================
-- begin;
--   update patrimonios set marca = 'Marca de teste' where id = '<uuid>';
--   select count(*) from patrimonio_tombamentos_historico where patrimonio_id = '<uuid>';
--   -- esperado: 0 (nenhuma linha nova — numero_patrimonio não mudou).
-- rollback;

-- =============================================================================
-- 12. (projeto de TESTE apenas, SEM sessão autenticada — ex.: psql direto
--     como o dono do banco) Alteração ADMINISTRATIVA
-- =============================================================================
-- begin;
--   update patrimonios set numero_patrimonio = '777777' where id = '<uuid>';
--   select origem, registrado_por, data_efetiva_alteracao
--   from patrimonio_tombamentos_historico
--   where patrimonio_id = '<uuid>' order by registrado_em desc limit 1;
--   -- esperado: origem='ADMINISTRATIVA', registrado_por = NULL,
--   -- data_efetiva_alteracao = NULL.
-- rollback;

-- =============================================================================
-- 14. (projeto de TESTE apenas) Cadastro NOVO com tombamento nunca
--     utilizado — deve ser permitido normalmente (comportamento de hoje
--     intacto)
-- =============================================================================
-- begin;
--   select cadastrar_patrimonio(p_tipo_id := '<uuid_tipo>', p_destino_id := '<uuid_setor>',
--     p_numero_patrimonio := '999001');
--   -- esperado: cadastro bem-sucedido, 0 linhas em
--   -- patrimonio_tombamentos_historico para o novo id (cadastro não é troca).
-- rollback;

-- =============================================================================
-- 15. (projeto de TESTE apenas) Cadastro NOVO colidindo com o tombamento
--     ATUAL de outro patrimônio — rejeitado (já coberto pelo índice único
--     da seção 2, redundante com a trigger da seção 6-bis)
-- =============================================================================
-- begin;
--   -- supondo que outro patrimônio já tem numero_patrimonio = '700000'
--   select cadastrar_patrimonio(p_tipo_id := '<uuid_tipo>', p_destino_id := '<uuid_setor>',
--     p_numero_patrimonio := '700000');
--   -- esperado: erro "já pertence a outro patrimônio" (23505), vindo da
--   -- trigger trg_patrimonios_validar_tombamento_historico_insert.
-- rollback;

-- =============================================================================
-- 16. (projeto de TESTE apenas) Cadastro NOVO com o tombamento HISTÓRICO
--     (não atual) de outro patrimônio — CENÁRIO CENTRAL da correção 3A.3,
--     item 1 (exemplo do pedido: A tinha numero_anterior=123456,
--     numero_atual=654321; cadastro novo com '123456' precisa ser rejeitado)
-- =============================================================================
-- begin;
--   -- supondo que o patrimônio A já trocou de '123456' para '654321'
--   -- (existe uma linha em patrimonio_tombamentos_historico com
--   -- numero_anterior_normalizado = '123456' para o id de A)
--   select cadastrar_patrimonio(p_tipo_id := '<uuid_tipo>', p_destino_id := '<uuid_setor>',
--     p_numero_patrimonio := '123456');
--   -- esperado: erro "já esteve associado a outro patrimônio no histórico"
--   -- (23505) — ANTES desta correção, este cadastro passava sem detecção.
-- rollback;

-- =============================================================================
-- 17. (projeto de TESTE apenas) Cadastro NOVO com o tombamento histórico
--     de outro patrimônio, mas escrito com zeros à esquerda diferentes —
--     a normalização precisa detectar a equivalência mesmo assim
-- =============================================================================
-- begin;
--   -- mesmo cenário do bloco 16, mas cadastrando com '000123456'
--   select cadastrar_patrimonio(p_tipo_id := '<uuid_tipo>', p_destino_id := '<uuid_setor>',
--     p_numero_patrimonio := '000123456');
--   -- esperado: mesmo erro do bloco 16 (chave normalizada idêntica: '123456').
-- rollback;

-- =============================================================================
-- 18. (projeto de TESTE apenas, PRECISA de duas sessões/conexões
--     simultâneas) Concorrência — dois patrimônios disputando o mesmo
--     número novo via RPC
-- =============================================================================
-- -- Sessão 1:
-- begin;
--   select alterar_tombamento_patrimonio('<uuid_A>', '600000');
--   -- NÃO comite ainda — deixe a transação aberta.
-- -- Sessão 2 (outra conexão, ao mesmo tempo):
-- begin;
--   select alterar_tombamento_patrimonio('<uuid_B>', '0600000'); -- mesmo normalizado
--   -- esperado: esta sessão FICA BLOQUEADA (esperando o advisory lock da
--   -- chave "600000" que a Sessão 1 já detém) até a Sessão 1 terminar.
-- -- Sessão 1: commit;
--   -- Sessão 2 destrava e então FALHA com "já pertence a outro patrimônio"
--   -- (23505) — nunca as duas tendo sucesso.
-- rollback; -- (sessão 2, depois de ver o erro)

-- =============================================================================
-- 19. (projeto de TESTE apenas, PRECISA de duas sessões/conexões
--     simultâneas) Concorrência CRUZADA — cadastro novo disputando com uma
--     troca via RPC pela MESMA chave (valida que o advisory lock da seção
--     6-bis e o da seção 7 são o MESMO lock, então se serializam entre si)
-- =============================================================================
-- -- Sessão 1:
-- begin;
--   select alterar_tombamento_patrimonio('<uuid_A>', '600000');
--   -- NÃO comite ainda.
-- -- Sessão 2 (outra conexão, ao mesmo tempo):
-- begin;
--   select cadastrar_patrimonio(p_tipo_id := '<uuid_tipo>', p_destino_id := '<uuid_setor>',
--     p_numero_patrimonio := '600000');
--   -- esperado: Sessão 2 FICA BLOQUEADA no mesmo advisory lock da chave
--   -- "600000" até a Sessão 1 terminar.
-- -- Sessão 1: commit;
--   -- Sessão 2 destrava e FALHA com "já pertence a outro patrimônio"
--   -- (23505) — nunca as duas tendo sucesso.
-- rollback; -- (sessão 2, depois de ver o erro)
