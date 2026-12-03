# M1 (assinatura RSA) — aplicação manual no SQL Editor (produção `xbqjeztuizydtxliwooe`)

Migration `20261128100000_add_inventario_assinatura_chaves`.
**Estado atual (2026-12-03): APLICADA em produção e verificada; homologação documental concluída (ver [M2_LEIA-ME.md](M2_LEIA-ME.md)).**
Chave pública `edge-2026-1` cadastrada, secrets configurados, Edge Function v3 publicada (é a que o texto abaixo chama de "Edge v2": o código novo; a plataforma a numera como 3) e M2 aplicada. **Não reaplicar, não gerar outra chave e não recadastrar.**
O texto abaixo é o registro do procedimento; trechos no futuro ou "ANTES" são históricos. `M1_verificar.sql` descreve o estado anterior à M2.

## 1. Arquivos (pasta `supabase/manual/implantacao/`)

| Arquivo | Para quê | Bytes | SHA-256 |
|---|---|---|---|
| `M1_aplicar_manual.sql` | **ÚNICA escrita**: a M1 em uma transação, com guardas e conferência interna | 44.033 (LF, sem CR) | `aacdd03d1c40f8ea402e35da46055c653c4efa4133832c9307daa4488de8fb0c` |
| `M1_verificar.sql` | **Somente leitura**: rodar ANTES, DEPOIS e de novo DEPOIS de cadastrar a chave | 19.255 | `a064eaee239cb5838e89c9d327737537fef42920804fe7404c459d24aa068dd6` |
| `M1_chave_publica_conferir_antes.sql` | Somente leitura: confere os valores da chave pública **antes** do INSERT (a linha é imutável). Roda também com o papel somente-leitura da CLI (não usa funções privadas) | 3.313 | `c4a128b4f43e56d2ff85173e7fc665bc8d1b72949ae95bead28e29cafa71fed1` |
| `M1_chave_publica_conferir_depois.sql` | Somente leitura: confere a chave **depois** do INSERT (recalcula a impressão digital a partir do módulo gravado) | 2.226 | `6437f8c7639160a8c2620ef00048ad400597f0a562e9ad44fea4c23501c7392c` |
| `M1_chave_assinatura.ps1` | Roteiro único das etapas da chave (Gerar / ConferirAntes / Cadastrar / ConferirDepois / Secrets) — ver §7A | 12.989 (ASCII, LF) | `1e8686a1fb18bcb463e1e9a91c082435c06a47f7b3d897d977ecc39e3c446f3f` |
| `M1_chave_assinatura_helper.mjs` | Teste de assinatura/verificação (só Node nativo; nunca imprime a privada) | 4.312 | `bd0f25c6182a15d6376957fca25e6f8c253105d1e9ebb6f9037501dce95fd985` |

Fonte da lógica: `supabase/migrations/20261128100000_add_inventario_assinatura_chaves.sql`. **No repositório ela está em CRLF (513 CR)**; o pacote usa a versão **LF**,
SHA-256 `a44602daff415ce4ece78256163d22957e2556b3ca252e8a7783dfa0842d746d` (igual ao manifesto do runbook §2; o SHA-256 do arquivo CRLF do repositório é `821d4d38…f295`, não o compare com o manifesto).
O corpo está **verbatim** entre os marcadores `INÍCIO DA M1` e `FIM DA M1`. Fora dele o pacote acrescenta apenas:

1. `begin; set local lock_timeout='3s'; set local statement_timeout='60s';` + checagem de que o `lock_timeout` valeu;
2. **guardas** (abortam sem alterar nada):
   - M1 já aplicada (existe o RPC de 11 args, `documento_assinatura_estado` ou o verificador RSA) → *"M1 ja aplicada"*;
   - **M27 íntegra**: `inventario_dossies` e as funções-base existem, e as **21 funções da M27** estão no md5 exato (CR removido) → *"Estado inesperado … (M27 nao esta integra)"*;
   - catálogo (colunas/triggers/constraints) com md5 idêntico ao da M27 (quando a base está “pristina”, i.e. sem tabela de chaves nem colunas da M1; após um rollback da M1 isso não se aplica);
   - nenhum resultado/documento existente (a M1 não reescreve dados, mas não deve ser aplicada às cegas sobre dados);
