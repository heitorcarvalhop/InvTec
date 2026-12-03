# M26 — aplicação manual no SQL Editor (produção `xbqjeztuizydtxliwooe`)

**Estado atual (2026-12-03): APLICADA em produção e verificada; homologação documental concluída (ver [M2_LEIA-ME.md](M2_LEIA-ME.md)).**
**Não reaplicar.** O texto abaixo é o registro de como o pacote foi preparado e aplicado; trechos no futuro ou "ANTES" são históricos.

## 1. A recusa do conector (registro literal)

A chamada `mcp__supabase__apply_migration` (nome `add_inventario_integridade_resultado`, mesma M26) foi enviada 3 vezes
e retornou, nas 3, exatamente:

```
{"status":"declined","message":"Migration was declined."}
```

Classificação: **indeterminada, sem proibição explícita**. A resposta não traz código de erro SQL, nem texto sobre política,
segurança ou autorização; "declined" é o retorno de uma etapa de aprovação que não foi concedida (pelo usuário ou pelo modo de
permissão da sessão — o conector não informa qual). A chamada nunca chegou ao banco: o estado em produção continuou BASE e
`supabase_migrations.schema_migrations` não ganhou linha. Por isso foi tratada como limitação operacional do conector, conforme
sua instrução. `apply_migration` e `execute_sql` **não** foram usados para contornar.

## 2. Arquivos (pasta `supabase/manual/implantacao/`)

| Arquivo | Para quê | SHA-256 |
|---|---|---|
| `M26_aplicar_manual.sql` (38.946 bytes, LF, UTF-8) | **ÚNICA escrita**: a M26 em uma transação | `7ce812cf12ec19ff15fb375faf86f204f3ca3a81c6a0811d49b1b9fe40101f87` |
| `M26_verificar.sql` v2 (10.572 bytes) | **Somente leitura**: rodar ANTES e DEPOIS. v2 compara o md5 com CR removido (ver §8) | `8e8cbd0fd42cf38239847676f43ded2d06122bdc8db5cb5be2bc67e16404cd24` |

Fonte da lógica: `supabase/migrations/20261126100000_add_inventario_integridade_resultado.sql`, normalizada para LF,
SHA-256 `355282c33b337f051478800454778ec5cc0e192b1652a5bf47f28cc5e5d08367` (igual ao manifesto do runbook §2). O corpo da M26 está
**verbatim** entre os marcadores `INÍCIO DA M26` e `FIM DA M26`; o pacote só acrescenta, fora dele:

1. `begin; set local lock_timeout='3s'; set local statement_timeout='60s';` e checagem de que o `lock_timeout` valeu;
2. guardas que abortam (sem alterar nada) se: a M26 já existe; `private.inventario_documento_decidivel` não está no md5 de produção
   conhecido (`906f4933…`); ou já existe resultado congelado;
3. no fim, o registro em `supabase_migrations.schema_migrations` (versão `20261126100000`, nome `add_inventario_integridade_resultado`) e `commit;`.

Dependências: M26 é a primeira da sequência (26 → 27 → M1 → M2); só depende do que já está em produção (`private.has_permission`,
`private.inventario_bloquear_alteracao`, `private.inventario_registrar_evento`, tabelas `inventario_*`). A M27 só deve ser aplicada
depois da M26 verificada.

## 3. Conferência local já feita (PostgreSQL 17 descartável)

- base → `M26_aplicar_manual.sql`: colunas, constraints, triggers e funções iguais ao estado de referência da M26
  (funções 78→87, triggers 31→37, constraints 143→148, colunas 248→254; 12 funções novas/alteradas com md5 esperado);
- reaplicar o mesmo arquivo aborta pela guarda ("M26 ja aplicada");
- `M26_verificar.sql`: no estado base devolve `estado: BASE`; após aplicar devolve `estado: M26` e `falhas_m26: []`.

Limite da conferência local: a base local não é cópia de produção. `finalizar_inventario` e `dashboard_distribuicoes` têm md5 diferente
no banco local; por isso a guarda "funções que não devem mudar" do `M26_verificar.sql` usa os md5 **de produção** (runbook §6.1) e
só é conclusiva em produção.

## 4. ANTES — histórico (já executado em produção, somente leitura)

`M26_verificar.sql` em produção, nesta sessão: `estado: BASE`; funções 78, triggers 31, constraints 143; as 12 funções batem com a
base (0 batem com M26); `funcoes_que_nao_devem_mudar_alteradas: 0`; nenhuma escrita direta de `service_role/anon/authenticated`
nas 6 tabelas de evidência; `historico_migration_registrado: false`.
Dados: patrimonios 11.446 · movimentacoes 2.162 · inventarios 1 · inventario_eventos 15 · resultados 0 · resultado_itens 0 ·
documentos 0 · aprovacoes 0 · selos (tabela inexistente).

