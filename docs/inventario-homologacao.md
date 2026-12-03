# Inventário — homologação (Fase 6B.1)

> **Atualização 2026-12-03:** foi concluída em produção a homologação **documental** (geração, assinatura, download e aprovação de PDF; geração, assinatura e
> download de JSON e TXT) — ver `supabase/manual/implantacao/M2_LEIA-ME.md`. **O módulo como um todo continua não homologado**: interface Android/Windows,
> scanner, armazenamento offline em aparelho, evidências e `CADERNO_EVIDENCIAS` seguem pendentes. O restante deste documento é o registro anterior.

> **Estado real: o módulo de Inventário NÃO está homologado.** A integração Flutter ↔ Supabase nunca foi
> exercitada contra um serviço real, o armazenamento local cifrado não foi testado num aparelho, e o scanner
> não foi testado com hardware. Os números abaixo estão separados por CATEGORIA e não se somam para "homologado".

## 1. Categorias de resultado (Fase 6B.1)

| Categoria | O que foi executado | Resultado |
|---|---|---|
| **Simulados** (Flutter, fakes/HTTP simulado/arquivos locais) | `flutter test` completo | **2.495 aprovados, 0 falhas, 7 pulados** |
| **PostgreSQL direto** (SQL local, sem Supabase) | 7 suítes das Fases 1–6A | **428 aprovados, 0 falhas** (60+74+66+132+43+46+7) |
| **PDFium real (leitor de PDF)** — extração de texto do PDF gerado | 6 testes de PDF/TXT | aprovados (inclui extração real pelo PDFium e render visual) |
| **Supabase real** | nada | **NÃO EXECUTADO** (7 testes pulados) |
| **Dispositivos reais** | nada | **NÃO EXECUTADO** |

## 2. Ambiente de homologação Supabase — bloqueio e procedimento

**Situação:** não havia projeto de homologação acessível: `env/homologacao.env` não existe (apenas o `.example`),
não há Docker nem Supabase CLI, e nenhuma variável `INVTEC_REAL_*` foi fornecida. O MCP do Supabase disponível na
sessão aponta para PRODUÇÃO e **não foi usado** (regra: nada de inventário em produção). Nenhum bloqueio de segurança
foi contornado.

**O que falta (precisa de você):** um projeto Supabase EXCLUSIVO de homologação (ou Supabase local via Docker) e
usuários fictícios. Procedimento:
1. Criar o projeto de homologação (ou `supabase start`). Copiar `env/homologacao.env.example` → `env/homologacao.env`
   com a URL e a chave **pública** (`anon`/publishable) dele. **Nunca** `service_role` no app nem nos testes.
2. Aplicar `supabase/migrations/*.sql` na ordem do nome — o schema base (20260910…) até 20261116 e depois
   20261117100000 → 20261122100000 (inventário). Conferir que o projeto de homologação tem o mesmo schema base.
3. Criar 4 usuários fictícios (+1 opcional sem `inventario.view`) e ajustar `public.profiles`
   (`perfil`, `ativo=true`, `access_status='ACTIVE'`). Criar o setor GETEC fictício e ≥ 3 patrimônios
   DISPONIVEL com tombamentos fictícios (inclua um com zeros à esquerda).
4. Exportar as variáveis (valores só na sua máquina/CI; não versionar):
   `INVTEC_REAL_AMBIENTE=homologacao`, `INVTEC_REAL_URL`, `INVTEC_REAL_ANON_KEY`,
   `INVTEC_REAL_{ADMIN,GESTOR,OPERADOR,CONSULTA}_{EMAIL,PASSWORD}`, `INVTEC_REAL_GETEC_SETOR_ID`,
   `INVTEC_REAL_TOMB_A`, `INVTEC_REAL_TOMB_B` (+ opcionais `INVTEC_REAL_SEMVIEW_*`, `INVTEC_REAL_PRODUCAO_REF`).
5. `flutter test test/integracao_real/inventario_supabase_real_test.dart`

**Proteções contra produção no teste:** exige `INVTEC_REAL_AMBIENTE=homologacao`; recusa se a URL for igual à
`SUPABASE_URL` do `.env` da raiz ou contiver `INVTEC_REAL_PRODUCAO_REF`; recusa chave contendo `service_role`; cancela a
campanha criada ao final.