3. **conferência interna** depois da M1 e **antes do `commit`** (se falhar, a transação inteira é revertida e a mensagem lista as falhas):
   as 11 funções (10 novas + `documento_protege` substituída) no md5 esperado; as 20 outras funções da M27 inalteradas; tabela de chaves com RLS e **nenhum** privilégio para
   `anon`/`authenticated`/`service_role`; colunas `assinatura`/`assinatura_kid`; 25 privilégios de execução (RPC de 11 args só `service_role`; auditoria só `authenticated`; 8 funções privadas sem
   execução para ninguém); 2 triggers na tabela de chaves; 113 funções e 44 triggers; md5 do catálogo = esperado M1;
4. registro em `supabase_migrations.schema_migrations` (versão `20261128100000`, nome `add_inventario_assinatura_chaves`) e `commit;`.

A M1 **não insere chave alguma** e **não remove nada**: só colunas novas em `inventario_documentos` (`assinatura_kid text`, `assinatura bytea`, ambas nulas), a tabela `private.inventario_chaves_assinatura`
(RLS ligada, sem policy, sem grant), 10 funções novas, a substituição de `private.inventario_documento_protege()` (passa a proteger também as 2 colunas novas) e 2 triggers na tabela de chaves.
Bloqueio: `inventario_documentos` (tabela vazia) em `AccessExclusive` por milissegundos (runbook §3: 7,9–8,8 ms).

## 2. Testes locais (PostgreSQL 17 descartável; **66 PASS / 0 FAIL** + **11 PASS / 0 FAIL** do procedimento de chave)

Cadeia sempre reconstruída: base → `M26_aplicar_manual.sql` → `M27_aplicar_manual.sql` → `M1_aplicar_manual.sql`.

| Grupo | O que foi provado |
|---|---|
| A (ANTES) | `estado M27`; 103/42/154/264; catálogo = esperado M27; sem tabela de chaves; histórico `false` |
| B (guardas) | aborta **sem M27**; com **função da M27 adulterada**; com **decidivel adulterada**; com **coluna estranha no catálogo**; com **resultado/documento existente** (campanha finalizada de verdade); **reaplicação**; **conferência interna** (md5 esperado trocado ⇒ aborta e reverte **tudo**: sem tabela, sem funções, sem colunas, sem histórico); **lock_timeout** (outra sessão com `access exclusive` ⇒ aborta em 3,0 s, estado M27 intacto) |
| C (CRLF) | aplicado com quebras CRLF (como o SQL Editor grava): `estado M1`, 11/11 funções batem **com CR removido**, 11 funções com CR (informativo), 113/44/157/275, catálogo = esperado M1, 25/25 privilégios, tabela de chaves sem privilégio, histórico registrado |
| D (reversão) | `inventario_assinatura_rollback_m1.sql` (LF) → `estado M27_RESIDUO_M1_REVERTIDA` (funções de volta ao md5 da M27; permanecem, **inertes**, a tabela de chaves, as 2 colunas e a função-gatilho da tabela); **reaplicar o pacote depois do rollback funciona** e volta a `M1` íntegro |
| E (gradual / falsificação) | ver §4 |
| F (chave) | ferramenta real `gerar_chave_assinatura.mjs` com chave de **teste** fora do repositório: só material público é impresso; `conferir_antes` (valores certos ⇒ `pode_cadastrar true`; 1 dígito errado, digital errada, kid inválido, kid já existente ⇒ `false`); INSERT; `conferir_depois` (impressão digital recalculada do módulo gravado = a da ferramenta); a chave privada do arquivo assina e **o banco verifica** com a pública cadastrada (e rejeita mensagem alterada) |

Limite: a base local não é cópia da produção (o `dashboard_distribuicoes` local difere); a verificação “funções que não devem mudar” só é conclusiva em produção (ver §3, 34/34).

## 3. ANTES — produção (histórico; somente leitura, 2026-12-01)

- **M27 íntegra**: 21/21 funções no md5 da M27; funções 103, triggers 42, constraints 154, colunas 264; md5 de colunas `a9faf6c0…`, triggers `8c478d5b…`, constraints `4d158b9f…` = esperado M27; histórico com `20261126100000` e `20261127100000`.
- `M1_verificar.sql` em produção: **`estado: M27`**; 11 funções “batem M27” (10 ausentes, `documento_protege` no md5 M27); `funcoes_que_nao_devem_mudar_alteradas.quantidade: 0` de **34 verificadas**
  (inclui `finalizar` `4e953f09…`, `aprovar` `ef9b8890…`, `devolver` `a7aff28a…`, `confirmar` `0444e6e2…`, `dashboard_distribuicoes` `09587be3…`); sem tabela de chaves; `chaves_publicas.cadastradas: 0`; `historico_migration_registrado: false`;
  `rpc_9_args_ainda_existe_ate_a_m2: true`; `funcoes_com_cr_informativo: 1` (o CRLF da M27 aplicada pelo editor).
