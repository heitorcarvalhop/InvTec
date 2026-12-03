-- =====================================================================================================================
-- InvTec — Implantação MANUAL da M27 (20261127100000_add_inventario_autenticidade_documentos) no SQL Editor do Supabase.
-- Gerado para supabase/manual/implantacao/ (ver M27_LEIA-ME.md). NÃO contém nada além da M27: lógica original preservada
-- integralmente (conteúdo LF de supabase/migrations/20261127100000_add_inventario_autenticidade_documentos.sql,
-- SHA-256 d966e0ecfa72a0fea2575b3b4925efa8765e6625ad14c1aa64743dbbd14f4cdf).
-- Uma única transação: ou tudo é aplicado, ou nada. Qualquer erro => reversão automática; se o editor acusar transação
-- abortada, execute apenas:  rollback;
-- ATENÇÃO: depois da M27 e ANTES da Edge Function v2, nenhum documento oficial pode ser registrado/aprovado (janela de
-- compatibilidade; hoje há 0 resultados e 0 documentos, então nada é afetado).
-- =====================================================================================================================
begin;
set local lock_timeout = '3s';
set local statement_timeout = '60s';
do $$
declare
  v_id text; v_h text; v_esp jsonb := '{"public.inventario_pode_registrar_documento(uuid)":"76d2305d01779dfae92d57f781b6114f","private.inventario_documento_decidivel(uuid,uuid)":"f45e6261243664ce2ada213c2103be8c","public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)":"b3b37a66c2b23d8ef332cb71324c0777","private.inventario_documento_protege()":"b2f07e4a7ca1f2fdab633593bc3084ac","public.inventario_versoes_documentais(uuid,text)":"c9030f9a94dad72007e50b0248746983"}'::jsonb;
begin
  if current_setting('lock_timeout') <> '3s' then raise exception 'lock_timeout NAO aplicado: abortar'; end if;
  if to_regclass('public.inventario_dossies') is not null then
    raise exception 'M27 ja aplicada (inventario_dossies existe): nada a fazer';
  end if;
  if to_regclass('public.inventario_resultado_selos') is null
     or to_regprocedure('private.inventario_integridade_falhas(uuid)') is null then
    raise exception 'M26 ausente: aplique e verifique a M26 antes da M27';
  end if;
  -- as 5 funcoes que a M27 substitui precisam estar exatamente no estado pos-M26 (md5 com CR removido: o SQL Editor grava CRLF)
  for v_id, v_h in select key, value from jsonb_each_text(v_esp) loop
    if to_regprocedure(v_id) is null
       or md5(replace(pg_get_functiondef(to_regprocedure(v_id)), E'\r', '')) <> v_h then
      raise exception 'Estado inesperado: % difere do estado pos-M26 conhecido', v_id;
    end if;
  end loop;
  if exists (select 1 from public.inventario_resultados) or exists (select 1 from public.inventario_documentos) then
    raise exception 'Ja existem resultados/documentos: a M27 nao e um no-op de dados; revisar antes de aplicar';
  end if;
end $$;
-- ---------------------------------------------------- INÍCIO DA M27 (verbatim) ----------------------------------------
-- InvTec — Módulo de Inventário: AUTENTICIDADE DOS DOCUMENTOS OFICIAIS.
--
-- STATUS: PREPARADA LOCALMENTE. NÃO APLICADA em produção. Depende de 20261126100000 (integridade do resultado).
--
-- PROBLEMA (comprovado em supabase/tests/inventario_autenticidade_test.mjs): o servidor aceitava, confirmava e deixava
-- APROVAR qualquer PDF/JSON/TXT que contivesse o hash do resultado congelado. O conteúdo vinha do cliente.
--
-- SOLUÇÃO (arquitetura):
--   1. DOSSIÊ CANÔNICO congelado no momento da finalização (tabela imutável `inventario_dossies`, esquema v1): resultado
--      congelado + itens (fotografia inicial + resultado) + leituras + anulações + divergências e suas revisões + equipe,
--      sessões, escopo, bloqueios/exceções, eventos e evidências ANTERIORES à finalização. Serialização determinística
--      (timestamps UTC com microssegundos, jsonb canônico, ordenação fixa). Nada que mude depois (status, posse, setor,
--      localização, nomes, movimentações, documentos, aprovações, evidências posteriores) integra o dossiê.
--   2. DOCUMENTOS OFICIAIS (RELATORIO_GERAL, EXPORTACAO_DADOS, PACOTE_ANALISE) são GERADOS NO SERVIDOR a partir do dossiê
--      (Edge Function). O cliente NÃO envia o conteúdo. O banco confere o JSON byte a byte contra o texto canônico.
--   3. A APROVAÇÃO só aceita documento de natureza OFICIAL_SERVIDOR (registrado por service_role com o digest do dossiê).
--      Não existe "atestação" informada pelo cliente: a procedência é a única prova, e ela nasce no servidor.
--   4. Arquivos vindos do cliente (CADERNO_EVIDENCIAS) são registrados como NAO_CERTIFICADO e NUNCA são aprováveis.
-- A assinatura antiga de registrar_documento_inventario (7 argumentos) permanece, mas só registra CADERNO_EVIDENCIAS
-- como NAO_CERTIFICADO: uma Edge Function antiga não consegue criar documento aprovável.

-- =============================================================================
-- 0. Pré-requisito (ordem de implantação): 20261126100000 (integridade do resultado) DEVE estar aplicada. Sem esta verificação o
--    PostgreSQL aceitaria esta migration (corpos plpgsql são resolvidos só na execução) e deixaria o módulo pela metade.
-- =============================================================================
do $$
begin
  if to_regprocedure('private.inventario_integridade_falhas(uuid)') is null
     or to_regprocedure('private.inventario_selo_calcular(uuid)') is null then
    raise exception 'Pré-requisito ausente: aplique antes a migration 20261126100000 (integridade do resultado)' using errcode = '55000';
  end if;
end $$;

-- =============================================================================
-- 1. Natureza do documento
-- =============================================================================
alter table public.inventario_documentos add column if not exists natureza text not null default 'NAO_CERTIFICADO';
alter table public.inventario_documentos add column if not exists dossie_sha256 text;
-- SHA-256 do TEXTO CANÔNICO (produzido pelo BANCO) que o documento oficial apresenta. Para JSON e TXT é o próprio SHA-256 do arquivo
-- (o banco confere byte a byte). Para o PDF é a referência de auditoria: o banco NÃO consegue ver o PDF, mas qualquer auditor extrai
-- o texto do arquivo e compara com private.inventario_documento_texto (ver docs/inventario-autenticidade-documentos.md).
alter table public.inventario_documentos add column if not exists texto_sha256 text;
alter table public.inventario_documentos drop constraint if exists inventario_documentos_natureza;
alter table public.inventario_documentos add constraint inventario_documentos_natureza
  check (natureza in ('OFICIAL_SERVIDOR', 'NAO_CERTIFICADO'));