**Cobertura do teste real (escrito, NUNCA executado):** login real das 4 contas e `minhas_permissoes` por perfil;
campanha GETEC com `setores.id` real, prévia e equipe; operações negadas a OPERADOR/CONSULTA/GESTOR (global);
Realtime recebido pelo painel autorizado e (opcional) usuário sem permissão; sessão e envio **automático** pelo
`ConferenciaServico` com fila cifrada e cliente real; reenvio idempotente (mesmo UUID → DUPLICADA); sessão **reservada**
com envio **parcial** (o restante fica local); contagem única (mesmo bem em 2 sessões = 1) e divergência
`NAO_IDENTIFICADO`; campanha suspensa (leitura fica local; nova sessão recusada) e retomada. **Itens 1–12 do pedido só
serão considerados validados depois que esse teste passar contra o ambiente real.**

## 3. Segurança do armazenamento offline

**Implementado e testado (arquivos reais, AES-GCM real, storage seguro simulado):**
* Cada linha do diário é cifrada com **AES-256-GCM** (pacote `cryptography`, nonce aleatório por linha). O usuário e a sessão
  entram como **dado autenticado**: copiar um arquivo para outro usuário/sessão falha na autenticação.
* **Chave por usuário** no armazenamento seguro do sistema (`flutter_secure_storage`: Android Keystore / Windows Credential Locker),
  nunca junto dos dados. Se a chave sumir e existirem dados cifrados, o app **não** gera chave nova nem mexe nos arquivos:
  mostra "dados protegidos, chave indisponível" (os arquivos continuam recuperáveis se a chave voltar).
* **Migração** dos diários antigos (texto puro, formato da 6B): lidos e reescritos cifrados no primeiro carregamento
  (temporário + rename; sem resíduo em texto puro).
* **Recuperação:** cauda truncada ou linha adulterada vai para **quarentena** (`.quarentena`, também cifrada), o diário é
  reescrito limpo e a interface **avisa** (nada é descartado em silêncio). Linhas íntegras nunca são perdidas.
* **Isolamento:** pasta por usuário; avisos de pendências de outros usuários usam um índice só de **contagens**
  (sem tombamentos, sem decifrar nada alheio). Guarda estática: o módulo não usa `print/debugPrint/log`.
* Bug real encontrado e corrigido na 6B: append após cauda truncada perdia a leitura nova.

**NÃO verificado / impedimentos para uso institucional (não declarar homologado):**
* `ProvedorChaveSecureStorage` (Keystore/Credential Locker) **não foi exercitado em aparelho real** — só com o armazenamento
  simulado do pacote. No **Windows**, `flutter_secure_storage` exige componentes de build (ATL do Visual Studio): o build
  Windows com o novo pacote **não foi executado**.
* Não há proteção contra um atacante com o aparelho **desbloqueado e a sessão do app aberta**, nem contra root/depuração.
* Backups do Android (`allowBackup`) podem copiar o diário cifrado (a chave fica no Keystore, que não é copiado → backup ilegível, o que
  é seguro mas significa perda de fila ao restaurar) — comportamento a decidir/documentar.
* Sem política de retenção/limpeza (leituras confirmadas permanecem cifradas no aparelho).

## 4. PDF e TXT das listas de conferência (não é o relatório institucional)
* Aviso "Helvetica has no Unicode support": **era real** (fonte padrão). Corrigido: PDF usa **Roboto** (Apache-2.0, a mesma
  do SDK do Flutter; licença em `assets/fonts/roboto_license.txt`), embutida. TXT agora é UTF-8 **com BOM**, com acentos.
* Verificado: o **PDFium extraiu do PDF real** acentos (ç ã õ ê ü ñ Ø), aspas curvas, `&`, `<>`, `%`, "Sala 3ª Andar — Coordenação",
  gerência, equipamento, tombamentos com zeros e `À É … /ç`, texto longo (token de 150 caracteres sem espaços, quebrado em pedaços,
  recuperado inteiro), paginação de 400 leituras ("Página N de N"). **Inspeção visual** da página renderizada: acentuação e layout corretos.
* Limite: fontes só cobrem Latin; emojis/CJK não são suportados.

