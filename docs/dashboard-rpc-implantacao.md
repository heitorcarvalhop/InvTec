# Dashboard — implantação controlada do RPC `dashboard_distribuicoes()`

**Estado:** **APLICADO em produção em 2026-12-01** (autorizado pelo responsável; `apply_migration`, nome
`add_dashboard_distribuicoes_rpc`, versão registrada `20261201162454`). Validado: 1 função criada, nenhuma tabela nova,
dados patrimoniais inalterados (impressão digital MD5 idêntica antes/depois), ADMIN e CONSULTA recebem 11.446 / 6.678 bytes,
usuário sem permissão e `anon` recebem 42501. Execução medida: 21,7 e 25,2 ms (EXPLAIN ANALYZE como `authenticated`).
O texto abaixo é o procedimento usado; o rollback continua válido. (O comentário "PREPARADA, NAO APLICADA" no topo do
arquivo .sql ficou desatualizado — é só comentário.)

Migration (única): `supabase/migrations/20261201100000_add_dashboard_distribuicoes_rpc.sql`

## 1. O que a migration faz — e o que não faz

| Faz | Não faz |
|---|---|
| Cria `public.dashboard_distribuicoes()` (`stable`, `security invoker`, `search_path = ''`) | Não altera tabelas, colunas, índices, policies nem dados |
| `revoke ... from public, anon, authenticated` + `grant execute ... to authenticated` | Não toca em `patrimonios`, `movimentacoes`, cadastros, campanhas ou documentos do Inventário |
| Lê (SELECT) `patrimonios`, `setores`, `tipos_patrimonio`, `localizacoes` | Não depende de nenhuma migration pendente do Inventário |
| Exige `patrimonio.view` (senão `42501`) | Não cria gatilhos, jobs nem extensões |

- **Idempotente:** `create or replace` + `revoke`/`grant` podem ser repetidos sem efeito colateral (testado aplicando 2×).
- **Bloqueios:** só um lock de catálogo instantâneo na criação; em execução, apenas `ACCESS SHARE` nas 4 tabelas lidas.
  Não bloqueia gravações de campanhas.
- **RLS:** `security invoker` → valem as policies de cada tabela para quem chama: `patrimonio.view`, `setor.view`,
  `tipo_patrimonio.view` e `localizacao.view`. Hoje os 4 perfis (ADMIN, GESTOR, OPERADOR, CONSULTA) têm as 4 permissões e não
  há overrides em `user_permissions`. Quem não tivesse `setor.view` receberia `porSetor` vazio e total 0 — idêntico ao
  comportamento anterior do app (embed nulo = linha ignorada).

## 2. Pré-verificação (somente leitura — pode ser repetida a qualquer momento)

```sql
-- 2.1 a função ainda não existe (esperado: 0 antes; 1 depois)
select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'dashboard_distribuicoes';

-- 2.2 dependências existem e estão acessíveis
select has_function_privilege('authenticated','private.has_permission(text)','execute') as exec_has_permission,
       has_schema_privilege('authenticated','private','usage')                          as usage_private;

-- 2.3 linha de base (anote — serão comparados no fim)
select (select count(*) from public.patrimonios)  as patrimonios,
       (select count(*) from public.movimentacoes) as movimentacoes,
       (select count(*) from public.setores)       as setores;
```

Verificado em 2026-12-01: função inexistente; `has_permission` e `private` acessíveis a `authenticated`; 11.446 patrimônios.

## 3. Aplicação — **ESCRITA (requer autorização)**

Aplicar **somente** este arquivo, com o conteúdo exato do repositório:

- Preferencial: `apply_migration` do MCP Supabase com `name = add_dashboard_distribuicoes_rpc` e o SQL do arquivo.
  (O histórico de produção usa versões próprias; o MCP registra a sua. Nenhuma outra migration é executada.)
- Alternativa sem registro no histórico: `execute_sql` com o mesmo conteúdo.

**Nunca** usar `supabase db push` (aplicaria todas as pendentes, inclusive as do Inventário).

## 4. Validação imediata (leitura; cada bloco roda em transação com `rollback`)

Substitua `<UUID_ATIVO>` por o id de um usuário ATIVO e `ACTIVE` com `patrimonio.view` (ex.: um ADMIN). O id é obtido por
`select id, perfil from public.profiles where ativo and access_status='ACTIVE' limit 5;`.

```sql
-- 4.1 existência, invoker e privilégios (esperado: prosecdef=false, volatilidade 's', anon=false, public=false, authenticated=true)
select p.prosecdef, p.provolatile,
       has_function_privilege('anon','public.dashboard_distribuicoes()','execute')          as anon,
       has_function_privilege('authenticated','public.dashboard_distribuicoes()','execute') as authenticated
  from pg_proc p where p.proname = 'dashboard_distribuicoes';

-- 4.2 usuário AUTORIZADO: devolve o JSON; anote tamanho
begin;
  set local role authenticated;
  select set_config('request.jwt.claims', json_build_object('sub','<UUID_ATIVO>','role','authenticated')::text, true);
  select octet_length(public.dashboard_distribuicoes()::text) as bytes_resposta;     -- esperado ≈ 6,7 KB
  select public.dashboard_distribuicoes();
rollback;

-- 4.3 NEGAÇÃO: usuário inexistente/sem permissão deve falhar com 42501 ("Sem permissão para ver patrimônios")
begin;
  set local role authenticated;
  select set_config('request.jwt.claims', json_build_object('sub','00000000-0000-4000-8000-000000000000','role','authenticated')::text, true);
  select public.dashboard_distribuicoes();   -- esperado: ERROR 42501
rollback;

-- 4.4 anon NÃO executa (esperado: ERROR 42501 permission denied for function)
begin;
  set local role anon;
  select public.dashboard_distribuicoes();
rollback;
```

