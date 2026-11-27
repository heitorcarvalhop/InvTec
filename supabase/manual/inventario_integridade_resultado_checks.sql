-- InvTec — Inventário: verificações da migration 20261126100000_add_inventario_integridade_resultado.
-- SOMENTE LEITURA: nenhum comando altera dados, esquema ou privilégios. Cole um bloco por vez no SQL Editor e guarde a saída.
-- Cada linha traz (verificacao, resultado, esperado). Divergiu do esperado = PARAR (ver procedimento).
--
-- Valores "esperado" conferidos em produção, em leitura, em 2026-11-23 (antes da migration).

-- =============================================================================
-- BLOCO A — PRÉ-CHECAGEM (imediatamente ANTES de aplicar a migration)
-- =============================================================================
select 'A1. campanhas por estado' as verificacao,
       coalesce((select string_agg(status || '=' || n, ', ' order by status) from (select status, count(*) n from public.inventarios group by status) x), '(nenhuma)') as resultado,
       'em 2026-11-23: EM_ANDAMENTO=1 (TESTE-GETEC-2026-01)' as esperado
union all select 'A2. resultados / itens / documentos / aprovações já gravados',
       (select count(*) from public.inventario_resultados) || ' / ' || (select count(*) from public.inventario_resultado_itens) || ' / '
         || (select count(*) from public.inventario_documentos) || ' / ' || (select count(*) from public.inventario_aprovacoes),
       'em 2026-11-23: 0 / 0 / 0 / 0 (se houver resultados, rode o BLOCO C depois e antes de ligar a parada dura)'
