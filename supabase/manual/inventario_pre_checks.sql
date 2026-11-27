-- InvTec — Inventário Patrimonial: PRÉ-CHECAGEM (SOMENTE LEITURA).
-- Cole INTEIRO no SQL Editor ANTES de aplicar as migrations 20261117…20261125 e guarde a saída.
-- Nada aqui altera dados. Cada linha traz (verificacao, resultado, esperado).

select 'A. posse aplicada (tabela + RPC)' as verificacao,
       (to_regclass('public.patrimonio_historico_posse') is not null and exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'alterar_posse_patrimonio'))::text as resultado,
       'true' as esperado
union all select 'B. funções de autorização existentes',
       (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname in ('has_permission', 'has_perfil')), '2'
union all select 'C. nenhum objeto do inventário já existe (tabelas public.inventario*)',
       (select count(*)::text from pg_tables where schemaname = 'public' and tablename like 'inventario%'), '0'
union all select 'D. permissões inventario.* já no catálogo',
       (select count(*)::text from public.permissions where permission_key like 'inventario.%'), '0'
union all select 'E. gerência GETEC existe (setores.id usado na criação da campanha)',
       coalesce((select string_agg(id::text || ' / ' || nome || ' / ' || coalesce(sigla, ''), ' | ') from public.setores where upper(coalesce(sigla, '')) = 'GETEC'), '(AUSENTE)'), '1 linha'
union all select 'F. GETEC ativa',
       coalesce((select bool_and(ativo)::text from public.setores where upper(coalesce(sigla, '')) = 'GETEC'), 'false'), 'true'
union all select 'G. patrimônios por situação (base do escopo)',
       (select string_agg(status::text || '=' || n, ', ' order by status::text) from (select status, count(*) n from public.patrimonios group by status) x), 'informativo'
union all select 'G2. GETEC por situação (escopo da campanha de teste: criterio EM_USO)',
       (select string_agg(status::text || '=' || n, ', ' order by status::text) from (select status, count(*) n from public.patrimonios where setor_atual_id = 'e07e6bbd-7755-49dd-93e2-856047358d50' group by status) x), 'em 2026-11-18: DISPONIVEL=1368, EM_USO=4'
union all select 'G3. bens GETEC em EM_USO',
       (select string_agg(numero_patrimonio, ',' order by numero_patrimonio) from public.patrimonios where setor_atual_id = 'e07e6bbd-7755-49dd-93e2-856047358d50' and status = 'EM_USO'), 'em 2026-11-18: 2318027,2342969,4041082,504797'
union all select 'H. patrimônios sem número (não entram na conferência por tombamento)',
       (select count(*)::text from public.patrimonios where numero_patrimonio is null or btrim(numero_patrimonio) = ''), 'informativo'
union all select 'I. tombamentos duplicados (case-insensitive) — devem ser 0',
       (select count(*)::text from (select lower(numero_patrimonio) from public.patrimonios where numero_patrimonio is not null group by 1 having count(*) > 1) d), '0'
union all select 'J. ADMINs ativos (únicos a registrar exceção ao bloqueio)',
       (select count(*)::text from public.profiles where perfil = 'ADMIN' and ativo and access_status = 'ACTIVE'), '>= 1'
union all select 'K. usuários ativos por perfil',
       (select string_agg(perfil::text || '=' || n, ', ' order by perfil::text) from (select perfil, count(*) n from public.profiles where ativo and access_status = 'ACTIVE' group by perfil) x), 'informativo'
union all select 'L. triggers em public.patrimonios (anote: o inventário adiciona um de bloqueio)',
       (select string_agg(tgname, ', ' order by tgname) from pg_trigger where tgrelid = 'public.patrimonios'::regclass and not tgisinternal), 'informativo'
union all select 'M. triggers em public.movimentacoes',
       coalesce((select string_agg(tgname, ', ' order by tgname) from pg_trigger where tgrelid = 'public.movimentacoes'::regclass and not tgisinternal), '(nenhum)'), 'informativo'
union all select 'N. buckets de Storage existentes',
       coalesce((select string_agg(id || ' (public=' || public::text || ')', ', ' order by id) from storage.buckets), '(nenhum)'), 'sem inventario-*'
union all select 'O. tabelas na publicação supabase_realtime',
       coalesce((select string_agg(tablename, ', ' order by tablename) from pg_publication_tables where pubname = 'supabase_realtime'), '(nenhuma)'), 'informativo'
union all select 'P. Edge Functions: conferir no painel (Edge Functions) — esperado: nenhuma inventario-*',
       '(manual)', '(manual)'
union all select 'Q. migrations 20261022/20261023 (retificação/importação em lote) aplicadas? (NÃO são requisito do inventário)',
       (to_regclass('public.patrimonio_importacao_lotes') is not null)::text, 'informativo';
