# Harness funcional — Posse do Patrimônio (PostgreSQL ISOLADO)

Roda `posse_rpc_test.mjs` (46 verificações) contra a RPC
`public.alterar_posse_patrimonio` (migration `20261116100000`) num Postgres 17
TEMPORÁRIO (npm `embedded-postgres`, sem Docker, sem Supabase, sem produção).
Reaproveita `start_postgres.mjs` e `aplicar_migrations.mjs` de
`../lote_functional_harness/` (aplica TODAS as migrations do repositório sobre
stubs mínimos de `auth`/roles do Supabase).

```
# numa pasta de trabalho FORA do repositório
npm i embedded-postgres@17.11.0-beta.19 pg
cp ../lote_functional_harness/{start_postgres,aplicar_migrations}.mjs posse_rpc_test.mjs .
node start_postgres.mjs &                       # porta 54329
node aplicar_migrations.mjs <repo>/supabase/migrations
node posse_rpc_test.mjs                         # exit 0 = tudo PASS
```

Cobre: atribuir/alterar/retirar, normalização, nomes inválidos, no-op sem
histórico, ADMIN/GESTOR/OPERADOR autorizados, CONSULTA (inclusive com override
concedido), sem sessão, conta inativa, permissão individual revogada, `anon`,
UPDATE/INSERT/DELETE diretos negados, imutabilidade do histórico, rollback
quando a auditoria falha, concorrência (esperada divergente e duas sessões
simultâneas), e preservação da posse por Comparar-e-Atualizar, ajuste direto,
edição de metadados e movimentação formal.

Ressalva: os stubs não reproduzem GoTrue/PostgREST — testa-se a RPC e o banco,
não o transporte HTTP.