```sql
-- 4.5 totais e agrupamentos (comparar com a consulta direta; esperado: nenhuma divergência)
with d as (select public.dashboard_distribuicoes() as j)
select (j->>'totalConsiderado')::int                                                         as total_rpc,
       (select count(*) from public.patrimonios where setor_atual_id is not null)            as total_tabela,
       jsonb_array_length(j->'porSetor')                                                     as n_setores_rpc,
       (select count(distinct setor_atual_id) from public.patrimonios)                       as n_setores_tabela,
       (select sum((x->>'quantidade')::int) from jsonb_array_elements(j->'porSetor') x)      as soma_setores
  from d;
-- (rodar como postgres para o total; o RPC sob RLS/autenticado já foi conferido em 4.2)
```

Conferir também, a olho, que o top 8 de tipos e o top 5 de localizações coincidem com um `group by` direto (empates na
fronteira do corte podem escolher a categoria por nome/id — esperado e documentado).

```sql
-- 4.6 tempo (5 repetições; esperado: poucos ms)
begin;
  set local role authenticated;
  select set_config('request.jwt.claims', json_build_object('sub','<UUID_ATIVO>','role','authenticated')::text, true);
  explain (analyze, timing on) select public.dashboard_distribuicoes();
  explain (analyze, timing on) select public.dashboard_distribuicoes();
  explain (analyze, timing on) select public.dashboard_distribuicoes();
rollback;
```

```sql
-- 4.7 nada mais mudou (comparar com 2.3: mesmos números)
select (select count(*) from public.patrimonios)  as patrimonios,
       (select count(*) from public.movimentacoes) as movimentacoes,
       (select count(*) from public.setores)       as setores;
```

**Pelo PostgREST** (como o app chama): se o app ainda mostrar o fallback e o log registrar `PGRST202` logo depois da criação,
o cache de schema do PostgREST ainda não recarregou. Contingência (não altera dados): `notify pgrst, 'reload schema';`.

## 5. Rollback

```sql
drop function if exists public.dashboard_distribuicoes();
```

- Efeito: o PostgREST passa a responder `PGRST202` e o app **volta sozinho** para a leitura paginada anterior (já
  implementada e testada). Nenhum novo APK é necessário. Dados, tabelas e campanhas permanecem intactos.
- Se tiver sido aplicada com `apply_migration`, o registro fica no histórico; removê-lo é opcional e é outra escrita
  (`delete from supabase_migrations.schema_migrations where name = 'add_dashboard_distribuicoes_rpc';`) — só com autorização.
- Verificação após o rollback: 2.1 devolve 0; o Dashboard continua abrindo (mais lento).
- Testado em PostgreSQL local (PGlite): `drop` → chamada seguinte falha com `42883` (no PostgREST, `PGRST202`).

## 6. Medição no Android (antes × depois, com o MESMO APK)

APK de medição: `invtec-1.5.0+17-release-chave-debug-medicao.apk` (idêntico ao normal, com `PERF_LOG=true`).
Roteiro recomendado — o fallback permite medir os dois lados sem trocar de APK:

1. **Antes (servidor sem RPC):** instalar o APK de medição, executar os cenários abaixo.
2. Autorizar e aplicar a migration (seção 3), validar (seção 4).
3. **Depois (com RPC):** repetir exatamente os mesmos cenários.

Cenários (repetir cada um 3×, em Wi-Fi e em rede móvel 4G/5G):

| Cenário | Como |
|---|---|
| Sem cache (frio) | Fechar o app por completo e abrir direto no Dashboard |
| Com cache | Sair do Dashboard e voltar em menos de 5 min |
| Cache expirado | Voltar ao Dashboard após mais de 5 min |

Leitura no aparelho (USB com depuração ativada):

```powershell
adb devices
adb logcat -c
adb logcat -s flutter | Select-String "InvTec/perf"
```

Linhas relevantes (a cada 15 s):

- `dashboard.distribuicoes(rpc): n= média= máx=` — tempo da chamada RPC (rede + servidor).
- `dashboard.distribuicoes(todas as paginas): ...` — fallback paginado (só aparece sem o RPC).
- `dashboard.carga sem cache (total): ...` — carga completa do Dashboard (rede + interpretação).
- `dashboard.cache: reaproveitado (sem rede)` / `expirado (recarrega)` — quantas visitas usaram o cache.
- `quadros=… lentosUI=… lentosRaster=… pior=…ms lentos=…%` — quedas de frames no intervalo.

Sem `adb`: não há leitura no aparelho; a medição de tempo só é possível com o cabo/depuração. Medições feitas aqui
(PGlite, SELECT em produção) são **locais/de servidor** e não substituem as do aparelho.