alter table public.inventario_documentos drop constraint if exists inventario_documentos_oficial;
alter table public.inventario_documentos add constraint inventario_documentos_oficial
  check (natureza <> 'OFICIAL_SERVIDOR'
         or (coalesce(dossie_sha256 ~ '^[0-9a-f]{64}$', false)
             and coalesce(texto_sha256 ~ '^[0-9a-f]{64}$', false)
             and tipo in ('RELATORIO_GERAL', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE')));

-- natureza, dossie_sha256 e texto_sha256 passam a ser imutáveis (corpo de 20261120110000 + 3 colunas)
create or replace function private.inventario_documento_protege()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id is distinct from old.id or new.inventario_id is distinct from old.inventario_id
     or new.tipo is distinct from old.tipo or new.revisao is distinct from old.revisao
     or new.storage_bucket is distinct from old.storage_bucket or new.storage_path is distinct from old.storage_path
     or new.tamanho_bytes is distinct from old.tamanho_bytes or new.sha256 is distinct from old.sha256
     or new.resultado_hash is distinct from old.resultado_hash or new.gerador is distinct from old.gerador
     or new.storage_verificado_em is distinct from old.storage_verificado_em
     or new.registrado_em is distinct from old.registrado_em
     or new.natureza is distinct from old.natureza or new.dossie_sha256 is distinct from old.dossie_sha256
     or new.texto_sha256 is distinct from old.texto_sha256
     or (old.integridade_confirmada_em is not null and new.integridade_confirmada_em is distinct from old.integridade_confirmada_em)
     or (old.status in ('APROVADO', 'DEVOLVIDO') and new.status <> old.status
         and not (old.status = 'APROVADO' and new.status = 'APROVADO')) then
    raise exception 'Documento registrado é imutável (só status e confirmação de integridade evoluem)' using errcode = '42501';
  end if;
  return new;
end;
$$;

-- =============================================================================
-- 2. Dossiê canônico (imutável, gravado na finalização)
-- =============================================================================
create or replace function private.inventario_ts(p timestamptz)
returns text
language sql
immutable
set search_path = ''
as $$ select to_char(p at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') $$;

create or replace function private.inventario_dia(p date)
returns text
language sql
immutable
set search_path = ''
as $$ select to_char(p, 'YYYY-MM-DD') $$;

create table if not exists public.inventario_dossies (
  inventario_id uuid primary key references public.inventario_resultados (inventario_id) on delete restrict,
  esquema_versao integer not null,
  conteudo jsonb not null,
  sha256 text not null,
  itens integer not null,
  leituras integer not null,
  criado_em timestamptz not null default now(),
  constraint inventario_dossies_esquema check (esquema_versao = 1),
  constraint inventario_dossies_sha check (sha256 ~ '^[0-9a-f]{64}$')
);
comment on table public.inventario_dossies is
  'Dossiê canônico do resultado congelado (esquema v1), gravado na mesma transação da finalização. sha256 = SHA-256 de conteudo::text em UTF-8.';
alter table public.inventario_dossies enable row level security;
drop policy if exists inventario_dossies_select on public.inventario_dossies;
create policy inventario_dossies_select on public.inventario_dossies
  for select to authenticated using ((select private.has_permission('inventario.view')));
revoke all on table public.inventario_dossies from public, anon, authenticated, service_role;
grant select on table public.inventario_dossies to authenticated;
drop trigger if exists trg_inv_dossies_imutavel on public.inventario_dossies;
create trigger trg_inv_dossies_imutavel before update or delete on public.inventario_dossies
  for each row execute function private.inventario_bloquear_alteracao();
drop trigger if exists trg_inv_dossies_imutavel_t on public.inventario_dossies;
create trigger trg_inv_dossies_imutavel_t before truncate on public.inventario_dossies
  for each statement execute function private.inventario_bloquear_alteracao();

create or replace function private.inventario_dossie_montar(p_inventario_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  r public.inventario_resultados%rowtype;
begin
  select * into v from public.inventarios where id = p_inventario_id;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  if v.id is null or r.inventario_id is null then
    return null;
  end if;
  return jsonb_build_object(
    'formato', 'invtec.inventario.dossie',
    'esquema', 1,
    'inventario_id', v.id,
    'hash_resultado', r.hash_resultado,
    'selo_resultado_sha256', private.inventario_selo_calcular(p_inventario_id),
    'fora_do_dossie', jsonb_build_array('status_atual', 'movimentacoes', 'historico_posse', 'documentos', 'aprovacoes',
                                        'evidencias_posteriores_a_finalizacao'),
    'campanha', jsonb_build_object(
      'id', v.id, 'nome', v.nome, 'exercicio', v.exercicio, 'identificacao', v.identificacao, 'descricao', v.descricao,
      'setor_id', v.setor_id,
      'gerencia_nome', (select s.nome from public.setores s where s.id = v.setor_id),
      'gerencia_sigla', (select s.sigla from public.setores s where s.id = v.setor_id),
      'periodo_inicio', private.inventario_dia(v.periodo_inicio), 'periodo_fim', private.inventario_dia(v.periodo_fim),
      'data_referencia', private.inventario_dia(v.data_referencia), 'criterios_status', v.criterios_status,
      'politica_fotos', v.politica_fotos, 'politica_conservacao', v.politica_conservacao,
      'politica_aprovacao', v.politica_aprovacao, 'criado_em', private.inventario_ts(v.criado_em),
      'criado_por', v.criado_por, 'criado_por_nome', (select p.nome from public.profiles p where p.id = v.criado_por)),
    'resultado', jsonb_build_object(
      'versao_escopo', r.versao_escopo, 'tipo_finalizacao', r.tipo_finalizacao, 'finalizado_por', r.finalizado_por,
      'finalizado_por_nome', (select p.nome from public.profiles p where p.id = r.finalizado_por),
      'finalizado_em', private.inventario_ts(r.finalizado_em), 'justificativa', r.justificativa, 'ressalvas', r.ressalvas,
      'pendencias_na_finalizacao', r.pendencias_na_finalizacao, 'indicadores', r.indicadores,
      'bloqueios_liberados', r.bloqueios_liberados, 'ressalva_sincronizacao', r.ressalva_sincronizacao,
      'sessoes_encerradas_na_finalizacao', r.sessoes_encerradas_na_finalizacao, 'hash_resultado', r.hash_resultado),
    'equipe', coalesce((select jsonb_agg(jsonb_build_object('user_id', e.user_id, 'nome', p.nome, 'perfil', p.perfil::text,
        'funcao', e.funcao::text, 'ativo', e.ativo, 'adicionado_em', private.inventario_ts(e.adicionado_em),
        'removido_em', private.inventario_ts(e.removido_em)) order by e.funcao::text, p.nome, e.user_id)
        from public.inventario_equipe e join public.profiles p on p.id = e.user_id where e.inventario_id = v.id), '[]'::jsonb),
    'versoes_escopo', coalesce((select jsonb_agg(jsonb_build_object('versao', sv.versao, 'criterios_status', sv.criterios_status,
        'justificativa', sv.justificativa, 'qtd_previstos', sv.qtd_previstos, 'qtd_adicionados', sv.qtd_adicionados,
        'qtd_retirados', sv.qtd_retirados, 'criado_em', private.inventario_ts(sv.criado_em), 'criado_por', sv.criado_por,
        'criado_por_nome', (select p.nome from public.profiles p where p.id = sv.criado_por)) order by sv.versao)
        from public.inventario_escopo_versoes sv where sv.inventario_id = v.id), '[]'::jsonb),
    'bloqueios', coalesce((select jsonb_agg(jsonb_build_object('escopo', b.escopo, 'ativo', b.ativo, 'justificativa', b.justificativa,
        'ativado_em', private.inventario_ts(b.ativado_em), 'ativado_por_nome', (select p.nome from public.profiles p where p.id = b.ativado_por),
        'suspenso_em', private.inventario_ts(b.suspenso_em), 'motivo_suspensao', b.motivo_suspensao)
        order by b.ativado_em, b.id) from public.inventario_bloqueios b where b.inventario_id = v.id), '[]'::jsonb),
    'excecoes_bloqueio', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'justificativa', x.justificativa,
        'criado_em', private.inventario_ts(x.criado_em), 'valido_ate', private.inventario_ts(x.valido_ate),
        'admin_nome', (select p.nome from public.profiles p where p.id = x.admin_id),
        'usos', (select count(*) from public.inventario_excecoes_uso u where u.excecao_id = x.id)) order by x.criado_em, x.id)
        from public.inventario_excecoes_bloqueio x where x.inventario_id = v.id), '[]'::jsonb),
    'sessoes', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'usuario_nome', p.nome, 'status', s.status,
        'iniciada_em', private.inventario_ts(s.iniciada_em), 'encerrada_em', private.inventario_ts(s.encerrada_em),
        'modo_envio', s.modo_envio, 'modo_pesquisa', s.modo_pesquisa,
        'localizacao', (select lo.nome from public.localizacoes lo where lo.id = s.localizacao_observada_id),
        'leituras_enviadas', (select count(*) from public.inventario_leituras l where l.sessao_id = s.id),
        'pendentes_declarados', s.pendentes_declarados) order by s.iniciada_em, s.id)
        from public.inventario_sessoes s join public.profiles p on p.id = s.user_id where s.inventario_id = v.id), '[]'::jsonb),
    'itens', coalesce((select jsonb_agg(jsonb_build_object(
        'patrimonio_id', ri.patrimonio_id, 'numero_patrimonio', f.numero_patrimonio, 'descricao', f.descricao,
        'observacao_cadastral', f.observacao, 'tipo_nome', f.tipo_nome, 'marca', f.marca, 'modelo', f.modelo,
        'numero_serie', f.numero_serie, 'status_cadastral', f.status::text, 'gerencia_nome', f.setor_nome,
        'localizacao_cadastral', f.localizacao_nome, 'responsavel_atual', f.responsavel_atual,
        'posse_atual_nome', f.posse_atual_nome, 'data_aquisicao', private.inventario_dia(f.data_aquisicao),
        'ultima_movimentacao_em', private.inventario_ts(f.ultima_movimentacao_em), 'versao_origem', f.versao_origem,
        'resultado_final', ri.resultado_final, 'qtd_conferencias', ri.qtd_conferencias,
        'primeira_lido_em', private.inventario_ts(ri.primeira_lido_em), 'ultima_lido_em', private.inventario_ts(ri.ultima_lido_em),
        'localizacao_observada', (select lo.nome from public.localizacoes lo where lo.id = ri.localizacao_observada_id),
        'estado_conservacao', ri.estado_conservacao, 'observacao_leitura', l.observacao,
        'conferente_nome', pl.nome, 'sessao_id', l.sessao_id) order by coalesce(f.numero_patrimonio, ''), ri.patrimonio_id)
        from public.inventario_resultado_itens ri
        join public.inventario_fotografia_itens f on f.inventario_id = ri.inventario_id and f.patrimonio_id = ri.patrimonio_id
        left join public.inventario_leituras l on l.id = ri.ultima_leitura_id
        left join public.profiles pl on pl.id = l.user_id
       where ri.inventario_id = v.id), '[]'::jsonb),
    'leituras', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'sessao_id', l.sessao_id, 'usuario_nome', p.nome, 'tombamento_lido', l.tombamento_lido,
        'patrimonio_id', l.patrimonio_id, 'metodo', l.metodo, 'lido_em', private.inventario_ts(l.lido_em),
        'recebido_em', private.inventario_ts(l.recebido_em), 'resultado', l.resultado, 'aceite', l.aceite,
        'localizacao_observada', (select lo.nome from public.localizacoes lo where lo.id = l.localizacao_observada_id),
        'estado_conservacao', l.estado_conservacao, 'observacao', l.observacao,
        'anulada', exists (select 1 from public.inventario_leitura_anulacoes a where a.leitura_id = l.id),
        'versao_escopo_recebimento', l.versao_escopo_recebimento) order by l.recebido_em, l.id)
        from public.inventario_leituras l join public.profiles p on p.id = l.user_id where l.inventario_id = v.id), '[]'::jsonb),
    'anulacoes_leitura', coalesce((select jsonb_agg(jsonb_build_object('leitura_id', a.leitura_id, 'motivo', a.motivo,
        'anulado_por_nome', (select p.nome from public.profiles p where p.id = a.anulado_por),
        'anulado_em', private.inventario_ts(a.anulado_em)) order by a.anulado_em, a.leitura_id)
        from public.inventario_leitura_anulacoes a where a.inventario_id = v.id), '[]'::jsonb),
    'divergencias', coalesce((select jsonb_agg(jsonb_build_object(
        'id', d.id, 'tipo', d.tipo, 'status', d.status, 'patrimonio_id', d.patrimonio_id, 'numero_patrimonio', f.numero_patrimonio,
        'tombamento_lido', l.tombamento_lido, 'leitura_id', d.leitura_id, 'leitura_conflitante_id', d.leitura_conflitante_id,
        'detalhes', d.detalhes, 'criado_em', private.inventario_ts(d.criado_em),
        'revisoes', coalesce((select jsonb_agg(jsonb_build_object('decisao', x.decisao, 'observacao', x.observacao,
            'revisado_por_nome', (select p.nome from public.profiles p where p.id = x.revisado_por),
            'revisado_em', private.inventario_ts(x.revisado_em)) order by x.revisado_em, x.id)
            from public.inventario_divergencia_revisoes x where x.divergencia_id = d.id), '[]'::jsonb)) order by d.criado_em, d.id)
        from public.inventario_divergencias d
        join public.inventario_leituras l on l.id = d.leitura_id
        left join public.inventario_fotografia_itens f on f.inventario_id = d.inventario_id and f.patrimonio_id = d.patrimonio_id
       where d.inventario_id = v.id), '[]'::jsonb),
    'eventos', coalesce((select jsonb_agg(jsonb_build_object('id', ev.id, 'tipo', ev.tipo, 'realizado_em', private.inventario_ts(ev.realizado_em),
        'realizado_por_nome', (select p.nome from public.profiles p where p.id = ev.realizado_por), 'detalhes', ev.detalhes)
        order by ev.realizado_em, ev.id) from public.inventario_eventos ev where ev.inventario_id = v.id), '[]'::jsonb),
    'evidencias', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'leitura_id', e.leitura_id, 'tipo', e.tipo,
        'storage_path', e.storage_path, 'mime', e.mime, 'tamanho_bytes', e.tamanho_bytes, 'sha256_declarado', e.sha256_declarado,
        'observacao', e.observacao, 'registrada_em', private.inventario_ts(e.registrada_em),
        'tombamento_lido', (select l.tombamento_lido from public.inventario_leituras l where l.id = e.leitura_id))
        order by e.registrada_em, e.id)
        from public.inventario_evidencias e where e.inventario_id = v.id and not e.posterior), '[]'::jsonb)
  );
