# Harness funcional - ajustar_patrimonios_admin_lote (PostgreSQL ISOLADO)

Sobe um Postgres 17 TEMPORARIO (npm `embedded-postgres`, sem Docker, sem Supabase,
sem producao), aplica as 33 migrations do repositorio sobre stubs minimos do
Supabase (roles anon/authenticated/service_role, `auth.users`, `auth.uid()`),
e roda 40 verificacoes da RPC com sessoes simuladas por `request.jwt.claim.sub`
e `set role authenticated|anon`. Cada cenario roda numa transacao com ROLLBACK.

Uso (numa pasta de trabalho FORA do repositorio):
    npm i embedded-postgres@17.11.0-beta.19 pg
    cp start_postgres.mjs aplicar_migrations.mjs rpc_lote_test.mjs .
    node start_postgres.mjs &            # porta 54329
    node aplicar_migrations.mjs <caminho>/supabase/migrations
    node rpc_lote_test.mjs

Ressalva do harness: `20261005120000_add_profile_access_control.sql` precisa de um
cast explicito em `CASE ... 'ACTIVE'/'BLOCKED'` para enum num Postgres limpo; o
harness aplica esse ajuste EM MEMORIA (o arquivo da migration nao foi alterado).
Stubs de Supabase nao reproduzem GoTrue/PostgREST: o teste cobre a RPC e o banco,
nao o transporte HTTP.