- `privilegios_divergentes: 23 de 25` e `falhas_m1` com 14 itens (tabela, colunas, contagens, md5, privilégios, histórico…): **é o esperado antes da M1** (os objetos ainda não existem); só os 2 privilégios do RPC de 9 args conferem.
- Dados: patrimônios 11.446 · movimentações 2.162 · inventários 1 · eventos 15 · resultados 0 · itens 0 · documentos 0 · aprovações 0 · selos 0 · dossiês 0.
- ACL padrão no `public` do dono `postgres` é só `postgres=X` (sem `anon/authenticated/service_role`), portanto as funções novas nascem sem execução para os papéis de API e a M1 concede só o necessário. A conferência interna confirma isso antes do commit.

## 4. A M1 permite implantação gradual sem liberar documento falsificado? **Sim — e o que ela não fecha**

Provado localmente (grupo E, com campanha finalizada e dossiê congelado de verdade; chave de **teste**; “atacante” = quem detém a chave de serviço mas **não** a chave privada de assinatura):

| Situação (M1 aplicada) | Resultado |
|---|---|
| Sem chave pública cadastrada, RPC de 11 args | **recusa** `ASSINATURA_CHAVE_INEXISTENTE` (fail-closed) |
| Chave cadastrada; assinatura de **outro par**, assinatura toda zero, malformada, `kid` desconhecido | recusadas (`ASSINATURA_INVALIDA` / `ASSINATURA_AUSENTE` / `ASSINATURA_CHAVE_INEXISTENTE`) |
| PDF/sha256, tamanho, caminho, gerador ou mensagem **alterados depois de assinar**; dossiê diferente do congelado | recusados (`ASSINATURA_INVALIDA` / `DOSSIE_DIVERGENTE`); **nenhum documento criado** |
| `authenticated`/`anon` chamando o RPC de 11 args; `service_role`/`authenticated` lendo a tabela de chaves ou chamando o verificador privado | `42501` (negado) |
| Assinatura válida da chave ativa | aceita (`OFICIAL_SERVIDOR`, `kid` gravado); auditoria `inventario_documento_assinatura` devolve `OK` e a mensagem remontável; repetir é idempotente |
| Alterar `assinatura`/`assinatura_kid` de um documento; apagar/truncar/alterar chave; cadastrar chave que não seja RSA-2048/e=65537; revogar duas vezes | recusados (imutabilidade) |
| Chave **revogada** | nova assinatura recusada (`ASSINATURA_CHAVE_INATIVA`); documento já assinado continua com assinatura `OK` |
| Edge v1 (RPC antigo de 7 args) | **só aceita `CADERNO_EVIDENCIAS`**; `RELATORIO_GERAL` é recusado desde a M27 (nenhum PDF arbitrário entra por ali) |

**O que a M1 sozinha NÃO fecha (limite declarado):** o RPC de **9 args** continua existindo até a M2 (a Edge v2 precisa de uma janela de troca sem indisponibilidade). Quem tem a chave de serviço **pode** registrar um PDF qualquer como
`OFICIAL_SERVIDOR` **sem assinatura** (estado de assinatura `SEM_ASSINATURA`) e a aprovação ainda o aceita — **exatamente a situação que já existe hoje, no estado M27**: a M1 não abre nada novo nem piora.
O fechamento é a **M2** (remove o RPC de 9 args; a aprovação passa a exigir assinatura válida — testado: o mesmo documento sem assinatura passa a ser recusado com `DOCUMENTO_SEM_ASSINATURA`).
Ordem segura: **M1 → chave pública → secrets → Edge v2 → validação → M2**. Enquanto isso, **não finalize nenhuma campanha** (janela da M27 até a Edge v2: não há como registrar relatório aprovável).

## 5. Como foi executado (histórico)

