# Ajuste direto em lote (scanner "Em massa") - migration pendente

Status: **migration criada localmente, NAO aplicada em producao** (aguardando autorizacao do responsavel).

- Arquivo: `supabase/migrations/20261110100000_add_ajustar_patrimonios_admin_lote_rpc.sql`
- RPC: `public.ajustar_patrimonios_admin_lote(p_itens jsonb, p_alterar_setor boolean, p_setor_destino_id uuid, p_alterar_localizacao boolean, p_localizacao_destino_id uuid, p_observacao text) returns jsonb`
- Pre-requisito: migrations `20261104100000` e `20261104100100` (ajuste direto individual) ja aplicadas.
- Seguranca: SECURITY DEFINER, `search_path` vazio, dupla trava `ADMIN` + `patrimonio.ajuste_direto` dentro do banco, EXECUTE so para `authenticated`.
- Regras: lote de 1 a 500 ids sem duplicados; todos precisam existir; lock `FOR UPDATE` em ordem de id; versao esperada (`atualizado_em`) opcional por item (o app sempre envia); tudo-ou-nada; auditoria em `patrimonio_ajustes_diretos` so para itens efetivamente alterados; sem movimentacao/aceite/SEI/inventario. Alterar so a gerencia limpa a localizacao dos itens cuja localizacao nao pertence a nova gerencia.
- Retorno: `{total, alterados, ignorados_ja_iguais, ids, itens[]}`.

Testes SQL preparados (NAO executados): `supabase/manual/ajustar_patrimonios_admin_lote_integration_tests.sql`.

## Implantacao (somente apos autorizacao)

1. Rodar os testes SQL num Postgres/projeto Supabase de TESTE (nunca producao).
2. Aplicar a migration em producao pelo procedimento de `supabase/manual/deployment_procedure.md`.
3. Publicar o app com o scanner "Em massa". Sem a migration, "Alterar localizacao dos selecionados" falha com mensagem de erro; leitura e coleta continuam funcionando.