## 5. Scanner e dispositivos reais — checklist (NÃO EXECUTADO)
Marque após executar em aparelho/janela reais:
- [ ] Android: câmera abre/fecha ao pausar, sair e voltar (sem câmera presa).
- [ ] Etiquetas pequenas, brilho, ângulo, parcialmente danificadas — taxa de leitura aceitável.
- [ ] Debounce: câmera fixa 10 s na mesma etiqueta gera UMA leitura; afastar > 3 s e voltar gera outra.
- [ ] Zeros à esquerda (`00045872`) e alfanuméricos (`AB-12x`) chegam exatos ao servidor.
- [ ] Digitação manual no Android e no Windows (foco, Enter, teclado).
- [ ] Leitor USB (HID teclado) no Windows: digita no campo e envia Enter.
- [ ] Perda e retorno da conexão: leituras ficam "aguardando envio" e sobem sozinhas (modo automático).
- [ ] Matar o app com leituras pendentes: ao reabrir, a fila está íntegra e cifrada.
- [ ] Troca de usuário no mesmo aparelho: dados do outro não aparecem; aviso de pendência aparece.
- [ ] Exportar TXT/PDF e abrir no aparelho (acentos corretos).
- [ ] Build Windows com `flutter_secure_storage`; chave persiste entre execuções.

**OCR/estabilizador existentes (análise de código, sem alterar o scanner antigo):** `ScannerEstabilizadorLeitura` é domínio puro
(relógio injetável, janelas configuráveis) e é reaproveitável sem mudanças. `ScannerLeituraOrquestrador` exige `PatrimonioRepository`
e `PatrimonioOcrService` e resolve tombamentos no cadastro — para usá-lo na conferência seria preciso um adaptador (ou extrair uma
interface), o que é uma refatoração do scanner antigo; **não feita**. Reuso fica para a Fase 6C+ com testes de regressão dedicados.

## 6. Pendências e impedimentos para homologação
1. Ambiente Supabase de homologação + execução do teste real (itens 1–12) — **impedimento principal**.
2. Teste em aparelho real da cifra/Keystore e build Windows com o novo pacote.
3. Checklist de hardware acima.
4. Decisão sobre backup do Android e retenção local.
5. Fotografias, relatório definitivo, consolidar/finalizar/aprovar na interface (fases futuras, não iniciadas).


---

# Fase 6C — Evidências, documentação definitiva e aprovação

> **Estado real continua: NÃO HOMOLOGADO.** Tudo abaixo foi testado com fakes, HTTP simulado, PostgreSQL local isolado (com `storage` de FIXTURE) e PDFium. **Nenhum teste rodou contra Supabase real (nem Storage, nem Edge Function), nenhum em aparelho.** Aprovação interna ≠ assinatura eletrônica ≠ homologação externa.

## 7. Categorias de resultado (Fase 6C)

| Categoria | O que foi executado | Resultado |
|---|---|---|
| **Simulados** (Flutter) | `flutter test` completo | ****2.577 aprovados, 7 pulados.** Na execução completa 1 teste de desempenho (2.000 leituras cifradas, limite 60 s) estourou por carga da máquina (rodando junto das suítes PostgreSQL: 84 s); isolado passa em ~10 s** |
| **PostgreSQL direto** (local, sem Supabase) | 10 suítes: f12 60, f3 74, f4 66, f5 132, f51 43, f6a 7, **f6c1 61, f6c2 41, f6c3 45**, posse 46 | **575 aprovados, 0 falhas** |
| **PDFium real** | extração de texto e render PNG do Relatório Técnico (inclui 253 páginas sintéticas) e do caderno | aprovados |
| **Supabase real** (Storage, Edge Function, RLS, Realtime) | nada | **NÃO EXECUTADO** (7 testes de integração real continuam pulados) |
| **Dispositivos reais** | nada | **NÃO EXECUTADO** |

`flutter analyze`: sem problemas.

## 8. O que cada camada provou (e o que NÃO provou)
| Item | Provado em | Falta provar em |
|---|---|---|
| Políticas de foto, RPCs de evidência, RLS/policies de Storage | PostgreSQL com fixture | Supabase real (Storage de verdade) |
| Cifra, reinício, upload retomável, troca de usuário, quarentena | testes Flutter (arquivos locais, chave em memória) | aparelho (Keystore/Keychain, câmera) |
| Relatório PDF (estrutura, sumário, zeros, SEI, exceções, 3.000 bens) | PDFium + inspeção visual de PNG | leitura por pessoa em produção; impressão |
| RPCs de dados do relatório (congelado, paginação, permissões) | PostgreSQL | volumes reais |
| Fluxo de documentos (`registrar_`/`confirmar_`, bucket, policies, aprovação, devolução, revisão) | PostgreSQL (Storage fixture) | Supabase real |
| **Edge Function** | **nada além de revisão de código** (sem Deno no ambiente) | implantar em TESTE e executar o roteiro abaixo |
| Chamada do app à Edge Function (URL, cabeçalhos, bytes, erros 403/422) | HTTP simulado | Supabase real |

