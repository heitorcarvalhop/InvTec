# InvTec — Runbook de implantação do Inventário (26 → 27 → M1 → chave/Edge → validação → M2)

> **Atualização 2026-12-03: o plano deste runbook foi EXECUTADO.** M26, M27, M1 e M2 aplicadas e verificadas, chave `edge-2026-1` e secrets configurados,
> Edge Function v3 ACTIVE, homologação documental concluída. Estado e ressalvas: `implantacao/M2_LEIA-ME.md`.
> **Tudo o que segue é o registro do planejamento anterior à execução** (bloqueios, veredito e "nada foi executado" são históricos). Os bloqueios de
> backup (plano Free) e de ambiente de teste não foram eliminados.

**Estado: PREPARADO PARA REVISÃO. NADA FOI EXECUTADO EM PRODUÇÃO.** Nenhuma migration aplicada, nenhuma Edge Function publicada,
nenhum segredo cadastrado, nenhuma chave de produção gerada, campanha `TESTE-GETEC-2026-01` intocada. Sem `git add/commit/push`, sem branch.
Dados de produção coletados **somente por leitura** em 2026-12-01 (projeto `xbqjeztuizydtxliwooe`, PostgreSQL 17.11, sa-east-1).
Este documento não autoriza nada: cada etapa de escrita exige autorização expressa, por etapa (§9).

Arquivos do pacote: migrations `20261126100000`, `20261127100000`, `20261128100000` (M1), `20261128110000` (M2); rollbacks em
`supabase/manual/` (`inventario_integridade_resultado_rollback.sql`, `inventario_autenticidade_rollback.sql`,
`inventario_assinatura_rollback_m1.sql`, `inventario_assinatura_rollback_m2.sql`); verificação de estado
`supabase/manual/inventario_implantacao_checks.sql` (um único SELECT); Edge v1 para rollback
`supabase/manual/inventario_edge_v1_rollback/index.ts`; gerador de chave `supabase/tools/gerar_chave_assinatura.mjs`.

---

## 1. Veredito

**Os arquivos estão prontos; a implantação NÃO está liberada.** Bloqueios (nenhum é de código):

| # | Bloqueio | Situação verificada |
|---|---|---|
| B1 | **Backup recuperável** | A organização está no **plano Free** (`get_organization`: `plan: free`). A documentação da plataforma só dá backup diário a Pro/Team/Enterprise e PITR a pagos; para Free recomenda `supabase db dump` e cópia externa. **Não existe backup da plataforma para restaurar.** Nesta máquina não há `pg_dump`, `pg_restore`, `psql`, `supabase`, `docker` nem `deno` no PATH. O backup precisa ser criado e **provado restaurável** (§4, G1) antes de qualquer escrita. |
| B2 | **Ambiente de teste real** | Não existe. Branching exige plano Pro (Free não tem). Sem ele, CPU/memória reais da Edge, Storage real, JWT real e o verificador RSA em PL/pgSQL no Postgres gerenciado **continuam sem prova** (§4, G2). |
| B3 | **Chave privada de produção** | Não gerada (de propósito). Precisa de custodiante, máquina de confiança e cofre (§4, G3). |
| B4 | **Versões dos apps instalados** | Não deduzíveis do repositório (um único commit contém o módulo). Precisam ser inventariadas (§4, G4). |
| B5 | **Autorização, janela e congelamento** | Pendentes (§9). |

## 2. Pacote exato a aplicar (manifesto) e fim de linha

Produção guarda todos os corpos de função **sem CR** (verificado: `pg_get_functiondef` sem `\r` nas 9 funções-base). No repositório,
**`20261128100000` (M1) e `inventario_autenticidade_rollback.sql` estão em CRLF** (513 e 289 CR); os demais estão em LF. Aplicar CRLF embutiria CR nos corpos das
funções e os `md5` esperados (e os de restauração do rollback) não bateriam. **Aplique somente a versão LF**, com estes SHA-256 (CR removido; BOM não existe):

| Arquivo | SHA-256 (LF) |
|---|---|
| `20261126100000_add_inventario_integridade_resultado.sql` | `355282c33b337f051478800454778ec5cc0e192b1652a5bf47f28cc5e5d08367` |
| `20261127100000_add_inventario_autenticidade_documentos.sql` | `d966e0ecfa72a0fea2575b3b4925efa8765e6625ad14c1aa64743dbbd14f4cdf` |
| `20261128100000_add_inventario_assinatura_chaves.sql` | `a44602daff415ce4ece78256163d22957e2556b3ca252e8a7783dfa0842d746d` |
| `20261128110000_enforce_inventario_assinatura_documentos.sql` | `ab7b132d8435cc22d43a012b6d9c83a6de3fe52e251cb260a98ef959af013604` |
| `inventario_integridade_resultado_rollback.sql` | `39294aad9b355a3237d861bbc85589e5d1da16780cc4bb46388c877d28d6f639` |
| `inventario_autenticidade_rollback.sql` | `a14b1f85cc061e3fe01a758f3e8ec2ec6f3bd020f2cea49c92a285ae34dd547f` |
| `inventario_assinatura_rollback_m1.sql` | `cb5635b2545b0765b29b7de8f85b19f1d2c517a72a0d2737b3af115152801af7` |
| `inventario_assinatura_rollback_m2.sql` | `95a492762c2dbfa61864d79a5a126a6147a76810f90191e0cade58fd128ab69b` |

