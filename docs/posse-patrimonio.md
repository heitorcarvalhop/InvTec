# Controle de Posse do Patrimônio

> **Status: migration APLICADA em produção em 2026-11-16 (versão registrada `20261116164545`,
> sem backup manual prévio, por decisão do responsável).** Falta distribuir a versão Android
> (APK de teste 1.5.0+17 gerado, não publicado). A 1.5.0+16 continua funcionando.
> Observação: no SQL aplicado via MCP os comentários foram omitidos e o NBSP da função
> `private.normalizar_nome_posse` foi reescrito como `E'[\\s\\u00a0]+'` (equivalente).

Registro **operacional** de *quem está com o equipamento*, por nome digitado
livremente, independente de gerência/localização. **Não** substitui termo de
responsabilidade/guarda oficial, **não** é movimentação, **não** gera SEI.

## 1. Arquitetura

```
Flutter (lib/features/patrimonios/posse/)         Supabase / PostgreSQL
  domain/   posse_nome, posse_historico_item,       migration 20261116100000_add_posse_patrimonio.sql
            posse_repository                          ├─ patrimonios.posse_atual_nome
  data/     posse_repository_supabase  ── RPC ──►     ├─ permissão patrimonio.alterar_posse
  presentation/ PosseSection, PosseHistoricoCard,     ├─ patrimonio_historico_posse (imutável, RLS)
            AlterarPosseDialog, posse_permissao       └─ alterar_posse_patrimonio (SECURITY DEFINER)
```

Repositório próprio (`PosseRepository`), sem novos métodos em
`PatrimonioRepository` — nenhum fake/implementação existente foi afetado.
A tela de detalhe (`patrimonio_detail_page.dart`) só ganhou 2 widgets.

## 2. Campo existente investigado — por que não foi reutilizado

`patrimonios.responsavel_atual` **existe**, mas é **institucional**: a constraint
da tabela o amarra ao status (`DISPONIVEL ⇒ NULL`, `EM_USO/EMPRESTADO ⇒ NOT NULL`)
e um trigger só deixa mudar por `registrar_movimentacao`. Usá-lo para posse
física quebraria essas regras. Por isso criou-se a coluna nova.

## 3. Modelo de dados

| Objeto | Detalhe |
|---|---|
| `patrimonios.posse_atual_nome text NULL` | `NULL` = "Posse não informada". CHECK: 1–150 chars e já trimado. Sem default, sem backfill (adição só de catálogo). Trigger `trg_patrimonios_protect_posse` barra escrita por `anon/authenticated` mesmo que um GRANT futuro abra a coluna. |
| `patrimonio_historico_posse` | `id`, `patrimonio_id` (FK **RESTRICT**), `numero_patrimonio_snapshot`, `tipo_operacao` (`ATRIBUICAO`/`ALTERACAO`/`REMOCAO`), `posse_anterior_nome`, `posse_nova_nome`, `realizado_por` (FK profiles RESTRICT), `realizado_em timestamptz`. CHECK de coerência tipo×valores. Índice `(patrimonio_id, realizado_em desc)`. |
| Imutabilidade | Triggers bloqueiam UPDATE/DELETE/TRUNCATE (até para o dono). `authenticated` só tem `SELECT`; nenhuma policy/grant de escrita. |
| RLS de leitura | `has_permission('patrimonio.view')` — mesma regra que já controla ver o patrimônio. |

Remover a posse grava um evento `REMOCAO` e põe `NULL`; o histórico permanece.

## 4. Autorização

Permissão nova **`patrimonio.alterar_posse`** (distinta de `patrimonio.ajuste_direto`,
que continua ADMIN-only). Preset em `role_permissions`: **ADMIN, GESTOR, OPERADOR**.
CONSULTA não recebe.

A RPC aplica, em ordem (fail closed, erro `42501`):
1. `auth.uid()` não nulo;
2. `private.has_perfil('ADMIN','GESTOR','OPERADOR')` — perfil ativo+`ACTIVE`;
3. `private.has_permission('patrimonio.alterar_posse')` (respeita override individual);
4. `private.has_permission('patrimonio.view')` (escopo).

