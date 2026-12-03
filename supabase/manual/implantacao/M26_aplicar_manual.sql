-- =====================================================================================================================
-- InvTec — Implantação MANUAL da M26 (20261126100000_add_inventario_integridade_resultado) no SQL Editor do Supabase.
-- Gerado por supabase/manual/implantacao/ (ver M26_LEIA-ME.md). NÃO contém nada além da M26: lógica original preservada
-- integralmente (conteúdo LF do arquivo supabase/migrations/20261126100000_add_inventario_integridade_resultado.sql,
-- SHA-256 355282c33b337f051478800454778ec5cc0e192b1652a5bf47f28cc5e5d08367).
-- Uma única transação: ou tudo é aplicado, ou nada. Qualquer erro => reversão automática; se o editor acusar transação
-- abortada, execute apenas:  rollback;
-- =====================================================================================================================
begin;
set local lock_timeout = '3s';
set local statement_timeout = '60s';
do $$ begin
  if current_setting('lock_timeout') <> '3s' then raise exception 'lock_timeout NAO aplicado: abortar'; end if;
  -- guarda: só aplica sobre o estado-base esperado e uma única vez
  if to_regclass('public.inventario_resultado_selos') is not null then
    raise exception 'M26 ja aplicada (inventario_resultado_selos existe): nada a fazer';
  end if;
  if md5(pg_get_functiondef('private.inventario_documento_decidivel(uuid,uuid)'::regprocedure)) <> '906f4933f505c115808cf22f6ad5433c' then
    raise exception 'Estado-base inesperado: private.inventario_documento_decidivel difere da versao de producao conhecida';
  end if;
  if exists (select 1 from public.inventario_resultados) then
    raise exception 'Ja existem resultados congelados: a M26 nao e um no-op de dados; revisar antes de aplicar';
  end if;
end $$;
-- ---------------------------------------------------- INÍCIO DA M26 (verbatim) ----------------------------------------
-- InvTec — Inventário: integridade do resultado congelado.
--
-- STATUS: PREPARADA PARA REVISÃO. NÃO APLICADA em nenhum ambiente do Supabase (homologação ou produção).
-- Validada apenas no PostgreSQL local descartável (porta 54329). Procedimento de implantação, verificações e
-- rollback: supabase/manual/inventario_integridade_resultado_procedimento.md
--
-- O QUE ESTA MIGRATION FAZ (nenhuma tabela, coluna ou assinatura de RPC existente muda; nenhum dado é reescrito):
--   1. Retira de service_role/anon/authenticated qualquer escrita direta nas tabelas de evidência do inventário
--      (idempotente: em produção service_role já não tem nenhum privilégio nelas — verificado em leitura —, então
--      isto é defesa em profundidade contra futuros GRANTs e contra os default privileges do Supabase).
--   2. Impede INSERT de itens e de cabeçalho de resultado fora da finalização, inclusive para o dono da tabela:
--        - itens: só entram com a campanha EM_CONSOLIDACAO, sem cabeçalho, na versão vigente do escopo e para bens
--          que pertencem ao escopo vigente;
--        - cabeçalho: só entra com a campanha EM_CONSOLIDACAO, na versão vigente, com hash IGUAL ao recalculado a
--          partir dos itens gravados e com os indicadores batendo com esses itens (autoverificação na criação).
--      A autorização se baseia EXCLUSIVAMENTE no estado gravado no banco. Não há variável de sessão, GUC, flag ou
--      "modo manutenção" que um chamador de SQL possa ligar para contornar: não existe bypass por design.
--   3. Recalcula o hash a partir dos dados efetivamente gravados (mesma fórmula de finalizar_inventario).
--   4. Expõe public.inventario_verificar_integridade_resultado(uuid): verificação SOMENTE LEITURA (STABLE).
--   5. Redefine a função PRIVADA private.inventario_documento_decidivel — ponto único usado por aprovar_inventario,
--      devolver_inventario e pela submissão de revisão —, preservando integralmente o corpo atual e acrescentando a
--      parada dura: resultado cujo conteúdo não confere com o hash gravado NÃO pode ser aprovado nem devolvido,
--      por nenhum chamador (interface Flutter, PostgREST, SQL direto como authenticated).
--
--   6. SELO v2 (cobertura integral do conteúdo): o hash_resultado de finalizar_inventario cobre só 4 colunas dos itens
--      e os indicadores. O selo v2 (tabela própria, imutável, gravada por gatilho na criação do cabeçalho) cobre TODAS
--      as colunas de inventario_resultados e de inventario_resultado_itens (setor, localização, conservação,
--      datas de leitura, justificativa, ressalvas, tipo, autor, pendências, contadores). finalizar_inventario e o
--      formato do hash_resultado NÃO mudam (documentos, aprovações, marca dos PDFs e Edge Function seguem iguais).
--   7. registrar_documento_inventario e inventario_pode_registrar_documento recusam resultado comprometido ou com
--      verificação indisponível (corpos atuais preservados; só se acrescenta o bloco de integridade).
--
-- LIMITE REAL (não resolvido aqui, por impossível dentro do mesmo banco): quem é dono das tabelas (postgres /
-- supabase_admin) pode desligar triggers (ALTER TABLE ... DISABLE TRIGGER, session_replication_role = replica) ou
-- substituir funções e reescrever, de forma consistente, itens, hash, evento, documentos e aprovações. Só uma âncora
-- do hash FORA do banco (SEI, e-mail institucional, log externo) detecta isso.
--
-- Rollback: supabase/manual/inventario_integridade_resultado_rollback.sql

