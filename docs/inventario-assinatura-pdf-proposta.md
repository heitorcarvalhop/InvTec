# Inventário — proposta técnica: assinatura do PDF oficial (caso S28)

> **Atualização 2026-12-03:** a solução B′ está **implantada em produção** (M1, M2, Edge Function v3, chave `edge-2026-1`) e homologada para PDF, JSON e TXT.
> Ver `supabase/manual/implantacao/M2_LEIA-ME.md`. O texto abaixo é o registro da proposta.

**Status: B′ IMPLEMENTADA E TESTADA LOCALMENTE (autorizada pelo usuário apenas para o ambiente local).** Migrations
`20261128100000` (M1) e `20261128110000` (M2), `assinatura.ts` e a integração em `index.ts` existem no repositório e passam nas suítes
locais (156 PASS autenticidade, 16 PASS verificador RSA, 25 PASS rollback/idempotência; detalhes e riscos remanescentes em
`docs/inventario-autenticidade-documentos.md`, seção 10). **Nada foi aplicado em produção, publicado ou commitado.** Produção só recebeu
consultas de leitura (catálogo de papéis/privilégios, extensões e lista de Edge Functions). O texto abaixo é a proposta original, mantida
como registro da decisão; onde divergir do código, vale o código (ex.: o segredo é `INVTEC_ASSINATURA_CHAVE_PKCS8` + `INVTEC_ASSINATURA_KID`).

## 0. Veredito
- **HMAC com a chave no Vault NÃO resolve o S28.** Em produção, `service_role` tem `USAGE` no schema `vault` e `SELECT` em
  `vault.decrypted_secrets` e `vault.secrets` (e `EXECUTE` em `vault.create_secret/update_secret`). Quem tem a chave de serviço lê a chave HMAC e
  assina o PDF que quiser. Não há como revogar de forma confiável: os privilégios foram concedidos por `supabase_admin` (o `postgres` não é o
  concedente, então um `REVOKE` não os remove) e a plataforma gerencia esse schema.
- **HMAC com a chave em tabela do schema `private`** (sem grant para `service_role`, que não tem `USAGE` em `private`) **bloqueia** o S28, mas é a
  variante mais fraca: a mesma chave secreta existe no banco (em claro, em backups/dumps, legível por `pg_read_all_data`/ETL) e no ambiente da Edge Function.
- **Assinatura assimétrica (RSA-2048, RSASSA-PKCS1-v1_5/SHA-256), com só a chave pública no banco, resolve o S28 de forma comprovável e sem
  segredo no banco.** Prova de viabilidade (protótipo local, 2026-11-25): o WebCrypto assina e o **PL/pgSQL puro, sem extensão nova**, verifica em ≈ 2 ms; aceita
  a assinatura válida e rejeita mensagem alterada, assinatura adulterada, assinatura de outra chave, assinatura curta e zerada. Recomendo chamá-la de **B′**.
- **Nenhuma** das opções protege contra o dono do banco (`postgres`), contra quem lê os segredos da Edge Function, nem contra quem implanta código na Edge Function.

## 1. Fatos verificados
| Fato | Fonte |
|---|---|
| `service_role`: `USAGE` em `vault`, `SELECT` em `vault.decrypted_secrets`/`vault.secrets`, `EXECUTE` em `vault.create_secret/update_secret`; `anon`/`authenticated` não | consulta read-only em produção |
| Concedente desses privilégios = `supabase_admin`; `postgres` os tem com *grant option* mas não é o concedente | `relacl` em produção |
| `service_role` **não** tem `USAGE` no schema `private` nem `SELECT` em `inventario_documentos` | produção |
| `pgcrypto` (`extensions.hmac`, executável por `service_role`) e `supabase_vault` instalados; `pgsodium` disponível mas **não** instalado (em descontinuação) e não há extensão de verificação RSA/Ed25519 | produção |
| Vault vazio hoje (0 segredos) | produção |
| Só existe **uma** Edge Function no projeto (`inventario-registrar-documento`, v1, a versão antiga) | produção |
| Segredos da Edge Function são do projeto (`Deno.env`), e toda função recebe `SUPABASE_SERVICE_ROLE_KEY`/`SUPABASE_SECRET_KEYS` e `SUPABASE_DB_URL`; a documentação não descreve escopo por função | docs do Supabase |
| `SUPABASE_DB_URL` é uma URL de conexão direta ao Postgres; **a documentação não diz com qual papel** — se for `postgres`, qualquer função implantada já é dona do banco. **Precisa ser verificado em ambiente de teste** | docs; NÃO verificado |
| O verificador RSA em PL/pgSQL funciona (cuidado real encontrado: `trunc(x/256)` com `numeric` grande **arredonda**; usar `(x - mod(x,256))/256`) | protótipo local |