end;
$$;
revoke all on function private.inventario_dossie_montar(uuid) from public, anon, authenticated;

create or replace function private.inventario_dossie_sha(p_conteudo jsonb)
returns text
language sql
immutable
set search_path = ''
as $$ select encode(sha256(convert_to(p_conteudo::text, 'UTF8')), 'hex') $$;

-- o dossiê só nasce coerente, dentro da finalização (campanha ainda EM_CONSOLIDACAO), sem contorno
create or replace function private.inventario_dossie_somente_valido()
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
    raise exception 'Dossiê sem resultado congelado' using errcode = '42501', hint = 'DOSSIE_IMUTAVEL';
  end if;
  if v_status is distinct from 'EM_CONSOLIDACAO' then
    raise exception 'O dossiê só é criado dentro da finalização' using errcode = '42501', hint = 'DOSSIE_IMUTAVEL';
  end if;
  if new.sha256 is distinct from private.inventario_dossie_sha(new.conteudo)
     or new.conteudo ->> 'hash_resultado' is distinct from v_hash
     or new.conteudo ->> 'inventario_id' is distinct from new.inventario_id::text
     or new.conteudo is distinct from private.inventario_dossie_montar(new.inventario_id) then
    raise exception 'O dossiê não corresponde ao resultado gravado' using errcode = '55000', hint = 'DOSSIE_INCONSISTENTE';
  end if;
  return new;
end;
$$;
revoke all on function private.inventario_dossie_somente_valido() from public, anon, authenticated;
drop trigger if exists trg_inv_dossies_somente_valido on public.inventario_dossies;
create trigger trg_inv_dossies_somente_valido before insert on public.inventario_dossies
  for each row execute function private.inventario_dossie_somente_valido();

-- grava o dossiê logo depois do cabeçalho do resultado (mesma transação de finalizar_inventario; função não alterada)
create or replace function private.inventario_resultado_dossie_gravar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  j jsonb;
begin
  j := private.inventario_dossie_montar(new.inventario_id);
  insert into public.inventario_dossies (inventario_id, esquema_versao, conteudo, sha256, itens, leituras)
  values (new.inventario_id, 1, j, private.inventario_dossie_sha(j), jsonb_array_length(j -> 'itens'), jsonb_array_length(j -> 'leituras'));
  return null;
