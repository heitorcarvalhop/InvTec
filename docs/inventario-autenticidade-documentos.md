# Inventário — autenticidade dos documentos (dossiê canônico + geração no servidor)

> **Atualização 2026-12-03:** as migrations `20261126100000`, `20261127100000`, `20261128100000` (M1) e `20261128110000` (M2) estão **aplicadas em produção**, a
> Edge Function (v3) está **publicada** com a chave `edge-2026-1`, e a homologação documental de PDF, JSON e TXT foi **concluída**. Ressalvas e estado:
> `supabase/manual/implantacao/M2_LEIA-ME.md`. Os trechos abaixo que dizem "não implantado", "não aplicadas", "bloqueada" ou "só a v1" são o registro
> anterior à implantação. Continuam válidos o desenho e os limites de confiança (chave de serviço, dono do banco, bugs do gerador).

**Status: implementado e testado LOCALMENTE. NADA foi implantado.** Produção não foi tocada; as migrations `20261126100000`,
`20261127100000`, `20261128100000` e `20261128110000` (assinatura RSA, seção 10) **não estão aplicadas** em produção; a Edge Function nova **não foi publicada**; nenhum aplicativo foi publicado;
a campanha TESTE-GETEC-2026-01 não foi alterada; nada foi commitado.

> **Esta vulnerabilidade NÃO está declarada como resolvida em produção.** O desenho fecha todos os caminhos de um cliente (inclusive
> modificado) e de qualquer usuário autenticado, mas (a) o gerador, o Storage e a Edge Function **não foram validados no ambiente
> real** e (b) quem detém a chave de serviço ou é dono do banco continua sendo a raiz de confiança (seção 5). A aprovação
> institucional definitiva permanece **bloqueada** até a homologação em ambiente de teste do Supabase (seção 7).

## 1. Problema (comprovado antes da correção)
O servidor aceitava, confirmava e deixava **aprovar** qualquer PDF/JSON/TXT que carregasse o hash do resultado congelado
(`invtec-resultado:<hash>`, legível por qualquer usuário com `inventario.view`). Foram comprovadas 16 adulterações aceitas:
conteúdo falso com marca correta, tipo trocado (caderno como relatório), revisão impressa falsa, dados de outra campanha,
PDF truncado/escrito à mão, JSON/TXT fabricados, e um PDF falso **aprovado** por aprovador independente.
Um PDF com JSON correto embutido, digest correto e texto visível falso **continua sendo adulterado** — por isso a verificação
de metadados/marcas/estruturas fornecidas pelo próprio documento foi descartada como solução.

## 2. Arquitetura escolhida (decisões D1–D3)

| Componente | Função |
|---|---|
| **Dossiê canônico** (`inventario_dossies`, esquema v1) | Gravado **na mesma transação da finalização** (gatilho AFTER INSERT em `inventario_resultados`), imutável, com SHA-256 do texto jsonb. Contém: campanha, resultado congelado (+hash e selo), equipe, versões de escopo, bloqueios e exceções, sessões, **itens (fotografia inicial + resultado)**, **leituras** (com anulações), **divergências e suas revisões**, eventos e evidências **anteriores** à finalização. Timestamps em UTC com microssegundos, jsonb canônico, ordenação fixa. **Fora do dossiê (declarado nele):** status atual, movimentações, histórico de posse, documentos, aprovações e evidências posteriores — nada que mude depois altera o conteúdo oficial. |
| **Geração no servidor** (Edge Function + `pdf_oficial.ts`) | `RELATORIO_GERAL` (PDF), `EXPORTACAO_DADOS` (JSON) e `PACOTE_ANALISE` (TXT) são **gerados pela Edge Function a partir do dossiê** lido do banco. O **corpo da requisição é ignorado** para esses tipos: não existe conteúdo, hash nem "atestação" enviados pelo cliente. |
| **Texto canônico produzido e conferido pelo banco** (hardening, seção 9) | O texto exato do **JSON** e do **TXT** (e o texto-fonte do PDF) é produzido **pelo banco** (`inventario_documento_json_oficial`, `inventario_documento_texto_oficial`, só `service_role`). No registro o banco o recalcula e, para JSON e TXT, compara SHA-256 e tamanho byte a byte, recusando divergência (`CONTEUDO_DIVERGENTE`). Para o PDF o banco guarda `texto_sha256` (SHA-256 do texto-fonte) como referência de auditoria. A Edge Function **nunca recebe o dossiê**: só metadados e o texto pronto. |
| **Natureza do documento** | `OFICIAL_SERVIDOR` só nasce por RPC exclusivo de `service_role` (`registrar_documento_oficial_inventario`), com o digest do dossiê e a revisão **conferidos pelo banco**. Arquivos enviados pelo cliente (`CADERNO_EVIDENCIAS`, qualquer registro pela assinatura antiga de 7 args) são `NAO_CERTIFICADO` e **nunca são aprováveis**. |
| **Aprovação** | `inventario_documento_decidivel` (usada por aprovar/devolver) exige natureza `OFICIAL_SERVIDOR`, dossiê íntegro (digest do documento = digest do dossiê = SHA do texto) e as verificações de integridade da migration `20261126`. |
| **Revisão** | Atribuída pelo banco e impressa pelo servidor no documento (`Revisão: N`); corrida de revisão → `REVISAO_DIVERGENTE` e a Edge Function regenera. |

**Por que não verificar o PDF do cliente:** impossível garantir o que uma pessoa *vê* num PDF arbitrário (texto oculto, camadas,
renderização) e renderizar no servidor para comparar estoura os limites do runtime Edge (2 s CPU, 256 MB). **Por que não
renderizar com pdf-lib:** spike = ≈4,3 s de CPU e 244 MB para 11.450 linhas. Por isso o PDF oficial é escrito por um escritor mínimo
próprio (fonte Roboto Regular, Apache-2.0, embutida como TrueType/Unicode; sem imagens/datas/ids aleatórios; determinístico), de layout **simples de propósito**: serve à
fidelidade (texto visível = dossiê), não à estética do relatório do aplicativo (que continua existindo como rascunho local).
**Nenhum serviço novo foi criado** (só Edge Function, Postgres e Storage já existentes).

## 3. O que as adulterações encontram agora

