# M2 — `20261128110000_enforce_inventario_assinatura_documentos` (enforce da assinatura)

Projeto: `xbqjeztuizydtxliwooe`.
**Estado: APLICADA em produção e homologação documental CONCLUÍDA em 2026-12-03** (aplicação pela Supabase CLI, autorizada para este
arquivo; histórico `20261128110000` registrado). **Não reaplicar** (as guardas abortam). As quatro migrations (M26, M27, M1, M2) estão aplicadas.

## 1. Arquivos (LF)

| Arquivo | Uso | SHA-256 |
|---|---|---|
| `M2_aplicar_manual.sql` | escrita (já executada): guardas + M2 verbatim + conferência + histórico, uma transação | `cacfc2331f06488ff0a9355f4d6ad203fd7c3ad991994665f14c9abb804ea02f` |
| `M2_verificar.sql` | somente leitura (roda com `--read-only`); **é o verificador vigente** | `254b6a4b2d1bc8a67ab1c4be6297a0500b2dbbed5e68a030e6e7951df6863be0` |
| `M2_testar_recusa.sql` | prova de recusa (já executada); termina sempre em erro proposital (nada gravado) | `5fb4d5760571e266370d97e5006e02593c661c178d1acdd6c2725aeeb609220c` |
| `../inventario_assinatura_rollback_m2.sql` | reversão (não executada) | `95a492762c2dbfa61864d79a5a126a6147a76810f90191e0cade58fd128ab69b` |

Migration embutida (LF): SHA-256 `ab7b132d8435cc22d43a012b6d9c83a6de3fe52e251cb260a98ef959af013604`.

## 2. O que a M2 faz

- remove `registrar_documento_oficial_inventario` de **9 argumentos**;
- cria a constraint `inventario_documentos_assinatura` (`NOT VALID`): documento `OFICIAL_SERVIDOR` novo exige kid e assinatura de 256 bytes;
- `inventario_documento_decidivel`: a aprovação re-verifica a assinatura;
- `inventario_dossie_oficial`: não reaproveita documento sem assinatura válida.

Não altera dados, chaves, secrets nem a Edge Function.

## 3. Estado verificado em produção após a aplicação (2026-12-03, somente leitura)

| Item | Resultado |
|---|---|
| `M2_verificar.sql` | `estado: M2`, `falhas_m2: []` |
| Funções / constraints / triggers / colunas | 112 (antes 113) / 158 (antes 157) / 44 / 275; 45 funções verificadas sem divergência; privilégios sem divergência |
| RPC oficial | só a de 11 argumentos, executável apenas por `service_role`; a de 9 não existe |
| Edge Function `inventario-registrar-documento` | **v3 ACTIVE**, `verify_jwt` ligado |
| Chave de assinatura | `edge-2026-1` ativa; secrets configurados |
| Documentos de homologação | 3 oficiais (PDF, JSON, TXT) com assinatura válida; 1 aprovação (`RELATORIO_GERAL` revisão 1) |
| Teste autenticado pós-M2 | **10/10** (chamadas repetidas devolvem o mesmo documento; downloads conferem SHA-256 e tamanho) |
| Dados institucionais | 11.446 patrimônios, 2.162 movimentações e a campanha GETEC (`EM_ANDAMENTO`) inalterados |

### Prova de recusa (`M2_testar_recusa.sql`, `falhas=0`, nada persistido)

| Tentativa | Resposta | Quem recusou |
|---|---|---|
| RPC de 9 argumentos | `INEXISTENTE` | a função não existe |
| RPC de 11 argumentos com assinatura falsa | `22023 ARQUIVO_NAO_ENCONTRADO` | **o Storage, não a assinatura** |
| `INSERT` de documento oficial sem assinatura | `23514 inventario_documentos_assinatura` | constraint |
| Verificador com cópia adulterada / sem assinatura | `ASSINATURA_INVALIDA` / `SEM_ASSINATURA` | verificação RSA (função) |