Edge Function nova (arquivos exatamente como estão no repositório; `index.ts` tem CR, irrelevante em TypeScript). Registre-os antes do deploy e compare com o conteúdo publicado depois:

| Arquivo | SHA-256 |
|---|---|
| `assinatura.ts` | `4ee565328a53a4af98aeeb61d87f1a8ca609b0e17641cac3d0b1780f16146f7f` |
| `fonte_roboto.ts` | `a1b67b3f3c5345821686f1dbd9f6c2e36d4d744ebee5481df54729bbed04c748` |
| `index.ts` | `f584d52e7cf2a1108683cf05e10c10938900a470c252c02d4eb4c71dee606c9b` |
| `pdf_oficial.ts` | `fd6d929cc2a8f01a942af2b56a09b52eaec9d3e29eaee2913de6bc06f3798b21` |
| `ttf.ts` | `64a2384a64cbd6c03b4048de4087452f26c0a99b573e399e14a3137fbcf0d70d` |

Gerar as cópias LF (PowerShell; reproduz exatamente os hashes acima — verificado em 2026-12-01):

```powershell
$repo=(Resolve-Path .\supabase).Path; $dst="$env:USERPROFILE\invtec_deploy_lf"; New-Item -ItemType Directory -Force $dst | Out-Null
$u8=New-Object System.Text.UTF8Encoding($false)
foreach($f in 'migrations\20261126100000_add_inventario_integridade_resultado.sql','migrations\20261127100000_add_inventario_autenticidade_documentos.sql','migrations\20261128100000_add_inventario_assinatura_chaves.sql','migrations\20261128110000_enforce_inventario_assinatura_documentos.sql','manual\inventario_integridade_resultado_rollback.sql','manual\inventario_autenticidade_rollback.sql','manual\inventario_assinatura_rollback_m1.sql','manual\inventario_assinatura_rollback_m2.sql'){
  [IO.File]::WriteAllText("$dst\$(Split-Path $f -Leaf)", ([IO.File]::ReadAllText("$repo\$f",$u8) -replace "`r",''), $u8) }