-- =============================================================================
-- 1. Privilégios: nenhuma escrita direta nas tabelas de evidência
-- =============================================================================
do $$
declare
  v_tab text;
begin
  foreach v_tab in array array[
    'inventario_resultados', 'inventario_resultado_itens', 'inventario_correcoes_posteriores',
    'inventario_documentos', 'inventario_aprovacoes', 'inventario_eventos'] loop
    if to_regclass('public.' || v_tab) is not null then
      execute format(
        'revoke insert, update, delete, truncate, references, trigger on table public.%I from service_role, anon, authenticated',
        v_tab);
    end if;
  end loop;
end;
$$;

-- =============================================================================
-- 2. Hash recalculado a partir do que está GRAVADO
--    Fórmula idêntica à de finalizar_inventario (20261120100000 e 20261123100000):
--      sha256( inventario_id | 'v'<versao> | <indicadores::text> | <itens ordenados por patrimonio_id> )
--    cada item entra como  patrimonio_id|resultado_final|qtd_conferencias|ultima_leitura_id  separados por ';'.
-- =============================================================================
create or replace function private.inventario_hash_calcular(
  p_inventario_id uuid, p_versao_escopo integer, p_indicadores jsonb)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select encode(sha256(convert_to(
    p_inventario_id::text || '|v' || p_versao_escopo || '|' || p_indicadores::text || '|' ||
    coalesce((select string_agg(ri.patrimonio_id::text || '|' || ri.resultado_final || '|' || ri.qtd_conferencias
                                || '|' || coalesce(ri.ultima_leitura_id::text, ''), ';' order by ri.patrimonio_id)
                from public.inventario_resultado_itens ri where ri.inventario_id = p_inventario_id), ''),
    'UTF8')), 'hex');
$$;
revoke all on function private.inventario_hash_calcular(uuid, integer, jsonb) from public, anon, authenticated;

