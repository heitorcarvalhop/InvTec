-- InvTec — ROLLBACK da migration 20261116100000_add_posse_patrimonio.sql.
-- NÃO executar automaticamente. Só com autorização, em janela controlada.
--
-- ATENÇÃO: remove a tabela de histórico de posse E a coluna com os nomes já
-- cadastrados. Isso é PERDA DE DADOS. Antes, exporte:
--   copy (select * from public.patrimonio_historico_posse) to stdout with csv header;
--   copy (select id, numero_patrimonio, posse_atual_nome from public.patrimonios
--         where posse_atual_nome is not null) to stdout with csv header;
-- Se NÃO houve nenhuma atribuição ainda, o rollback é inócuo para os dados.
--
-- O app Android 1.5.0+16 em produção não referencia nada disto; o app novo
-- (com a funcionalidade) deve ser retirado/desativado ANTES do rollback, senão
-- a seção de posse passa a exibir erro.

begin;

drop function if exists public.alterar_posse_patrimonio(uuid, text, text);
drop function if exists private.normalizar_nome_posse(text);

-- A imutabilidade bloqueia DROP de linhas, não DROP TABLE.
drop table if exists public.patrimonio_historico_posse;
drop function if exists private.bloquear_alteracao_historico_posse();

drop trigger if exists trg_patrimonios_protect_posse on public.patrimonios;
drop function if exists private.protect_posse_atual_nome();
alter table public.patrimonios drop constraint if exists patrimonios_posse_atual_nome_formato;
alter table public.patrimonios drop column if exists posse_atual_nome;

-- user_permissions/role_permissions têm FK para permissions (ON DELETE
-- CASCADE no catálogo): confira antes se existem overrides individuais.
delete from public.user_permissions where permission_key = 'patrimonio.alterar_posse';
delete from public.role_permissions where permission_key = 'patrimonio.alterar_posse';
delete from public.permissions where permission_key = 'patrimonio.alterar_posse';

commit;