1. *New query* → cole e rode **`M1_verificar.sql`**: deve dar `"estado": "M27"`, `funcoes_que_nao_devem_mudar_alteradas.quantidade: 0`, `documentos: 0`, `resultados: 0` (as falhas/privilégios divergentes são esperadas neste momento, §3).
2. *New query* → copie **o arquivo `M1_aplicar_manual.sql` inteiro** (do `-- ====` inicial até `commit;`), sem editar, e rode. Aceite o aviso de operação destrutiva (há `drop trigger if exists`, `revoke`). Esperado: *Success. No rows returned*.
3. Se der erro: a transação inteira é revertida (a mensagem diz qual guarda/conferência falhou). Se o editor disser “transação abortada”, rode só `rollback;` e me envie a mensagem exata. **Não** rode de novo antes de eu analisar.
4. Rode **`M1_verificar.sql`** de novo e me avise; confiro por leitura.

**Esperado DEPOIS:** `estado: M1`; `falhas_m1: []`; funções 113 · triggers 44 · constraints 157 · colunas 275; `funcoes_m1: batem_m1 11 de 11`; `funcoes_que_nao_devem_mudar_alteradas.quantidade: 0 (34)`;
`privilegios_divergentes.quantidade: 0 (25)`; `catalogo_md5` = `esperado_m1` (colunas `4aa88ecb…`, triggers `eade41e6…`, constraints `8ec329a1…`); `m1`: RLS true, policies 0, privilégios anon/authenticated/service_role **false**, 2 triggers; `colunas_novas: assinatura:bytea,assinatura_kid:text`;
`chaves_publicas.cadastradas: 0`; `documentos_oficiais_sem_assinatura: 0`; `rpc_9_args_ainda_existe_ate_a_m2: true`; `historico_migration_registrado: true`; dados idênticos ao ANTES. `funcoes_com_cr_informativo` > 0 é esperado (CRLF do editor) e **não** é falha.

## 6. Reverter (se necessário)

`supabase/manual/inventario_assinatura_rollback_m1.sql` — usar a versão **LF** (SHA-256 LF `cb5635b2545b0765b29b7de8f85b19f1d2c517a72a0d2737b3af115152801af7`). Pré-condição: M2 **revertida antes** (a M2 está aplicada; o script aborta se o RPC de 9 args não existir). Também exige a Edge Function nova revertida (senão 500). Há documentos oficiais assinados: não reverter sem nova análise. Depois, remover a linha do histórico:
`delete from supabase_migrations.schema_migrations where version = '20261128100000';` (alteração do **histórico**, não de dados patrimoniais). O rollback é não destrutivo: preserva colunas, tabela e **chaves já cadastradas** (imutáveis; para desativar, **revogue**).
O verificador passa a dizer `M27_RESIDUO_M1_REVERTIDA` e o pacote pode ser reaplicado (testado).

## 7. Cadastrar a chave pública RSA (histórico — **já executado** com `edge-2026-1`; serve de referência para uma futura rotação com novo `kid`)

Pré-condição: M1 `estado M1`, `falhas_m1: []`. Arquitetura B′: a chave **privada nunca** entra no banco, no repositório, em log, em chat ou nesta conversa; o banco guarda só a pública.

1. **Gerar** (terminal de confiança, fora do repositório; a ferramenta recusa caminho dentro do repo e não sobrescreve):
   ```powershell
   node supabase\tools\gerar_chave_assinatura.mjs <kid> "$env:USERPROFILE\invtec_chaves\<kid>.pkcs8.b64"
   ```
   `kid` = `^[a-z0-9][a-z0-9._-]{0,39}$` (ex.: `edge-2026-1`, exclusivo deste ambiente). A pasta de destino precisa existir. Ela imprime **apenas**: a impressão digital (SHA-256 do SPKI), o `insert … values ('<kid>', <módulo>::numeric, 65537, '…')` e os nomes dos secrets. Não cole o arquivo da chave privada em lugar nenhum.