## 9. Roteiro de homologação do fluxo de documentos (NÃO EXECUTADO)
Pré-requisito: projeto Supabase **de teste** com as migrations 20261123/24/25 aplicadas e a função implantada (`supabase functions deploy inventario-registrar-documento`), sem service_role no app.
1. Campanha finalizada → *Documentos → Gerar documentos* → **registrar relatório definitivo**. Esperado: revisão 1, "Integridade confirmada", hash do servidor = hash local.
2. Repetir o registro com o mesmo arquivo: `repetida=true`, sem revisão 2.
3. Enviar um PDF qualquer (sem a marca do resultado) pelo cliente HTTP: **422 ARQUIVO_INVALIDO**.
4. Chamar a função como OPERADOR/CONSULTA: **403**.
5. Tentar `storage.upload`/`update`/`remove` no bucket `inventario-documentos` com o token de um usuário: **negado**.
6. Aprovar com aprovador independente (política `EXIGE_OUTRO_APROVADOR`); autoaprovação do finalizador: recusada.
7. Devolver, registrar nova revisão, submeter revisão, aprovar; conferir "versão aprovada vigente × revisão pendente".
8. Baixar documento verificado (hash conferido); adulterar o arquivo no bucket (como admin do projeto) e confirmar que o app **recusa** o download.
9. Fotos: política obrigatória → foto só "cumprida" após confirmação; upload interrompido/retomado; usuário B não lê fotos de A sem `inventario.view`.
10. Exceção administrativa ao bloqueio: registrar (ADMIN), mover bem pelo fluxo normal, conferir `inventario_excecoes_uso` e a marcação "EXCEPCIONAL" no relatório.

## 10. Hardware, desempenho e segurança — pendências
- Câmera Android (captura, compressão, galeria pública **não** usada), seleção de arquivo no Windows, `flutter_secure_storage` (Keystore/DPAPI), restauração de backup sem dados cifrados.
- Desempenho: geração do relatório em Isolate foi medida só em máquina de desenvolvimento (253 páginas ≈ 12 s); medir em celular de entrada. Download de muitas evidências para o caderno é sequencial.
- Segurança a revisar: política do bucket `inventario-documentos` e limite de 200 MB em Supabase real; limite de corpo das Edge Functions do plano contratado; rotação de chaves; retenção/limpeza das fotos no Storage (hoje: nunca apaga).
- Logotipos institucionais da GETEC/SEMAD-GO: **não há arquivo autorizado no projeto** — a capa usa só o logotipo do InvTec.

## 11. Próximos passos até a homologação
1. Ambiente Supabase de homologação (migrations 6C aplicadas) + implantar a Edge Function.
2. Executar o roteiro da seção 9 e o teste real (`test/integracao_real/`, `INVTEC_REAL_*`).
3. Checklist de hardware (seção 5) + câmera/foto em aparelho.
4. Revisão do Relatório Técnico por um responsável da GETEC (texto institucional, campos de assinatura).
5. Só então considerar publicação — **não autorizada** nesta fase.


---

# Preparação da integração real (2026-11-18)

> Continua **NÃO HOMOLOGADO / NÃO ATIVADO**. Nada foi aplicado no Supabase atual; só houve consultas de leitura. O procedimento de ativação está em `supabase/manual/inventario_deployment_procedure.md` (pré-checagem, 11 migrations em ordem, pós-checagem, Edge Function, validação, rollback).