end;
$$;
revoke all on function private.inventario_resultado_dossie_gravar() from public, anon, authenticated;
drop trigger if exists trg_inv_resultados_dossie on public.inventario_resultados;
create trigger trg_inv_resultados_dossie after insert on public.inventario_resultados
  for each row execute function private.inventario_resultado_dossie_gravar();

create or replace function private.inventario_dossie_falhas(p_inventario_id uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d public.inventario_dossies%rowtype;
  r public.inventario_resultados%rowtype;
  f text[] := '{}';
begin
  select * into d from public.inventario_dossies where inventario_id = p_inventario_id;
  if not found then
    return array['DOSSIE_AUSENTE'];
  end if;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  if d.sha256 is distinct from private.inventario_dossie_sha(d.conteudo) then
    f := array_append(f, 'DOSSIE_DIVERGENTE'::text);
  end if;
  if d.conteudo ->> 'hash_resultado' is distinct from r.hash_resultado then
    f := array_append(f, 'DOSSIE_HASH_DIVERGENTE'::text);
  end if;
  if d.conteudo ->> 'selo_resultado_sha256' is distinct from private.inventario_selo_calcular(p_inventario_id) then
    f := array_append(f, 'DOSSIE_SELO_DIVERGENTE'::text);
  end if;
  return f;
end;
$$;
revoke all on function private.inventario_dossie_falhas(uuid) from public, anon, authenticated;

-- =============================================================================
-- 3. Insert de documento oficial: só service_role, só com o dossiê gravado
-- =============================================================================
create or replace function private.inventario_documento_oficial_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.natureza = 'OFICIAL_SERVIDOR' then
    if coalesce(auth.role(), '') <> 'service_role' then
      raise exception 'Documento oficial só nasce no fluxo confiável do servidor' using errcode = '42501', hint = 'DOCUMENTO_NAO_CERTIFICADO';
    end if;
    if new.dossie_sha256 is distinct from (select d.sha256 from public.inventario_dossies d where d.inventario_id = new.inventario_id) then
      raise exception 'Documento oficial não corresponde ao dossiê congelado' using errcode = '55000', hint = 'DOSSIE_DIVERGENTE';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function private.inventario_documento_oficial_guard() from public, anon, authenticated;
drop trigger if exists trg_inv_documentos_oficial_guard on public.inventario_documentos;
create trigger trg_inv_documentos_oficial_guard before insert on public.inventario_documentos
  for each row execute function private.inventario_documento_oficial_guard();

-- =============================================================================
-- 4. Aprovação: SOMENTE documento oficial, do dossiê íntegro (corpo de 20261126100000 + 3 blocos)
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
  v_dos text[];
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
  -- NOVO: só documento GERADO NO SERVIDOR a partir do dossiê congelado é aprovável
  if v_d.natureza is distinct from 'OFICIAL_SERVIDOR' then
    raise exception 'Documento não certificado: o conteúdo não foi gerado pelo servidor a partir do dossiê congelado'
      using errcode = '55000', hint = 'DOCUMENTO_NAO_CERTIFICADO';
  end if;
  select * into v_res from public.inventario_resultados where inventario_id = p_inventario_id;
  if v_res.hash_resultado is distinct from v_d.resultado_hash then
    raise exception 'Documento não corresponde ao resultado congelado' using errcode = '55000';
  end if;
  v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): decisão recusada', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  -- NOVO: o dossiê precisa estar íntegro e ser exatamente o que o documento declara
  v_dos := private.inventario_dossie_falhas(p_inventario_id);
  if cardinality(v_dos) > 0
     or v_d.dossie_sha256 is distinct from (select d.sha256 from public.inventario_dossies d where d.inventario_id = p_inventario_id) then
    raise exception 'Dossiê congelado inconsistente (%): decisão recusada', array_to_string(coalesce(nullif(v_dos, '{}'), array['DOSSIE_DIVERGENTE']), ', ')
      using errcode = '55000', hint = 'DOSSIE_COMPROMETIDO';
  end if;
  return v_d;
end;
$$;
revoke all on function private.inventario_documento_decidivel(uuid, uuid) from public, anon, authenticated;

-- =============================================================================
-- 5. Registro: pode (JWT do usuário), registro de CADERNO (7 args, NAO_CERTIFICADO) e registro OFICIAL (service_role)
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
  v_dos text[];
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
  begin
    v_falhas := private.inventario_integridade_falhas(p_inventario_id);
    v_dos := private.inventario_dossie_falhas(p_inventario_id);
  exception when others then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end;
  if v_falhas is null or v_dos is null then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): registro de documento recusado', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  if cardinality(v_dos) > 0 then
    raise exception 'Dossiê congelado inconsistente ou ausente (%): registro de documento recusado', array_to_string(v_dos, ', ')
      using errcode = '55000', hint = 'DOSSIE_COMPROMETIDO';
  end if;
  return jsonb_build_object('status', v.status, 'hash_resultado', r.hash_resultado, 'versao_escopo', r.versao_escopo,
                            'usuario_id', auth.uid(),
                            'dossie_sha256', (select d.sha256 from public.inventario_dossies d where d.inventario_id = p_inventario_id));
end;
$$;

-- Assinatura antiga (7 args): só CADERNO_EVIDENCIAS, sempre NAO_CERTIFICADO. Corpo de 20261126100000 + restrição de tipo.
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
  if p_tipo is distinct from 'CADERNO_EVIDENCIAS' then
    raise exception 'Este tipo de documento só pode ser gerado pelo servidor a partir do dossiê congelado (registrar_documento_oficial_inventario)'
      using errcode = '22023', hint = 'TIPO_EXIGE_GERACAO_NO_SERVIDOR';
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
    resultado_hash, gerador, storage_verificado_em, natureza)
  values (p_inventario_id, p_tipo, v_rev, 'inventario-documentos', p_storage_path, p_tamanho_bytes, p_sha256,
          p_resultado_hash, btrim(p_gerador), now(), 'NAO_CERTIFICADO')
  returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'DOCUMENTO_REGISTRADO',
    jsonb_build_object('documento_id', v_id, 'tipo', p_tipo, 'revisao', v_rev, 'sha256', p_sha256, 'gerador', btrim(p_gerador),
                       'natureza', 'NAO_CERTIFICADO'));
  return jsonb_build_object('documento_id', v_id, 'revisao', v_rev, 'repetida', false, 'natureza', 'NAO_CERTIFICADO');
end;
$$;

-- Texto EXATO do JSON oficial (a Edge Function grava estes bytes; o banco recalcula o SHA-256 no registro)
create or replace function private.inventario_documento_json_texto(p_inventario_id uuid, p_revisao integer)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'formato', 'invtec.inventario.documento', 'esquema', 1, 'tipo', 'EXPORTACAO_DADOS', 'natureza', 'OFICIAL_SERVIDOR',
    'revisao', p_revisao, 'inventario_id', d.inventario_id, 'hash_resultado', d.conteudo ->> 'hash_resultado',
    'dossie_sha256', d.sha256, 'dossie', d.conteudo)::text
    from public.inventario_dossies d where d.inventario_id = p_inventario_id
$$;
revoke all on function private.inventario_documento_json_texto(uuid, integer) from public, anon, authenticated;