| Adulteração | Resultado |
|---|---|
| PDF com digest/marca corretos e texto falso (patrimônios, quantidades, justificativas, 50 bens inventados) enviado como relatório | **Ignorado**: o documento registrado é o gerado do dossiê (texto = dossiê, sem nada do arquivo falso) |
| PDF com dossiê correto embutido + visual alterado; PDF com texto legítimo escondido + informação falsa | Idem (o arquivo do cliente nunca é gravado como oficial) |
| Tipo forjado (relatório oficial reenviado como caderno; `x-tipo` `constructor`/`__proto__`…) | Vira upload `NAO_CERTIFICADO` / `400`; aprovar caderno → `DOCUMENTO_DEFINITIVO_INEXISTENTE` |
| Revisão forjada ("Revisão 7 — Aprovado internamente") | Revisão e texto impressos pelo servidor; JSON com revisão alterada → `CONTEUDO_DIVERGENTE` |
| PDF de outra campanha / dossiê ou hash de outra campanha | Corpo ignorado; RPC recusa `DOSSIE_DIVERGENTE` / `RESULTADO_HASH_DIVERGENTE`; aprovar documento de outra campanha recusado |
| PDF truncado, vazio, mini-PDF, não-PDF | Ignorado como relatório; como **caderno** só passam os que têm cabeçalho+`%%EOF`+marca (entram `NAO_CERTIFICADO`, nunca aprováveis) |
| JSON/TXT com digest correto e dados alterados | Corpo ignorado; JSON alterado registrado direto no RPC é recusado pelo **banco** |
| Cliente modificado: RPCs direto com "atestação" falsa, INSERT/UPDATE em `inventario_documentos`, parâmetro extra em `aprovar_inventario` | `42501` (sem grant), `42883` (função inexistente); natureza imutável até para o dono |
| Edge Function **antiga** (7 args) registrando relatório | `TIPO_EXIGE_GERACAO_NO_SERVIDOR` |
| Resultado ou dossiê adulterado no banco | `INTEGRIDADE_RESULTADO_COMPROMETIDA` / `DOSSIE_COMPROMETIDO`: nenhum registro novo e o documento anterior deixa de ser aprovável |

## 4. Testes executados (PostgreSQL local isolado; **simulado × real**)

| Suíte | Resultado |
|---|---|
| `supabase/tests/inventario_autenticidade_test.mjs` (segurança: dossiê, fluxo legítimo, 8 casos obrigatórios, aprovação, revisões/corrida/devolução, autenticação, falhas de Storage, RLS, integridade, mudanças posteriores, dossiê adulterado, **assinatura RSA: S28/S28a–h e SG01–SG18, seção 10**) | **157 PASS / 0 FAIL** (122 anteriores + 34 da assinatura + SG18b: JSON/TXT não aprováveis) |
| `supabase/tests/inventario_assinatura_diferencial_test.mjs` (revisão final, seção 11.2: SQL × OpenSSL em 3.600 entradas, zero à esquerda, aritmética `numeric` × BigInt, chaves NaN/Infinity) | **5 PASS / 0 FAIL** |
| `supabase/tests/inventario_ordem_migrations_test.mjs` (migrations 26 > 27 > M1 > M2 em ordens erradas recusadas com "Pré-requisito ausente", sem efeito colateral; reaplicação) | **8 PASS / 0 FAIL** |
| `supabase/tests/inventario_assinatura_rsa_test.mjs` (verificador RSASSA-PKCS1-v1_5/SHA-256 em PL/pgSQL: assinaturas verdadeiras, 2048 bits invertidos, mensagens alteradas, tamanhos/codificações, ataques de padding, chaves inválidas, privilégios) | **16 PASS / 0 FAIL** |
| `supabase/tests/inventario_assinatura_rollback_test.mjs` (M1/M2: rollback em ordem, corpos restaurados, não destrutivo, S28 reabre sem M2, reaplicação e SEGUNDA reaplicação) | **25 PASS / 0 FAIL** |
| `test/.../autenticidade_pdf_oficial_test.dart` (PDFium, independente do gerador: texto visível = dossiê, marca em todas as páginas, nada proibido) | 2 PASS (relatórios das campanhas + relatório Unicode de várias páginas) |
| `inventario_autenticidade_rollback_test.mjs` (aplicar → rollback de M2/M1 → rollback de 27 → reaplicar 27, M1, M2; corpos restaurados idênticos às migrations de origem) | 17 PASS / 0 FAIL |
| Regressão das suítes existentes (f12, f3, f4, f5, f51, f6a, f6c1, f6c2, f6c3, finalização/validação, integridade resultado 238, integridade migração 34, posse 46, carga 15 — com C05/C06 e C09 corrigidos, seção 11.1) com a migration nova; esquema vs. produção compatível; rollback total do módulo restaura o catálogo | todas **PASS**: f12 60, f3 74, f4 66, f5 132, f51 43, f6a 7, f6c1 61, f6c2 41, f6c3 45, finalização/validação 117, integridade resultado 238 (um caso a menos: o antigo registro direto de PACOTE_ANALISE com bytes aleatórios agora é recusado pelo banco; coberto em S28b), integridade migração 34 (agora também reverte M2/M1 antes de 27/26), carga 15 (C09 inclui a verificação RSA), posse 46; rollback total do módulo (`inventario_rollback.sql`) passou a remover a tabela de chaves públicas |
| Flutter: `flutter analyze` (projeto inteiro) e `flutter test` completo (2654 PASS, 10 skipped — os 2 testes PDFium da autenticidade rodam à parte com `INVTEC_AUTENTICIDADE_DIR` —, 0 falhas); `flutter test test/features/inventario` 307 PASS | **sem problemas** |

**REAL:** código da Edge Function (`index.ts` e `pdf_oficial.ts`, só a linha de import do supabase-js redirecionada ao shim),
migrations/RPCs SQL, PostgreSQL, geradores Flutter (para fabricar os arquivos falsos do atacante), PDFium (verificação independente).
**SIMULADO:** PostgREST (RPC = SQL com `SET LOCAL ROLE` + claims), validação de JWT, **Storage** (memória + `storage.objects` de
fixture), runtime Deno. **NÃO exercitado:** Storage real, Edge Function implantada, JWT/`verify_jwt` reais, limites reais de
CPU/memória do runtime, políticas reais de `storage.objects`, tamanho de resposta do PostgREST para dossiês grandes.

**Medidas (Node, não o runtime Edge):** ver a seção 9.2 (CPU, memória e tamanho por volume, antes × depois do hardening).
A medição real no runtime Edge continua obrigatória antes de liberar campanhas grandes.

