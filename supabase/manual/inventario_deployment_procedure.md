# InvTec — Inventário Patrimonial: aplicação controlada no Supabase ATUAL

Mesmo método do módulo de usuários/posse: um passo por vez, pré e pós-checagem somente leitura, **sem segundo projeto,
Docker ou staging**. Nada daqui foi executado em produção. **A primeira alteração só ocorre após autorização expressa**
(ver "PORTÃO DE AUTORIZAÇÃO"). **Não há rollback automático**: qualquer falha → parar e decidir (rollback manual:
`inventario_rollback.sql`).

## Decisões vigentes (2026-11-18)
- Aplicar as **11 migrations** abaixo, os **2 buckets privados**, o Realtime (5 tabelas) e a **Edge Function**.
- As 4 migrations antigas de outubro (`20261022140000/140100`, `20261023150000/150100`) **NÃO** são aplicadas.
- Validação com **campanha de teste identificada, sem bloqueios patrimoniais**.
- **PDF:** a geração atual serve a testes de integração. `hash + marca` **não** provam a autenticidade do conteúdo (o servidor
  não regenera o relatório). **Aprovação institucional definitiva fica NÃO liberada** até essa limitação ser tratada; as
  aprovações feitas nos testes valem só para a campanha de teste. Os documentos registrados trazem em `gerador` o rótulo
  `conteudo-nao-regenerado-no-servidor`.
- Windows: criptografia mantida; requisito C++ ATL instalado (nenhum recurso de segurança removido).
- `finalizar_inventario` só executa `ANALYZE` quando as estatísticas estão defasadas (>500 ou >10 % de modificações desde o
  último analyze); em operação normal não há manutenção extra (teste `inventario_carga_test.mjs`, C05/C06).

## PASSO 0 — Backup
Confirmar em Database > Backups o último backup (ou anotar o horário para PITR). Opcional: `pg_dump`.

## PASSO 1 — Pré-checagem (já executada em leitura; refazer imediatamente antes de aplicar)
`supabase/manual/inventario_pre_checks.sql`. Esperado: A=true, B=2, C=0, D=0, E=GETEC `e07e6bbd-7755-49dd-93e2-856047358d50`, F=true,
I=0, J≥1, N sem `inventario-*`. (Total da organização: 11.446 bens; **GETEC: 1.372** — 1.368 DISPONIVEL + 4 EM_USO.)

## PORTÃO DE AUTORIZAÇÃO
Só prosseguir quando o responsável autorizar, após ver a saída da pré-checagem.

## PASSOS 2–12 — Migrations, nesta ordem (um arquivo por vez)
Aplicar cada arquivo **inteiro**; depois conferir a linha da tabela com `inventario_passo_check.sql` (abaixo). Divergiu = parar.

| Passo | Migration | tabelas | RPCs | permissões | gatilhos bloqueio | policies Storage | tabelas Realtime | buckets |
|---|---|---|---|---|---|---|---|---|
| 2 | `20261117100000_add_inventario_fundacao` | 6 | 4 | 4 | 0 | 0 | 0 | 0 |
| 3 | `20261117110000_add_inventario_bloqueio` | 9 | 8 | 4 | 2 | 0 | 0 | 0 |
| 4 | `20261118100000_add_inventario_conferencia` | 15 | 14 | 4 | 2 | 0 | 0 | 0 |
| 5 | `20261119100000_add_inventario_painel` | 15 | 21 | 4 | 2 | 0 | 5 | 0 |
| 6 | `20261120100000_add_inventario_consolidacao` | 18 | 29 | 5 | 2 | 0 | 5 | 0 |
| 7 | `20261120110000_add_inventario_aprovacao` | 20 | 34 | 5 | 2 | 0 | 5 | 0 |
| 8 | `20261121100000_add_inventario_aprovacao_revisoes` | 20 | 36 | 5 | 2 | 0 | 5 | 0 |
| 9 | `20261122100000_add_inventario_equipe_leitura` | 20 | 38 | 5 | 2 | 0 | 5 | 0 |
| 10 | `20261123100000_add_inventario_evidencias` (**cria bucket `inventario-evidencias`**) | 22 | 41 | 5 | 2 | 2 | 5 | 1 |
| 11 | `20261124100000_add_inventario_relatorio_dados` | 22 | 47 | 5 | 2 | 2 | 5 | 1 |
| 12 | `20261125100000_add_inventario_documentos_fluxo` (**cria bucket `inventario-documentos`**) | 22 | 49 | 5 | 2 | 3 | 5 | 2 |

