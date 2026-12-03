# InvTec — Inventário: integridade do resultado congelado (migration `20261126100000`)

> **Atualização 2026-12-03:** a migration `20261126100000` foi **aplicada em produção** (pacote `implantacao/M26_*`), seguida de M27, M1 e M2. O texto abaixo é o
> registro anterior à aplicação. A reversão descrita aqui **não** deve ser usada agora: há resultado e documentos oficiais emitidos.

**Estado:** preparada e validada **apenas no PostgreSQL local descartável**. **Nada foi aplicado** no Supabase de produção nem em
outro ambiente. A implantação só ocorre depois de revisão e autorização expressa, **separada** desta preparação.

Arquivos:
| Arquivo | Papel |
|---|---|
| `supabase/migrations/20261126100000_add_inventario_integridade_resultado.sql` | migration (aditiva; reexecutável) |
| `supabase/manual/inventario_integridade_resultado_rollback.sql` | rollback não destrutivo (restaura os corpos originais byte a byte) |
| `supabase/manual/inventario_integridade_resultado_checks.sql` | pré, pós e verificação de cada resultado (somente leitura) |
| `supabase/tests/inventario_integridade_resultado_test.mjs` | verificações de INSERT não autorizado, adulteração, RPC direta, selo v2, registro de documentos, papéis e compatibilidade |
| `supabase/tests/inventario_integridade_migracao_test.mjs` | migration sobre dados legados + rollback + reaplicação |
| `lib/features/inventario/presentation/finalizacao/integridade_resultado.dart` | indicador e bloqueios da interface |

## 1. O que a migration faz

1. **Privilégios.** Revoga `INSERT/UPDATE/DELETE/TRUNCATE/REFERENCES/TRIGGER` de `service_role`, `anon` e `authenticated` nas 6 tabelas de
   evidência (`inventario_resultados`, `_resultado_itens`, `_correcoes_posteriores`, `_documentos`, `_aprovacoes`, `_eventos`).
   **Em produção é um no-op hoje** (verificado em leitura: só `postgres` escreve; `authenticated` só `SELECT`;
   `service_role` não tem privilégio algum nessas tabelas). Fica como defesa contra GRANT futuro.
2. **INSERT só dentro da finalização.** Dois triggers que decidem **apenas pelo estado gravado no banco** (sem variável de sessão, GUC, flag
   ou parâmetro que um chamador de SQL possa ligar):
   - item: campanha `EM_CONSOLIDACAO`, sem cabeçalho, versão vigente do escopo e bem pertencente ao escopo vigente;
   - cabeçalho: campanha `EM_CONSOLIDACAO`, versão vigente, **hash igual ao recalculado dos itens gravados**, indicadores batendo com os itens e itens cobrindo
     o escopo inteiro.
   Valem também para o dono da tabela. UPDATE/DELETE/TRUNCATE continuam bloqueados pelos triggers já existentes.
3. **Hash recalculado** (`private.inventario_hash_calcular/recalculado`): mesma fórmula de `finalizar_inventario`, sobre os dados efetivamente gravados. **O `hash_resultado` e a fórmula não mudam.**
4. **Selo v2 — cobertura integral do conteúdo** (`inventario_resultado_selos`, `private.inventario_selo_calcular`): um segundo SHA-256, em tabela própria imutável, que cobre
   **todas** as colunas de `inventario_resultados` (tipo, autor, data, justificativa, ressalvas, pendências, indicadores, contadores, ressalva de sincronização e o próprio `hash_resultado`) e de
   `inventario_resultado_itens` (resultado, conferências, datas de leitura, última leitura, **setor, localização, estado de conservação**). É gravado por trigger logo depois do cabeçalho, **sem alterar `finalizar_inventario`**.
   Resultados anteriores à migration e ainda íntegros são selados uma única vez (`origem = RETROATIVO`); resultado já comprometido **não** é selado e fica `SELO_AUSENTE`.
   Serialização canônica (jsonb com chaves fixas; timestamps em UTC com microssegundos): testada contra mudanças de fuso/estilo de data da sessão.