## 5. Limites remanescentes (declarados, não escondidos)
1. **Raiz de confiança = chave PRIVADA de assinatura (segredo da Edge Function) + dono do banco.** Desde a seção 10, quem tem só a `service_role` **não** registra mais
   um PDF qualquer como oficial (S28 fechado, comprovado). Quem detém a chave privada, lê os segredos do projeto, implanta código na função ou é dono do banco ainda pode
   (`S28L [LIMITE]`): a assinatura atesta a **origem**, não o desenho do PDF. O banco confere dossiê/hash/objeto/tamanho/assinatura, **não o conteúdo do PDF**
   (JSON e TXT são conferidos byte a byte pelo banco — seção 9). O dono do banco que reescreve resultado **e** dossiê
   consistentemente não é detectado (`M06 [LIMITE]`); só ancoragem externa do digest resolveria (não implementada).
2. **O PDF não é verificado pelo banco** (o banco não vê os bytes do Storage nem desenha PDF): a garantia depende do código da Edge Function implantada ser o do repositório (um bug do gerador gera um PDF errado **assinado**) e da guarda da chave privada. Um objeto de Storage diferente do SHA declarado é detectável por qualquer auditor que recalcule o SHA-256 (`S28k [LIMITE]`).
3. **Caderno de evidências** é arquivo do cliente: validação estrutural mínima (cabeçalho, `%%EOF`, marca). Fica `NAO_CERTIFICADO`.
4. Layout oficial **simples** (Roboto 7 pt, 88 linhas por página). Caracteres que a fonte não tem (CJK, emoji, símbolos raros) aparecem como `<U+XXXX>` (visível, contado, anotado no rodapé e no metadado); o texto íntegro está no JSON/TXT (UTF-8). Nunca há `?` silencioso. Caractere de controle (ex.: BEL) aparece como `<U+0007>`.
5. Compressão `deflate` determinística **por runtime**, não entre versões de runtime (o SHA não é comparado entre ambientes).
6. Aprovação continua **interna** (não é assinatura eletrônica nem homologação externa).
7. `inventario.view` lê o dossiê e os documentos de **todas** as campanhas (não há escopo por campanha/gerência) — limitação anterior mantida.
8. Resultados finalizados **antes** da migration não têm dossiê e não geram documento oficial (em produção há 0 resultados/documentos/aprovações).
9. (Resolvido em 2026-12-03) O aviso "PENDENTE: gerador oficial ainda não homologado" foi retirado da aba Documentos após a homologação.

## 6. Impacto nos quatro tipos de documento
| Tipo | Antes | Agora |
|---|---|---|
| `RELATORIO_GERAL` (PDF) | PDF do aplicativo enviado pelo cliente | **Gerado no servidor** do dossiê; aprovável; o PDF bonito do aplicativo vira rascunho local |
| `EXPORTACAO_DADOS` (JSON) | JSON do aplicativo | **Gerado no servidor**, texto canônico produzido e conferido pelo banco (dossiê completo embutido) |
| `PACOTE_ANALISE` (TXT) | TXT do aplicativo | **Gerado no servidor** (TSV determinístico); não aprovável (só o relatório é decidível) |
| `CADERNO_EVIDENCIAS` (PDF) | PDF do aplicativo | Upload do cliente, **NAO_CERTIFICADO**, nunca aprovável |

Aplicativo: o botão "Registrar relatório definitivo" virou **"Gerar relatório oficial (PDF)"** (+ JSON e pacote), sem enviar bytes; o
caderno é opcional e rotulado "não certificado"; a lista de versões mostra "Oficial (gerado no servidor)" × "NÃO certificado";
sem `natureza` (servidor antigo) o app trata como não certificado (fail-closed).

## 7. O que ainda bloqueia a aprovação institucional definitiva
1. Homologar em **ambiente de TESTE do Supabase** (não em produção): Storage real, JWT/`verify_jwt`, a Edge Function com
   `pdf_oficial.ts`, medição real de CPU/memória/tempo com campanha de ~11.450 itens, política real de `storage.objects`.
2. Decidir sobre **ancoragem externa** do digest do dossiê/do resultado (resolve o dono do banco) e sobre restringir quem pode
   invocar a Edge Function / rotação e guarda da chave de serviço (raiz de confiança).
3. Revisão humana do **layout oficial** (aceitar o formato simples) e do conteúdo do dossiê.
4. Autorização explícita para aplicar as migrations (ordem: `20261126` → `20261127`), publicar a Edge Function e o aplicativo
   (checagens/rollback: `supabase/manual/inventario_autenticidade_rollback.sql`).

## 8. Como reproduzir
```powershell
$env:INVTEC_SUPABASE_DIR = "C:/.../InvTech/supabase"
# banco local descartável recém-criado com TODAS as migrations (incl. 20261126 e 20261127), depois:
node supabase/tests/inventario_autenticidade_test.mjs            # segurança (gera arquivos falsos via flutter test)
flutter test test/features/inventario/relatorio/autenticidade_pdf_oficial_test.dart   # com INVTEC_AUTENTICIDADE_DIR apontando p/ a mesma pasta
node supabase/tests/inventario_autenticidade_rollback_test.mjs   # rollback
node --experimental-strip-types supabase/tools/medir_geracao_documentos.mjs 11450 RELATORIO_GERAL   # CPU/memória (Node)
```

## 9. Hardening do gerador oficial (INVTEC 4.0)

**Status: implementado e testado localmente; nada implantado** (sem migration/Edge Function/app em produção, sem commit).

### 9.1 Proteção da geração oficial (caso S28)
Antes: com a `service_role` era possível chamar `registrar_documento_oficial_inventario` por fora da Edge Function e registrar
**qualquer** conteúdo como oficial, porque o banco só conferia dossiê, hash, objeto e tamanho. Correções:
- O **texto canônico passou a ser produzido pelo banco** (`private.inventario_documento_corpo` + `inventario_documento_texto_oficial`, só `service_role`) a partir do dossiê congelado, com formatação determinística (NFC, controles neutralizados).
- No registro o banco **recalcula o texto e confere SHA-256 e tamanho** para `EXPORTACAO_DADOS` e `PACOTE_ANALISE`: `service_role` com TXT/JSON arbitrário recebe `CONTEUDO_DIVERGENTE` (S28b, S28c). Não há parâmetro, marcador ou digest do chamador que substitua isso: o chamador só aponta o objeto, e o banco compara com o **seu** cálculo.
- Para o **PDF** o banco grava `texto_sha256` (imutável, exigido para `OFICIAL_SERVIDOR`) = SHA-256 do texto-fonte que ele calculou, e a Edge Function nunca recebe o dossiê (S30: `inventario_dossie_oficial` só devolve metadados).
- Versão do gerador validada (`^[A-Za-z0-9._-]{1,40}$`, S29); o texto é negado a usuários (S31).