-- =============================================================================
-- Texto canônico dos documentos PDF/TXT: PRODUZIDO PELO BANCO (fonte única; a Edge Function só diagrama/grava)
-- =============================================================================
-- Hardening: antes a Edge Function recebia o dossiê inteiro (≈10 MB de jsonb -> objetos JS) e montava as linhas. Agora o banco
-- entrega o TEXTO pronto: (1) o TXT é conferido byte a byte pelo banco, como o JSON; (2) o PDF só diagrama este mesmo texto, e o
-- banco registra o SHA-256 dele (texto_sha256) para auditoria; (3) a Edge Function nunca mantém o dossiê em memória.
-- Regras do texto: UTF-8, normalizado NFC, uma linha por registro, colunas separadas por TAB; quebras de linha, tabulação e
-- separadores de linha/parágrafo DENTRO de um valor viram espaço (nenhum valor consegue forjar linhas ou colunas).
create or replace function private.inventario_fmt(v jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select translate(
    case
      when t.x is null then '-'
      when t.x = '' then '-'
      when t.x is nfc normalized then t.x
      else normalize(t.x, nfc)
    end,
    E'\t\r\n\x0b\f\u0085\u2028\u2029', '        ')
  from (select case
          when v is null or jsonb_typeof(v) = 'null' then null
          when jsonb_typeof(v) in ('object', 'array') then v::text
          else v #>> '{}' end as x) t
$$;
revoke all on function private.inventario_fmt(jsonb) from public, anon, authenticated;

create or replace function private.inventario_documento_corpo(
  p_dossie jsonb, p_dossie_sha text, p_tipo text, p_revisao integer, p_versao text)
returns text
language sql
stable
set search_path = ''
as $$
  with
  c as (select p_dossie -> 'campanha' as v),
  r as (select p_dossie -> 'resultado' as v),
  l(sec, ord, txt) as (
    select 0, 1::bigint, 'INVTEC — ' || case when p_tipo = 'RELATORIO_GERAL' then 'RELATÓRIO GERAL DO INVENTÁRIO PATRIMONIAL'
                                              else 'PACOTE DE ANÁLISE DO INVENTÁRIO PATRIMONIAL' end
    union all select 0, 2, 'DOCUMENTO OFICIAL GERADO NO SERVIDOR A PARTIR DO DOSSIÊ CONGELADO DA CAMPANHA.'
    union all select 0, 3, 'Este documento não aceita conteúdo enviado pelo cliente; qualquer outro arquivo é NÃO CERTIFICADO.'
    union all select 0, 4, 'Tipo: ' || p_tipo
    union all select 0, 5, 'Revisão: ' || p_revisao
    union all select 0, 6, 'Esquema do dossiê: ' || private.inventario_fmt(p_dossie -> 'esquema')
    union all select 0, 7, 'Gerador: ' || p_versao
    union all select 0, 8, 'invtec-resultado: ' || private.inventario_fmt(p_dossie -> 'hash_resultado')
    union all select 0, 9, 'invtec-selo: ' || private.inventario_fmt(p_dossie -> 'selo_resultado_sha256')
    union all select 0, 10, 'invtec-dossie: ' || p_dossie_sha
    union all select 0, 11, 'Campanha (id): ' || private.inventario_fmt(p_dossie -> 'inventario_id')

    union all select 1, 0, ''
    union all select 1, 1, '== CAMPANHA =='
    union all select 1, 1 + k.o, k.t || ': ' || k.x from c, lateral (values
      (1, 'Nome', private.inventario_fmt(c.v -> 'nome')),
      (2, 'Exercício', private.inventario_fmt(c.v -> 'exercicio')),
      (3, 'Identificação', private.inventario_fmt(c.v -> 'identificacao')),
      (4, 'Descrição', private.inventario_fmt(c.v -> 'descricao')),
      (5, 'Gerência', private.inventario_fmt(c.v -> 'gerencia_nome') || ' (' || private.inventario_fmt(c.v -> 'gerencia_sigla') || ')'),
      (6, 'Período', private.inventario_fmt(c.v -> 'periodo_inicio') || ' a ' || private.inventario_fmt(c.v -> 'periodo_fim')),
      (7, 'Data de referência', private.inventario_fmt(c.v -> 'data_referencia')),
      (8, 'Critérios de status', private.inventario_fmt(c.v -> 'criterios_status')),
      (9, 'Política de fotos', private.inventario_fmt(c.v -> 'politica_fotos')),
      (10, 'Política de conservação', private.inventario_fmt(c.v -> 'politica_conservacao')),
      (11, 'Política de aprovação', private.inventario_fmt(c.v -> 'politica_aprovacao')),
      (12, 'Criada por', private.inventario_fmt(c.v -> 'criado_por_nome') || ' em ' || private.inventario_fmt(c.v -> 'criado_em'))
    ) as k(o, t, x)

    union all select 2, 0, ''
    union all select 2, 1, '== RESULTADO CONGELADO =='
    union all select 2, 1 + k.o, k.t || ': ' || k.x from r, lateral (values
      (1, 'Finalizado por', private.inventario_fmt(r.v -> 'finalizado_por_nome') || ' em ' || private.inventario_fmt(r.v -> 'finalizado_em')),
      (2, 'Tipo de finalização', private.inventario_fmt(r.v -> 'tipo_finalizacao')),
      (3, 'Versão do escopo', private.inventario_fmt(r.v -> 'versao_escopo')),
      (4, 'Justificativa', private.inventario_fmt(r.v -> 'justificativa')),
      (5, 'Ressalvas', private.inventario_fmt(r.v -> 'ressalvas')),
      (6, 'Ressalva de sincronização', private.inventario_fmt(r.v -> 'ressalva_sincronizacao')),
      (7, 'Pendências na finalização', private.inventario_fmt(r.v -> 'pendencias_na_finalizacao')),
      (8, 'Sessões encerradas na finalização', private.inventario_fmt(r.v -> 'sessoes_encerradas_na_finalizacao')),
      (9, 'Bloqueios liberados', private.inventario_fmt(r.v -> 'bloqueios_liberados'))
    ) as k(o, t, x)

    union all select 3, 0, ''
    union all select 3, 1, '== INDICADORES =='
    union all select 3, 1 + i.n, private.inventario_fmt(to_jsonb(i.k)) || ': ' || private.inventario_fmt(i.v)
      from r, jsonb_each(case when jsonb_typeof(r.v -> 'indicadores') = 'object' then r.v -> 'indicadores' else '{}'::jsonb end)
           with ordinality as i(k, v, n)

    union all select 4, 0, ''
    union all select 4, 1, '== EQUIPE (' || coalesce(jsonb_array_length(p_dossie -> 'equipe'), 0) || ') =='
    union all select 4, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'funcao'), private.inventario_fmt(e.v -> 'nome'),
        private.inventario_fmt(e.v -> 'perfil'), case when (e.v ->> 'ativo')::boolean then 'ativo' else 'removido' end,
        private.inventario_fmt(e.v -> 'adicionado_em'), private.inventario_fmt(e.v -> 'removido_em'))
      from jsonb_array_elements(p_dossie -> 'equipe') with ordinality as e(v, n)

    union all select 5, 0, ''
    union all select 5, 1, '== VERSÕES DO ESCOPO (' || coalesce(jsonb_array_length(p_dossie -> 'versoes_escopo'), 0) || ') =='
    union all select 5, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'versao'), private.inventario_fmt(e.v -> 'criterios_status'),
        private.inventario_fmt(e.v -> 'qtd_previstos'), private.inventario_fmt(e.v -> 'qtd_adicionados'), private.inventario_fmt(e.v -> 'qtd_retirados'),
        private.inventario_fmt(e.v -> 'criado_por_nome'), private.inventario_fmt(e.v -> 'criado_em'), private.inventario_fmt(e.v -> 'justificativa'))
      from jsonb_array_elements(p_dossie -> 'versoes_escopo') with ordinality as e(v, n)

    union all select 6, 0, ''
    union all select 6, 1, '== BLOQUEIOS (' || coalesce(jsonb_array_length(p_dossie -> 'bloqueios'), 0) || ') E EXCEÇÕES ('
                           || coalesce(jsonb_array_length(p_dossie -> 'excecoes_bloqueio'), 0) || ') =='
    union all select 6, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'escopo'), case when (e.v ->> 'ativo')::boolean then 'ativo' else 'suspenso' end,
        private.inventario_fmt(e.v -> 'ativado_por_nome'), private.inventario_fmt(e.v -> 'ativado_em'), private.inventario_fmt(e.v -> 'suspenso_em'),
        private.inventario_fmt(e.v -> 'justificativa'), private.inventario_fmt(e.v -> 'motivo_suspensao'))
      from jsonb_array_elements(p_dossie -> 'bloqueios') with ordinality as e(v, n)
    union all select 6, 1000000 + e.n, concat_ws(E'\t', 'EXCEÇÃO', private.inventario_fmt(e.v -> 'admin_nome'), private.inventario_fmt(e.v -> 'criado_em'),
        private.inventario_fmt(e.v -> 'valido_ate'), private.inventario_fmt(e.v -> 'usos'), private.inventario_fmt(e.v -> 'justificativa'))
      from jsonb_array_elements(p_dossie -> 'excecoes_bloqueio') with ordinality as e(v, n)

    union all select 7, 0, ''
    union all select 7, 1, '== SESSÕES DE CONFERÊNCIA (' || coalesce(jsonb_array_length(p_dossie -> 'sessoes'), 0) || ') =='
    union all select 7, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'id'), private.inventario_fmt(e.v -> 'usuario_nome'),
        private.inventario_fmt(e.v -> 'status'), private.inventario_fmt(e.v -> 'iniciada_em'), private.inventario_fmt(e.v -> 'encerrada_em'),
        private.inventario_fmt(e.v -> 'modo_envio'), private.inventario_fmt(e.v -> 'modo_pesquisa'), private.inventario_fmt(e.v -> 'localizacao'),
        private.inventario_fmt(e.v -> 'leituras_enviadas'), private.inventario_fmt(e.v -> 'pendentes_declarados'))
      from jsonb_array_elements(p_dossie -> 'sessoes') with ordinality as e(v, n)

    union all select 8, 0, ''
    union all select 8, 1, '== ITENS DA FOTOGRAFIA E RESULTADO (' || coalesce(jsonb_array_length(p_dossie -> 'itens'), 0) || ') =='
    union all select 8, 2, concat_ws(E'\t', 'patrimônio', 'resultado', 'descrição', 'tipo', 'marca/modelo', 'série', 'status cadastral', 'gerência',
        'local cadastral', 'responsável', 'posse', 'conferências', '1ª leitura', 'última leitura', 'local observado', 'conservação', 'conferente', 'observação')
    union all select 8, 2 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'numero_patrimonio'), private.inventario_fmt(e.v -> 'resultado_final'),
        private.inventario_fmt(e.v -> 'descricao'), private.inventario_fmt(e.v -> 'tipo_nome'),
        private.inventario_fmt(e.v -> 'marca') || '/' || private.inventario_fmt(e.v -> 'modelo'), private.inventario_fmt(e.v -> 'numero_serie'),
        private.inventario_fmt(e.v -> 'status_cadastral'), private.inventario_fmt(e.v -> 'gerencia_nome'), private.inventario_fmt(e.v -> 'localizacao_cadastral'),
        private.inventario_fmt(e.v -> 'responsavel_atual'), private.inventario_fmt(e.v -> 'posse_atual_nome'), private.inventario_fmt(e.v -> 'qtd_conferencias'),
        private.inventario_fmt(e.v -> 'primeira_lido_em'), private.inventario_fmt(e.v -> 'ultima_lido_em'), private.inventario_fmt(e.v -> 'localizacao_observada'),
        private.inventario_fmt(e.v -> 'estado_conservacao'), private.inventario_fmt(e.v -> 'conferente_nome'), private.inventario_fmt(e.v -> 'observacao_leitura'))
      from jsonb_array_elements(p_dossie -> 'itens') with ordinality as e(v, n)

    union all select 9, 0, ''
    union all select 9, 1, '== LEITURAS (' || coalesce(jsonb_array_length(p_dossie -> 'leituras'), 0) || ') =='
    union all select 9, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'id'), private.inventario_fmt(e.v -> 'tombamento_lido'),
        private.inventario_fmt(e.v -> 'resultado'), private.inventario_fmt(e.v -> 'aceite'), private.inventario_fmt(e.v -> 'metodo'),
        private.inventario_fmt(e.v -> 'usuario_nome'), private.inventario_fmt(e.v -> 'lido_em'), private.inventario_fmt(e.v -> 'recebido_em'),
        private.inventario_fmt(e.v -> 'localizacao_observada'), private.inventario_fmt(e.v -> 'estado_conservacao'),
        case when (e.v ->> 'anulada')::boolean then 'ANULADA' else 'válida' end, private.inventario_fmt(e.v -> 'observacao'))
      from jsonb_array_elements(p_dossie -> 'leituras') with ordinality as e(v, n)

    union all select 10, 0, ''
    union all select 10, 1, '== ANULAÇÕES DE LEITURA (' || coalesce(jsonb_array_length(p_dossie -> 'anulacoes_leitura'), 0) || ') =='
    union all select 10, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'leitura_id'), private.inventario_fmt(e.v -> 'anulado_por_nome'),
        private.inventario_fmt(e.v -> 'anulado_em'), private.inventario_fmt(e.v -> 'motivo'))
      from jsonb_array_elements(p_dossie -> 'anulacoes_leitura') with ordinality as e(v, n)

    union all select 11, 0, ''
    union all select 11, 1, '== DIVERGÊNCIAS (' || coalesce(jsonb_array_length(p_dossie -> 'divergencias'), 0) || ') =='
    union all select 11, 1 + e.n * 1000000, concat_ws(E'\t', private.inventario_fmt(e.v -> 'id'), private.inventario_fmt(e.v -> 'tipo'),
        private.inventario_fmt(e.v -> 'status'), private.inventario_fmt(e.v -> 'numero_patrimonio'), private.inventario_fmt(e.v -> 'tombamento_lido'),
        private.inventario_fmt(e.v -> 'criado_em'), private.inventario_fmt(e.v -> 'detalhes'))
      from jsonb_array_elements(p_dossie -> 'divergencias') with ordinality as e(v, n)
    union all select 11, 1 + e.n * 1000000 + rv.n, concat_ws(E'\t', '  REVISÃO', private.inventario_fmt(rv.v -> 'decisao'),
        private.inventario_fmt(rv.v -> 'revisado_por_nome'), private.inventario_fmt(rv.v -> 'revisado_em'), private.inventario_fmt(rv.v -> 'observacao'))
      from jsonb_array_elements(p_dossie -> 'divergencias') with ordinality as e(v, n),
           lateral jsonb_array_elements(case when jsonb_typeof(e.v -> 'revisoes') = 'array' then e.v -> 'revisoes' else '[]'::jsonb end) with ordinality as rv(v, n)

    union all select 12, 0, ''
    union all select 12, 1, '== EVIDÊNCIAS ANTERIORES À FINALIZAÇÃO (' || coalesce(jsonb_array_length(p_dossie -> 'evidencias'), 0) || ') =='
    union all select 12, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'id'), private.inventario_fmt(e.v -> 'tipo'),
        private.inventario_fmt(e.v -> 'tombamento_lido'), private.inventario_fmt(e.v -> 'mime'), private.inventario_fmt(e.v -> 'tamanho_bytes'),
        private.inventario_fmt(e.v -> 'sha256_declarado'), private.inventario_fmt(e.v -> 'registrada_em'), private.inventario_fmt(e.v -> 'observacao'))
      from jsonb_array_elements(p_dossie -> 'evidencias') with ordinality as e(v, n)

    union all select 13, 0, ''
    union all select 13, 1, '== EVENTOS (' || coalesce(jsonb_array_length(p_dossie -> 'eventos'), 0) || ') =='
    union all select 13, 1 + e.n, concat_ws(E'\t', private.inventario_fmt(e.v -> 'tipo'), private.inventario_fmt(e.v -> 'realizado_em'),
        private.inventario_fmt(e.v -> 'realizado_por_nome'), private.inventario_fmt(e.v -> 'detalhes'))
      from jsonb_array_elements(p_dossie -> 'eventos') with ordinality as e(v, n)

    union all select 14, 0, ''
    union all select 14, 1, '== FORA DO DOSSIÊ (não integra este documento e pode mudar depois da finalização) =='
    union all select 14, 2, coalesce((select string_agg(private.inventario_fmt(x.v), ', ' order by x.n)
        from jsonb_array_elements(case when jsonb_typeof(p_dossie -> 'fora_do_dossie') = 'array' then p_dossie -> 'fora_do_dossie' else '[]'::jsonb end)
             with ordinality as x(v, n)), '')
    union all select 14, 3, case when p_tipo = 'RELATORIO_GERAL'
        then 'Dossiê (SHA-256): ' || p_dossie_sha || ' (também no rodapé de cada página).'
        else 'Dossiê (SHA-256): ' || p_dossie_sha || ' (também no cabeçalho do arquivo).' end
  )
  select string_agg(l.txt, E'\n' order by l.sec, l.ord) from l
