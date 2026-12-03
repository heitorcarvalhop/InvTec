# M27 — aplicação manual no SQL Editor (produção `xbqjeztuizydtxliwooe`)

**Estado atual (2026-12-03): APLICADA em produção e verificada; homologação documental concluída (ver [M2_LEIA-ME.md](M2_LEIA-ME.md)).**
**Não reaplicar.** O texto abaixo é o registro de como o pacote foi preparado e aplicado; trechos no futuro ou "ANTES" são históricos.

## 1. Arquivos (pasta `supabase/manual/implantacao/`)

| Arquivo | Para quê | SHA-256 |
|---|---|---|
| `M27_aplicar_manual.sql` (71.471 bytes, LF, sem CR) | **ÚNICA escrita**: a M27 em uma transação | `ac5e8e5255c9e25b32666882fe4ce7efa4c7becbe4c043e6f757a411cd247526` |
| `M27_verificar.sql` (15.230 bytes) | **Somente leitura**: rodar ANTES e DEPOIS | `a358c26a33aebed8f778a09edf97b45dc3639fd46ee5d52aae126183caa9d4c4` |

Fonte da lógica: `supabase/migrations/20261127100000_add_inventario_autenticidade_documentos.sql` em LF, SHA-256
`d966e0ecfa72a0fea2575b3b4925efa8765e6625ad14c1aa64743dbbd14f4cdf` (igual ao manifesto do runbook §2). O corpo está **verbatim** entre os marcadores
`INÍCIO DA M27` e `FIM DA M27`. Fora dele o pacote só acrescenta:

1. `begin; set local lock_timeout='3s'; set local statement_timeout='60s';` e checagem de que o `lock_timeout` valeu;
2. guardas que abortam sem alterar nada se: a M27 já existe (`inventario_dossies`); a M26 não está aplicada; qualquer uma das 5 funções que a M27 substitui
   (`pode_registrar_documento`, `documento_decidivel`, `registrar_documento_inventario` 7 args, `documento_protege`, `versoes_documentais`) não estiver **exatamente**
   no estado pós-M26 (md5 com CR removido); ou já existir resultado/documento (a M27 não reescreve dados, mas não deve ser aplicada às cegas sobre dados);
3. no fim, o registro em `supabase_migrations.schema_migrations` (versão `20261127100000`, nome `add_inventario_autenticidade_documentos`) e `commit;`.

A M27 não tem `INSERT/UPDATE/DELETE` de dados: só colunas novas em `inventario_documentos` (`natureza`, `dossie_sha256`, `texto_sha256`), tabela `inventario_dossies`
(imutável, RLS), 16 funções novas, 5 substituídas, 5 triggers, 2 constraints e grants. Bloqueio: `inventario_documentos` (tabela vazia) por milissegundos.

## 2. Conferência local já feita (PostgreSQL 17 descartável)

- base → M26 → `M27_aplicar_manual.sql`: colunas, constraints, triggers e funções iguais ao estado de referência da M27
  (funções 87→103, triggers 37→42, constraints 148→154, colunas 254→264; **21** funções novas/alteradas, **5** triggers novos);
- os md5 das 5 funções substituídas coincidem com a coluna "Após M27" do runbook §6.1 (5 de 5);
- guarda testada: com uma função base adulterada, o script aborta ("Estado inesperado"); reaplicar aborta ("M27 ja aplicada");
- aplicar a M27 **com CRLF** (como o SQL Editor faz) → verificador v2 devolve `estado: M27`, `funcoes_divergentes_de_m27: []`, privilégios sem divergência;
- verificador: antes = `M26` (21/21 batem o estado M26); depois = `M27` (21/21 batem a M27).

Limite: a base local não é cópia de produção (`finalizar_inventario` difere localmente); a verificação "funções que não devem mudar" só é conclusiva em produção.

## 3. ANTES — histórico (já executado em produção, somente leitura)

`M27_verificar.sql` em produção: `estado: M26`; 21 de 21 funções no md5 pós-M26 (0 da M27; 3 delas com CR por terem sido aplicadas pelo SQL Editor — informativo);
`funcoes_que_nao_devem_mudar_alteradas: 0`; catálogo (colunas/triggers/constraints) com md5 **idêntico** ao esperado pós-M26; funções 87, triggers 37, constraints 148, colunas 254;
`historico_migration_registrado: false`. Dados: patrimônios 11.446 · movimentações 2.162 · inventários 1 · inventario_eventos 15 · resultados 0 · itens 0 · documentos 0 · aprovações 0 · selos 0 · dossiês (tabela inexistente).

## 4. Janela de compatibilidade (histórico — encerrada com a Edge Function v3)

Depois da M27 e **até a Edge Function v2 estar publicada**:
- a Edge v1 (publicada hoje) registra relatórios pela RPC antiga de 7 args, que agora só cria documento `NAO_CERTIFICADO` — **não aprovável**;
- a aprovação/confirmação de relatório fica indisponível (não há dado a perder: 0 resultados e 0 documentos; a campanha `TESTE-GETEC-2026-01` continua `EM_ANDAMENTO`);
- conferência, divergências, consolidação e finalização continuam como hoje. **Não finalize nenhuma campanha** entre a M27 e a Edge v2.
Objetivo: M27 → M1 → chave/segredos → Edge v2 na sequência, sem pausa longa; limite duro de 60 min no runbook.

## 5. Como foi executado no SQL Editor (histórico)

1. SQL Editor → *New query*. (Opcional) cole e rode `M27_verificar.sql`: deve dar `"estado": "M26"`.
2. Nova query: copie **o arquivo inteiro** `M27_aplicar_manual.sql` (do `-- ====` inicial até `commit;`), sem editar, e rode. Aceite o aviso de operação destrutiva
   (há `drop ... if exists`, `revoke`, `alter table ... drop constraint if exists`). Pode demorar 1–3 s de tela; o bloqueio real é de milissegundos.
3. Esperado: *Success. No rows returned*. Em erro, a transação inteira é revertida; se o editor disser "transação abortada", rode só `rollback;` e me envie a mensagem exata.
4. Rode `M27_verificar.sql` de novo e me avise; confiro por leitura.

**Esperado DEPOIS:** `estado: M27`; funções 103; triggers 42; constraints 154; colunas 254→264; `funcoes_alteradas_ou_novas.batem_m27: 21 de 21`; `funcoes_que_nao_devem_mudar_alteradas: 0`;
`privilegios_divergentes.quantidade: 0`; `catalogo_md5` igual a `esperado_m27`; `historico_migration_registrado: true`; `falhas_m27: []`; dados idênticos ao ANTES, com `dossies: 0`.
`funcoes_com_cr_informativo` > 0 é esperado (CRLF do editor) e não é falha.

## 6. Reverter (se necessário)

`supabase/manual/inventario_autenticidade_rollback.sql` — usar a versão **LF** (SHA-256 LF `a14b1f85cc061e3fe01a758f3e8ec2ec6f3bd020f2cea49c92a285ae34dd547f`); só depois de reverter M1/M2 (**ambas aplicadas**) e
sem documentos oficiais emitidos (**já existem 3, da homologação: a precondição não é mais satisfeita; não reverter sem nova análise**). Consequências no runbook §7. Remover também a linha `20261127100000` de `supabase_migrations.schema_migrations`.

## 7. Etapas seguintes (concluídas)

M1, chave RSA, secrets, Edge Function v3, homologação e M2 foram concluídos depois deste passo.