**O que continua dependendo da `service_role` (fronteira de confiança):** o banco não lê o PDF do Storage nem produz PDF em SQL (fonte embutida e compressão). Quem detém a chave de serviço (ou é dono do banco) ainda pode registrar um PDF qualquer como oficial (`S28 [LIMITE]`) e gravar no Storage bytes diferentes do SHA declarado para JSON/TXT (`S28d [LIMITE]`; um auditor detecta recalculando o SHA-256).
Controles necessários: guarda e rotação da `service_role` (só no ambiente da Edge Function, nunca em cliente ou CI aberto), restrição de quem implanta a função, logs de invocação e auditoria periódica (recalcular o SHA-256 do objeto; extrair o texto do PDF e compará-lo ao texto do banco / `texto_sha256`).

**Propostas arquiteturais (decididas):**
- **A.** Papel/credencial de banco dedicado à Edge Function geradora: **não implementada** (defesa em profundidade opcional; exige conexão Postgres direta e um segredo novo).
- **B.** Assinatura HMAC com chave no Vault: **descartada** — `service_role` lê o Vault em produção (verificado), logo não resolveria o S28. **Implementada a B′ (RSA-2048, chave pública no banco): seção 10.**

### 9.2 Memória, CPU e tamanho (Node — NÃO é o runtime Edge)
Onde a memória ia: cópias simultâneas do dossiê (JSON da resposta + objeto parseado), das linhas do documento, das páginas e do PDF.
Mudanças: o dossiê **não trafega mais** para a Edge Function (só o texto, bem menor); o texto vive apenas dentro de `gerarBytes`; o PDF mede o texto em uma passagem que guarda só deslocamentos e **emite uma página por vez** em buffer reutilizável, comprimindo cada página com `CompressionStream` (sem `Blob`); o resultado final é o único buffer grande.

Medidas (mediana de 3 execuções, processo próprio, harness que reproduz uma requisição: resposta do banco → parse → geração → SHA-256 → upload simulado → 2ª passagem; o processo Node parte de ≈ 80 MB de RSS):

| Itens (leituras) | Documento | v1 (antes): CPU / pico RSS / arquivo | v2 (agora): CPU / pico RSS / arquivo |
|---|---|---|---|
| 200 (260) | PDF | 94 ms / 88 MB / 0,02 MB (Courier, `?`) | 79 ms / 93 MB / 0,12 MB (14 págs, fonte embutida) |
| 2.000 (2.600) | PDF | 282 ms / 123 MB / 0,16 MB | 203–266 ms / 106 MB / 0,33 MB (130 págs) |
| 11.450 (14.885) | PDF | 594–688 ms / **296 MB** / 0,92 MB | 593–657 ms / **171 MB** / 1,45 MB (742 págs) |
| 11.450 | TXT | 125–172 ms / 231 MB / 7,05 MB | 47–79 ms / **151 MB** / 7,05 MB |
| 11.450 (dossiê 13,4 MB) | JSON | — | 93 ms / ≈ 228 MB (*) / 13,7 MB |

(*) O harness mantém o arquivo-fonte em memória (partida ≈ 117 MB). O JSON existe como resposta HTTP, texto parseado, bytes UTF-8, corpo do upload e download da 2ª passagem (≈ 8× o arquivo): **é o caminho mais pesado e o provável gargalo real**; o ganho de liberar a cópia em texto (`gerarBytes`) não aparece nesse harness.
O PDF ficou maior porque a fonte Roboto (≈ 90 KB comprimida) é embutida e o texto agora preserva acentos. Banco local (11.450 itens): texto canônico RELATORIO/PACOTE ≈ 1,4 s cada (a Edge pede 1×, o registro recalcula 1×), JSON canônico 0,13 s, registro oficial 1,6 s, `inventario_dossie_oficial` 0,2 s.
Ferramenta: `supabase/tools/medir_geracao_documentos.mjs <N|arquivo.json> <tipo>`.

**Não validado:** os limites reais da Edge Function (2 s de CPU, 256 MB, tempo de relógio, tamanho da resposta do PostgREST, *statement timeout* do papel `service_role`) **não foram medidos** — não se usou Deno nem Supabase. Nada aqui prova que cabem.

### 9.3 Fidelidade do PDF (Unicode)
O PDF usava Courier/WinAnsi e trocava por `?` o que não fosse cp1252. Agora usa Roboto Regular embutida (Type0/Identity-H, `CIDFontType2`, um CID por caractere distinto, `ToUnicode` exato): a extração de texto devolve **exatamente** os caracteres do texto canônico (acentos, `ç ã õ ü ñ`, aspas/travessões tipográficos, `€ ½ º ² ‰`, latim estendido, grego, cirílico). O que a fonte não tem vira `<U+XXXX>` visível e contado. TAB vira dois espaços; quebras de linha e separadores dentro de valores são neutralizados no banco (um valor não forja linha nem coluna). Quebra por largura (recuo de 4 espaços; palavra maior que a linha é cortada), 88 linhas por página, cabeçalho "página i/N" e rodapé (resultado, dossiê, tipo, revisão) em todas as páginas.
Testes (U01–U12 + PDFium): fidelidade linha a linha ao texto do banco, zero `?` introduzido, textos longos (≈ 2.800 caracteres; token de 700 caracteres sem espaço), 4 páginas com cabeçalho/rodapé em todas, fonte embutida idêntica ao `assets/fonts/roboto-regular.ttf`, CID→glifo e largura conferidos por leitor TTF independente, determinismo e extração do PDFium idêntica. Licença: `LICENSE-roboto.txt` (Apache-2.0, `fsType` 0). Atenção: `assets/fonts/`, `fonte_roboto.ts` e `ttf.ts` são arquivos novos (ainda não rastreados no git).

### 9.4 Prontidão para um teste real da Edge Function (ambiente de TESTE)
Pronto para **iniciar** a homologação em ambiente de teste, não para produção: (1) aplicar as duas migrations e implantar a função em um projeto/branch de teste; (2) rodar o fluxo com campanhas pequena, média e ≈ 11.450 itens, lendo CPU/memória/tempo da plataforma; (3) incluir JSON e o *statement timeout* das RPCs de texto (≈ 1,4 s locais); (4) decidir as propostas A/B. Se o JSON de 11.450 itens estourar o limite, o passo seguinte seria transmiti-lo em partes (mudança arquitetural: exige aprovação).

## 10. Assinatura RSA dos documentos oficiais (B′) — S28 FECHADO

**Status: implementada e testada LOCALMENTE (PostgreSQL local descartável). Nada foi aplicado em produção, nada publicado, nada commitado.**
Proposta e justificativa: `docs/inventario-assinatura-pdf-proposta.md`.