## 5. Como foi executado no SQL Editor (histórico)

1. Supabase Dashboard → projeto `xbqjeztuizydtxliwooe` → **SQL Editor** → *New query*. Confira que o papel é `postgres` (padrão).
2. (Opcional) Cole e rode `M26_verificar.sql` → deve mostrar `"estado": "BASE"`.
3. Nova query: abra `M26_aplicar_manual.sql` no editor de texto, copie **o arquivo inteiro** (do `-- ====` inicial até `commit;`) e cole.
   Não edite nada. Rode (**Run**). O editor pode avisar de "operação potencialmente destrutiva" (há `drop trigger/policy if exists` e `revoke`);
   é esperado — confirme.
4. Resultado esperado: *Success. No rows returned*. Se aparecer erro, a transação inteira foi revertida; se o editor disser que a
   transação está abortada, rode só `rollback;`. Me envie a mensagem exata do erro.
5. Rode `M26_verificar.sql` de novo e me avise: eu confiro por leitura (objetos, funções, triggers, permissões, dados).

**Esperado DEPOIS:** `estado: M26`; funções 87; triggers 37; constraints 148; `funcoes_alteradas_ou_novas` = 12 de 12 em `batem_m26`;
`funcoes_que_nao_devem_mudar_alteradas: 0`; `escritas_diretas_remanescentes… quantidade: 0`; `historico_migration_registrado: true`;
`falhas_m26: []`; dados idênticos ao ANTES, com `selos: 0`.

## 6. Reverter (se necessário)

`supabase/manual/inventario_integridade_resultado_rollback.sql` (LF; SHA-256 `39294aad…f639`; consequências em runbook §7). A M26 não
reescreve dados. **Atenção: a premissa original ("não há resultado congelado, o rollback não perde evidência") deixou de valer**: existem resultado,
selo e documentos oficiais da homologação. Não reverter sem nova análise (e só depois de M2, M1 e M27). Se reverter, remova também a
linha `20261126100000` de `supabase_migrations.schema_migrations`.

## 7. Etapas seguintes (concluídas)

M27, M1, chave RSA, secrets, Edge Function v3, homologação e M2 foram concluídos depois deste passo.

## 8. Pós-aplicação: `md5_funcoes` divergente (diagnóstico)

Após aplicar manualmente, o verificador v1 acusou `md5_funcoes` nas 12 funções. **Causa: CRLF.** O SQL Editor (navegador no Windows) gravou
os corpos das funções com `\r\n`; o arquivo aplicado era LF. Evidências (somente leitura em produção):

- Nas 12 funções, `CR` = `LF` = pares `CRLF` no corpo (ex.: `registrar_documento_inventario` 79/79/79; `integridade_falhas` 66/66/66) e **nenhum CR solto**.
- Removendo o CR de `pg_get_functiondef`, o md5 das 12 funções fica **idêntico** ao esperado (12 de 12; hashes esperados não foram alterados).
- Reprodução local: aplicar a M26 convertida para CRLF num PostgreSQL limpo gera, nas 12 funções, exatamente os md5 observados em produção (12 de 12).
- Nenhum literal de string nos corpos atravessa linha (229 literais verificados): CR só aparece como espaço em branco, sem efeito semântico.
- `search_path=""`, `SECURITY DEFINER`, volatilidade, dono (`postgres`) e assinaturas iguais ao esperado. `inventario_hash_calcular` com entrada fixa devolve o mesmo
  hash em produção e no banco local; `inventario_selo_calcular` idem (`null` sem resultado).
- Comentário da tabela, policy, definições de triggers e constraints não têm CR; histórico em `schema_migrations` registrado (sem CR).

Conclusão: diferença **somente textual**; M26 íntegra. `M26_verificar.sql` v2 passou a comparar `md5(replace(pg_get_functiondef(...), E'\r', ''))` e a informar
`funcoes_com_cr_informativo` (12). Os md5 esperados continuam sendo os do runbook. Resultado v2 em produção: `estado: M26`, `falhas_m26: []`, 12/12 batem,
0 funções intocadas alteradas, 0 escritas diretas remanescentes; dados inalterados (patrimônios 11.446, movimentações 2.162, resultados 0, selos 0).

Para M27, M1 e M2: se também forem coladas no SQL Editor, os verificadores devem usar a mesma normalização (CR removido).