## 4. Ressalvas

1. A recusa de uma **assinatura falsa no caminho de escrita da RPC** está provada **só localmente**: em produção a chamada parou antes, no Storage.
2. **Não homologados em produção:** `CADERNO_EVIDENCIAS` (anexo não certificado) e o fluxo pela interface do aplicativo (Android/Windows).
3. A campanha de homologação (`46362e54-b092-4204-93e3-0cca3d1dacc2`, "NÃO INSTITUCIONAL") é **permanente** (registros imutáveis), não teve
   conferência física (6 bens, todos não encontrados) e foi finalizada e aprovada pela mesma pessoa (permitido pela política dela). Não valida o processo institucional.
4. A autenticidade depende de proteger a chave privada (secret da Edge Function; quem implanta funções no projeto a alcança) e o acesso de dono do banco.
5. A constraint é `NOT VALID`: vale para linhas novas (não há documento oficial sem assinatura).
6. O comentário de cabeçalho de `index.ts` e os cabeçalhos das migrations `.sql` ainda dizem "não implantada/não aplicada". É só comentário;
   não foram editados para o código local continuar igual ao implantado/aplicado e os SHA-256 continuarem válidos.

## 5. Verificar o estado (somente leitura)

```powershell
npx supabase db query --remote=xbqjeztuizydtxliwooe --read-only -f supabase/manual/implantacao/M2_verificar.sql
```

`M1_verificar.sql` (e os verificadores da M26/M27) descrevem estados anteriores e deixaram de dizer o nome da etapa; use `M2_verificar.sql`.

## 6. Guardas do pacote (como foi aplicado)

M2 não aplicada; histórico com M26, M27 e M1; 45 funções no md5 do estado M1 (CR removido); catálogo M1; ao menos uma chave ativa;
nenhum documento oficial sem assinatura válida; ao menos um relatório assinado **aprovado**; `lock_timeout` 3 s.
Conferência interna antes do `commit`: RPC de 9 args ausente; md5 pós-M2; catálogo; constraint; privilégios; assinaturas existentes `OK`,
cópias adulteradas/sem assinatura recusadas; md5 de documentos, aprovações, resultados, inventários, patrimônios e movimentações idênticos.

## 7. Testes locais (PostgreSQL 17 embutido)

- pacote M2 (base → M26 → M27 → M1 → M2): 13/13 (guardas, aplicação com CRLF, verificador, prova de recusa, reversão, reaplicação);
- autenticidade com o handler real da Edge Function, todas as migrations: 157/0;
- verificador RSA: 16/0; rollback M1/M2: 25/0;
- diferencial RSA (`supabase/tests/inventario_assinatura_diferencial_test.mjs`): na homologação deu 4/1 por **defeito do teste**
  (o caso `byte` podia sortear o mesmo byte; SQL e OpenSSL não divergiram). **Corrigido no repositório** em 2026-12-03: 5/0 em 5 execuções seguidas.

## 8. Reversão — consequências (não executar sem decisão explícita)

- **Reabre o S28**: o RPC de 9 args volta; quem tiver a chave de serviço registra um PDF qualquer como `OFICIAL_SERVIDOR` sem assinatura.
- A aprovação deixa de verificar assinatura; um documento forjado desse modo pode ser aprovado, e **a aprovação é imutável**.
- Documentos criados durante a janela revertida permanecem para sempre; reaplicar a M2 será barrado pela guarda de documento sem assinatura.
- Não destrói dados, assinaturas nem chaves; a Edge Function v3 continua funcionando.
- Após o rollback, remover o histórico: `delete from supabase_migrations.schema_migrations where version = '20261128110000';`
- A M1 só pode ser revertida depois da M2. Como já existem documentos oficiais emitidos, **M1, M27 e M26 não devem ser revertidas** sem nova análise.