create or replace function private.inventario_hash_recalculado(p_inventario_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select private.inventario_hash_calcular(r.inventario_id, r.versao_escopo, r.indicadores)
    from public.inventario_resultados r
   where r.inventario_id = p_inventario_id;
$$;
revoke all on function private.inventario_hash_recalculado(uuid) from public, anon, authenticated;

-- =============================================================================
-- 2b. SELO v2 — cobertura integral do conteúdo do resultado congelado
--     Cobre TODAS as colunas das duas tabelas (nada é excluído, exceto os metadados do próprio selo): o conteúdo do
--     resultado é inteiramente definido no ato da finalização e imutável depois, então não há campo "transitório".
--     Serialização canônica, independente de TimeZone/DateStyle da sessão: jsonb com chaves fixas (o texto de jsonb é
--     determinístico) e timestamps em UTC com microssegundos via to_char (não depende de configuração).
--     selo = sha256( 'invtec-selo-v2|' || <cabeçalho jsonb> || '|' || <itens jsonb por patrimonio_id, separados por ';'> )
--     O cabeçalho inclui o hash_resultado (v1), então o selo também amarra o formato antigo.
-- =============================================================================
create table if not exists public.inventario_resultado_selos (
  inventario_id uuid primary key references public.inventario_resultados (inventario_id) on delete restrict,
  algoritmo text not null default 'v2',
  selo_sha256 text not null,
  itens integer not null,
  origem text not null,
  selado_em timestamptz not null default now(),
  constraint inventario_resultado_selos_algoritmo check (algoritmo = 'v2'),
  constraint inventario_resultado_selos_sha check (selo_sha256 ~ '^[0-9a-f]{64}$'),
  constraint inventario_resultado_selos_origem check (origem in ('FINALIZACAO', 'RETROATIVO'))
);
comment on table public.inventario_resultado_selos is
  'Selo v2 do resultado congelado (todas as colunas do cabeçalho e dos itens). origem=RETROATIVO: resultado anterior à migration, selado no estado em que foi encontrado (confiança na primeira observação).';
alter table public.inventario_resultado_selos enable row level security;
drop policy if exists inventario_resultado_selos_select on public.inventario_resultado_selos;
create policy inventario_resultado_selos_select on public.inventario_resultado_selos
  for select to authenticated using ((select private.has_permission('inventario.view')));
revoke all on table public.inventario_resultado_selos from public, anon, authenticated, service_role;
grant select on table public.inventario_resultado_selos to authenticated;
drop trigger if exists trg_inv_selos_imutavel on public.inventario_resultado_selos;
create trigger trg_inv_selos_imutavel before update or delete on public.inventario_resultado_selos
  for each row execute function private.inventario_bloquear_alteracao();
drop trigger if exists trg_inv_selos_imutavel_t on public.inventario_resultado_selos;
create trigger trg_inv_selos_imutavel_t before truncate on public.inventario_resultado_selos
  for each statement execute function private.inventario_bloquear_alteracao();

create or replace function private.inventario_selo_calcular(p_inventario_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select encode(sha256(convert_to(
    'invtec-selo-v2|' ||
    (select jsonb_build_object(
        'inventario_id', r.inventario_id,
        'versao_escopo', r.versao_escopo,
        'tipo_finalizacao', r.tipo_finalizacao,
        'finalizado_por', r.finalizado_por,
        'finalizado_em', to_char(r.finalizado_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
        'justificativa', r.justificativa,
        'ressalvas', r.ressalvas,
        'pendencias_na_finalizacao', r.pendencias_na_finalizacao,
        'indicadores', r.indicadores,
        'bloqueios_liberados', r.bloqueios_liberados,
        'sessoes_encerradas_na_finalizacao', r.sessoes_encerradas_na_finalizacao,
        'hash_resultado', r.hash_resultado,
        'ressalva_sincronizacao', r.ressalva_sincronizacao)::text
       from public.inventario_resultados r where r.inventario_id = p_inventario_id)
    || '|' ||
    coalesce((select string_agg(jsonb_build_object(
        'patrimonio_id', ri.patrimonio_id,
        'versao_escopo', ri.versao_escopo,
        'resultado_final', ri.resultado_final,
        'qtd_conferencias', ri.qtd_conferencias,
        'primeira_lido_em', to_char(ri.primeira_lido_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
        'ultima_lido_em', to_char(ri.ultima_lido_em at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
        'ultima_leitura_id', ri.ultima_leitura_id,
        'setor_observado_id', ri.setor_observado_id,
        'localizacao_observada_id', ri.localizacao_observada_id,
        'estado_conservacao', ri.estado_conservacao)::text, ';' order by ri.patrimonio_id)
                from public.inventario_resultado_itens ri where ri.inventario_id = p_inventario_id), ''),
    'UTF8')), 'hex');
$$;   -- NULL quando não há cabeçalho de resultado
revoke all on function private.inventario_selo_calcular(uuid) from public, anon, authenticated;

-- o selo só nasce coerente com os dados gravados (decisão apenas pelo estado do banco; sem bypass)
create or replace function private.inventario_selo_somente_valido()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_hash text;
begin
  select i.status into v_status from public.inventarios i where i.id = new.inventario_id;
  select r.hash_resultado into v_hash from public.inventario_resultados r where r.inventario_id = new.inventario_id;
  if v_hash is null then
    raise exception 'Selo sem resultado congelado' using errcode = '42501', hint = 'RESULTADO_IMUTAVEL';
  end if;
  if new.origem = 'FINALIZACAO' and v_status is distinct from 'EM_CONSOLIDACAO' then
    raise exception 'O selo da finalização só é criado dentro da finalização' using errcode = '42501', hint = 'RESULTADO_IMUTAVEL';
  end if;
  if new.selo_sha256 is distinct from private.inventario_selo_calcular(new.inventario_id)
     or v_hash is distinct from private.inventario_hash_recalculado(new.inventario_id)
     or new.itens <> (select count(*) from public.inventario_resultado_itens where inventario_id = new.inventario_id) then
    raise exception 'O selo não corresponde ao resultado gravado' using errcode = '55000', hint = 'RESULTADO_INCONSISTENTE';
  end if;
  return new;
end;
$$;
revoke all on function private.inventario_selo_somente_valido() from public, anon, authenticated;
drop trigger if exists trg_inv_selos_somente_valido on public.inventario_resultado_selos;
create trigger trg_inv_selos_somente_valido before insert on public.inventario_resultado_selos
  for each row execute function private.inventario_selo_somente_valido();

-- grava o selo logo depois do cabeçalho (mesma transação de finalizar_inventario; nenhuma alteração nessa função)
create or replace function private.inventario_resultado_selar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.inventario_resultado_selos (inventario_id, selo_sha256, itens, origem)
  values (new.inventario_id, private.inventario_selo_calcular(new.inventario_id),
          (select count(*) from public.inventario_resultado_itens where inventario_id = new.inventario_id), 'FINALIZACAO');
  return null;
end;
$$;
revoke all on function private.inventario_resultado_selar() from public, anon, authenticated;
drop trigger if exists trg_inv_resultados_selar on public.inventario_resultados;
create trigger trg_inv_resultados_selar after insert on public.inventario_resultados
  for each row execute function private.inventario_resultado_selar();

-- =============================================================================
-- 3. INSERT só dentro da finalização (gatilhos baseados apenas no estado gravado)
--    finalizar_inventario insere os itens e, depois, o cabeçalho, ainda com a campanha EM_CONSOLIDACAO e antes de
--    gravar FINALIZADO. Qualquer outro INSERT é recusado.
-- =============================================================================
create or replace function private.inventario_resultado_itens_somente_na_finalizacao()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1
      from novos n
      left join public.inventarios i on i.id = n.inventario_id
     where i.id is null
        or i.status <> 'EM_CONSOLIDACAO'
        or n.versao_escopo <> i.versao_escopo_atual
        or exists (select 1 from public.inventario_resultados r where r.inventario_id = n.inventario_id)
        or not exists (select 1 from public.inventario_escopo_itens e
                        where e.inventario_id = n.inventario_id and e.patrimonio_id = n.patrimonio_id
                          and e.versao_saida is null)) then
    raise exception 'Itens do resultado só são criados pela finalização do inventário (resultado congelado é imutável)'
      using errcode = '42501', hint = 'RESULTADO_IMUTAVEL';
  end if;
  return null;
end;
$$;
revoke all on function private.inventario_resultado_itens_somente_na_finalizacao() from public, anon, authenticated;
drop trigger if exists trg_inv_resultado_itens_somente_finalizacao on public.inventario_resultado_itens;
create trigger trg_inv_resultado_itens_somente_finalizacao
  after insert on public.inventario_resultado_itens
  referencing new table as novos
  for each statement execute function private.inventario_resultado_itens_somente_na_finalizacao();

create or replace function private.inventario_resultado_somente_na_finalizacao()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_n integer; v_enc integer; v_div integer; v_nao integer;
  v_ok boolean;
begin
  select * into v_inv from public.inventarios where id = new.inventario_id;
  if not found or v_inv.status <> 'EM_CONSOLIDACAO' then
    raise exception 'O resultado só é criado pela finalização de um inventário em consolidação'
      using errcode = '42501', hint = 'RESULTADO_IMUTAVEL';
  end if;
  if new.versao_escopo <> v_inv.versao_escopo_atual then
    raise exception 'O resultado precisa referir a versão vigente do escopo'
      using errcode = '42501', hint = 'RESULTADO_IMUTAVEL';
  end if;
  -- autoverificação: o hash informado precisa ser o dos itens efetivamente gravados
  if new.hash_resultado is distinct from private.inventario_hash_calcular(new.inventario_id, new.versao_escopo, new.indicadores) then
    raise exception 'O hash do resultado não corresponde aos itens gravados'
      using errcode = '55000', hint = 'RESULTADO_INCONSISTENTE';
  end if;
  select count(*), count(*) filter (where resultado_final like 'ENCONTRADO%'),
         count(*) filter (where resultado_final = 'ENCONTRADO_COM_DIVERGENCIA'),
         count(*) filter (where resultado_final = 'NAO_ENCONTRADO')
    into v_n, v_enc, v_div, v_nao
    from public.inventario_resultado_itens where inventario_id = new.inventario_id;
  begin
    v_ok := (new.indicadores ->> 'previstos')::int = v_n
        and (new.indicadores ->> 'encontrados_unicos')::int = v_enc
        and (new.indicadores ->> 'encontrados_com_divergencia')::int = v_div
        and (new.indicadores ->> 'pendentes_conferencia')::int = v_nao;
  exception when others then
    v_ok := false;
  end;
  if v_ok is not true then
    raise exception 'Os indicadores do resultado não correspondem aos itens gravados'
      using errcode = '55000', hint = 'RESULTADO_INCONSISTENTE';
  end if;
  -- o resultado cobre o escopo vigente INTEIRO (finalizar_inventario insere um item por bem previsto)
  if v_n <> (select count(*) from public.inventario_escopo_itens e
              where e.inventario_id = new.inventario_id and e.versao_saida is null) then
    raise exception 'Os itens gravados não cobrem o escopo vigente do inventário'
      using errcode = '55000', hint = 'RESULTADO_INCONSISTENTE';
  end if;
  return new;
end;
$$;
revoke all on function private.inventario_resultado_somente_na_finalizacao() from public, anon, authenticated;
drop trigger if exists trg_inv_resultados_somente_finalizacao on public.inventario_resultados;
create trigger trg_inv_resultados_somente_finalizacao
  before insert on public.inventario_resultados
  for each row execute function private.inventario_resultado_somente_na_finalizacao();

-- =============================================================================
-- 4. Falhas de integridade (núcleo único: usado pela verificação pública e pela parada dura)
-- =============================================================================
create or replace function private.inventario_integridade_falhas(p_inventario_id uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_res public.inventario_resultados%rowtype;
  v_calc text;
  v_selo text;
  v_n integer; v_enc integer; v_div integer; v_nao integer; v_versao_dif integer;
  v_falhas text[] := array[]::text[];
  v_ok boolean;
begin
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if not found then
    return array['RESULTADO_INEXISTENTE'];
  end if;

  v_calc := private.inventario_hash_calcular(v_res.inventario_id, v_res.versao_escopo, v_res.indicadores);
  if v_calc is distinct from v_res.hash_resultado then
    v_falhas := array_append(v_falhas, 'HASH_DIVERGENTE'::text);
  end if;

  select count(*), count(*) filter (where resultado_final like 'ENCONTRADO%'),
         count(*) filter (where resultado_final = 'ENCONTRADO_COM_DIVERGENCIA'),
         count(*) filter (where resultado_final = 'NAO_ENCONTRADO'),
         count(*) filter (where versao_escopo <> v_res.versao_escopo)
    into v_n, v_enc, v_div, v_nao, v_versao_dif
    from public.inventario_resultado_itens where inventario_id = p_inventario_id;
  begin
    v_ok := (v_res.indicadores ->> 'previstos')::int = v_n
        and (v_res.indicadores ->> 'encontrados_unicos')::int = v_enc
        and (v_res.indicadores ->> 'encontrados_com_divergencia')::int = v_div
        and (v_res.indicadores ->> 'pendentes_conferencia')::int = v_nao;
  exception when others then
    v_ok := false;
  end;
  if v_ok is not true then
    v_falhas := array_append(v_falhas, 'ITENS_NAO_RECONCILIAM'::text);
  end if;
  if v_versao_dif > 0 then
    v_falhas := array_append(v_falhas, 'ITENS_VERSAO_DIVERGENTE'::text);
  end if;

  -- cópias do hash gravadas em momentos diferentes, em tabelas imutáveis
  if not exists (select 1 from public.inventario_eventos e
                  where e.inventario_id = p_inventario_id and e.tipo = 'INVENTARIO_FINALIZADO')
     or exists (select 1 from public.inventario_eventos e
                 where e.inventario_id = p_inventario_id and e.tipo = 'INVENTARIO_FINALIZADO'
                   and e.detalhes ->> 'hash_resultado' is distinct from v_res.hash_resultado) then
    v_falhas := array_append(v_falhas, 'EVENTO_FINALIZACAO_DIVERGENTE'::text);
  end if;
  if exists (select 1 from public.inventario_documentos d
              where d.inventario_id = p_inventario_id and d.resultado_hash is distinct from v_res.hash_resultado) then
    v_falhas := array_append(v_falhas, 'DOCUMENTO_HASH_DIVERGENTE'::text);
  end if;
  if exists (select 1 from public.inventario_aprovacoes a
              where a.inventario_id = p_inventario_id and a.resultado_hash is distinct from v_res.hash_resultado) then
    v_falhas := array_append(v_falhas, 'APROVACAO_HASH_DIVERGENTE'::text);
  end if;

  -- selo v2: cobertura de TODAS as colunas do cabeçalho e dos itens (resultado sem selo = não verificável = falha)
  select s.selo_sha256 into v_selo from public.inventario_resultado_selos s where s.inventario_id = p_inventario_id;
  if not found then
    v_falhas := array_append(v_falhas, 'SELO_AUSENTE'::text);
  elsif v_selo is distinct from private.inventario_selo_calcular(p_inventario_id) then
    v_falhas := array_append(v_falhas, 'SELO_DIVERGENTE'::text);
  end if;
  return v_falhas;
end;
$$;
revoke all on function private.inventario_integridade_falhas(uuid) from public, anon, authenticated;

-- =============================================================================
-- 5. Verificação de integridade — SOMENTE LEITURA (STABLE: não grava nada, nem evento)
-- =============================================================================
create or replace function public.inventario_verificar_integridade_resultado(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_res public.inventario_resultados%rowtype;
  v_falhas text[];
  v_calc text;
  v_selo_gravado text;
  v_selo_calc text;
  v_n integer;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if not found then
    raise exception 'Inventário ainda não finalizado' using errcode = 'P0002';
  end if;
  v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  v_calc := private.inventario_hash_recalculado(p_inventario_id);
  select count(*) into v_n from public.inventario_resultado_itens where inventario_id = p_inventario_id;
  select s.selo_sha256 into v_selo_gravado from public.inventario_resultado_selos s where s.inventario_id = p_inventario_id;
  v_selo_calc := private.inventario_selo_calcular(p_inventario_id);
  return jsonb_build_object(
    'inventario_id', p_inventario_id,
    'estado', case when cardinality(v_falhas) = 0 then 'INTEGRO' else 'COMPROMETIDO' end,
    'integro', cardinality(v_falhas) = 0,
    'falhas', to_jsonb(v_falhas),
    'hash_gravado', v_res.hash_resultado,
    'hash_recalculado', v_calc,
    'hash_confere', v_calc is not distinct from v_res.hash_resultado,
    'selo_gravado', v_selo_gravado,
    'selo_recalculado', v_selo_calc,
    'selo_confere', v_selo_gravado is not null and v_selo_gravado = v_selo_calc,
    'itens', v_n,
    'verificado_em', now());
end;
$$;
revoke all on function public.inventario_verificar_integridade_resultado(uuid) from public, anon;
grant execute on function public.inventario_verificar_integridade_resultado(uuid) to authenticated;

-- =============================================================================
-- 6. Parada dura nas decisões: não se aprova, devolve nem submete revisão sobre resultado que não confere.
--    Corpo de 20261120110000 preservado integralmente; acrescenta APENAS o último bloco.
-- =============================================================================
create or replace function private.inventario_documento_decidivel(
  p_inventario_id uuid, p_documento_id uuid)
returns public.inventario_documentos
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.inventario_documentos%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_falhas text[];
begin
  if p_documento_id is null then
    raise exception 'Não há relatório definitivo registrado e verificado' using errcode = '55000', hint = 'DOCUMENTO_DEFINITIVO_INEXISTENTE';
  end if;
  select * into v_d from public.inventario_documentos
   where id = p_documento_id and inventario_id = p_inventario_id for update;
  if not found or v_d.tipo <> 'RELATORIO_GERAL' then
    raise exception 'Relatório definitivo inexistente para este inventário' using errcode = '55000', hint = 'DOCUMENTO_DEFINITIVO_INEXISTENTE';
  end if;
  if v_d.integridade_confirmada_em is null then
    raise exception 'Integridade do documento ainda não confirmada' using errcode = '55000', hint = 'INTEGRIDADE_NAO_CONFIRMADA';
  end if;
  if v_d.status <> 'REGISTRADO' then
    raise exception 'Documento já decidido ou substituído (status %)', v_d.status using errcode = '55000';
  end if;
  if exists (select 1 from public.inventario_documentos x
              where x.inventario_id = p_inventario_id and x.tipo = v_d.tipo and x.revisao > v_d.revisao) then
    raise exception 'Existe revisão mais recente do relatório' using errcode = '55000';
  end if;
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if v_res.hash_resultado is distinct from v_d.resultado_hash then
    raise exception 'Documento não corresponde ao resultado congelado' using errcode = '55000';
  end if;
  -- NOVO: o conteúdo gravado precisa bater com o hash gravado (e com as cópias dele). Decisão apenas sobre
  -- dados que passam na verificação; sem exceção, sem parâmetro de contorno.
  v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): decisão recusada', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  return v_d;
end;
$$;
revoke all on function private.inventario_documento_decidivel(uuid, uuid) from public, anon, authenticated;

-- =============================================================================
-- 7. Registro de documentos: nenhum documento é registrado sobre resultado comprometido ou NÃO verificável
--    Corpos de 20261120110000 (registrar_documento_inventario) e 20261125100000 (inventario_pode_registrar_documento)
--    preservados integralmente; acrescenta-se APENAS o bloco de integridade. Assinaturas, retornos e grants iguais
--    (a Edge Function atual não muda: erros chegam como 55000 com hint, que ela já repassa como 409/codigo).
--    Vale para os 4 tipos de documento: todos carregam a marca/hash do resultado congelado.
--    Falha fechada: qualquer erro ao verificar (função ausente, dado malformado, falha interna) recusa o registro
--    com INTEGRIDADE_INDISPONIVEL; nada é gravado (a transação inteira é revertida).
-- =============================================================================
create or replace function public.inventario_pode_registrar_documento(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  r public.inventario_resultados%rowtype;
  v_falhas text[];
begin
  if not (select private.has_permission('inventario.manage')) or not (select private.has_perfil('ADMIN', 'GESTOR')) then
    raise exception 'Sem permissão para registrar documentos do inventário' using errcode = '42501';
  end if;
  select * into v from public.inventarios where id = p_inventario_id;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  if not found or v.status not in ('FINALIZADO', 'DEVOLVIDO', 'APROVADO') then
    raise exception 'Só há documento para inventário finalizado (atual: %)', v.status
      using errcode = '55000', hint = 'RESULTADO_NAO_CONGELADO';
  end if;
  -- NOVO: o resultado precisa estar íntegro ANTES de a Edge Function receber/gravar qualquer byte
  begin
    v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  exception when others then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end;
  if v_falhas is null then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): registro de documento recusado', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  return jsonb_build_object('status', v.status, 'hash_resultado', r.hash_resultado, 'versao_escopo', r.versao_escopo,
                            'usuario_id', auth.uid());
end;
$$;

create or replace function public.registrar_documento_inventario(
  p_inventario_id uuid, p_tipo text, p_storage_path text, p_tamanho_bytes bigint,
  p_sha256 text, p_resultado_hash text, p_gerador text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_ex public.inventario_documentos%rowtype;
  v_n bigint;
  v_rev integer;
  v_id uuid;
  v_falhas text[];
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Documentos só podem ser registrados pelo fluxo confiável de geração' using errcode = '42501';
  end if;
  if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' or coalesce(p_tamanho_bytes, 0) <= 0
     or btrim(coalesce(p_storage_path, '')) = '' or btrim(coalesce(p_gerador, '')) = '' then
    raise exception 'Dados do documento inválidos' using errcode = '22023';
  end if;

  select * into v_inv from public.inventarios where id = p_inventario_id for update;
  if not found then
    raise exception 'Inventário inexistente' using errcode = 'P0002';
  end if;
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if not found or v_inv.status not in ('FINALIZADO', 'DEVOLVIDO', 'APROVADO') then
    raise exception 'Só há documento para inventário finalizado (atual: %)', v_inv.status using errcode = '55000';
  end if;
  if p_resultado_hash is distinct from v_res.hash_resultado then
    raise exception 'Documento não corresponde ao resultado congelado' using errcode = '22023', hint = 'RESULTADO_HASH_DIVERGENTE';
  end if;
  -- NOVO: parada dura no servidor, ANTES de qualquer retorno idempotente e de qualquer gravação. Não há parâmetro de
  -- contorno; vale para chamadas diretas à RPC (service_role) independentemente da Edge Function e do Flutter.
  begin
    v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  exception when others then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end;
  if v_falhas is null then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): registro de documento recusado', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;

  select * into v_ex from public.inventario_documentos
   where storage_bucket = 'inventario-documentos' and storage_path = p_storage_path;
  if found then
    if v_ex.inventario_id = p_inventario_id and v_ex.tipo = p_tipo and v_ex.sha256 = p_sha256 then
      return jsonb_build_object('documento_id', v_ex.id, 'revisao', v_ex.revisao, 'repetida', true);
    end if;
    raise exception 'Caminho de armazenamento já utilizado por outro documento' using errcode = '23505';
  end if;

  -- o objeto precisa EXISTIR no Storage com o tamanho informado
  if to_regclass('storage.objects') is null then
    raise exception 'Storage indisponível: não é possível verificar o arquivo' using errcode = '55000', hint = 'STORAGE_INDISPONIVEL';
  end if;
  execute 'select count(*) from storage.objects o where o.bucket_id = $1 and o.name = $2 and (o.metadata ->> ''size'')::bigint = $3'
    into v_n using 'inventario-documentos', p_storage_path, p_tamanho_bytes;
  if v_n = 0 then
    raise exception 'Arquivo não encontrado no Storage com o tamanho informado' using errcode = '22023', hint = 'ARQUIVO_NAO_ENCONTRADO';
  end if;

  select coalesce(max(d.revisao), 0) + 1 into v_rev from public.inventario_documentos d
   where d.inventario_id = p_inventario_id and d.tipo = p_tipo;
  update public.inventario_documentos set status = 'SUBSTITUIDO'
   where inventario_id = p_inventario_id and tipo = p_tipo and status = 'REGISTRADO';
  insert into public.inventario_documentos (
    inventario_id, tipo, revisao, storage_bucket, storage_path, tamanho_bytes, sha256,
    resultado_hash, gerador, storage_verificado_em)
  values (p_inventario_id, p_tipo, v_rev, 'inventario-documentos', p_storage_path, p_tamanho_bytes, p_sha256,
          p_resultado_hash, btrim(p_gerador), now())
  returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'DOCUMENTO_REGISTRADO',
    jsonb_build_object('documento_id', v_id, 'tipo', p_tipo, 'revisao', v_rev, 'sha256', p_sha256, 'gerador', btrim(p_gerador)));
  return jsonb_build_object('documento_id', v_id, 'revisao', v_rev, 'repetida', false);
end;
$$;
-- (create or replace preserva os grants anteriores; reafirmados para não depender disso)
revoke all on function public.inventario_pode_registrar_documento(uuid) from public, anon;
grant execute on function public.inventario_pode_registrar_documento(uuid) to authenticated;
revoke all on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) from public, anon, authenticated;
grant execute on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) to service_role;

-- =============================================================================
-- 8. Selagem retroativa de resultados anteriores a esta migration (em produção hoje: nenhum resultado; no-op).
--    Só sela o resultado que passa em TODAS as verificações anteriores ao selo (hash, reconciliação, cópias do hash).
--    Resultado já comprometido NÃO é selado: fica SELO_AUSENTE + a falha que o denuncia, e não pode ser decidido.
--    Limite honesto: o selo retroativo prova que nada mudou DEPOIS desta migration, não antes (origem = RETROATIVO).
-- =============================================================================
insert into public.inventario_resultado_selos (inventario_id, selo_sha256, itens, origem)
select r.inventario_id, private.inventario_selo_calcular(r.inventario_id),
       (select count(*) from public.inventario_resultado_itens ri where ri.inventario_id = r.inventario_id), 'RETROATIVO'
  from public.inventario_resultados r
 where not exists (select 1 from public.inventario_resultado_selos s where s.inventario_id = r.inventario_id)
   and cardinality(array_remove(array_remove(private.inventario_integridade_falhas(r.inventario_id), 'SELO_AUSENTE'), 'SELO_DIVERGENTE')) = 0;

-- ---------------------------------------------------- FIM DA M26 (verbatim) -------------------------------------------
-- Registro no histórico de migrations (equivalente ao que apply_migration faria)
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261126100000', 'add_inventario_integridade_resultado',
        array['-- aplicada manualmente pelo SQL Editor; fonte: supabase/migrations/20261126100000_add_inventario_integridade_resultado.sql (LF, sha256 355282c33b337f051478800454778ec5cc0e192b1652a5bf47f28cc5e5d08367)'])
on conflict (version) do nothing;
commit;