5. **Verificação somente leitura** `public.inventario_verificar_integridade_resultado(uuid)` (`STABLE`, `inventario.view`): `estado` `INTEGRO|COMPROMETIDO`, `falhas[]`
   (`HASH_DIVERGENTE`, `ITENS_NAO_RECONCILIAM`, `ITENS_VERSAO_DIVERGENTE`, `EVENTO_FINALIZACAO_DIVERGENTE`, `DOCUMENTO_HASH_DIVERGENTE`, `APROVACAO_HASH_DIVERGENTE`, `SELO_DIVERGENTE`, `SELO_AUSENTE`),
   `hash_gravado/recalculado`, `selo_gravado/recalculado/confere`. Não grava nada.
6. **Parada dura nas decisões.** `private.inventario_documento_decidivel` (ponto único de `aprovar_inventario`, `devolver_inventario` e das revisões) mantém o corpo atual e
   recusa com `55000` / `INTEGRIDADE_RESULTADO_COMPROMETIDA` se houver qualquer falha. Sem parâmetro de contorno.
7. **Parada dura no REGISTRO de documentos.** `registrar_documento_inventario` (service_role) e `inventario_pode_registrar_documento` (passo 1 da Edge Function, com o JWT do usuário) mantêm o corpo atual e
   acrescentam, **antes de qualquer retorno idempotente e de qualquer gravação**, a verificação de integridade:
   - falhas → `55000` / `INTEGRIDADE_RESULTADO_COMPROMETIDA` (mensagem cita os códigos);
   - **verificação indisponível** (função ausente, erro interno, retorno nulo) → `55000` / `INTEGRIDADE_INDISPONIVEL` (falha fechada: nada é gravado);
   - estouro de tempo (`statement_timeout`) → `57014` (a operação é cancelada; nada é gravado).
   Vale para os 4 tipos de documento (todos carregam a marca/hash do resultado congelado).

**Não muda:** nenhuma tabela existente, coluna, assinatura ou retorno de RPC; `finalizar_inventario`, `aprovar_inventario`, `devolver_inventario`, `confirmar_integridade_documento_inventario` e a Edge Function
**não são redefinidas nem alteradas**. Redefinidas (mesma assinatura, mesmos grants, corpo preservado + bloco de integridade): `inventario_documento_decidivel` (private),
`registrar_documento_inventario` e `inventario_pode_registrar_documento`. Nenhuma linha existente é reescrita (md5 das tabelas antes/depois, teste M23). A única tabela nova é `inventario_resultado_selos`.

## 2. Impacto nas funções existentes

| Função / objeto | Efeito |
|---|---|
| `finalizar_inventario` | **inalterada** (md5 igual); passa pelos 2 triggers de autoverificação e pelo trigger que grava o selo. Custo medido: ver §5. |
| `aprovar_inventario`, `devolver_inventario`, revisões | inalteradas; passam a recusar resultado comprometido (via `inventario_documento_decidivel`). Fluxo legítimo idêntico. |
| `registrar_documento_inventario` | **redefinida** (corpo + bloco de integridade). Resultado íntegro: comportamento idêntico, inclusive a resposta idempotente (`repetida`). Comprometido/indisponível: recusa sem gravar. |
| `inventario_pode_registrar_documento` | **redefinida** (idem). Mesmas chaves de retorno (`status`, `hash_resultado`, `versao_escopo`, `usuario_id`). |
| `confirmar_integridade_documento_inventario` | inalterada. |
| Edge Function `inventario-registrar-documento` | **sem alteração.** Já repassa `hint`/`code` das duas RPCs como `409 {erro, codigo}`; com resultado comprometido a recusa ocorre **no passo 1**, antes de receber/gravar bytes. |
| `inventario_resultado_final`, relatórios, RPCs de leitura | inalterados. |
| `registrar_correcao_posterior` | inalterada. |
| Flutter | método `verificarIntegridadeResultado`; indicador e bloqueios (ver §6); mensagens dedicadas para a recusa do registro. |

## 3. Riscos residuais (honestos)

1. **Dono do banco (`postgres`/`supabase_admin`/SQL Editor) não é contido.** Quem é dono pode `ALTER TABLE … DISABLE TRIGGER`, `SET session_replication_role = replica` ou substituir funções, e reescrever itens, hash, evento, documentos,
   aprovações **e o selo** de forma consistente: **não é detectado** (testes E02/E03). O selo eleva o custo (antes, alterar setor/localização/justificativa sem tocar no hash passava despercebido; agora exige reescrever também o selo — teste E02a),
   mas só uma âncora do hash/selo **fora do banco** (SEI, e-mail institucional, log append-only) resolve; **não está incluída**.