### 10.1 Desenho
- A Edge Function assina (WebCrypto `RSASSA-PKCS1-v1_5` + SHA-256, RSA-2048, e=65537) uma **mensagem canônica `invtec-doc-sig/v1`** (UTF-8, uma linha por campo, LF):
  `inventario_id`, `tipo`, `revisao`, `dossie_sha256`, `resultado_hash`, `texto_sha256` (texto-fonte calculado pelo **banco**), `documento_sha256` e `tamanho_bytes` (bytes exatos do arquivo), `storage_path`, `gerador` e `kid`.
- A chave **privada** só existe no ambiente da Edge Function (`INVTEC_ASSINATURA_CHAVE_PKCS8`, PKCS#8 em base64; `INVTEC_ASSINATURA_KID`), importada como **não extraível**. **Nunca** vai ao PostgreSQL, ao Vault, ao repositório, a logs ou a este chat. Sem chave válida (ausente, lixo, RSA-3072, kid inválido) a função responde `500 ASSINATURA_NAO_CONFIGURADA` **antes** de gerar ou gravar qualquer coisa.
- O banco guarda só **chaves públicas** (`private.inventario_chaves_assinatura`, sem nenhum privilégio para `anon`/`authenticated`/`service_role`; imutáveis; revogar/comprometer só uma vez; sem DELETE/TRUNCATE) e **verifica a assinatura em PL/pgSQL puro** (`numeric`, `sha256()` nativo, sem extensão): assinatura com exatos 256 bytes, `s < n`, módulo de exatos 2048 bits e ímpar, `e = 65537`, e a mensagem codificada (EM) é **comparada inteira** com `00 01 FF… 00 ‖ DigestInfo(SHA-256) ‖ hash` — sem interpretar padding, logo sem variantes frouxas/BER. Entrada ruim devolve `false`, nunca exceção.
- O banco **remonta a mensagem com o próprio estado** (dossiê, resultado, texto-fonte que ele calculou) e com os argumentos; trocar **qualquer** campo invalida a assinatura. A aprovação (`inventario_documento_decidivel`) **reverifica** a assinatura com o que está gravado na linha; `inventario_dossie_oficial` não reaproveita documento sem assinatura válida.
- **Migrations:** M1 `20261128100000` (aditiva: colunas `assinatura_kid`/`assinatura`, tabela de chaves públicas, verificador, RPC assinado de 11 args, leitura de auditoria `inventario_documento_assinatura`) e M2 `20261128110000` (enforce: **remove o RPC de 9 args**, constraint `inventario_documentos_assinatura` (NOT VALID), verificação na aprovação). Rollbacks: `supabase/manual/inventario_assinatura_rollback_m2.sql` e `..._m1.sql` (M1 só depois de M2; não destrutivos).
- Ferramenta de chave: `supabase/tools/gerar_chave_assinatura.mjs <kid> <arquivo>` (recusa caminho dentro do repositório e arquivo existente; imprime só material público + SQL de cadastro).

### 10.2 S28 não é mais explorável só com `service_role` (provas — `inventario_autenticidade_test.mjs`)
| Teste | Tentativa de `service_role` | Resultado |
|---|---|---|
| S28 | chamar o RPC antigo de 9 args | `42883` (**não existe mais**) |
| S28a | 11 args sem assinatura (nula, vazia, curta, maiúscula) | `22023 ASSINATURA_AUSENTE` |
| S28b | assinatura bem formatada porém zerada | `42501 ASSINATURA_INVALIDA` |
| S28c | assinar com a **própria** chave RSA (kid legítimo / kid inventado) | `ASSINATURA_INVALIDA` / `ASSINATURA_CHAVE_INEXISTENTE` |
| S28d/e | cadastrar a chave do atacante, ler/alterar a tabela de chaves, chamar o verificador | `42501` em todos; sem `USAGE` em `private` no catálogo |
| S28f | assinatura válida (chave legítima) de mensagem com **um campo diferente** (campanha, tipo, revisão, dossiê, hash do resultado, texto-fonte, SHA do PDF, tamanho, caminho, gerador ou kid) | as 11 variações recusadas (`ASSINATURA_INVALIDA`) |
| S28g | replay da assinatura **real** do relatório de A / de B sobre o PDF forjado | `ASSINATURA_INVALIDA` |
| S28h | — | nenhuma tentativa deixou documento registrado |
| **S28L [LIMITE]** | **com a chave privada** (segredo da Edge Function) | registra qualquer PDF — é a raiz de confiança remanescente |

### 10.3 Fluxo real e ciclo de vida das chaves (SG01–SG18)
PDF **gerado pela Edge Function real** e assinado com **WebCrypto** (não fabricado pelo teste); o relatório é verificado de forma **independente com `node:crypto`/OpenSSL** usando a chave pública que o próprio banco expõe; a mensagem é idêntica byte a byte na Edge (a que o WebCrypto assinou), em `montarMensagem` (TS), no SQL e num construtor independente (SG01–SG04). Idempotência: repetir devolve o mesmo documento, não assina de novo, e a assinatura determinística é a mesma (SG05). **A Edge nunca assina bytes do cliente**: PDF falso como relatório é ignorado sem assinar; como `PACOTE_ANALISE` assina-se só o TXT gerado pelo servidor; o caderno do cliente não é assinado; análise estática: uma única chamada `.assinar(` dentro de `registrarOficial` (SG06). Falha fechada sem chave (SG07); chave privada errada / kid desconhecido → `409` e objeto removido (SG08). **Rotação** (kids coexistem, SG09), **revogação** (nova assinatura recusada, passado continua válido, SG10), **adulteração da linha pelo dono do banco** (estado `ASSINATURA_INVALIDA`/`SEM_ASSINATURA`, decisão recusada, SG12), **comprometimento** (`DOCUMENTO_ASSINATURA_COMPROMETIDA`, recusa de nova assinatura pela chave, recuperação com chave nova e aprovação ponta a ponta, SG13–SG16), constraint (SG17) e demais tipos preservados — gerados, registrados e assinados; **só o PDF é aprovável** (SG18/SG18b).

### 10.4 Correção criptográfica do verificador (`inventario_assinatura_rsa_test.mjs`, 16 PASS)
144 assinaturas legítimas (12 chaves × 6 mensagens, incl. vazia, UTF-8, NUL e 1 MB), **conferidas também pelo OpenSSL**; inverter **cada um dos 2048 bits** da assinatura → nenhuma aceita; alterar **cada bit** da mensagem (e acréscimo, truncamento, CRLF) → nenhuma aceita; tamanhos/representações erradas (0, 1, 255, 257, 512 bytes, zeros, `FF…`, `s+n`, `s=n`, `n−1`, 1, 0); SHA-1/224/384/512 e RSA-PSS; **12 codificações EM malformadas assinadas com a chave privada** (bloco tipo 02, sem separador, PS não-FF, primeiro byte ≠ 0, lixo depois do hash, BER sem NULL, EM de SHA-1…) → nenhuma aceita; módulos de 2047/2049 bits, pares, expoentes 3/17 → recusados. Bug real encontrado e corrigido no caminho: `trunc(x/256)` com `numeric` grande **arredonda**; o código usa `(x − mod(x,256))/256`. Outro bug real (só o teste integrado achou): `{512}` e `{1,300}` em regex do PostgreSQL excedem o limite de repetição (255) e levantariam `2201B` — substituídos por `length()` + classe de caracteres.

### 10.5 Riscos que permanecem (não escondidos)
1. **Acesso à chave privada.** Quem lê os segredos do projeto Supabase (dashboard/CLI) ou **implanta qualquer função no mesmo projeto** obtém a chave (segredos de Edge Function são do projeto, não de uma função) e assina o que quiser. Mitigação operacional: poucos administradores, nenhuma outra função não revisada no projeto, rotação periódica e após qualquer suspeita (o `comprometida_desde` invalida o que foi assinado depois). Não há como o banco impedir isso.
2. **Dono do banco / quem conecta como `postgres`.** Pode trocar a chave pública ou o verificador, ou reescrever linhas (`SG12` mostra que alterar a linha **sem** a chave privada é detectado na leitura/aprovação, mas quem substitui também a chave pública não é). A tabela de chaves e as migrations só mudam por quem é dono. **Confirmado na revisão final (seção 11.3):** a documentação do Supabase lista `SUPABASE_DB_URL` (conexão direta ao Postgres) entre os segredos que **toda** Edge Function recebe por padrão; esta função não a usa (só `supabase-js` com a chave `service_role`), mas qualquer função do projeto pode lê-la. O papel dessa conexão **não foi verificado** (só se vê o valor dentro de uma função implantada, o que não foi feito); em projetos Supabase é, tipicamente, o `postgres`, que em produção é dono das tabelas do módulo, tem `CREATEROLE` e `BYPASSRLS` e não é superusuário (conferido só por SELECT em `pg_roles`). Se for ele, quem implanta ou edita qualquer função do projeto é, na prática, dono do banco.
3. **Bugs no gerador de PDF.** A assinatura atesta *quem* emitiu e *a partir de qual texto*, não que o desenho do PDF esteja correto: um bug em `pdf_oficial.ts` produz um PDF errado **com assinatura válida**. Mitigação: verificação independente (PDFium) e revisão humana do layout antes da homologação.
4. **Storage.** Trocar o objeto depois do registro é detectável (recalcular o SHA-256 e comparar com o assinado), não impedido; o banco não lê o Storage.
5. **Documentos oficiais anteriores a M2** (se existirem): a constraint nasce `NOT VALID`; ficam sem assinatura e deixam de ser aprováveis (`DOCUMENTO_SEM_ASSINATURA`) até regerar. Em produção há 0 documentos hoje.
6. **Não validado no ambiente real:** o verificador PL/pgSQL no Postgres gerenciado do Supabase (testado em PostgreSQL 17 local), o WebCrypto do Deno importando o PKCS#8, o comportamento de `Deno.env` com segredos, e o custo de CPU da assinatura no runtime Edge (a verificação no banco custa ≈ 2 ms; C09 mede o registro de 11.450 itens com ela incluída).

### 10.6 Implantação (NÃO autorizada — só quando houver autorização explícita, em ambiente de TESTE primeiro)
Ordem segura: gerar o par (`gerar_chave_assinatura.mjs`, fora do repositório) → aplicar M1 → cadastrar a chave pública (como dono) → definir os dois segredos da Edge Function → implantar a Edge Function assinadora → testar o fluxo completo → aplicar M2. Enquanto só M1 estiver aplicada, **o S28 continua aberto pelo RPC de 9 args**. Reverter M2 reabre o S28. Pré-requisito: as migrations `20261126100000` e `20261127100000` e a Edge Function nova ainda não estão em produção (a única função implantada é a versão antiga, v1).

## 11. Verificação final da assinatura B′ (2026-11-26) — somente local, nada implantado

Três perguntas antes de planejar a implantação. Nada foi aplicado, publicado, commitado nem escrito em produção (só `SELECT` em `pg_roles`, `list_*` e busca na documentação); nenhuma chave de produção foi gerada.

### 11.1 Falhas intermitentes da suíte de carga

**Erros originais.** A bateria guardava só a última linha de cada suíte (`tail -1`); por isso os nomes dos checks da primeira falha (`13 PASS / 2 FAIL`; antes, durante o desenvolvimento, houve também um `13 PASS / 1 FAIL`) **não foram preservados**, e o log do PostgreSQL daquela janela não traz erro da carga (os `statement timeout` que aparecem são o teste de timeout da suíte de integridade, de propósito). A bateria agora grava a saída completa de cada suíte (`bat_out/`). O defeito foi **reproduzido com a saída completa** na primeira tentativa (1 de 8 execuções sem intervenção): `13 PASS / 2 FAIL`, falhando exatamente **C05 e C06**.

**Causa A — C05/C06 (oráculo do teste; provada).** O teste exigia `last_analyze` (ANALYZE manual) em `inventario_escopo_itens`, `inventario_leituras` e `inventario_encontrados`. O autovacuum (ciclo de 1 min) pode ter **analisado a tabela sozinho** (`last_autoanalyze`) entre a carga do escopo e a finalização; aí `finalizar_inventario` **corretamente** não roda um ANALYZE redundante (`n_mod_since_analyze = 0`) e o teste reclamava. Prova controlada: com `autovacuum_naptime = 1s` o oráculo antigo falha **de forma determinística** (2 de 2: `man=false, auto=true, mod=0`) e o oráculo novo passa 3 de 3 (15/15) sob o mesmo ciclo. Frequência natural: 1 em 14 execuções (1/8 + 0/6). **Correção só no teste** (`inventario_carga_test.mjs`): C05 aceita ANALYZE manual **ou** do autovacuum; C06 exige que nenhuma tabela seja analisada manualmente na campanha pequena sem que as estatísticas a mostrassem defasada logo antes. A lógica do banco (ANALYZE condicional) **não foi alterada**: comportou-se como projetada. Observação (não reproduzida dentro da carga): logo após um ANALYZE manual o contador `n_mod_since_analyze` pode ficar diferente de 0 por defasagem de contabilização das estatísticas (numa tabela de teste mediu 5.000 em 1 de 2 cenários); isso explicaria o segundo ANALYZE manual, inofensivo, que o C06 do relato original viu na campanha pequena. A pior consequência é um ANALYZE a mais.

**Causa B — C09 (folga de tempo; reproduzida).** Na bateria seguinte, `[full] carga` deu `14 PASS / 1 FAIL`. Repetida 8 vezes com a saída completa, **2 de 8 falharam** (a 1ª e a 8ª): C09 = 3.256 e 3.342 ms contra o limite de 3 s, e nas duas **todos os tempos ficaram ≈ 2× maiores** (texto canônico 2.936 ms contra 1.405 — consulta só de CPU, sem escrita —, finalizar 2.434 contra 1.265, 5.000 leituras 16–18 s contra 5–10 s, registro 3.256 contra 1.618); as outras seis ficaram em ≈ 1,6 s. Ou seja, o desempenho é **bimodal por causa da máquina** (consulta de CPU pura dobrou junto com tudo), não por regressão de desempenho, concorrência no banco ou falha de isolamento (cada execução usa um banco novo). O processador é um Core i7-12700 híbrido (núcleos P e E) com processos de fundo do próprio computador; um processo que cai em núcleo mais lento explicaria o fator 2, mas **isso é hipótese, não foi provado**. Uma medição de 24/11 (`carga.out`) também mostra as 5.000 leituras em 17,8 s: o "modo lento" não é novo. Como a saída completa da falha original não foi guardada, **não é possível afirmar** que ela estava em modo lento; só que a causa A basta para explicar C05/C06. O limite de 3 s não tinha relação com o limite real da plataforma (`statement_timeout` de 8 s no papel `authenticator`, conferido em produção); passou a **5 s**, com o motivo no código. Tempos típicos locais: registro oficial ≈ 1,6 s e texto canônico ≈ 1,4 s. **Medir no Postgres hospedado**: uma instância pequena pode ser 2–4× mais lenta, e 8 s é o teto.

### 11.2 Revisão criptográfica (RFC 8017: §8.2.2 RSASSA-PKCS1-v1_5-VERIFY, §9.2 EMSA-PKCS1-v1_5)

| Exigência | Implementação (`private.inventario_rsa_sha256_verifica`) | Prova |
|---|---|---|
| Assinatura com exatamente `k` = 256 octetos | `octet_length <> 256 → false` (sem aceitar 255, nem 257 com zero à esquerda) | V04; D1 (truncada, estendida, zero à esquerda); D2; um mutante que afrouxa o tamanho é pego por D1 e D2 |
| Representante `0 ≤ s < n` (sem maleabilidade `s+n`) | `s >= n → false` | V04 (`s+n`, `s=n`, `n−1`, 0, 1) |
| `m = s^e mod n`, com `e` fixo | `numeric` exato, `e = 65537` | D3: 60 exponenciações de 2048 bits == BigInt; fronteiras de 256; ida-e-volta com zeros; valor que não cabe → NULL |
| Codificação EM: `00 01 FF…FF 00 ‖ DigestInfo(SHA-256) ‖ H` | monta a EM esperada e a **compara inteira** (não interpreta o padding: sem BER frouxo, sem lixo depois do hash, `PS ≥ 8` automático) | V07 (12 EM malformadas assinadas com a chave privada), V06 (SHA-1/224/384/512, PSS) |
| Chave: RSA de exatamente 2048 bits, ímpar, inteira, `e = 65537` | no verificador **e** no gatilho de inserção; recusa NaN, ±Infinity, 0, negativo, fracionário, `1e700` | V08, V09, D4 |
| Entradas malformadas | NULL → `false`; nunca levanta exceção | V05, D4 |
| Chave revogada / comprometida | fora do verificador, no registro e na aprovação: `revogada_em` → recusa **nova** assinatura (o passado continua válido); `comprometida_desde` → recusa nova assinatura e invalida documentos registrados **a partir** daquela data; `ativa_desde > now()` → recusa | SG10–SG15, V09d |
| Interoperabilidade WebCrypto × OpenSSL × PostgreSQL | RSASSA-PKCS1-v1_5 é determinístico: WebCrypto e OpenSSL produzem os **mesmos bytes**; o SQL verifica ambos | V01 (144), **D1: 3.600 verificações (400 válidas + 3.200 mutadas) com o SQL decidindo IGUAL ao OpenSSL em todas, 0 divergências**; D2 (6 assinaturas com byte `00` inicial) |

Novo teste desta revisão: `inventario_assinatura_diferencial_test.mjs` (D1–D5, 5 PASS; sensível a mutante: um verificador que aceita zero à esquerda reprova D1 e D2). **Defeitos criptográficos encontrados nesta revisão: nenhum.** Cuidado operacional (não é defeito do verificador): quem declara `comprometida_desde` deve usar a **data mais antiga possível** do comprometimento, pois documentos assinados por um invasor *antes* dela continuam passando.

**Não testado:** o WebCrypto do **Deno** (o harness usa o do Node) e o verificador no Postgres gerenciado. Não há vetores Wycheproof locais e baixar arquivos não foi autorizado: a comparação com implementações consolidadas é com OpenSSL (`node:crypto`) e WebCrypto.

**Alternativa que dispensaria o verificador próprio?** Examinadas, **sem implementar**:
1. `pgsodium` (libsodium; Ed25519 `crypto_sign_verify_detached`) existe como extensão disponível, mas **não está instalada**, e a documentação do Supabase diz "DOES NOT RECOMMEND any new usage" (descontinuação prevista). Descartada como base de uma garantia nova.
2. `pgcrypto` (instalada) não verifica assinaturas; `pgjwt` só faz HMAC e não está instalada. HMAC não resolve o S28: a chave teria de estar no banco, alcançável pelo `service_role` via Vault.
3. **KMS/HSM externo** (chave não exportável; a Edge Function só chama "assinar") elimina o maior risco residual (leitura da chave por quem lê segredos ou implanta funções), mas exige infraestrutura externa nova, e o banco ainda precisaria verificar a assinatura. Fica como evolução, não como substituição.
4. **Selo de tempo / assinatura ICP-Brasil (PAdES)** externa, para validade jurídica: decisão institucional, complementar.

Recomendação: manter o B′. O verificador é curto, foi validado contra OpenSSL e WebCrypto e não depende de extensão.

### 11.3 Prontidão operacional (sem implantar)

| Ponto | Constatação |
|---|---|
| Dependências da Edge Function | Uma só externa: `npm:@supabase/supabase-js@2.45.4` (versão fixa). O resto é local: `pdf_oficial.ts`, `ttf.ts`, `assinatura.ts`, `fonte_roboto.ts` (≈ 240 KB); bem abaixo do limite de 20 MB. APIs do runtime usadas: `crypto.subtle`, `atob`, `TextEncoder`, `Deno.env`. Deno e Supabase CLI **não estão instalados** aqui: **nada foi executado no Deno**. |
| Chave PKCS#8 | O segredo é DER PKCS#8 em base64 (sem cabeçalho PEM). PEM colado por engano, base64 inválido, chave que não é RSA-2048 ou ausente → 500 `ASSINATURA_NAO_CONFIGURADA`, antes de gerar ou gravar qualquer coisa (SG07). Importada como não extraível. **Não testado no Deno** (só `webcrypto` do Node). Limites de segredo: ≤ 48 KiB (a chave tem ≈ 2,4 KB) e nome sem prefixo `SUPABASE_` (os nossos começam com `INVTEC_`). |
| CPU e memória | Limites hospedados: 2 s de CPU por requisição, 256 MB, 150/400 s de relógio. Medido só em Node (seção 9.2): PDF de 11.450 itens ≈ 0,6 s de CPU e 171 MB; JSON ≈ 228 MB (**o caminho mais pesado e o provável gargalo**). A assinatura RSA-2048 custa milissegundos. **Falta medir no runtime Edge** com ~11.450 itens (principalmente o JSON). |
| Quem alcança a chave privada | (1) Quem **implanta ou edita qualquer função do projeto** (os segredos são do projeto: basta `Deno.env.get`): membros com permissão de deploy e tokens de acesso (Management API, CLI, CI, MCP). (2) Quem tiver o arquivo gerado por `gerar_chave_assinatura.mjs` (fora do repositório, modo 0600) ou cópias dele. **Não verificado** se o painel ou a CLI revelam o valor de um segredo depois de criado (a documentação só mostra a listagem). A chave `service_role` **não** dá acesso a ela. |
| Papel da Edge Function | A função usa `supabase-js` com `SUPABASE_SERVICE_ROLE_KEY`, isto é, o papel `service_role`: **não** é superusuário (`rolsuper=false`), tem `BYPASSRLS` e não tem `statement_timeout` próprio, mas as chamadas passam pelo PostgREST (`authenticator`, 8 s). Executa os RPCs liberados a `service_role` e, **no Storage**, contorna RLS (pode substituir objetos depois do registro: risco 4). **Perigo maior:** `SUPABASE_DB_URL` (conexão direta, tipicamente como `postgres`: dono das tabelas do módulo, `CREATEROLE`, `BYPASSRLS`, não superusuário) é entregue **a todas** as funções do projeto por padrão; esta não a usa, mas qualquer outra pode. Quem consegue publicar uma função obtém a chave privada **e** poder de dono do banco (trocar chave pública ou verificador). |
| Função em produção hoje | Só a **v1** (`verify_jwt = true`), a versão antiga que aceita bytes do cliente. Registra pelo RPC de 7 args, que depois de `20261127100000` só aceita `CADERNO_EVIDENCIAS`. |
| Ordem das migrations | `20261126100000` → `20261127100000` → `20261128100000` (M1) → `20261128110000` (M2). **Defeito encontrado e corrigido:** fora de ordem, a `27` **passava sem a `26`** e deixava o módulo pela metade (sem verificação de integridade), e M1 e M2 também passavam por cima disso (os corpos plpgsql só são resolvidos na execução). Agora `27`, M1 e M2 **recusam com "Pré-requisito ausente" (55000), sem efeito colateral** (`inventario_ordem_migrations_test.mjs`, O1–O8: 8 PASS; reaplicação idempotente; a ordem alfabética dos arquivos é a ordem correta). O histórico de migrations da produção usa **versões e nomes diferentes dos arquivos do repositório**; por isso `supabase db push` não serve e a ordem tem de ser garantida manualmente (as guardas ajudam). |
| Implantação sem interromper o registro | **Não dá para ser perfeitamente contínua:** depois da `27`, a v1 não registra mais RELATORIO_GERAL (só o caderno), e a função nova só funciona depois de `27` + M1 + chave + segredos. Há uma janela (minutos) sem geração de documento oficial; documentos já registrados (hoje 0) não são afetados. Fazer fora de finalização e aprovação em curso: aplicar `26` (compatível com a v1) → `27` + M1 + chave pública + segredos + **implantar a função nova na sequência** → testar → M2. Se `verify_jwt` continuar `true`, chaves `sb_publishable_*` (não são JWT) seriam recusadas pela plataforma. |
| JSON e TXT: aprovação ou só registro? | **Só registro.** Apenas o `RELATORIO_GERAL` (PDF) é decidível: `inventario_documento_decidivel` recusa qualquer outro tipo com `DOCUMENTO_DEFINITIVO_INEXISTENTE`, e `submeter`/`devolver`/`aprovar` operam sobre ele. `EXPORTACAO_DADOS` (JSON) e `PACOTE_ANALISE` (TXT) são **gerados, registrados e assinados** (o banco confere o conteúdo byte a byte), mas **nunca aprováveis**. Os relatórios anteriores descreviam isto de forma inconsistente (o rótulo do teste SG18 dizia "gerados e aprovados" e a mensagem de entrega da etapa anterior repetiu o erro). Corrigido: SG18 só afirma geração, registro e assinatura, e **SG18b** prova a recusa de decidir e aprovar JSON e TXT. |

**O que falta para testar a Edge Function hospedada com segurança** (nada disso foi feito): (1) um ambiente **de teste** do Supabase (projeto ou branch), não criado aqui; (2) gerar um par de chaves **de teste** fora do repositório; (3) aplicar `26`, `27`, M1 e cadastrar a chave pública de teste como dono; (4) definir `INVTEC_ASSINATURA_CHAVE_PKCS8` e `INVTEC_ASSINATURA_KID` no ambiente de teste; (5) implantar a função e rodar o fluxo (campanhas pequena, média e ≈ 11.450 itens), lendo CPU, memória e tempo da plataforma e a duração dos RPCs (registro e texto canônico contra 8 s); (6) confirmar o papel de `SUPABASE_DB_URL` e se o valor de um segredo é legível pelo painel; (7) só então aplicar M2 e repetir os testes de recusa com a chave `service_role` de teste; (8) decidir o destino da chave (KMS) e quem terá permissão de deploy.