`supabase/manual/inventario_passo_check.sql` (somente leitura) devolve essas 7 contagens. Em seguida a **pós-checagem completa**
(`inventario_post_checks.sql`) após o passo 12; além disso, `public.patrimonios`/`movimentacoes` devem ter as mesmas contagens
da pré-checagem. A aplicação não cria dados nem altera bens.

## PASSO 13 — Edge Function (somente depois do pós-check limpo)
Criar `inventario-registrar-documento` com `supabase/functions/inventario-registrar-documento/index.ts`, **Verify JWT ligado**, sem
segredos (as chaves da plataforma são injetadas; nenhuma está no app). Conferir `list_edge_functions` e fazer uma chamada **sem**
token (esperado 401) e outra com token de OPERADOR (esperado 403).

## PASSO 14 — Campanha de TESTE (escopo reduzido com as regras atuais)
- **Escopo:** gerência **GETEC** (`setores.id` acima) com critério de situação **`EM_USO`** → hoje **4 bens** (`2318027`, `2342969`,
  `4041082`, `504797`). É um critério já suportado (`criterios_status`); nada é inventado. **Antes de confirmar**, usar a prévia
  (`inventario_previa_escopo`) e exigir "4 previstos"; se o número mudou (um bem trocou de situação), parar e reavaliar.
- **Identificação:** nome `TESTE DE INTEGRAÇÃO — NÃO É INVENTÁRIO OFICIAL`, identificação `TESTE-GETEC-2026-INT`, descrição explicando.
- **Sem bloqueios:** não ativar bloqueio de gerência nem global (os gatilhos ficam instalados, mas inertes sem bloqueio ativo).
- **Bens reais não são alterados:** nenhuma RPC do inventário escreve em `patrimonios`, `movimentacoes` ou posse (verificado por busca
  nas migrations); divergências nunca mudam cadastro. Registros do inventário são imutáveis (só `inventario_rollback.sql` remove).
- **Equipe:** 1 coordenador (GESTOR) + 1 conferente (OPERADOR), usuários reais existentes.
- **Roteiro:** abrir → sessão → ler os 4 bens (scanner e digitação) → foto (política `OPCIONAIS`) → acompanhamento/Realtime em 2 aparelhos →
  consolidar → finalizar → gerar → **registrar relatório** → conferir hash do servidor × local → baixar com conferência → aprovar
  **somente como teste** → (opcional) devolver/revisar. Verificar: Storage privado (token de usuário não consegue `upload`/`update`/`remove`
  em `inventario-documentos`), Edge 401/403/422, exceções de bloqueio **não** são testadas (exigiriam bloqueio).

## Reversão
Sem rollback automático. Manual: `inventario_rollback.sql` (apaga dados do inventário), depois esvaziar/excluir os 2 buckets no painel e
remover a Edge Function.

## Complemento — integridade do resultado congelado (migration `20261126100000`, **APLICADA em produção**; ver `implantacao/M2_LEIA-ME.md`)
Migration aditiva posterior ao passo 12, com procedimento, pré/pós-checagem e rollback próprios:
`inventario_integridade_resultado_procedimento.md`, `inventario_integridade_resultado_checks.sql` e `inventario_integridade_resultado_rollback.sql`.
Só aplicar com autorização expressa e **antes** de publicar a versão do app que mostra o indicador de integridade (ordem inversa no rollback).