## 12. O que foi verificado nesta etapa
| Verificação | Como | Resultado |
|---|---|---|
| Produção × migrations (somente leitura) | colunas, enums, triggers de `patrimonios`, catálogo de permissões, funções `has_permission/has_perfil`, buckets, publicação Realtime | **compatível**; produção tem posse (20261116) e **não** tem 20261022/23 (retificação/importação em lote) |
| Inventário **sem** as migrations ausentes em produção | base idêntica à de produção + 11 migrations | **aplicam sem erro; 9 suítes passam** (`supabase/tests/inventario_compat_producao.mjs` compara o esquema) |
| Contratos Flutter × PostgreSQL | `supabase/tests/inventario_contratos_flutter.mjs` extrai todas as chamadas `_rpc`/`.rpc` e tabelas do código Dart e confere nomes/obrigatoriedade dos parâmetros | **65 contratos, 0 divergências** |
| Volume de produção (11.450 bens, sintético) | `supabase/tests/inventario_carga_test.mjs` | abrir 0,8 s; 5.000 leituras em 10 lotes de 500 ≈ 17 s (~1,8 s/lote); finalizar 0,45 s; relatório paginado completo 0,8 s |
| Rollback | aplicar → `inventario_rollback.sql` → catálogo idêntico à base | **restaura** tabelas, colunas, funções, triggers, policies, permissões, Realtime |
| `service_role` | busca em `lib/`, `android/`, `windows/`, `assets/`, `pubspec.yaml` | só em comentários; nenhuma credencial no app |
| Build Android debug | `flutter build apk --debug` | **OK** (não publicado) |
| Build Windows debug | `flutter build windows --debug` | falhava por falta do componente ATL; **compila após a instalação** (seção 14) |

## 13. Incompatibilidades/falhas reais encontradas e corrigidas
1. **Finalização lenta logo após carga em massa** (6–8,7 s para 11.450 itens, acima do `statement_timeout` padrão de 8 s do Supabase para `authenticated`): sem estatísticas o planejador escolhia plano ruim. Correção: `ANALYZE` **condicional** (só quando há >500 ou >10 % de modificações desde o último analyze) dentro de `finalizar_inventario` (migration 20261123, ainda não aplicada) → ~0,2–0,45 s; em operação normal nenhuma manutenção extra. Regressão: `inventario_carga_test.mjs` (C02, C05, C06).
2. **Interface permitia aprovar/devolver só pelo perfil**; o banco exige também `inventario.aprovar`. A tela agora exige a permissão (teste de regressão no UI).
3. **Isolate do relatório** capturava o completer do método `async` (falha "object is unsendable" fora do ambiente de teste simples): fechamento isolado em função não assíncrona (corrigido na 6C; teste de widget cobre).

## 14. Windows — requisito ATL (RESOLVIDO em 2026-11-18)
`flutter_secure_storage` (cifra do diário offline) exige o componente **"C++ ATL"** do Visual Studio Build Tools. Foi **instalado**
(`Microsoft.VisualStudio.Component.VC.ATL`, VS Build Tools 2026) por decisão do responsável; **nenhum recurso de segurança foi removido**.
`flutter build windows --debug` agora **compila** (`build\windowsdunner\Debug\invtec.exe`; não publicado; o funcionamento da cifra
em execução no Windows continua sem teste).

## 15. Limites que continuam
- **PDFs forjados (decisão 2026-11-18):** a geração atual serve a testes de integração; **aprovação institucional definitiva NÃO liberada** até a limitação ser tratada. Os documentos registrados trazem `gerador = …conteudo-nao-regenerado-no-servidor…` e a tela avisa. A Edge Function confere tipo, integridade, marca do resultado e calcula o hash no backend, mas **não regenera** o relatório: um GESTOR/ADMIN autorizado poderia enviar um PDF diferente que contenha a marca. Mitigações existentes: o aprovador vê o SHA-256, o documento registra quem o enviou (`gerador`), política "outro aprovador" e download com hash conferido. Regeneração no servidor seria nova construção — não feita.
- Storage, Edge Function, Realtime e RLS **reais** continuam sem execução. `BEGIN/ROLLBACK` não os valida; por isso a pós-checagem consulta o catálogo depois de aplicar.
- Efeito colateral da validação em produção: registros de inventário são **imutáveis** (só o rollback completo remove).

## 16. Escopo da campanha de teste (decisão 2026-11-18)
GETEC (`e07e6bbd-7755-49dd-93e2-856047358d50`) com critério de situação `EM_USO` = **4 bens reais** (`2318027, 2342969, 4041082, 504797`), sem
bloqueios. Os bens GETEC são 1.372 (1.368 DISPONIVEL + 4 EM_USO; organização: 11.446). Nenhuma RPC do inventário escreve em `patrimonios`,
`movimentacoes` ou posse. Roteiro e verificações por passo: `supabase/manual/inventario_deployment_procedure.md`.