Get-FileHash "$dst\*.sql" -Algorithm SHA256 | % { '{0}  {1}' -f $_.Hash.ToLower(),(Split-Path $_.Path -Leaf) }
```

**Histórico de migrations.** Produção registra as 11 migrations de inventário com versões `202611181…` e o Dashboard como `20261201162454`; o repositório usa `20261117…20261125` e `20261201100000`.
**Não usar `supabase db push` nem `migration repair`**: o `push` tentaria reaplicar as 11 anteriores. Aplicar cada arquivo isolado (SQL Editor ou `apply_migration`); as 4 novas
entrarão no histórico com a versão do dia da aplicação — divergência de nome apenas cosmética.

**Cabeçalho obrigatório de cada aplicação** (colar antes do conteúdo LF do arquivo, no mesmo envio, para que `SET LOCAL` valha dentro da transação implícita do envio único):

```sql
set local lock_timeout = '3s';
set local statement_timeout = '60s';
do $$ begin if current_setting('lock_timeout') <> '3s' then raise exception 'lock_timeout NAO aplicado: abortar'; end if; end $$;
```

(Em produção o papel `postgres` tem `lock_timeout = 0` e `statement_timeout = 2min` — sem o cabeçalho, uma transação ociosa concorrente faria a migration esperar indefinidamente e **enfileirar todo leitor novo atrás dela**, ver §3.)

## 3. A afirmação "janela de indisponibilidade praticamente nula": revisada e demonstrada

A frase anterior era uma inferência (tabelas vazias + DDL aditivo). Foi **medida** em PostgreSQL 17 descartável com o esquema idêntico ao de produção atual (migrations até 20261125 + Dashboard; `inventario_implantacao_checks.sql` dá o mesmo estado local e em produção: 78 funções, 31 gatilhos, mesmos md5). Tabelas vazias como em produção (0 resultados, 0 itens, 0 documentos).

**Bloqueios fortes retidos até o COMMIT e duração `BEGIN → arquivo → COMMIT` (5 rodadas, base recriada a cada uma):**

| Migration | Tabelas **já existentes** com bloqueio forte | Leitura concorrente durante a transação | Duração (5 rodadas) |
|---|---|---|---|
| 26 | `inventario_resultados`, `inventario_resultado_itens`: `ShareRowExclusive` (bloqueia **escrita**, não leitura) | livre (1–2 ms) em todas as tabelas | 21,4–23,1 ms |
| 27 | `inventario_documentos`: **`AccessExclusive`** (ALTER TABLE); `inventario_resultados`: `ShareRowExclusive` | **`inventario_documentos` bloqueada** (`55P03` após 1 s no teste); demais livres | 12,9–13,9 ms |
| M1 | `inventario_documentos`: **`AccessExclusive`** | **`inventario_documentos` bloqueada**; demais livres | 7,9–8,8 ms |
| M2 | `inventario_documentos`: **`AccessExclusive`** (constraint `NOT VALID`) | **`inventario_documentos` bloqueada**; demais livres | 1,2–1,3 ms |

`patrimonios`, `movimentacoes`, `inventarios`, `profiles` e demais tabelas do app **nunca** foram bloqueadas (a DDL não as toca; não há referência a elas nem ao Dashboard nas 4 migrations). Os arquivos não têm `begin/commit`: o envio único é uma transação.

**Risco real = fila de bloqueio, não a duração.** Demonstrado: com uma transação ociosa segurando `AccessShare` em `inventario_documentos`:
- **sem `lock_timeout`**: a migration espera e um leitor **novo** fica bloqueado atrás dela (observado: bloqueado 2 s até o timeout do leitor; migration concluiu só em 3,3 s ao liberar o segurador);
- **com `lock_timeout = 1,5 s`**: a migration **aborta limpa** (`55P03`, nada aplicado) em 1,51 s e o leitor seguinte fica livre (2 ms).

Estado de produção na coleta: 7 conexões `authenticator` ociosas, transação mais antiga 0 s, 0 bloqueios exclusivos em tabelas `inventario*`, 0 transações preparadas, 0 slots de replicação; `authenticator` tem `lock_timeout = 8 s` e `statement_timeout = 8 s` (requisição da API bloqueada por DDL **falha em 8 s**, não pendura), `authenticated` 8 s, `anon` 3 s.

**Afirmação corrigida (o que está e o que não está demonstrado):**
- **Demonstrado (local):** cada migration retém bloqueio de **≤ ~25 ms** com dados vazios; só `inventario_documentos` (hoje 0 linhas, sem uso concorrente) bloqueia **leitura**; nada do restante do app é afetado; com o cabeçalho do §2 o pior caso é **abortar sem efeito**.
- **Não demonstrado:** latência de rede/pooler do Postgres gerenciado (some-se o RTT ao envio único), carga concorrente no instante da aplicação, comportamento do SQL Editor/`apply_migration` quanto à transação (o cabeçalho com `DO` falha se `SET LOCAL` não valer — é a trava), e efeito sobre Realtime (a publicação `supabase_realtime` hoje inclui `inventario_bloqueios`, `_divergencias`, `_encontrados`, `_sessoes`, `inventarios`; **nenhuma** das 4 migrations a altera nem toca essas tabelas).
- **A indisponibilidade que existe é funcional, não de banco:** entre M27 e a Edge v2 **não há como registrar documento aprovável** (§5). Ela é projetada, curta e controlada — **não zero**.

## 4. Portões obrigatórios (nada de escrita antes de todos)

**G1 — Backup recuperável (B1).** Critério de aceite: dump lógico completo (schemas `public`, `private`, `storage` metadados, `auth`) com SHA-256 registrado **e restaurado com sucesso num banco descartável**, com contagens conferidas.
1. Opções (decisão do usuário, §9): (a) instalar PostgreSQL 17 client tools (`pg_dump` 17) — **instalação precisa de autorização**; (b) `supabase db dump` (CLI + Docker, também a instalar); (c) migrar o plano para Pro (backup diário de 7 dias; PITR é add-on pago). Dump a cargo do usuário com a senha do banco no próprio terminal (a senha **não** passa por este chat).
2. Exemplo (`pg_dump` 17; senha em `PGPASSWORD`, string da conexão direta ou pooler do painel):
   ```powershell
   # no terminal do usuário: defina $env:PGPASSWORD com a senha do banco (nunca neste chat); o dump contém dados de auth — guardar cifrado
   pg_dump --format=custom --no-owner --no-privileges --schema=public --schema=private --schema=auth --schema=storage --file=invtec_pre_inventario.dump "<conexão>"
   Get-FileHash invtec_pre_inventario.dump -Algorithm SHA256
   pg_restore --list invtec_pre_inventario.dump | Select-String 'TABLE DATA .* (patrimonios|movimentacoes|inventarios|inventario_eventos)'
   ```
3. Prova de restauração: restaurar em PostgreSQL 17 descartável e conferir **11.446** `patrimonios`, **2.162** `movimentacoes`, **1** `inventarios`, **15** `inventario_eventos`, os 9 md5 de funções-base (§6, P1) — e guardar o arquivo fora da máquina de trabalho. O dump **não inclui objetos do Storage** (só metadados); os buckets `inventario-*` têm **0 objetos** hoje (conferido).
4. Validade: dump tirado ≤ 30 min antes de P2. Restaurar um dump **perde escritas posteriores** (cadastro de bens editado depois) — é último recurso; o caminho normal de reversão são os scripts do §7, testados.

**G2 — Ambiente de teste real (B2)** — exigido para declarar **homologação**; sem ele só se pode dizer "aplicado em produção sem prova prévia dos itens abaixo".
- Alternativas: (A) **segundo projeto Supabase Free** de homologação (a organização tem 1 projeto; confirmar no painel o limite de projetos ativos do Free — **criar exige autorização**, custo zero); (B) branching (exige Pro); (C) **rejeitada:** testar com outro slug no projeto de produção (compartilha `service_role`, banco e Storage reais; cria registros imutáveis).
- Em A: aplicar os mesmos arquivos LF (26 → 27 → M1), **chave de TESTE própria** (kid distinto; a de produção nunca entra aqui), mesmos secrets, Edge v2, buckets/policies iguais aos de produção.
- Testes e critérios (cada um: PASS/FAIL objetivo):

| Item | Teste | PASS |
|---|---|---|
| CPU/memória/tempo reais da Edge | campanhas sintéticas de **50, ~1.400 (≈ GETEC real, 1.372) e 11.450** itens; 3 execuções por tamanho × 4 tipos (PDF, JSON, TXT, caderno); logs da função (`query_logs`: `execution_time_ms`, status) | 0 respostas `546`/`502`/`504`/5xx; `confirmado=true`; 2ª chamada idêntica `repetida=true`; limites documentados: **256 MB, 2 s de CPU por requisição, 150 s de relógio (Free)** — o painel não expõe pico de memória por requisição, então o critério é **não ser encerrada pela plataforma** em 11.450 itens + registrar tempos. Local (Deno 2.9.8, **não** é o limite hospedado): PDF 11.450 ≈ 0,44 s CPU / 154 MB RSS |
| Tempo das RPCs de texto | `inventario_documento_json_oficial` / `_texto_oficial` com 11.450 itens como `service_role` | < 4 s (limite de 8 s do papel `authenticator`/`authenticated`); sem `57014` |
| Verificador RSA em PL/pgSQL no Postgres gerenciado | RPC de 11 args com assinatura válida | aceita; ≤ 200 ms; local ≈ 2 ms |
| S28 fechado no gerenciado | `service_role` real chamando `registrar_documento_oficial_inventario` (11 args) com: sem assinatura; chave de atacante; bytes alterados; replay de outra revisão | **todas recusadas**, 0 linhas gravadas |
| JWT e `verify_jwt` | sem token; token inválido/expirado; chave `anon` como bearer; OPERADOR; GESTOR/ADMIN | 401; 401; 401/403; 403; 200. Confirmar que `SUPABASE_URL`, `SUPABASE_ANON_KEY` e `SUPABASE_SERVICE_ROLE_KEY` **são injetadas** (as chaves legadas `anon` e a `sb_publishable` estão ativas em produção; a função recusa com 500 "mal configurada" se faltar alguma) |
| Storage e políticas | `authenticated` tentando `upload`/`update`/`remove` em `inventario-documentos`; `anon` | **negado** (só existe a policy `select`); download com SHA conferido; MIME `pdf/json/plain` aceito (bucket permite `pdf, json, text/plain, csv`; limite 200 MB ≥ 150 MB da função) |
| Permissões/RLS | `inventario_implantacao_checks.sql` + chamadas reais com papéis | `private` sem `USAGE` para `service_role`; chaves sem `SELECT` para ninguém; `verificar` só `authenticated` |

**G3 — Chave privada RSA (B3).** Regras (não negociáveis):
1. Gerada **fora do repositório, fora deste chat e de qualquer ferramenta de IA**, numa máquina de confiança do custodiante: `node supabase/tools/gerar_chave_assinatura.mjs <kid> <arquivo-fora-do-repo>` (recusa caminho dentro do repo, não sobrescreve, não imprime a chave privada; imprime só o SQL da chave **pública**, a impressão digital SPKI e os nomes dos secrets). `kid` sugerido: `inv-doc-2026-1` (minúsculas, até 40 caracteres).
2. Custódia: o arquivo (PKCS#8 base64, uma linha) em cofre/gerenciador institucional com **2 cópias cifradas em locais distintos e 2 responsáveis**; nunca em e-mail, chat, ticket, CI, repositório, nem no banco. Perda da chave ⇒ gerar novo `kid`, inserir a pública, trocar os secrets (documentos antigos continuam verificáveis).
3. O segredo entra na Edge **pelo painel ou `supabase secrets set` no terminal do custodiante**. **Não usar a ferramenta MCP `create_edge_function_secret`** (passaria a chave pela cadeia de IA). Secrets: `INVTEC_ASSINATURA_CHAVE_PKCS8` (≈ 1,6 KB; limite 48 KiB) e `INVTEC_ASSINATURA_KID`.
4. Conferência: SHA-256 do SPKI impresso pelo gerador ↔ `md5(modulo::text)` da linha inserida ↔ prova funcional (assinatura emitida pela Edge aceita pelo banco, G2/P8).
5. Comprometimento: `update private.inventario_chaves_assinatura set comprometida_desde = now() where kid = '…'` (uma vez) ⇒ documentos assinados depois ficam não decidíveis (`DOCUMENTO_ASSINATURA_COMPROMETIDA`) até regerar com chave nova. Risco residual declarado: quem lê os secrets do projeto ou implanta função assina qualquer coisa — manter **uma única função** no projeto.

**G4 — Apps instalados (B4).** Inventariar: versão/build do MSIX (`GETEC.InvTec`, hoje 1.5.0.0 na máquina de teste), de cada instalação Windows (ZIP/MSIX) e de cada Android (o aparelho de teste tem build **assinada com chave debug**; a build release não atualiza por cima — memória do projeto). Build correta a distribuir: `invtec-1.5.0+17-windows-release-portable.zip` (SHA-256 `26DBB4A0…758E`, já com as correções de CSV/PDF local) e APK equivalente. Os apps do repositório (1.5.0+17) falham **fechado** em qualquer estado do servidor (§5), então podem ser distribuídos **depois** de P7.

**G5 — Janela e congelamento.** Janela combinada com o coordenador; durante ela ninguém finaliza, aprova, devolve nem registra documento (leituras e o app de patrimônio seguem normais). Minutos antes: P1 comprova ausência de transações longas.

**G6 — Linha de base** (P1). **G7 — Autorização por etapa** (§9).

## 5. Compatibilidade e janela de incompatibilidade (por estado do servidor)

Clientes: **C0** = app anterior ao módulo de autenticidade (envia os bytes do arquivo local; não conhece `natureza`) — *comportamento inferido do contrato da Edge v1, **não verificado** contra a build instalada*; **C1** = repositório 1.5.0+17 (`registrarDocumentoOficial` com corpo vazio para PDF/JSON/TXT oficiais; caderno com bytes; exige `natureza`; usa a verificação de integridade).

| Estado | Banco | Edge | C0 | C1 |
|---|---|---|---|---|
| **E0 (hoje)** | base | v1 | funciona (aprova qualquer relatório — o S28 aberto) | registro oficial falha com 422 "Arquivo vazio" (v1 valida o corpo); indicador "indisponível"; registrar/aprovar/devolver bloqueados (fail-closed) |
| E1 após 26 | + integridade | v1 | igual; decisões passam a recusar resultado comprometido | indicador funciona; registro oficial ainda 422 |
| **E2 após 27** | + dossiê/natureza | v1 | **v1 registra via RPC de 7 args ⇒ documento `NAO_CERTIFICADO` ⇒ não aprovável** | idem E1 |
| E3 após M1 | + assinatura (9 e 11 args coexistem) | v1 | igual E2 | igual E2 |
| E4 chave + secrets | = E3 | v1 | = E3 | = E3 |
| **E5 Edge v2** | = E3 | v2 | funciona: o servidor **ignora o corpo**, gera e assina o oficial (o arquivo local do C0 ≠ o oficial; não verificado se a tela do C0 compara hashes) | funciona de ponta a ponta |
| E6 após M2 | RPC de 9 args removida | v2 | = E5 | = E5 |

Falhas encadeadas, todas **fechadas**: Edge v2 sem M27 ⇒ RPC `inventario_dossie_oficial` ausente ⇒ erro; sem M1 ⇒ RPC de 11 args ausente; sem secrets ⇒ **500 `ASSINATURA_NAO_CONFIGURADA` antes de qualquer trabalho**; o caderno (`NAO_CERTIFICADO`) continua passando pela RPC de 7 args. Nenhum cliente chama as RPCs oficiais diretamente (só `functions.invoke`; conferido por busca em `lib/`), por isso M2 não tem consumidor.

**Janela de incompatibilidade = de P3 (M27) até P7 (Edge v2)**: sem registro de documento aprovável. Meta ≤ 30 min com tudo preparado (as migrations levam < 0,1 s; o tempo é humano: chave pública, secrets, deploy, conferências); **limite duro 60 min**: estourou ⇒ reverter M1 e M27 (§7) para voltar ao E0, ou manter E2 se o congelamento estiver comunicado e a pendência for horas. Nesta janela o dano máximo é "não consigo registrar relatório" — não há perda de dado (0 resultados/documentos).
Ordem de publicação: **banco → Edge → apps** (migrations antes do app; no rollback, apps antes do banco).

## 6. Sequência de execução (cada linha exige autorização própria)

Legenda: **Cont.** = critério para continuar; **Parar** = interromper e manter o estado (nada de rollback automático); **Rev.** = reverter.
Todos os valores esperados vêm de calibração local (aplicar → verificar → rollback, 2026-12-01); a base de produção bate 1:1 com a local em todas as chaves exceto `md5.finalizar_inventario` local (artefato de CRLF do arquivo local; **produção = `4e953f09…6b02` e não muda em nenhum passo**).

| Passo | Ação | Pré-condição | Esperado (`inventario_implantacao_checks.sql`, **diferença** em relação ao passo anterior) |
|---|---|---|---|
| **P0** | G1–G5 cumpridos; cópias LF + SHA conferidas; Edge v1 preservada: comparar `get_edge_function` (v1, `ezbr_sha256` `18621600d0e17f2839ba8267a0327d05b2f5c9b524aa6d6e46b89d6fd75fb0e9`) com `inventario_edge_v1_rollback/index.ts` | autorização do usuário | — |
| **P1** | **Linha de base (leitura):** executar o checks; `pg_stat_activity` (nenhuma transação > 60 s, nenhum `idle in transaction`), ausência de locks em `inventario*`; baseline do Dashboard (§8) | P0 | **Estado base de produção (coletado em 2026-12-01):** funções 78, gatilhos 31; `patrimonios` 11.446, `movimentacoes` 2.162, `inventarios` 1, `eventos` 15, `resultados` 0, `documentos` 0; todos `m26/m27/m1_*` = false; md5 completos na tabela **6.1**. **Qualquer diferença ⇒ Parar.** |
| **P2** | Aplicar **M26** (cabeçalho §2 + arquivo LF) | P1 limpo; backup G1 ≤ 30 min | funções 78→**87**; gatilhos 31→**37**; md5 de `decidivel`, `pode_registrar`, `registrar_7args` mudam para os valores da tabela 6.1 (coluna M26); `m26_selos_tabela`/`m26_fn_verificar` true; `verificar_authenticated` true, `verificar_anon` false; RLS `inventario_resultado_selos=true`. Fumaça somente leitura: `inventario_verificar_integridade_resultado` na campanha real ⇒ `P0002` (sem resultado). **Nada mais muda** (finalizar/aprovar/devolver/confirmar, contagens, Dashboard idênticos) |
| **P3** | Aplicar **M27** — *abre a janela de incompatibilidade* | P2 conferido | funções 87→**103**; gatilhos 37→**42**; md5 de `decidivel`, `pode_registrar`, `documento_protege`, `versoes`, `registrar_7args` = coluna M27; colunas `dossie_sha256,natureza,texto_sha256`; constraints `natureza` e `oficial` **validadas**; `m27_*` true; `rpc9_service_role` true; RLS inclui `inventario_dossies=true` |
| **P4** | Aplicar **M1** | P3 conferido | funções 103→**113**; gatilhos 42→**44**; `documento_protege` = coluna M1; colunas + `assinatura,assinatura_kid`; `m1_*` true; `rpc11_service_role` true, `rpc11_anon`/`rpc11_authenticated` false; `chaves_service_role_select`/`chaves_authenticated_select` false; `chaves_cadastradas` 0; RLS `inventario_chaves_assinatura=true` |
| **P5** | Inserir a **chave pública** como dono do banco (SQL impresso pelo gerador; **sem segredo**) | P4 conferido; G3 | `chaves_cadastradas` 0→**1**; `md5(modulo::text)` = o calculado do `n` impresso; `kid` correto; nenhuma outra diferença |
| **P6** | Cadastrar os 2 **secrets** (custodiante, terminal/painel) | P5 | `supabase secrets list`: os 2 nomes presentes (digest apenas); **valor nunca lido nem repassado** |
| **P7** | Publicar **Edge v2** (6 arquivos do §2; `verify_jwt` ligado) — *encerra a janela* | P6; hashes conferidos | `list_edge_functions`: versão **2**, `ACTIVE`, `verify_jwt: true`; arquivos do deploy = SHA do manifesto. Sem token ⇒ **401**; token inválido ⇒ **401**. Logs sem 5xx. **Não** invocar com usuário real na campanha real |
| **P8** | **Validação sem tocar na campanha real:** (a) checks completo = P5; (b) negativos sem escrita dentro de `begin … rollback` como `service_role`: RPC de 11 args **sem** assinatura, com assinatura inválida e com `kid` inexistente ⇒ recusadas (`0 linhas`); (c) permissões do §4/G2; (d) Dashboard §8. **Prova positiva (assinar e registrar de verdade) só existe em G2**; em produção ela exigiria campanha de teste nova (registros **imutáveis**, só removíveis com `inventario_rollback.sql`, que apaga todo o inventário) ⇒ **decisão do usuário (§9)** | P7 | 0 linhas novas em `inventario_documentos`; sem diferença no checks |
| **P9** | Observação (sugerido ≥ 24 h ou até o primeiro uso real): logs de API/Postgres/Edge sem 5xx/`42501` inesperado; ninguém usa fluxo C0 não atualizado | P8 | **Cont.** só se 0 erros inesperados |
| **P10** | Aplicar **M2** | P9 + autorização expressa separada | funções 113→**112**; `rpc9_service_role` null; `decidivel` = coluna M2; constraint `inventario_documentos_assinatura=NOT VALID` (esperado: nasce `NOT VALID`); gatilhos 44; resto idêntico. Repetir negativos de P8 |
| **P11** | Fechamento | P10 | checks final guardado; dump pré-implantação arquivado; chave privada **apagada da máquina de geração** (cópias só no cofre); registro de versões/horários/hashes |

**6.1 — `md5(pg_get_functiondef)` esperados** (chave `md5.*` do checks; só valem para os arquivos **LF** do §2). Linhas fora das 5 primeiras **nunca mudam**:

| Função | Base (produção hoje) | Após M26 | Após M27 | Após M1 | Após M2 |
|---|---|---|---|---|---|
| `decidivel` | `906f4933f505c115808cf22f6ad5433c` | `f45e6261243664ce2ada213c2103be8c` | `8bec6f63147ef4e369a33f57caf7af6d` | = M27 | `10d5a508f07804af2dc3d35523f56001` |
| `pode_registrar` | `0012692789f299742b59b7fdfa2caf9c` | `76d2305d01779dfae92d57f781b6114f` | `f5033263fdb7131513ff2b575389809c` | = M27 | = M27 |
| `registrar_documento_7args` | `65cca0b5394f4c562d76a2d739c16ac9` | `b3b37a66c2b23d8ef332cb71324c0777` | `fc221862f437cec865eb95424cfcc4d0` | = M27 | = M27 |
| `documento_protege` | `b2f07e4a7ca1f2fdab633593bc3084ac` | = base | `cdd0da20ad64cc57fc6733f49e96feb4` | `83ed5be3be518e64b88588031084f4c8` | = M1 |
| `versoes_documentais` | `c9030f9a94dad72007e50b0248746983` | = base | `189b32baf938c0872c6eb77f8cb9a4bc` | = M27 | = M27 |
| `finalizar_inventario` | `4e953f093eb9648bb06980da82606b02` | **idêntico** | idêntico | idêntico | idêntico |
| `aprovar_inventario` | `ef9b88906f26989e10ae1f080c783ee4` | idêntico | idêntico | idêntico | idêntico |
| `devolver_inventario` | `a7aff28a57f23b6a1e895c5f32f10c92` | idêntico | idêntico | idêntico | idêntico |
| `confirmar_integridade_documento` | `0444e6e22900d0168371d33562a9a482` | idêntico | idêntico | idêntico | idêntico |
| `dashboard_distribuicoes` (md5 da definição) | `09587be30f247fcafff290fc4b87754b` | idêntico | idêntico | idêntico | idêntico |

**Critérios globais.**
- **Continuar** só se o JSON do checks for **exatamente** o esperado (diferença idêntica à tabela, nada além) e sem erros novos nos logs.
- **Parar (manter o estado, investigar):** erro `55P03` (reexecutar até 3 vezes, 30 s entre elas; o estado não muda porque o envio é uma transação); `pg_stat_activity` com transação longa; qualquer md5/contagem fora do esperado; falha de verificação de hash dos arquivos.
- **Reverter o passo (§7):** diferença em objeto **fora** do módulo (`finalizar`, `aprovar`, `devolver`, `confirmar`, `patrimonios`, `movimentacoes`, Dashboard); Edge v2 devolve 5xx nos testes de P7/P8; `chaves_cadastradas` ≠ 1 após P5 por erro de chave; janela > 60 min.
- **Nunca** executar M2 antes de P8/P9 aprovados e autorização expressa; nunca finalizar/aprovar/registrar na campanha `TESTE-GETEC-2026-01`.

## 7. Rollback por etapa — e o que acontece com documentos já emitidos

Ordem inversa e obrigatória: **apps → Edge → M2 → M1 → 27 → 26**. Cada script é transacional (`begin/commit`), **não destrutivo** (nenhum `DELETE`/`TRUNCATE`; documentos têm gatilho que impede `DELETE`), e foi **executado localmente em cadeia em 2026-12-01 (M2rb → M1rb → 27rb → 26rb a partir do estado final)** retornando os 5 md5 de funções alteradas aos valores de produção da tabela 6.1 (`906f4933…`, `00126927…`, `65cca0b5…`, `b2f07e4a…`, `c9030f9a…`). Reaplicar depois do rollback é suportado (reexecutável).

| Reverter | Script (LF) | Pré-condição | Consequência para documentos **já emitidos** e para o sistema |
|---|---|---|---|
| Edge v2 | republicar `inventario_edge_v1_rollback/index.ts` (v1, `verify_jwt` ligado) | — | documentos oficiais já registrados e seus objetos no Storage permanecem; o v1 volta a registrar via RPC de 7 args (`NAO_CERTIFICADO`) |
| M2 | `inventario_assinatura_rollback_m2.sql` | — | **reabre o S28** (quem tem só `service_role` registra PDF qualquer como oficial). Documentos assinados continuam íntegros e aprováveis; a constraint de assinatura some; aprovação deixa de re-verificar assinatura |
| M1 | `inventario_assinatura_rollback_m1.sql` | **M2 revertida antes** (aborta se não) **e Edge v2 revertida** (senão 500) | remove RPC de 11 args, verificador e leitura de auditoria; **colunas `assinatura`/`assinatura_kid`, linhas e chaves públicas permanecem** (inertes); documentos assinados deixam de ser verificáveis **pelo banco** (um auditor ainda os verifica offline com a chave pública) |
| 27 | `inventario_autenticidade_rollback.sql` | M1 revertida antes; **apps C1 revertidos** | a aprovação volta a aceitar **qualquer** relatório registrado (S28/autenticidade volta ao E0). Documentos oficiais emitidos **permanecem** com `natureza`/`dossie_sha256`/`texto_sha256` (colunas e dossiê preservados); documentos novos do fluxo v1 nascem `NAO_CERTIFICADO` (default) — o C1 os recusa (fail-closed), o C0 os aprova |
| 26 | `inventario_integridade_resultado_rollback.sql` | 27 revertida antes; **apps C1 revertidos antes** (sem `inventario_verificar_integridade_resultado` o C1 mostra "indisponível" e bloqueia registrar/aprovar/devolver) | perde a parada dura de integridade e os gatilhos de selo; **tabela de selos e selos gravados permanecem**; resultados e documentos já emitidos não são alterados |

Não são desfeitos por nenhum script: a linha da chave pública (imutável — **revogar** em vez de apagar: `update … set revogada_em = now()`), os secrets, a versão da Edge, o histórico de migrations. Restauração por dump (G1) é **último recurso** e descarta tudo escrito depois do dump.

## 8. Dashboard (RPC já em produção) — conferência de que permanece intacta

Nenhuma das 4 migrations referencia `dashboard_distribuicoes`, `patrimonios`, `movimentacoes`, `profiles` ou `setores` (busca textual) nem altera a publicação Realtime. Mesmo assim, conferir **antes e depois de cada passo** (o checks já traz os 3 primeiros itens):
- `public.dashboard_distribuicoes()`: **1 função**; `md5(pg_get_functiondef)` = **`09587be30f247fcafff290fc4b87754b`**; ACL `{postgres=X/postgres,authenticated=X/postgres}`; `SECURITY INVOKER`; `proconfig = {search_path=""}`; migration `20261201162454 add_dashboard_distribuicoes_rpc` presente no histórico.
- Funcional (leitura): como `authenticated` administrador, a chamada devolve objeto com as 4 chaves `porSetor`, `porTipo`, `topLocalizacoes`, `totalConsiderado` (baseline 2026-12-01: 6.662 bytes, md5 do JSON `127ff6f64f1772aed5c9dd4163f4a083`, com 11.446 bens — o md5 do JSON só vale se o cadastro não mudou; senão comparar a estrutura). Exemplo, sem escrita (substituir o `<uuid>` de um administrador ativo):
  ```sql
  begin read only;
  select set_config('request.jwt.claims', json_build_object('sub','<uuid-admin>','role','authenticated')::text, true);
  set local role authenticated;
  select jsonb_object_keys(public.dashboard_distribuicoes());
  rollback;
  ```
- No app: abrir o Dashboard no Windows (ZIP validado) e conferir nos logs da API um `POST /rpc/dashboard_distribuicoes` 200.

## 9. Decisões e autorizações que dependem do usuário (nada é feito sem elas)

1. **Backup (G1):** autorizar instalar `pg_dump` 17 / Supabase CLI+Docker nesta máquina, **ou** o próprio usuário gera o dump; **ou** migrar a organização para Pro. Sem isso a implantação fica **bloqueada** (instrução original: apresentar o impedimento e o risco).
2. **Homologação (G2):** autorizar o **2º projeto Free** (cria-se um segundo projeto Supabase — hoje proibido sem autorização) ou aceitar, por escrito, implantar **sem** prova prévia de CPU/memória/Storage/JWT reais (risco: a primeira finalização real pode falhar em `546`/timeout; mitigação: rollback da Edge para v1 em minutos).
3. **Prova positiva em produção (P8):** autorizar ou não uma campanha de teste **nova** e identificada (registros imutáveis permanentes) — a campanha real **não** é usada.
4. **Chave (G3):** custodiante(s), máquina de confiança, cofre, `kid`.
5. **Janela e congelamento (G5)** e quem aprova cada etapa (uma autorização por passo P2…P10; P10/M2 separada).
6. **Inventário dos apps (G4)** e plano de distribuição Windows/Android após P7.
7. Pendência herdada, fora destas migrations: os CSVs de importação/inventário rápido/retificação não foram auditados para injeção de fórmula.

## 10. O que foi verificado para este runbook (somente leitura / local)

- Produção (leitura): catálogo e md5 de funções, triggers, constraints, privilégios, buckets/policies/objetos (0 objetos), Realtime, sessões/locks, `lock_timeout`/`statement_timeout` por papel, Edge v1 (código e `verify_jwt`), histórico de migrations, plano da organização, chaves de API ativas.
- Local (PostgreSQL 17 descartável): estado calibrado passo a passo e cadeia de rollback; bloqueios e durações (5 rodadas); fila de bloqueio com e sem `lock_timeout`. Suítes anteriores: autenticidade 157/0 e HTTP real sob Deno 16/16 (**local**; não provam limites hospedados).
- Não verificado: tudo o que a tabela do G2 lista; a build instalada dos apps; o comportamento do SQL Editor/`apply_migration` quanto à transação (coberto pela trava do §2).