## 2. Respostas aos oito pontos (para B′; notas para HMAC quando difere)

**1. Onde fica a chave e quem a obtém.**
B′: a **chave privada** (RSA-2048, PKCS#8) só existe como segredo da Edge Function (`INVTEC_ASSINATURA_CHAVE_PKCS8`), gerada fora do repositório, do chat e de qualquer
ferramenta de IA, numa máquina de confiança. Obtêm: quem lê os segredos do projeto (dashboard/CLI) e **qualquer função implantada no projeto** (segredos são do projeto). **Não** obtêm: titulares da chave de serviço que só chamam a API/PostgREST (`service_role`, `authenticated`, `anon`),
nem o banco, que guarda só a **chave pública** (`n`, `e`) em `private.inventario_chaves_assinatura`. HMAC/Vault: a chave ficaria legível por `service_role` (falha). HMAC/tabela `private`: a chave existe no banco e na Edge.

**2. Impedir que uma chamada externa com `service_role` produza ou obtenha assinatura válida.** Não há segredo no banco para obter, nem RPC que assine. O RPC de registro
só aceita um registro com assinatura que o banco verifica contra a chave pública; `service_role` sem a chave privada não forja (provado no protótipo: assinatura de outra chave, adulterada,
zerada e mensagem alterada → rejeitadas). A tabela de chaves públicas fica em `private` (sem grant para `service_role`) e só muda por migration.

**3. O que a assinatura cobre.** Mensagem canônica `invtec-doc-sig/v1` com: `inventario_id`, `tipo`, `revisao`, `dossie_sha256`, `resultado_hash`, `texto_sha256` (calculado pelo
**banco**), `pdf_sha256` e `tamanho_bytes` (bytes exatos do PDF), `storage_path` (que o banco exige igual a `{inv}/{tipo}/{sha}.pdf`), `gerador` e `kid`. O banco **remonta a mensagem com o seu
próprio estado** (dossiê, resultado, texto) e com os argumentos, e verifica a assinatura sobre ela. Trocar qualquer um desses campos invalida a assinatura. A assinatura atesta
"este PDF foi gerado a partir do texto T do banco"; **o banco não consegue refazer o desenho do PDF**, então a fidelidade da renderização continua dependendo do código da função.

**4. Verificação sem expor a chave.** Assimétrica: o banco só tem a chave pública; nada a proteger. O verificador é `private.inventario_assinatura_verifica(kid, mensagem, assinatura)`
(RSASSA-PKCS1-v1_5/SHA-256, `numeric` + `sha256()` nativo, sem extensão). Auditores verificam também **offline**, só com a chave pública e a assinatura guardada.

**5. Impedir que a Edge Function vire serviço de assinatura de arquivos arbitrários.** A função **nunca assina bytes recebidos**: para os tipos oficiais o corpo é ignorado, os bytes vêm do gerador alimentado pelo texto do banco,
a mensagem é montada dentro da função com valores lidos do banco, e a assinatura só é usada na chamada de registro (não é devolvida nem exposta). A função exige JWT de ADMIN/GESTOR com `inventario.manage` e passa por
`inventario_pode_registrar_documento` antes de gerar. **Resta:** qualquer outro código implantado no mesmo projeto lê a chave (segredos são do projeto) e pode assinar o que quiser. Hoje há uma só função; a regra operacional é manter o projeto sem outras funções não revisadas.

**6. Rotação, versionamento, idempotência, rollback.**
- *Versionamento:* `kid` na assinatura e na tabela (`kid`, `n`, `e`, `ativa_desde`, `revogada_em`, `comprometida_desde`); formato da mensagem versionado (`v1`).
- *Rotação:* gerar novo par offline → migration insere a chave pública `kid=v2` → definir o segredo `INVTEC_ASSINATURA_CHAVE`/`KID` → implantar. Registro novo só aceita chaves ativas e não revogadas; documentos antigos continuam verificáveis com a chave antiga. Se uma chave vazar: `comprometida_desde` faz os documentos assinados por ela depois dessa data deixarem de ser decidíveis (`DOCUMENTO_ASSINATURA_COMPROMETIDA`) até regerar com a chave nova.
- *Idempotência:* o RSASSA-PKCS1-v1_5 é determinístico e o caminho é endereçado pelo SHA; repetir devolve o documento existente (a assinatura não entra na chave de idempotência).
- *Rollback:* duas migrations. **M1** (não quebra nada): tabela de chaves, colunas `assinatura_kid`/`assinatura`, verificador e RPC novo (11 args). **M2** (enforce): revoga o RPC de 9 args. Implantar a Edge Function entre M1 e M2. O rollback remove função e tabela, **preserva colunas e dados**; reverter M2 reabre o S28 e deve ser dito como tal. O app já tem fail-closed para documento sem natureza.

**7. Riscos que permanecem com a assinatura.**
(a) dono do banco ou quem conecta como `postgres` (se `SUPABASE_DB_URL` for `postgres`, **toda função** o é) pode trocar a chave pública ou o verificador; (b) quem lê os segredos do projeto ou implanta função assina qualquer coisa; (c) bug ou comprometimento do gerador assina PDF errado sem o banco perceber;
(d) a assinatura não prova o que um humano vê, só quem a emitiu; (e) objeto do Storage trocado depois do registro: detectável por recálculo do SHA-256, não impedido; (f) custo/DoS: ≈ 2 ms por verificação, desprezível; (g) segurança da guarda da chave privada (gerada e guardada fora do repositório).

**8. A opção A também seria necessária?** Não para bloquear o S28: B′ sozinha o bloqueia de forma comprovável. A é uma defesa em profundidade com segredo **independente** (credencial de banco só com `EXECUTE` nos RPCs oficiais, sem `EXECUTE` para `service_role`): só vale a pena se vazamentos de um segredo isolado forem plausíveis. Custa uma mudança arquitetural na Edge Function (PostgREST/supabase-js só trocam para `anon/authenticated/service_role`; um papel próprio exige conexão Postgres direta, pooler, e um segredo novo). Ambas as credenciais ficariam no mesmo ambiente da função, então o ganho real é contra vazamentos parciais.

## 3. Comparação objetiva
| | A — papel dedicado | B — HMAC/Vault | B — HMAC/tabela `private` | **B′ — RSA, chave pública no banco** | A + B′ |
|---|---|---|---|---|---|
| Bloqueia o S28 (só `service_role`) | **sim** (`EXECUTE`) | **não** (service_role lê o Vault) | sim | **sim** (criptografia) | sim |
| Segredo no banco | não | **sim, legível** | sim (em claro, dump/backup) | **não** | não |
| Evidência por documento verificável offline | não | só com a chave | só com a chave | **sim** (chave pública) | sim |
| Muda o transporte Edge→banco | **sim** (conexão Postgres direta) | não | não | não | sim |
| Cobre PDF com bytes exatos/campanha/dossiê/revisão | não | sim | sim | **sim** | sim |
| Resiste a dono do banco / leitor de segredos da Edge | não | não | não | não | não |
| Prova em teste local | `has_function_privilege` + S28→`42501` | demonstra a **falha** | S28→recusa | S28→recusa + assinaturas forjadas/repetidas | ambas |
| Custo/complexidade | média | baixa | média | média (SQL do verificador + gestão de chave) | alta |

**Recomendação:** B′ sozinha (bloqueia o S28, sem segredo no banco, sem mudar o transporte). A só se houver motivo concreto para uma segunda credencial.

## 4. O que provaria o bloqueio do S28 (testes a escrever se você autorizar)
`service_role` tentando registrar PDF arbitrário: (a) sem assinatura; (b) assinado por chave do atacante; (c) assinatura válida de **outros** bytes; (d) assinatura de outra campanha/revisão/dossiê/tipo (replay); (e) `kid` revogado/inexistente; (f) ler/inserir/alterar a tabela de chaves → `42501`; (g) verificador chamado direto → `42501`;
(h) o fluxo legítimo continua aprovável; idempotência, rotação e rollback testados; mais o teste de **demonstração da falha** do HMAC/Vault (concede ao papel de teste o mesmo `SELECT` de produção e mostra a forja).

## 5. Pendências que só um ambiente de teste do Supabase resolve
(1) com qual papel `SUPABASE_DB_URL` conecta; (2) se os segredos são realmente visíveis a todas as funções; (3) o verificador PL/pgSQL no Postgres gerenciado (testado só em Postgres local) e o WebCrypto do Deno assinando o PKCS#8; (4) como a plataforma reage a `REVOKE` no `vault` (não recomendado depender disso).