2. **O selo cobre apenas o conteúdo das duas tabelas de resultado.** Não cobre as tabelas de origem referenciadas por id (`inventario_leituras`, `inventario_encontrados`, `inventario_escopo_itens`, cadastro de patrimônio, setores/localizações): o resultado guarda o `id` da última leitura, não uma cópia dela.
3. **Selagem retroativa = confiança na primeira observação.** Resultado anterior à migration é selado como está (`origem = RETROATIVO`); adulteração **anterior** em coluna que o hash v1 não cobria (setor, localização, conservação…) passa a valer como original (teste M40).
   Em produção hoje: **nenhum resultado existe** — o risco é nulo agora e só existiria se resultados fossem criados antes da migration.
4. A verificação é `STABLE`: **não registra evento** quando detecta adulteração. Registrar exigiria uma RPC não estável chamada pelo app (opção futura).
5. **Janela `EM_CONSOLIDACAO`:** o dono pode reproduzir à mão o que `finalizar_inventario` faz (itens do escopo + hash coerente); os triggers garantem as mesmas invariantes, não a origem da chamada (teste E03).
6. Aprovações **já feitas** não são reavaliadas pela migration; a verificação é feita na decisão, no registro e sob demanda (BLOCO C do arquivo de checks).
7. **Documentos já registrados** não são removidos nem invalidados se o resultado ficar comprometido depois: apenas novos registros e decisões são recusados.
8. **Ordem de implantação Flutter × banco:** o app novo, falando com um banco **sem** a migration, mostra "verificação indisponível" e **bloqueia** registro/aprovação/devolução (falha fechada).
   Por isso: migration **antes** do app; no rollback, reverter o **app antes** da migration. O app **antigo** sobre o banco novo continua funcionando (nenhuma assinatura mudou); só vê as recusas como mensagens do servidor.
9. Histórico de migrations: em produção as versões registradas são `202611181xxxxx` (aplicadas pelo SQL Editor/MCP), diferentes dos nomes dos arquivos do repositório (`20261117…20261125`).
   Esta migration **não** deve ser aplicada com `supabase db push` sem antes reconciliar esse histórico (ele tentaria reaplicar as anteriores). Use o mesmo método usado até aqui (colar o arquivo inteiro).
10. **Evolução do esquema:** se uma coluna for acrescentada a `inventario_resultados` ou `inventario_resultado_itens`, o selo v2 não a cobrirá até a função de cálculo ser estendida (e isso invalidaria selos já gravados: exigiria `algoritmo = 'v3'`).
    O teste G01 falha se isso acontecer, como lembrete.

## 4. Procedimento seguro de implantação (NADA disto foi executado)

**Pré-requisitos:** backup/ponto de restauração confirmado; autorização expressa; ninguém finalizando/aprovando/registrando documentos durante a janela (a migration é rápida, mas é DDL com `ACCESS EXCLUSIVE` breve nas 2 tabelas de resultado).

1. **Pré-checagem** — `inventario_integridade_resultado_checks.sql`, BLOCO A. Esperado (produção, verificado em leitura em 2026-11-24): 1 campanha `EM_ANDAMENTO`; 0/0/0/0 resultados-itens-documentos-aprovações; nenhum privilégio de escrita
   de `service_role`/`anon`/`authenticated`; funções/triggers/tabela novos ausentes; **A7 = `906f4933f505c115808cf22f6ad5433c`** (`inventario_documento_decidivel`) e
   **A9 = `65cca0b5394f4c562d76a2d739c16ac9 / 0012692789f299742b59b7fdfa2caf9c`** (`registrar_documento_inventario` / `inventario_pode_registrar_documento`). Divergiu → **parar**.