2. **Conferir ANTES de inserir** (a linha é imutável e não pode ser apagada): abra `M1_chave_publica_conferir_antes.sql`, troque os 3 marcadores (`COLE_O_KID`, `COLE_O_MODULO_DECIMAL`, `COLE_A_IMPRESSAO_DIGITAL_64_HEX`) pelos valores impressos e rode. Esperado: `"pode_cadastrar": true`, `impressao_digital_confere: true`, `rsa_2048_e65537: true`, `kid_ja_existe: false`.
3. **Cadastrar**: no SQL Editor, rode **exatamente** o `insert` impresso pela ferramenta (como dono do banco; `service_role` não acessa a tabela). O gatilho recusa o que não for RSA-2048 com e=65537.
4. **Conferir DEPOIS**: `M1_chave_publica_conferir_depois.sql` com o `kid` e a impressão digital → `confere: true`, `rsa_2048: true`, `expoente: "65537"`, `ativa: true`, `total_de_chaves_ativas: 1`; e `M1_verificar.sql` → `chaves_publicas.cadastradas: 1`, `falhas_m1: []`.
5. **Secrets da Edge Function** (valor **não** passa por esta conversa): `INVTEC_ASSINATURA_CHAVE_PKCS8` = conteúdo do arquivo (uma linha) e `INVTEC_ASSINATURA_KID` = `<kid>`, no painel do Supabase (Edge Functions → Secrets) ou `supabase secrets set` num terminal de confiança. Depois, **apague** a cópia local da chave privada ou guarde-a num cofre. Rotação = nova linha com novo `kid`; revogação/comprometimento = `update … set revogada_em = now()` (uma vez).
6. A Edge Function v2 e a M2 **só** avançam depois de você confirmar o passo 4 e de eu provar (por leitura) que o `kid` dos secrets é o da chave cadastrada.

## 7A. Roteiro automatizado da chave (3 comandos) — `M1_chave_assinatura.ps1`

**Já executado para `edge-2026-1`.** Pré-requisitos como verificados em 2026-12-02, antes da execução: Node 24; Supabase CLI autenticada com acesso ao projeto `xbqjeztuizydtxliwooe` (a encontrada na máquina é a `3.6.0-beta.6` do cache do `npx`, **não** está no PATH:
`%LOCALAPPDATA%\npm-cache\_npx\<hash>\node_modules\.bin\supabase.cmd` — o roteiro a localiza sozinho ou receba `-Cli <caminho>`); `supabase secrets list` ainda **não** tem `INVTEC_*`; `chaves_publicas.cadastradas: 0`.
Rode no PowerShell, na pasta `supabase\manual\implantacao` (kid padrão `edge-2026-1`; mude com `-Kid`):

```powershell
.\M1_chave_assinatura.ps1 -Etapa Gerar      # 1) gera o par; chave privada só em %USERPROFILE%\invtec_chaves (ACL só sua); confere ANTES (leitura)
.\M1_chave_assinatura.ps1 -Etapa Cadastrar  # 2) pede o kid, faz 1 INSERT da chave PÚBLICA, confere DEPOIS e testa assinatura+verificação
.\M1_chave_assinatura.ps1 -Etapa Secrets    # 3) pede o kid, grava os 2 secrets via --env-file temporário (apagado) e confere o digest
```

Garantias (todas testadas com CLI simulada e PostgreSQL local, 20/20): a privada nunca vai a stdout/stderr/log/argumento de linha de comando/Git; `-Etapa Gerar` recusa kid já existente e não sobrescreve; `Cadastrar` e `Secrets` só escrevem se você **digitar o kid**
e só depois de a conferência ANTES/DEPOIS passar; o script **não usa `--yes`** (se a CLI pedir confirmação, ela pergunta a você); o arquivo `.env` temporário dos secrets é sobrescrito com zeros e removido; a conferência dos secrets compara o digest SHA-256 que a CLI lista com o do valor enviado (o valor nunca é lido de volta).
O teste de assinatura assina uma mensagem de teste com a privada e a verifica com a pública **reconstruída só com o módulo/expoente lidos do banco** (e recusa a mensagem alterada). O verificador SQL do próprio banco pode ser rodado no SQL Editor com o `.teste_banco.sql` gerado na pasta da chave (opcional; é só `SELECT`).
Depois: guarde uma cópia da privada no cofre de senhas (o Supabase não devolve o valor do secret) e só então apague o arquivo local. **Edge Function v2 e M2 não fazem parte deste roteiro.**
Alternativa de entrada privada dos secrets pelo painel: Edge Functions → Secrets → *Add new secret* e cole o conteúdo do arquivo (`Get-Content "$env:USERPROFILE\invtec_chaves\<kid>.pkcs8.b64" | Set-Clipboard`, cole no painel e limpe com `Set-Clipboard -Value ' '`).

## 8. Etapas seguintes (concluídas)

Chave, secrets, Edge Function (versão 3 na plataforma), campanha de homologação e M2 foram concluídos depois deste passo. A chave privada **não** está no repositório;
mantenha a cópia somente em cofre.