A trava de **perfil (2) vem antes e não depende de `user_permissions`**: um CONSULTA
que receba a permissão por override continua bloqueado (testado). Sem `service_role`
no app; `EXECUTE` só para `authenticated`, revogado de `public/anon`; `search_path = ''`.

**Perfis reais:** o enum `perfil_usuario` contém `ADMIN, GESTOR, OPERADOR, CONSULTA` —
OPERADOR existe e já tem preset de permissões. Nenhuma incompatibilidade de perfis.

**Escopo por gerência:** o InvTec **não** tem escopo por gerência — `patrimonios_select/update`
são globais por permissão. "Escopo que o usuário já pode gerenciar" foi implementado como
*quem pode ver o patrimônio*; nada foi concedido além disso. Se o negócio quiser restringir
por gerência, é uma mudança de modelo à parte (ver §11).

## 5. RPC `alterar_posse_patrimonio(p_patrimonio_id, p_nova_posse, p_posse_esperada) → jsonb`

- `p_nova_posse`: nome novo; **`NULL` = retirar**. String só de espaços → **erro** (nunca vira remoção silenciosa).
- `p_posse_esperada`: posse que o usuário viu ao abrir a edição (`NULL` = nenhuma) — **controle otimista**.
- Fluxo: autoriza → valida nome → `SELECT … FOR UPDATE` → se sem mudança efetiva, retorna `alterado:false` (**sem histórico, sem tocar a linha**) → se posse real ≠ esperada, recusa (*"foi alterada por outra operação"*) → se `BAIXADO` e nome não nulo, recusa → `UPDATE` só de `posse_atual_nome` → `INSERT` no histórico (mesma transação; falha ⇒ rollback).
- Retorno: `{alterado, tipo_operacao, patrimonio_id, posse_anterior, posse_atual, historico_id, atualizado_em}`.
- Regras do nome (espelhadas no Flutter em `posse_nome.dart`): trim, colapsa espaços/tabs/NBSP, máx. 150, sem caracteres de controle, ao menos um caractere que não seja espaço/pontuação/dígito. Preserva caixa, acentos, hífen e apóstrofo. Sem CPF/matrícula/e-mail.
- Efeito colateral conhecido: o trigger genérico `set_updated_at` atualiza `patrimonios.atualizado_em` numa mudança de posse. Consequência: uma sessão de "Comparar e Atualizar"/ajuste em lote que tenha capturado a versão antes verá "alterado por outra operação" e deverá revisar — comportamento conservador, não perda de dados.
- Patrimônio `BAIXADO`: não recebe novo possuidor (retirar é permitido). Decisão minha; ajuste se o negócio discordar.

## 6. Interface

- **Detalhe do patrimônio → card "Posse do equipamento"** (mesmo `Card`/tipografia/espaçamento das demais seções; título em *Title Case* como as outras, não em caixa alta). Mostra o nome em destaque ou **"Posse não informada"**.
- Botão **Atribuir posse** (sem possuidor) / **Alterar posse** (com possuidor) só para quem passa na dupla trava de UX (perfil + permissão). CONSULTA: somente leitura. É só conveniência — o servidor decide.
- **Modal "Alterar posse do patrimônio"**: tombamento, descrição, possuidor atual, campo (máx. 150, validação imediata), **Cancelar**, **Confirmar alteração**, **Retirar posse** (só com possuidor). Antes de salvar há diálogo de confirmação (*Posse anterior → Nova posse*). Mesmo nome da posse atual: aviso, sem chamada. Erro do servidor: mensagem no modal, **sem** "sucesso" e **sem** alterar a tela. Sucesso: invalida detalhe e histórico, fecha o modal e mostra SnackBar.
- **Histórico de posse**: seção expansível (carrega ao expandir), mais recente primeiro: `dd/MM/aaaa — HH:mm` no horário **local**, `anterior → nova`, tipo, "Alterado por". O nome do autor só aparece quando a RLS de `profiles` permite (ADMIN/GESTOR); senão mostra "não disponível" — **nunca inventado**. Sem ações de editar/excluir.

## 7. Importação / atualização — preservação da posse