$$;
revoke all on function private.inventario_documento_corpo(jsonb, text, text, integer, text) from public, anon, authenticated;

-- Texto EXATO do documento: PACOTE_ANALISE = arquivo TXT completo (cabeçalho + corpo + LF final, conferido byte a byte no
-- registro); RELATORIO_GERAL = texto que o PDF apresenta (a Edge Function só o diagrama).
create or replace function private.inventario_documento_texto(
  p_inventario_id uuid, p_tipo text, p_revisao integer, p_versao text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d public.inventario_dossies%rowtype;
  v_corpo text;
begin
  select * into d from public.inventario_dossies where inventario_id = p_inventario_id;
  if not found then
    return null;
  end if;
  v_corpo := private.inventario_documento_corpo(d.conteudo, d.sha256, p_tipo, p_revisao, p_versao);
  if p_tipo = 'PACOTE_ANALISE' then
    return 'invtec-resultado:' || (d.conteudo ->> 'hash_resultado') || E'\n' || 'invtec-dossie:' || d.sha256 || E'\n'
           || 'invtec-tipo:PACOTE_ANALISE' || E'\n' || 'invtec-revisao:' || p_revisao || E'\n' || 'gerador:' || p_versao
           || E'\n\n' || v_corpo || E'\n';
  end if;
  return v_corpo;
end;
$$;
revoke all on function private.inventario_documento_texto(uuid, text, integer, text) from public, anon, authenticated;

create or replace function public.inventario_documento_texto_oficial(
  p_inventario_id uuid, p_tipo text, p_revisao integer, p_versao_gerador text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Reservado ao fluxo confiável do servidor' using errcode = '42501';
  end if;
  if p_tipo not in ('RELATORIO_GERAL', 'PACOTE_ANALISE') or coalesce(p_revisao, 0) <= 0
     or p_versao_gerador is null or p_versao_gerador !~ '^[A-Za-z0-9._-]{1,40}$' then
    raise exception 'Parâmetros inválidos para o texto oficial' using errcode = '22023';
  end if;
  return private.inventario_documento_texto(p_inventario_id, p_tipo, p_revisao, p_versao_gerador);
end;
$$;

create or replace function public.inventario_dossie_oficial(
  p_inventario_id uuid, p_tipo text, p_versao_gerador text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.inventarios%rowtype;
  d public.inventario_dossies%rowtype;
  r public.inventario_resultados%rowtype;
  v_rev integer;
  v_ex public.inventario_documentos%rowtype;
  v_falhas text[];
  v_dos text[];
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Reservado ao fluxo confiável do servidor' using errcode = '42501';
  end if;
  if p_tipo not in ('RELATORIO_GERAL', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE') or btrim(coalesce(p_versao_gerador, '')) = '' then
    raise exception 'Tipo de documento oficial inválido' using errcode = '22023';
  end if;
  select * into v from public.inventarios where id = p_inventario_id;
  select * into r from public.inventario_resultados where inventario_id = p_inventario_id;
  if v.id is null or r.inventario_id is null or v.status not in ('FINALIZADO', 'DEVOLVIDO', 'APROVADO') then
    raise exception 'Só há documento para inventário finalizado' using errcode = '55000', hint = 'RESULTADO_NAO_CONGELADO';
  end if;
  v_falhas := private.inventario_integridade_falhas(p_inventario_id);
  v_dos := private.inventario_dossie_falhas(p_inventario_id);
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%)', array_to_string(v_falhas, ', ') using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  if cardinality(v_dos) > 0 then
    raise exception 'Dossiê congelado inconsistente ou ausente (%)', array_to_string(v_dos, ', ') using errcode = '55000', hint = 'DOSSIE_COMPROMETIDO';
  end if;
  select * into d from public.inventario_dossies where inventario_id = p_inventario_id;
  select coalesce(max(x.revisao), 0) + 1 into v_rev from public.inventario_documentos x
   where x.inventario_id = p_inventario_id and x.tipo = p_tipo;
  -- idempotência: o conteúdo é função do dossiê + gerador; a última revisão oficial viva do mesmo gerador é reaproveitada
  select * into v_ex from public.inventario_documentos x
   where x.inventario_id = p_inventario_id and x.tipo = p_tipo and x.natureza = 'OFICIAL_SERVIDOR'
   order by x.revisao desc limit 1;
  if not found or v_ex.status not in ('REGISTRADO', 'APROVADO') or v_ex.dossie_sha256 is distinct from d.sha256
     or position(':' || p_versao_gerador || ':' in v_ex.gerador) = 0 then
    v_ex := null;
  end if;
  return jsonb_build_object(
    'dossie_sha256', d.sha256, 'esquema', d.esquema_versao, 'hash_resultado', r.hash_resultado, 'tipo', p_tipo,
    'proxima_revisao', v_rev,
    'existente', case when v_ex.id is null then null else jsonb_build_object(
        'documento_id', v_ex.id, 'revisao', v_ex.revisao, 'storage_path', v_ex.storage_path, 'sha256', v_ex.sha256,
        'tamanho_bytes', v_ex.tamanho_bytes, 'confirmado', v_ex.integridade_confirmada_em is not null) end);
end;
$$;

create or replace function public.inventario_documento_json_oficial(p_inventario_id uuid, p_revisao integer)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Reservado ao fluxo confiável do servidor' using errcode = '42501';
  end if;
  if coalesce(p_revisao, 0) <= 0 then
    raise exception 'Revisão inválida' using errcode = '22023';
  end if;
  return private.inventario_documento_json_texto(p_inventario_id, p_revisao);
end;
$$;

create or replace function public.registrar_documento_oficial_inventario(
  p_inventario_id uuid, p_tipo text, p_storage_path text, p_tamanho_bytes bigint, p_sha256 text,
  p_resultado_hash text, p_dossie_sha256 text, p_revisao integer, p_gerador text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.inventarios%rowtype;
  v_res public.inventario_resultados%rowtype;
  v_dos public.inventario_dossies%rowtype;
  v_ex public.inventario_documentos%rowtype;
  v_n bigint;
  v_rev integer;
  v_id uuid;
  v_falhas text[];
  v_df text[];
  v_texto text;
  v_texto_sha text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Documentos só podem ser registrados pelo fluxo confiável de geração' using errcode = '42501';
  end if;
  if p_tipo not in ('RELATORIO_GERAL', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE')
     or p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' or p_dossie_sha256 is null or p_dossie_sha256 !~ '^[0-9a-f]{64}$'
     or coalesce(p_tamanho_bytes, 0) <= 0 or coalesce(p_revisao, 0) <= 0
     or btrim(coalesce(p_storage_path, '')) = '' or p_gerador is null
     or p_gerador not like 'edge:inventario-registrar-documento:%:gerado-no-servidor:%'
     or split_part(p_gerador, ':', 3) !~ '^[A-Za-z0-9._-]{1,40}$' then
    raise exception 'Dados do documento oficial inválidos' using errcode = '22023';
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
  begin
    v_falhas := private.inventario_integridade_falhas(p_inventario_id);
    v_df := private.inventario_dossie_falhas(p_inventario_id);
  exception when others then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end;
  if v_falhas is null or v_df is null then
    raise exception 'Verificação de integridade do resultado indisponível: registro de documento recusado'
      using errcode = '55000', hint = 'INTEGRIDADE_INDISPONIVEL';
  end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Resultado congelado inconsistente (%): registro de documento recusado', array_to_string(v_falhas, ', ')
      using errcode = '55000', hint = 'INTEGRIDADE_RESULTADO_COMPROMETIDA';
  end if;
  if cardinality(v_df) > 0 then
    raise exception 'Dossiê congelado inconsistente ou ausente (%): registro de documento recusado', array_to_string(v_df, ', ')
      using errcode = '55000', hint = 'DOSSIE_COMPROMETIDO';
  end if;
  select * into v_dos from public.inventario_dossies where inventario_id = p_inventario_id;
  if p_dossie_sha256 is distinct from v_dos.sha256 then
    raise exception 'O documento declara outro dossiê que não o congelado desta campanha' using errcode = '22023', hint = 'DOSSIE_DIVERGENTE';
  end if;

  select * into v_ex from public.inventario_documentos
   where storage_bucket = 'inventario-documentos' and storage_path = p_storage_path;
  if found then
    if v_ex.inventario_id = p_inventario_id and v_ex.tipo = p_tipo and v_ex.sha256 = p_sha256
       and v_ex.natureza = 'OFICIAL_SERVIDOR' and v_ex.dossie_sha256 = p_dossie_sha256 then
      return jsonb_build_object('documento_id', v_ex.id, 'revisao', v_ex.revisao, 'repetida', true, 'natureza', 'OFICIAL_SERVIDOR');
    end if;
    raise exception 'Caminho de armazenamento já utilizado por outro documento' using errcode = '23505';
  end if;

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
  if p_revisao <> v_rev then
    raise exception 'A revisão mudou durante a geração (esperada %, atual %): gere novamente', p_revisao, v_rev
      using errcode = '55000', hint = 'REVISAO_DIVERGENTE';
  end if;
  -- JSON e TXT: o BANCO produz o texto canônico (tipo, revisão, campanha, dossiê, gerador) e confere byte a byte (SHA-256 + tamanho):
  -- nem mesmo quem detém a chave de serviço consegue registrar outro conteúdo como oficial.
  -- PDF: o banco NÃO consegue ver os bytes do PDF. Registra o SHA-256 do TEXTO que ele próprio produziu (texto_sha256) como
  -- referência de auditoria; a garantia de que o PDF apresenta esse texto continua dependendo do gerador (ver docs, "S28").
  if p_tipo = 'EXPORTACAO_DADOS' then
    v_texto := private.inventario_documento_json_texto(p_inventario_id, v_rev);
  else
    v_texto := private.inventario_documento_texto(p_inventario_id, p_tipo, v_rev, split_part(p_gerador, ':', 3));
  end if;
  if v_texto is null then
    raise exception 'Texto canônico indisponível: registro de documento recusado' using errcode = '55000', hint = 'DOSSIE_COMPROMETIDO';
  end if;
  v_texto_sha := encode(sha256(convert_to(v_texto, 'UTF8')), 'hex');
  if p_tipo in ('EXPORTACAO_DADOS', 'PACOTE_ANALISE')
     and (p_sha256 is distinct from v_texto_sha
          or p_tamanho_bytes is distinct from octet_length(convert_to(v_texto, 'UTF8'))::bigint) then
    raise exception 'O conteúdo do documento não corresponde à representação canônica do dossiê congelado'
      using errcode = '22023', hint = 'CONTEUDO_DIVERGENTE';
  end if;

  update public.inventario_documentos set status = 'SUBSTITUIDO'
   where inventario_id = p_inventario_id and tipo = p_tipo and status = 'REGISTRADO';
  insert into public.inventario_documentos (
    inventario_id, tipo, revisao, storage_bucket, storage_path, tamanho_bytes, sha256,
    resultado_hash, gerador, storage_verificado_em, natureza, dossie_sha256, texto_sha256)
  values (p_inventario_id, p_tipo, v_rev, 'inventario-documentos', p_storage_path, p_tamanho_bytes, p_sha256,
          p_resultado_hash, btrim(p_gerador), now(), 'OFICIAL_SERVIDOR', p_dossie_sha256, v_texto_sha)
  returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'DOCUMENTO_REGISTRADO',
    jsonb_build_object('documento_id', v_id, 'tipo', p_tipo, 'revisao', v_rev, 'sha256', p_sha256, 'gerador', btrim(p_gerador),
                       'natureza', 'OFICIAL_SERVIDOR', 'dossie_sha256', p_dossie_sha256, 'texto_sha256', v_texto_sha));
  return jsonb_build_object('documento_id', v_id, 'revisao', v_rev, 'repetida', false, 'natureza', 'OFICIAL_SERVIDOR');
end;
$$;

-- =============================================================================
-- 6. Leitura de versões: expõe a natureza (documento não certificado nunca é "pendente de aprovação")
-- =============================================================================
drop function if exists public.inventario_versoes_documentais(uuid, text);
create function public.inventario_versoes_documentais(
  p_inventario_id uuid, p_tipo text default 'RELATORIO_GERAL')
returns table (
  documento_id uuid, revisao integer, status_documento text, estado_aprovacao text,
  versao_aprovada_vigente boolean, integridade_confirmada boolean, sha256 text, resultado_hash text,
  registrado_em timestamptz, decidido_por uuid, decidido_em timestamptz, observacao_decisao text,
  natureza text, dossie_sha256 text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_vigente uuid;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select a.documento_id into v_vigente
    from public.inventario_aprovacoes a join public.inventario_documentos d on d.id = a.documento_id
   where a.inventario_id = p_inventario_id and a.decisao = 'APROVADO' and d.tipo = p_tipo
   order by a.decidido_em desc, a.documento_revisao desc limit 1;
  return query
  select d.id, d.revisao, d.status,
         case when d.status = 'APROVADO' and d.id = v_vigente then 'APROVADA_VIGENTE'
              when d.status = 'APROVADO' then 'APROVADA_SUPERADA'
              when d.status = 'DEVOLVIDO' then 'DEVOLVIDA'
              when d.status = 'SUBSTITUIDO' then 'SUBSTITUIDA_ANTES_DA_DECISAO'
              when d.natureza <> 'OFICIAL_SERVIDOR' then 'NAO_CERTIFICADO'
              when d.integridade_confirmada_em is not null then 'PENDENTE_APROVACAO'
              else 'PENDENTE_VERIFICACAO' end,
         d.id = v_vigente, d.integridade_confirmada_em is not null, d.sha256, d.resultado_hash,
         d.registrado_em, ap.decidido_por, ap.decidido_em, ap.observacao, d.natureza, d.dossie_sha256
    from public.inventario_documentos d
    left join lateral (select x.decidido_por, x.decidido_em, x.observacao from public.inventario_aprovacoes x
                        where x.documento_id = d.id order by x.decidido_em desc limit 1) ap on true
   where d.inventario_id = p_inventario_id and d.tipo = p_tipo
   order by d.revisao;
end;
$$;

-- =============================================================================
-- 7. Grants
-- =============================================================================
revoke all on function public.inventario_pode_registrar_documento(uuid) from public, anon;
grant execute on function public.inventario_pode_registrar_documento(uuid) to authenticated;
revoke all on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) from public, anon, authenticated;
grant execute on function public.registrar_documento_inventario(uuid, text, text, bigint, text, text, text) to service_role;
revoke all on function public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text) to service_role;
revoke all on function public.inventario_dossie_oficial(uuid, text, text) from public, anon, authenticated;
grant execute on function public.inventario_dossie_oficial(uuid, text, text) to service_role;
revoke all on function public.inventario_documento_json_oficial(uuid, integer) from public, anon, authenticated;
grant execute on function public.inventario_documento_json_oficial(uuid, integer) to service_role;
revoke all on function public.inventario_documento_texto_oficial(uuid, text, integer, text) from public, anon, authenticated;
grant execute on function public.inventario_documento_texto_oficial(uuid, text, integer, text) to service_role;
revoke all on function public.inventario_versoes_documentais(uuid, text) from public, anon;
grant execute on function public.inventario_versoes_documentais(uuid, text) to authenticated;

-- ---------------------------------------------------- FIM DA M27 (verbatim) -------------------------------------------
-- Registro no histórico de migrations (equivalente ao que apply_migration faria)
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261127100000', 'add_inventario_autenticidade_documentos',
        array['-- aplicada manualmente pelo SQL Editor; fonte: supabase/migrations/20261127100000_add_inventario_autenticidade_documentos.sql (LF, sha256 d966e0ecfa72a0fea2575b3b4925efa8765e6625ad14c1aa64743dbbd14f4cdf)'])
on conflict (version) do nothing;
commit;