2. **Homologação primeiro** (se existir outro ambiente; o projeto não tem): aplicar e executar os testes que forem possíveis. Sem ambiente de homologação, a validação equivalente já foi feita no PostgreSQL local descartável.
3. **Aplicar** a migration inteira (um único arquivo) no SQL Editor.
4. **Pós-checagem** — BLOCO B (esperado B1=9, B2=4, B3=true, B4=true/false, B5=0, B6=0, B7=true/true/false, B8 e B9 = md5 de antes, B10=`true / true / false / true / false`, B11=`true / true / 0 / true`, B12=0) e **BLOCO C** (nenhuma falha).
5. **Teste funcional de fumaça no próprio ambiente, sem escrever em campanha real:** como usuário com `inventario.view`, chamar `inventario_verificar_integridade_resultado` numa campanha **sem** resultado → `P0002` (esperado; prova que a função existe e autoriza).
   **Não** finalizar, aprovar nem registrar documento na campanha `TESTE-GETEC-2026-01` para testar.
6. **Só então** publicar o app com a parte Flutter (indicador/bloqueios/mensagens).
7. **Rollback**, se necessário: reverter o app, aplicar `inventario_integridade_resultado_rollback.sql` e conferir o BLOCO D (D1=0, D2=md5 original do `decidivel`, D3=md5 originais de registrar/pode). O rollback não apaga dado algum, mantém a tabela de selos (inerte) e não devolve privilégios (que em produção não existiam).

## 5. Resultados dos testes locais (PostgreSQL 17, banco descartável)

Última bateria completa (PostgreSQL 17 descartável, cada suíte em banco recém-criado; conjunto de migrations "de produção" e conjunto completo do repositório):

| Suíte | Resultado |
|---|---|
| f12 / f3 / f4 / f5 / f51 / f6a / f6c1 / f6c2 / f6c3 | 60 / 74 / 66 / 132 / 43 / 7 / 61 / 41 / 45 aprovados |
| finalização (validação do fluxo) | 117 aprovados (também **sem** a migration) |
| integridade do resultado (inclui selo v2 e registro de documentos) | 240 aprovados |
| migração sobre dados legados + rollback + reaplicação | 34 aprovados |
| carga (11.450 bens) | 11 aprovados (7 sem a migration) |
| posse | 46 aprovados |
| contratos Flutter × RPC | 66 conferidos, 0 problema |
| esquema local × produção | compatível |
| rollback total do módulo | restaura o catálogo |
| Flutter | `flutter analyze` sem problemas; 2.649 testes aprovados (7 ignorados) |

Teste de mutação: devolvendo `registrar_documento_inventario` e `inventario_pode_registrar_documento` aos corpos originais, 50 verificações da suíte de integridade FALHAM (os testes não são vácuos).

Desempenho com 11.450 bens (3 execuções cada): `finalizar_inventario` 396–508 ms sem a migration × 544–689 ms com ela (≈ +0,18 s: custo do selo, ≈ 0,11 s, e dos triggers); verificação de integridade ≈ 0,25 s;
cálculo do selo ≈ 0,11 s; `registrar_documento_inventario` com a verificação ≈ 0,13 s; `inventario_pode_registrar_documento` ≈ 0,15 s. Todos muito abaixo do `statement_timeout` padrão.

## 6. Interface Flutter

- `VerificacaoIntegridade.fromJson` só devolve **íntegro** quando `estado='INTEGRO'`, `integro=true`, `falhas=[]`, `hash_confere=true` e, se o servidor informar `selo_confere`, ele for `true`; resposta malformada lança e vira **indisponível**.
- Três estados distintos na tela: **íntegro** (chip verde), **comprometido** (aviso vermelho com os motivos em PT-BR) e **verificação indisponível** (aviso amarelo; **não** significa íntegro), mais **verificando**.
- Registrar relatório definitivo, aprovar, devolver e submeter revisão só habilitam com **íntegro**. A geração de relatórios (PDF/CSV/JSON) continua como antes, sem alterar seu conteúdo.
- O provider não usa retry automático (a falha aparece de imediato como "indisponível").
- Mensagens dedicadas para `INTEGRIDADE_RESULTADO_COMPROMETIDA`, `INTEGRIDADE_INDISPONIVEL`, `RESULTADO_IMUTAVEL` e `RESULTADO_INCONSISTENTE`; o `codigo` devolvido pela Edge Function no registro recusado usa as mesmas mensagens.