Todas as RPCs existentes (`cadastrar_patrimonio[_lote]`, `aplicar_decisao_comparacao_patrimonio`,
`retificar_*`, `ajustar_*`, `registrar_movimentacao`) usam listas **explícitas** de colunas;
nenhuma conhece `posse_atual_nome`. Logo:
- planilhas continuam com o mesmo formato; **sem** coluna de posse (nem obrigatória, nem lida);
- patrimônio novo importado entra com `NULL` e pode receber posse depois, sem reimportar;
- reimportar/comparar-e-atualizar/ajustar/mover **não** apaga a posse (testado no Postgres);
- o app Flutter também não envia a coluna em `atualizar`/importação.

## 8. Testes executados

| Suíte | Resultado |
|---|---|
| PostgreSQL 17 isolado (`supabase/manual/posse_functional_harness/`) | **46 PASS / 0 FAIL** (aplicando as 35 migrations do zero) |
| Flutter — novos (`test/features/patrimonios/posse/`) | **35 PASS** |
| `flutter analyze` / `flutter test` (suíte completa) | ver relatório final |

SQL cobre: atribuir/alterar/retirar, acentos/hífen/apóstrofo, 6 nomes inválidos, 150 chars, no-op sem histórico, BAIXADO, ADMIN/GESTOR/OPERADOR ok, CONSULTA (também com override), sem sessão, conta inativa, permissão individual revogada (OPERADOR e ADMIN), `anon`, UPDATE direto da coluna, INSERT/UPDATE/DELETE/TRUNCATE no histórico, preset da permissão, rollback por falha de auditoria, conflito de versão, **duas sessões concorrentes reais**, gerência/localização/situação/`responsavel_atual`/tombamento intactos, nenhuma movimentação/SEI/ajuste criado, preservação por Comparar-e-Atualizar/ajuste direto/edição/movimentação, e importação nova com `NULL`.

**Limitações:** stubs de Supabase não reproduzem PostgREST/GoTrue (o transporte HTTP e o embed `profiles!realizado_por` do histórico **não** foram exercitados contra um Supabase real); a UI foi testada com widget tests, não em dispositivo.

## 9. Plano de implantação (requer sua autorização explícita)

1. Backup/PITR confirmado (ver `supabase/manual/deployment_procedure.md`, Passo 0).
2. Pré-check somente leitura: `perfil_usuario` contém OPERADOR; permissão `patrimonio.alterar_posse` ainda não existe; `patrimonios.posse_atual_nome` não existe.
3. Aplicar **só** `20261116100000_add_posse_patrimonio.sql` (uma transação implícita do SQL Editor).
4. Pós-check: coluna existe e `count(*) where posse_atual_nome is not null = 0`; `role_permissions` tem exatamente ADMIN/GESTOR/OPERADOR para a chave; RLS ligada e sem grants de escrita no histórico.
5. Validar com um patrimônio de teste *combinado com você* (atribuir → alterar → retirar → ver histórico) e reverter o dado de teste não é possível no histórico (imutável) — use um patrimônio descartável.
6. Só então gerar/publicar a nova versão Android (número a definir) e atualizar `manifest.json`.
7. Versões antigas (1.5.0+16) seguem funcionando: ignoram a coluna nova.

## 10. Plano de rollback

`supabase/manual/posse_patrimonio_rollback.sql` (validado no Postgres isolado: remove coluna, tabela, funções, triggers e permissão). **Exporte antes** o histórico e as posses cadastradas — o rollback apaga esses dados. Retire o app novo antes, para a seção não exibir erro.

## 11. Pendências / decisões em aberto

- Aplicação da migration em produção e nova versão Android (não feitas, por instrução).
- Busca/filtro da listagem por possuidor **não** foi implementado (fora do escopo pedido); o filtro "responsável" existente continua sobre `responsavel_atual`.
- Escopo por gerência inexistente hoje (ver §4).
- O repositório ignora `supabase/` no `.gitignore` (como as migrations anteriores); a migration, o rollback e o harness ficam só em disco — decida como versioná-los.

## 12. Privacidade

Registra-se **somente o nome** necessário à identificação operacional — sem CPF, matrícula, e-mail ou telefone. A leitura segue os controles já existentes (`patrimonio.view`); o nome de quem fez a alteração segue a RLS de `profiles` (não é exposto a perfis que hoje não o veem). O histórico é imutável: um nome digitado por engano não pode ser apagado pela interface — corrija com uma nova alteração e, se houver exigência legal de eliminação, trate por procedimento administrativo no banco.