union all select 'A3. privilégios de escrita de service_role/anon/authenticated nas 6 tabelas de evidência (linhas)',
       (select count(*)::text from information_schema.role_table_grants
         where table_schema = 'public'
           and table_name in ('inventario_resultados', 'inventario_resultado_itens', 'inventario_correcoes_posteriores', 'inventario_documentos', 'inventario_aprovacoes', 'inventario_eventos')
           and grantee in ('service_role', 'anon', 'authenticated')
           and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER')),
       '0 (em 2026-11-23: só postgres escreve; authenticated só SELECT)'
union all select 'A4. service_role pode INSERIR em inventario_resultado_itens?',
       has_table_privilege('service_role', 'public.inventario_resultado_itens', 'insert')::text, 'false'
union all select 'A5. funções novas ainda NÃO existem',
       (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname in ('public', 'private')
           and p.proname in ('inventario_verificar_integridade_resultado', 'inventario_integridade_falhas', 'inventario_hash_recalculado',
                             'inventario_hash_calcular', 'inventario_resultado_itens_somente_na_finalizacao', 'inventario_resultado_somente_na_finalizacao',
                             'inventario_resultado_selar', 'inventario_selo_somente_valido', 'inventario_selo_calcular')),
       '0'
union all select 'A6. triggers novos ainda NÃO existem',
       (select count(*)::text from pg_trigger where tgname in ('trg_inv_resultado_itens_somente_finalizacao', 'trg_inv_resultados_somente_finalizacao', 'trg_inv_resultados_selar', 'trg_inv_selos_somente_valido')), '0'
union all select 'A7. private.inventario_documento_decidivel é o corpo CONHECIDO (md5 do pg_get_functiondef)',
       md5(pg_get_functiondef('private.inventario_documento_decidivel(uuid,uuid)'::regprocedure)),
       '906f4933f505c115808cf22f6ad5433c (se mudou, alguém redefiniu a função: PARAR e reavaliar a migration)'
union all select 'A8. triggers de imutabilidade existentes nas tabelas de resultado',
       (select count(*)::text from pg_trigger t join pg_class c on c.oid = t.tgrelid
         where not t.tgisinternal and c.relname in ('inventario_resultados', 'inventario_resultado_itens')),
       '4 (2 em cada: update/delete e truncate)'
union all select 'A9. registrar_documento_inventario e inventario_pode_registrar_documento são os corpos CONHECIDOS (md5 do pg_get_functiondef)',
       md5(pg_get_functiondef('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure)) || ' / '
         || md5(pg_get_functiondef('public.inventario_pode_registrar_documento(uuid)'::regprocedure)),
       '65cca0b5394f4c562d76a2d739c16ac9 / 0012692789f299742b59b7fdfa2caf9c (valores de produção em 2026-11-24; se mudaram, PARAR e reavaliar a migration)'
union all select 'A10. tabela de selos ainda NÃO existe',
       coalesce(to_regclass('public.inventario_resultado_selos')::text, '(não existe)'), '(não existe)';

-- =============================================================================
-- BLOCO B — PÓS-CHECAGEM (imediatamente DEPOIS de aplicar a migration)
-- =============================================================================
select 'B1. 9 funções novas presentes' as verificacao,
       (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname in ('public', 'private')
           and p.proname in ('inventario_verificar_integridade_resultado', 'inventario_integridade_falhas', 'inventario_hash_recalculado',
                             'inventario_hash_calcular', 'inventario_resultado_itens_somente_na_finalizacao', 'inventario_resultado_somente_na_finalizacao',
                             'inventario_resultado_selar', 'inventario_selo_somente_valido', 'inventario_selo_calcular')) as resultado,
       '9' as esperado
union all select 'B2. 4 triggers novos habilitados',
       (select count(*)::text from pg_trigger where tgname in ('trg_inv_resultado_itens_somente_finalizacao', 'trg_inv_resultados_somente_finalizacao', 'trg_inv_resultados_selar', 'trg_inv_selos_somente_valido') and tgenabled = 'O'), '4'
union all select 'B3. decidivel contém o bloco de integridade',
       (pg_get_functiondef('private.inventario_documento_decidivel(uuid,uuid)'::regprocedure) like '%INTEGRIDADE_RESULTADO_COMPROMETIDA%')::text, 'true'
union all select 'B4. verificação pública: authenticated executa; anon não',
       has_function_privilege('authenticated', 'public.inventario_verificar_integridade_resultado(uuid)', 'execute')::text || ' / '
         || has_function_privilege('anon', 'public.inventario_verificar_integridade_resultado(uuid)', 'execute')::text, 'true / false'
union all select 'B5. funções private NÃO executáveis por authenticated/anon/service_role',
       (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'private'
           and p.proname in ('inventario_integridade_falhas', 'inventario_hash_recalculado', 'inventario_hash_calcular',
                             'inventario_resultado_itens_somente_na_finalizacao', 'inventario_resultado_somente_na_finalizacao',
                             'inventario_resultado_selar', 'inventario_selo_somente_valido', 'inventario_selo_calcular')
           and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute'))),
       '0'
union all select 'B6. nenhum privilégio de escrita de service_role/anon/authenticated nas 6 tabelas',
       (select count(*)::text from information_schema.role_table_grants
         where table_schema = 'public'
           and table_name in ('inventario_resultados', 'inventario_resultado_itens', 'inventario_correcoes_posteriores', 'inventario_documentos', 'inventario_aprovacoes', 'inventario_eventos')
           and grantee in ('service_role', 'anon', 'authenticated')
           and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER')), '0'
union all select 'B7. as RPCs de aprovação mantêm a assinatura e o grant (authenticated executa; service_role não)',
       has_function_privilege('authenticated', 'public.aprovar_inventario(uuid,uuid,text)', 'execute')::text || ' / '
         || has_function_privilege('authenticated', 'public.devolver_inventario(uuid,uuid,text)', 'execute')::text || ' / '
         || has_function_privilege('service_role', 'public.aprovar_inventario(uuid,uuid,text)', 'execute')::text, 'true / true / false'
union all select 'B8. finalizar_inventario NÃO foi redefinida (md5)',
       md5(pg_get_functiondef('public.finalizar_inventario(uuid,boolean,text,text)'::regprocedure)),
       '4e953f093eb9648bb06980da82606b02 (valor de produção em 2026-11-23)'
union all select 'B9. aprovar_inventario / devolver_inventario NÃO foram redefinidas (md5)',
       md5(pg_get_functiondef('public.aprovar_inventario(uuid,uuid,text)'::regprocedure)) || ' / ' || md5(pg_get_functiondef('public.devolver_inventario(uuid,uuid,text)'::regprocedure)),
       'ef9b88906f26989e10ae1f080c783ee4 / a7aff28a57f23b6a1e895c5f32f10c92 (valores de produção em 2026-11-23)'
union all select 'B10. registrar_documento_inventario e pode_registrar contêm a parada de integridade; grants inalterados',
       (pg_get_functiondef('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure) like '%INTEGRIDADE_RESULTADO_COMPROMETIDA%'
         and pg_get_functiondef('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure) like '%INTEGRIDADE_INDISPONIVEL%'
         and pg_get_functiondef('public.inventario_pode_registrar_documento(uuid)'::regprocedure) like '%INTEGRIDADE_RESULTADO_COMPROMETIDA%')::text || ' / '
         || has_function_privilege('service_role', 'public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'execute')::text || ' / '
         || has_function_privilege('authenticated', 'public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)', 'execute')::text || ' / '
         || has_function_privilege('authenticated', 'public.inventario_pode_registrar_documento(uuid)', 'execute')::text || ' / '
         || has_function_privilege('anon', 'public.inventario_pode_registrar_documento(uuid)', 'execute')::text,
       'true / true / false / true / false'
union all select 'B11. tabela de selos: existe, RLS ligada, sem escrita para service_role/anon/authenticated, SELECT para authenticated',
       (to_regclass('public.inventario_resultado_selos') is not null)::text || ' / '
         || (select relrowsecurity::text from pg_class where oid = 'public.inventario_resultado_selos'::regclass) || ' / '
         || (select count(*)::text from information_schema.role_table_grants
              where table_schema = 'public' and table_name = 'inventario_resultado_selos'
                and grantee in ('service_role', 'anon', 'authenticated') and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER')) || ' / '
         || has_table_privilege('authenticated', 'public.inventario_resultado_selos', 'select')::text,
       'true / true / 0 / true'
union all select 'B12. todo resultado tem selo (resultados sem selo)',
       (select count(*)::text from public.inventario_resultados r where not exists (select 1 from public.inventario_resultado_selos s where s.inventario_id = r.inventario_id)),
       '0 (em 2026-11-24 não há resultados; se houver resultado já comprometido ele NÃO é selado retroativamente e aparece aqui)';

-- =============================================================================
-- BLOCO C — INTEGRIDADE DE CADA RESULTADO JÁ EXISTENTE (rode DEPOIS da migration; antes de qualquer aprovação)
-- Esperado: nenhuma linha com falhas (ou "(nenhum resultado existente)"). Roda como dono no SQL Editor (não depende de JWT).
-- =============================================================================
select i.id as inventario_id, i.identificacao, i.status,
       cardinality(f.falhas) as qtd_falhas, array_to_string(f.falhas, ', ') as falhas
  from public.inventario_resultados r
  join public.inventarios i on i.id = r.inventario_id
 cross join lateral (select private.inventario_integridade_falhas(r.inventario_id) as falhas) f
union all
select null, '(nenhum resultado existente)', null, 0, ''
 where not exists (select 1 from public.inventario_resultados)
 order by 1 nulls last;

-- =============================================================================
-- BLOCO D — após ROLLBACK (inventario_integridade_resultado_rollback.sql)
-- =============================================================================
select 'D1. funções/triggers da migration removidos' as verificacao,
       ((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
          where n.nspname in ('public', 'private')
            and p.proname in ('inventario_verificar_integridade_resultado', 'inventario_integridade_falhas', 'inventario_hash_recalculado',
                              'inventario_hash_calcular', 'inventario_resultado_itens_somente_na_finalizacao', 'inventario_resultado_somente_na_finalizacao',
                              'inventario_resultado_selar', 'inventario_selo_somente_valido', 'inventario_selo_calcular'))
         + (select count(*) from pg_trigger where tgname in ('trg_inv_resultado_itens_somente_finalizacao', 'trg_inv_resultados_somente_finalizacao', 'trg_inv_resultados_selar', 'trg_inv_selos_somente_valido')))::text as resultado,
       '0' as esperado
union all select 'D2. decidivel voltou ao corpo original (md5)',
       md5(pg_get_functiondef('private.inventario_documento_decidivel(uuid,uuid)'::regprocedure)),
       '906f4933f505c115808cf22f6ad5433c (byte a byte; se diferir só por espaços/fim de linha, confirme com B3 = false: o corpo sem o bloco de integridade)'
union all select 'D3. registrar_documento_inventario e pode_registrar voltaram aos corpos originais (md5)',
       md5(pg_get_functiondef('public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)'::regprocedure)) || ' / '
         || md5(pg_get_functiondef('public.inventario_pode_registrar_documento(uuid)'::regprocedure)),
       '65cca0b5394f4c562d76a2d739c16ac9 / 0012692789f299742b59b7fdfa2caf9c (iguais ao A9; sem o bloco INTEGRIDADE_*)'
union all select 'D4. a tabela de selos PERMANECE (inerte) e suas linhas não foram apagadas',
       coalesce((select count(*)::text from public.inventario_resultado_selos), '(tabela ausente)'), 'o mesmo número de antes do rollback';
