-- =====================================================================================================================
-- InvTec — Implantação MANUAL da M1 (20261128100000_add_inventario_assinatura_chaves) no SQL Editor do Supabase.
-- Gerado para supabase/manual/implantacao/ (ver M1_LEIA-ME.md). NÃO contém nada além da M1: lógica original preservada
-- integralmente (conteúdo LF de supabase/migrations/20261128100000_add_inventario_assinatura_chaves.sql, SHA-256 a44602daff415ce4ece78256163d22957e2556b3ca252e8a7783dfa0842d746d).
-- A M1 NÃO insere chave alguma e NÃO remove nada: o RPC de 9 argumentos continua existindo até a M2; sem chave pública ativa o RPC
-- assinado de 11 argumentos recusa tudo (fail-closed). A chave privada nunca está no banco.
-- Uma única transação: ou tudo é aplicado e conferido (bloco "CONFERÊNCIA INTERNA" no fim), ou nada. Qualquer erro => reversão
-- automática; se o editor acusar transação abortada, execute apenas:  rollback;
-- =====================================================================================================================
begin;
set local lock_timeout = '3s';
set local statement_timeout = '60s';
do $$
declare
  v_id text; v_h text; v_esp jsonb := '{"public.inventario_documento_json_oficial(uuid,integer)":"db7e3f2cf3b633d1dc8d040e4fedca7a","public.inventario_documento_texto_oficial(uuid,text,integer,text)":"a7be467d743a03499acb68e4150fa45f","public.inventario_dossie_oficial(uuid,text,text)":"c70ef6f0d4c3fbcbebda85fdd8fb7e5a","public.inventario_pode_registrar_documento(uuid)":"f5033263fdb7131513ff2b575389809c","public.inventario_versoes_documentais(uuid,text)":"189b32baf938c0872c6eb77f8cb9a4bc","private.inventario_dia(date)":"c1184a6b1061f1285e53d53159dfd507","private.inventario_documento_corpo(jsonb,text,text,integer,text)":"c4e1fb9047900bb5f5cb90a532ccd639","private.inventario_documento_decidivel(uuid,uuid)":"8bec6f63147ef4e369a33f57caf7af6d","private.inventario_documento_json_texto(uuid,integer)":"9b85af795379b3585537083eb5af8c53","private.inventario_documento_oficial_guard()":"61c9cf2264d21a0f3952ae9e09a925c5","private.inventario_documento_protege()":"cdd0da20ad64cc57fc6733f49e96feb4","private.inventario_documento_texto(uuid,text,integer,text)":"38400fb4dcf51988bc529ffc98fb6e92","private.inventario_dossie_falhas(uuid)":"79a50f0ff676dfda21f527aad32239bb","private.inventario_dossie_montar(uuid)":"ee21da8292095ac0fb94ca5fcf87026a","private.inventario_dossie_sha(jsonb)":"735716f24ebd7919eb85d4cd11aad6e5","private.inventario_dossie_somente_valido()":"cf15f3f9385dfaebc4c0e80575036bf6","private.inventario_fmt(jsonb)":"09abd0fa7b2307cb370a16871af442dd","private.inventario_resultado_dossie_gravar()":"1af3f32a406ff1865977f4cbb0c6cf44","private.inventario_ts(timestamp with time zone)":"adb878a0e5abfb5339595b326b55c267","public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)":"fc221862f437cec865eb95424cfcc4d0","public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)":"f5b530a9e5b9e6d1612269132b8e6a0f"}'::jsonb;
  v_pristino boolean;
begin
  if current_setting('lock_timeout') <> '3s' then raise exception 'lock_timeout NAO aplicado: abortar'; end if;
  -- 1) a M1 ainda nao pode estar aplicada
  if to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)') is not null
     or to_regprocedure('private.inventario_documento_assinatura_estado(public.inventario_documentos)') is not null
     or to_regprocedure('private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)') is not null then
    raise exception 'M1 ja aplicada (funcoes de assinatura existem): nada a fazer';
  end if;
  -- 2) a M27 precisa estar INTEGRA: dossies + as 21 funcoes no md5 exato da M27 (CR removido: o SQL Editor grava CRLF)
  if to_regclass('public.inventario_dossies') is null or to_regprocedure('private.inventario_dossie_falhas(uuid)') is null
     or to_regprocedure('private.inventario_integridade_falhas(uuid)') is null then
    raise exception 'Pre-requisito ausente: aplique e verifique a M26 e a M27 antes da M1';
  end if;
  for v_id, v_h in select key, value from jsonb_each_text(v_esp) loop
    if to_regprocedure(v_id) is null
       or md5(replace(pg_get_functiondef(to_regprocedure(v_id)), E'\r', '')) <> v_h then
      raise exception 'Estado inesperado: % difere do estado M27 conhecido (M27 nao esta integra)', v_id;
    end if;
  end loop;
  -- 3) catalogo identico ao da M27 quando a base e "pristina" (sem colunas/tabela da M1). Apos um rollback da M1 as colunas e a tabela de chaves
  --    permanecem (inertes) e este item nao se aplica.
  v_pristino := to_regclass('private.inventario_chaves_assinatura') is null
                and not exists (select 1 from pg_attribute where attrelid = 'public.inventario_documentos'::regclass and attname in ('assinatura', 'assinatura_kid') and not attisdropped);
  if v_pristino then
    if (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || tg.tgname as id, md5(pg_get_triggerdef(tg.oid)) as h from pg_trigger tg join pg_class c on c.oid = tg.tgrelid where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '8c478d5b8e60a44a7961f305ce6b6dc4'
       or (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || co.conname as id, md5(pg_get_constraintdef(co.oid)) as h from pg_constraint co join pg_class c on c.oid = co.conrelid where c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '4d158b9400d4d7ac22b43235e73df4bd'
       or (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || a.attname as id, md5(format_type(a.atttypid, a.atttypmod) || a.attnotnull::text || coalesce(pg_get_expr(d.adbin, d.adrelid), '')) as h from pg_attribute a join pg_class c on c.oid = a.attrelid left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum where a.attnum > 0 and not a.attisdropped and c.relkind = 'r' and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> 'a9faf6c0b6c5d44cabd13d6bac203c4a' then
      raise exception 'Catalogo (colunas/triggers/constraints) difere do estado M27 conhecido';
    end if;
  end if;
  -- 4) nada de resultados/documentos (a M1 nao reescreve dados, mas nao deve ser aplicada as cegas sobre dados)
  if exists (select 1 from public.inventario_resultados) or exists (select 1 from public.inventario_documentos) then
    raise exception 'Ja existem resultados/documentos: a M1 nao e um no-op de dados; revisar antes de aplicar';
  end if;
  -- 5) se ja houver chave publica cadastrada (rollback anterior), ela e preservada; nao e erro
end $$;
-- ---------------------------------------------------- INÍCIO DA M1 (verbatim) -----------------------------------------
-- InvTec — Inventário: ASSINATURA dos documentos oficiais (M1 — aditiva). Depende de 20261127100000 (autenticidade).
--
-- STATUS: PREPARADA LOCALMENTE e testada em PostgreSQL local isolado. NÃO aplicada em produção. A chave PRIVADA nunca está no banco:
-- o banco guarda só chaves PÚBLICAS e VERIFICA assinaturas RSASSA-PKCS1-v1_5 / SHA-256 (RFC 8017 §8.2.2) em SQL puro, sem extensão.
--
-- PROBLEMA (S28): quem detém a chave de serviço (service_role) e chama o RPC oficial por fora da Edge Function conseguia registrar um
-- PDF qualquer como OFICIAL_SERVIDOR (o banco não vê os bytes do PDF). Solução: a Edge Function assina (WebCrypto, chave privada só no
-- ambiente dela) uma mensagem canônica que vincula os bytes exatos do documento ao dossiê, resultado, texto-fonte, campanha, tipo,
-- revisão e `kid`; o banco REMONTA a mensagem com o próprio estado e exige uma assinatura válida de uma chave pública ativa.
--
-- M1 (esta): adiciona tabela de chaves públicas, colunas, verificador, RPC de registro ASSINADO (11 args) e leitura de auditoria.
--   NÃO remove o RPC antigo de 9 args (a Edge Function pode ser trocada sem janela de indisponibilidade).
-- M2 (20261128110000): remove o RPC de 9 args (fecha o S28), exige assinatura na aprovação e na constraint.
-- Enquanto só M1 estiver aplicada, o S28 continua aberto pelo RPC de 9 args.
--
-- A mensagem assinada (UTF-8, cada linha termina em LF; ver private.inventario_assinatura_mensagem):
--   invtec-doc-sig/v1 / inventario_id= / tipo= / revisao= / dossie_sha256= / resultado_hash= / texto_sha256= /
--   documento_sha256= / tamanho_bytes= / storage_path= / gerador= / kid=
--
-- OPERAÇÃO DE CHAVES (fora desta migration; ver docs/inventario-assinatura-pdf-proposta.md): a chave pública é inserida pelo DONO do
-- banco com o SQL gerado por supabase/tools/gerar_chave_assinatura.mjs; rotação = nova linha; revogação/comprometimento = set-once.
-- Esta migration NÃO insere chave alguma: sem chave ativa o registro oficial é recusado (fail-closed).

-- =============================================================================
-- 0. Pré-requisito (ordem de implantação): 20261126100000 e 20261127100000 DEVEM estar aplicadas (mensagem clara em vez de falha tardia).
-- =============================================================================
do $$
begin
  if to_regprocedure('private.inventario_integridade_falhas(uuid)') is null
     or to_regclass('public.inventario_dossies') is null
     or to_regprocedure('private.inventario_dossie_falhas(uuid)') is null then
    raise exception 'Pré-requisito ausente: aplique antes 20261126100000 (integridade) e 20261127100000 (autenticidade)' using errcode = '55000';
  end if;
end $$;

-- =============================================================================
-- 1. Colunas do documento (imutáveis depois do registro)
-- =============================================================================
alter table public.inventario_documentos add column if not exists assinatura_kid text;
alter table public.inventario_documentos add column if not exists assinatura bytea;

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
     or new.assinatura_kid is distinct from old.assinatura_kid or new.assinatura is distinct from old.assinatura
     or (old.integridade_confirmada_em is not null and new.integridade_confirmada_em is distinct from old.integridade_confirmada_em)
     or (old.status in ('APROVADO', 'DEVOLVIDO') and new.status <> old.status
         and not (old.status = 'APROVADO' and new.status = 'APROVADO')) then
    raise exception 'Documento registrado é imutável (só status e confirmação de integridade evoluem)' using errcode = '42501';
  end if;
  return new;
end;
$$;

-- =============================================================================
-- 2. Chaves PÚBLICAS de assinatura (schema private: sem nenhum grant a anon/authenticated/service_role)
-- =============================================================================
create table if not exists private.inventario_chaves_assinatura (
  kid text primary key check (kid ~ '^[a-z0-9][a-z0-9._-]{0,39}$'),
  algoritmo text not null default 'RS256' check (algoritmo = 'RS256'),
  modulo numeric not null,
  expoente numeric not null default 65537,
  ativa_desde timestamptz not null default now(),
  revogada_em timestamptz,
  comprometida_desde timestamptz,
  descricao text,
  criada_em timestamptz not null default now()
);
alter table private.inventario_chaves_assinatura enable row level security;
revoke all on table private.inventario_chaves_assinatura from public, anon, authenticated, service_role;

create or replace function private.inventario_chave_valida()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_min numeric := power(2::numeric, 2047::numeric);
begin
  if tg_op in ('DELETE', 'TRUNCATE') then
    raise exception 'Chave de assinatura não pode ser apagada: revogue-a' using errcode = '42501';
  elsif tg_op = 'INSERT' then
    if new.expoente <> 65537 or new.modulo <> trunc(new.modulo) or mod(new.modulo, 2) <> 1
       or new.modulo < v_min or new.modulo >= v_min * 2 then
      raise exception 'Chave pública inválida: exige RSA de 2048 bits com expoente 65537' using errcode = '22023';
    end if;
    return new;
  end if;
  -- UPDATE: só revogação/comprometimento, uma única vez; nada mais muda
  if new.kid is distinct from old.kid or new.algoritmo is distinct from old.algoritmo or new.modulo is distinct from old.modulo
     or new.expoente is distinct from old.expoente or new.ativa_desde is distinct from old.ativa_desde
     or new.criada_em is distinct from old.criada_em
     or (old.revogada_em is not null and new.revogada_em is distinct from old.revogada_em)
     or (old.comprometida_desde is not null and new.comprometida_desde is distinct from old.comprometida_desde) then
    raise exception 'Chave de assinatura é imutável (só revogação e comprometimento, uma vez)' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function private.inventario_chave_valida() from public, anon, authenticated, service_role;
drop trigger if exists trg_inv_chaves_valida on private.inventario_chaves_assinatura;
create trigger trg_inv_chaves_valida before insert or update or delete on private.inventario_chaves_assinatura
  for each row execute function private.inventario_chave_valida();
drop trigger if exists trg_inv_chaves_truncate on private.inventario_chaves_assinatura;
create trigger trg_inv_chaves_truncate before truncate on private.inventario_chaves_assinatura
  for each statement execute function private.inventario_chave_valida();

-- =============================================================================
-- 3. Verificador RSASSA-PKCS1-v1_5 / SHA-256 (RFC 8017). Só chave pública. Nunca levanta exceção por entrada ruim: devolve false.
--    Rigor: assinatura com EXATOS 256 bytes; representante < n; exponente 65537; módulo de EXATOS 2048 bits; e a mensagem codificada
--    (EM) é comparada INTEIRA com a codificação esperada 00 01 FF..FF 00 || DigestInfo(SHA-256) || hash (sem interpretar o padding:
--    não há como aceitar variantes frouxas/BER nem lixo depois do hash).
-- =============================================================================
create or replace function private.inventario_bytes_num(b bytea)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  r numeric := 0;
  i integer;
begin
  for i in 0 .. octet_length(b) - 1 loop
    r := r * 256 + get_byte(b, i);
  end loop;
  return r;
end;
$$;

-- NOTA: não usar trunc(x / 256): a divisão de numeric ARREDONDA na escala do resultado; a subtração do resto torna a divisão exata.
create or replace function private.inventario_num_bytes(x numeric, n integer)
returns bytea
language plpgsql
immutable
set search_path = ''
as $$
declare
  r bytea := '\x'::bytea;
  v numeric := x;
  i integer;
begin
  for i in 1 .. n loop
    r := set_byte(('\x00'::bytea || r), 0, mod(v, 256)::integer);
    v := (v - mod(v, 256)) / 256;
  end loop;
  if v <> 0 then
    return null;
  end if;
  return r;
end;
$$;

create or replace function private.inventario_modexp(b numeric, e numeric, m numeric)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare
  r numeric := 1;
  base numeric := mod(b, m);
  ex numeric := e;
begin
  while ex > 0 loop
    if mod(ex, 2) = 1 then
      r := mod(r * base, m);
    end if;
    ex := (ex - mod(ex, 2)) / 2;
    base := mod(base * base, m);
  end loop;
  return r;
end;
$$;

create or replace function private.inventario_rsa_sha256_verifica(
  p_modulo numeric, p_expoente numeric, p_mensagem bytea, p_assinatura bytea)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  k constant integer := 256;
  v_prefixo constant bytea := '\x3031300d060960864801650304020105000420';
  v_min numeric := power(2::numeric, 2047::numeric);
  v_s numeric;
  v_em bytea;
  v_esperado bytea;
begin
  if p_modulo is null or p_expoente is null or p_mensagem is null or p_assinatura is null then
    return false;
  end if;
  if p_expoente <> 65537 or p_modulo <> trunc(p_modulo) or mod(p_modulo, 2) <> 1
     or p_modulo < v_min or p_modulo >= v_min * 2 then
    return false;
  end if;
  if octet_length(p_assinatura) <> k then
    return false;
  end if;
  v_s := private.inventario_bytes_num(p_assinatura);
  if v_s >= p_modulo then
    return false;
  end if;
  v_em := private.inventario_num_bytes(private.inventario_modexp(v_s, p_expoente, p_modulo), k);
  if v_em is null then
    return false;
  end if;
  v_esperado := '\x0001'::bytea || decode(repeat('ff', k - 3 - octet_length(v_prefixo) - 32), 'hex') || '\x00'::bytea
                || v_prefixo || sha256(p_mensagem);
  return v_em = v_esperado;
end;
$$;

-- mensagem canônica (todos os campos já validados pelo chamador: sem LF, sem separadores)
create or replace function private.inventario_assinatura_mensagem(
  p_inventario_id uuid, p_tipo text, p_revisao integer, p_dossie_sha text, p_resultado_hash text, p_texto_sha text,
  p_documento_sha text, p_tamanho bigint, p_path text, p_gerador text, p_kid text)
returns bytea
language sql
immutable
set search_path = ''
as $$
  select convert_to(
    'invtec-doc-sig/v1' || E'\n'
    || 'inventario_id=' || p_inventario_id::text || E'\n'
    || 'tipo=' || p_tipo || E'\n'
    || 'revisao=' || p_revisao::text || E'\n'
    || 'dossie_sha256=' || p_dossie_sha || E'\n'
    || 'resultado_hash=' || p_resultado_hash || E'\n'
    || 'texto_sha256=' || p_texto_sha || E'\n'
    || 'documento_sha256=' || p_documento_sha || E'\n'
    || 'tamanho_bytes=' || p_tamanho::text || E'\n'
    || 'storage_path=' || p_path || E'\n'
    || 'gerador=' || p_gerador || E'\n'
    || 'kid=' || p_kid || E'\n', 'UTF8')
$$;

-- verifica contra a chave pública `kid`: 'OK' | 'CHAVE_INEXISTENTE' | 'ASSINATURA_INVALIDA' (revogação/comprometimento são tratados por quem chama)
create or replace function private.inventario_assinatura_verifica(p_kid text, p_mensagem bytea, p_assinatura bytea)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  c private.inventario_chaves_assinatura%rowtype;
begin
  select * into c from private.inventario_chaves_assinatura where kid = p_kid;
  if not found then
    return 'CHAVE_INEXISTENTE';
  end if;
  if private.inventario_rsa_sha256_verifica(c.modulo, c.expoente, p_mensagem, p_assinatura) then
    return 'OK';
  end if;
  return 'ASSINATURA_INVALIDA';
end;
$$;

-- estado da assinatura de um documento JÁ registrado (remonta a mensagem só com o que está gravado na linha)
create or replace function private.inventario_documento_assinatura_estado(p_doc public.inventario_documentos)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  c private.inventario_chaves_assinatura%rowtype;
  v_msg bytea;
begin
  if p_doc.natureza is distinct from 'OFICIAL_SERVIDOR' then
    return 'NAO_APLICAVEL';
  end if;
  if p_doc.assinatura_kid is null or p_doc.assinatura is null then
    return 'SEM_ASSINATURA';
  end if;
  select * into c from private.inventario_chaves_assinatura where kid = p_doc.assinatura_kid;
  if not found then
    return 'CHAVE_INEXISTENTE';
  end if;
  v_msg := private.inventario_assinatura_mensagem(p_doc.inventario_id, p_doc.tipo, p_doc.revisao, p_doc.dossie_sha256,
             p_doc.resultado_hash, p_doc.texto_sha256, p_doc.sha256, p_doc.tamanho_bytes, p_doc.storage_path, p_doc.gerador,
             p_doc.assinatura_kid);
  if v_msg is null or not private.inventario_rsa_sha256_verifica(c.modulo, c.expoente, v_msg, p_doc.assinatura) then
    return 'ASSINATURA_INVALIDA';
  end if;
  if c.comprometida_desde is not null and p_doc.registrado_em >= c.comprometida_desde then
    return 'CHAVE_COMPROMETIDA';
  end if;
  return 'OK';
end;
$$;

revoke all on function private.inventario_bytes_num(bytea) from public, anon, authenticated, service_role;
revoke all on function private.inventario_num_bytes(numeric, integer) from public, anon, authenticated, service_role;
revoke all on function private.inventario_modexp(numeric, numeric, numeric) from public, anon, authenticated, service_role;
revoke all on function private.inventario_rsa_sha256_verifica(numeric, numeric, bytea, bytea) from public, anon, authenticated, service_role;
revoke all on function private.inventario_assinatura_mensagem(uuid, text, integer, text, text, text, text, bigint, text, text, text)
  from public, anon, authenticated, service_role;
revoke all on function private.inventario_assinatura_verifica(text, bytea, bytea) from public, anon, authenticated, service_role;
revoke all on function private.inventario_documento_assinatura_estado(public.inventario_documentos)
  from public, anon, authenticated, service_role;

-- =============================================================================
-- 4. Registro de documento oficial ASSINADO (11 args). Só service_role; exige assinatura válida de chave pública ATIVA.
--    Corpo de 20261127100000 (9 args) + parâmetros de assinatura + verificação (depois da conferência do conteúdo canônico).
-- =============================================================================
create or replace function public.registrar_documento_oficial_inventario(
  p_inventario_id uuid, p_tipo text, p_storage_path text, p_tamanho_bytes bigint, p_sha256 text,
  p_resultado_hash text, p_dossie_sha256 text, p_revisao integer, p_gerador text,
  p_assinatura_kid text, p_assinatura text)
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
  v_chave private.inventario_chaves_assinatura%rowtype;
  v_n bigint;
  v_rev integer;
  v_id uuid;
  v_falhas text[];
  v_df text[];
  v_texto text;
  v_texto_sha text;
  v_sig bytea;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Documentos só podem ser registrados pelo fluxo confiável de geração' using errcode = '42501';
  end if;
  if p_tipo not in ('RELATORIO_GERAL', 'EXPORTACAO_DADOS', 'PACOTE_ANALISE')
     or p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' or p_dossie_sha256 is null or p_dossie_sha256 !~ '^[0-9a-f]{64}$'
     or coalesce(p_tamanho_bytes, 0) <= 0 or coalesce(p_revisao, 0) <= 0
     or p_storage_path is null or length(p_storage_path) > 300 or p_storage_path !~ '^[A-Za-z0-9._/-]+$' or p_gerador is null
     or p_gerador !~ '^[A-Za-z0-9._:-]{1,200}$'
     or p_gerador not like 'edge:inventario-registrar-documento:%:gerado-no-servidor:%'
     or split_part(p_gerador, ':', 3) !~ '^[A-Za-z0-9._-]{1,40}$' then
    raise exception 'Dados do documento oficial inválidos' using errcode = '22023';
  end if;
  if p_assinatura_kid is null or p_assinatura_kid !~ '^[a-z0-9][a-z0-9._-]{0,39}$'
     or p_assinatura is null or length(p_assinatura) <> 512 or p_assinatura !~ '^[0-9a-f]+$' then
    raise exception 'Assinatura do documento ausente ou malformada' using errcode = '22023', hint = 'ASSINATURA_AUSENTE';
  end if;
  v_sig := decode(p_assinatura, 'hex');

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

  -- ASSINATURA: o banco REMONTA a mensagem com o PRÓPRIO estado (dossiê, resultado, texto-fonte que ele calculou) e com os
  -- argumentos (bytes do documento, tamanho, caminho, gerador, kid). Só a chave privada da Edge Function produz uma assinatura válida.
  select * into v_chave from private.inventario_chaves_assinatura where kid = p_assinatura_kid;
  if not found then
    raise exception 'Chave de assinatura desconhecida' using errcode = '42501', hint = 'ASSINATURA_CHAVE_INEXISTENTE';
  end if;
  if v_chave.revogada_em is not null or v_chave.comprometida_desde is not null or v_chave.ativa_desde > now() then
    raise exception 'Chave de assinatura inativa, revogada ou comprometida' using errcode = '42501', hint = 'ASSINATURA_CHAVE_INATIVA';
  end if;
  if not private.inventario_rsa_sha256_verifica(
       v_chave.modulo, v_chave.expoente,
       private.inventario_assinatura_mensagem(p_inventario_id, p_tipo, v_rev, v_dos.sha256, v_res.hash_resultado, v_texto_sha,
                                              p_sha256, p_tamanho_bytes, p_storage_path, btrim(p_gerador), p_assinatura_kid),
       v_sig) then
    raise exception 'Assinatura do documento inválida' using errcode = '42501', hint = 'ASSINATURA_INVALIDA';
  end if;

  update public.inventario_documentos set status = 'SUBSTITUIDO'
   where inventario_id = p_inventario_id and tipo = p_tipo and status = 'REGISTRADO';
  insert into public.inventario_documentos (
    inventario_id, tipo, revisao, storage_bucket, storage_path, tamanho_bytes, sha256,
    resultado_hash, gerador, storage_verificado_em, natureza, dossie_sha256, texto_sha256, assinatura_kid, assinatura)
  values (p_inventario_id, p_tipo, v_rev, 'inventario-documentos', p_storage_path, p_tamanho_bytes, p_sha256,
          p_resultado_hash, btrim(p_gerador), now(), 'OFICIAL_SERVIDOR', p_dossie_sha256, v_texto_sha, p_assinatura_kid, v_sig)
  returning id into v_id;
  perform private.inventario_registrar_evento(p_inventario_id, 'DOCUMENTO_REGISTRADO',
    jsonb_build_object('documento_id', v_id, 'tipo', p_tipo, 'revisao', v_rev, 'sha256', p_sha256, 'gerador', btrim(p_gerador),
                       'natureza', 'OFICIAL_SERVIDOR', 'dossie_sha256', p_dossie_sha256, 'texto_sha256', v_texto_sha,
                       'assinatura_kid', p_assinatura_kid));
  return jsonb_build_object('documento_id', v_id, 'revisao', v_rev, 'repetida', false, 'natureza', 'OFICIAL_SERVIDOR',
                            'assinatura_kid', p_assinatura_kid);
end;
$$;

-- =============================================================================
-- 5. Auditoria da assinatura (leitura; qualquer pessoa com inventario.view pode verificar OFFLINE com a chave pública)
-- =============================================================================
create or replace function public.inventario_documento_assinatura(p_documento_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  d public.inventario_documentos%rowtype;
  c private.inventario_chaves_assinatura%rowtype;
begin
  if not (select private.has_permission('inventario.view')) then
    raise exception 'Sem permissão para ver o inventário' using errcode = '42501';
  end if;
  select * into d from public.inventario_documentos where id = p_documento_id;
  if not found then
    raise exception 'Documento inexistente' using errcode = 'P0002';
  end if;
  select * into c from private.inventario_chaves_assinatura where kid = d.assinatura_kid;
  return jsonb_build_object(
    'documento_id', d.id, 'natureza', d.natureza, 'estado', private.inventario_documento_assinatura_estado(d),
    'algoritmo', 'RSASSA-PKCS1-v1_5/SHA-256', 'assinatura_kid', d.assinatura_kid,
    'assinatura_hex', case when d.assinatura is null then null else encode(d.assinatura, 'hex') end,
    'mensagem', case when d.assinatura_kid is null or d.natureza <> 'OFICIAL_SERVIDOR' then null else convert_from(
        private.inventario_assinatura_mensagem(d.inventario_id, d.tipo, d.revisao, d.dossie_sha256, d.resultado_hash, d.texto_sha256,
          d.sha256, d.tamanho_bytes, d.storage_path, d.gerador, d.assinatura_kid), 'UTF8') end,
    'chave_publica', case when c.kid is null then null else jsonb_build_object('modulo', c.modulo::text, 'expoente', c.expoente::text) end,
    'chave_revogada_em', c.revogada_em, 'chave_comprometida_desde', c.comprometida_desde);
end;
$$;
revoke all on function public.inventario_documento_assinatura(uuid) from public, anon;
grant execute on function public.inventario_documento_assinatura(uuid) to authenticated;

revoke all on function public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text, text, text)
  from public, anon, authenticated;
grant execute on function public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text, text, text)
  to service_role;

-- ---------------------------------------------------- FIM DA M1 (verbatim) --------------------------------------------
-- ---------------------------------------------------- CONFERÊNCIA INTERNA (somente leitura; aborta e reverte tudo se falhar) --
do $$
declare
  v_esp jsonb := '{"public.inventario_documento_assinatura(uuid)":"e26ddc665c9ca8c9750cc7a3b1379b58","private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)":"b113b7e0b7e67d16435efdea947e0c59","private.inventario_assinatura_verifica(text,bytea,bytea)":"15ace384aefb7fec106c1e524f62882b","private.inventario_bytes_num(bytea)":"84b616949013c9b9ce7bc5af8151e1f2","private.inventario_chave_valida()":"eb5ab7a41cc1ff9f3fff24dcbd258933","private.inventario_documento_assinatura_estado(public.inventario_documentos)":"ac6dca59f5010ed1b1ebd71a0fd3975b","private.inventario_documento_protege()":"83ed5be3be518e64b88588031084f4c8","private.inventario_modexp(numeric,numeric,numeric)":"ba43309a629b14d7343d9d9e3a197302","private.inventario_num_bytes(numeric,integer)":"67aad29e7303e89af4d22da06ea5e840","private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)":"7da9f53ecdd7c10c1769c074807e7a5b","public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)":"12f811a8da8e58069975ecf04e1a1b3c"}'::jsonb;
  v_id text; v_h text; v_falhas text[] := '{}'; v_f record; v_rel regclass := to_regclass('private.inventario_chaves_assinatura');
begin
  -- 11 funcoes (10 novas + documento_protege substituida) no md5 esperado
  for v_id, v_h in select key, value from jsonb_each_text(v_esp) loop
    if to_regprocedure(v_id) is null or md5(replace(pg_get_functiondef(to_regprocedure(v_id)), E'\r', '')) <> v_h then
      v_falhas := v_falhas || ('md5:' || v_id);
    end if;
  end loop;
  -- as 20 demais funcoes da M27 nao mudaram (as 21 menos documento_protege)
  for v_id, v_h in select key, value from jsonb_each_text('{"public.inventario_documento_json_oficial(uuid,integer)":"db7e3f2cf3b633d1dc8d040e4fedca7a","public.inventario_documento_texto_oficial(uuid,text,integer,text)":"a7be467d743a03499acb68e4150fa45f","public.inventario_dossie_oficial(uuid,text,text)":"c70ef6f0d4c3fbcbebda85fdd8fb7e5a","public.inventario_pode_registrar_documento(uuid)":"f5033263fdb7131513ff2b575389809c","public.inventario_versoes_documentais(uuid,text)":"189b32baf938c0872c6eb77f8cb9a4bc","private.inventario_dia(date)":"c1184a6b1061f1285e53d53159dfd507","private.inventario_documento_corpo(jsonb,text,text,integer,text)":"c4e1fb9047900bb5f5cb90a532ccd639","private.inventario_documento_decidivel(uuid,uuid)":"8bec6f63147ef4e369a33f57caf7af6d","private.inventario_documento_json_texto(uuid,integer)":"9b85af795379b3585537083eb5af8c53","private.inventario_documento_oficial_guard()":"61c9cf2264d21a0f3952ae9e09a925c5","private.inventario_documento_texto(uuid,text,integer,text)":"38400fb4dcf51988bc529ffc98fb6e92","private.inventario_dossie_falhas(uuid)":"79a50f0ff676dfda21f527aad32239bb","private.inventario_dossie_montar(uuid)":"ee21da8292095ac0fb94ca5fcf87026a","private.inventario_dossie_sha(jsonb)":"735716f24ebd7919eb85d4cd11aad6e5","private.inventario_dossie_somente_valido()":"cf15f3f9385dfaebc4c0e80575036bf6","private.inventario_fmt(jsonb)":"09abd0fa7b2307cb370a16871af442dd","private.inventario_resultado_dossie_gravar()":"1af3f32a406ff1865977f4cbb0c6cf44","private.inventario_ts(timestamp with time zone)":"adb878a0e5abfb5339595b326b55c267","public.registrar_documento_inventario(uuid,text,text,bigint,text,text,text)":"fc221862f437cec865eb95424cfcc4d0","public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)":"f5b530a9e5b9e6d1612269132b8e6a0f"}'::jsonb) loop
    if md5(replace(pg_get_functiondef(to_regprocedure(v_id)), E'\r', '')) <> v_h then v_falhas := v_falhas || ('alterada:' || v_id); end if;
  end loop;
  -- tabela de chaves: existe, RLS ligada, SEM nenhum privilegio para anon/authenticated/service_role, sem linhas
  if v_rel is null then v_falhas := v_falhas || 'chaves_tabela';
  else
    if not (select relrowsecurity from pg_class where oid = v_rel) then v_falhas := v_falhas || 'chaves_rls'; end if;
    if has_table_privilege('anon', v_rel, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') or has_table_privilege('authenticated', v_rel, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') or has_table_privilege('service_role', v_rel, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
      v_falhas := v_falhas || 'chaves_privilegio';
    end if;
  end if;
  if (select count(*) from pg_attribute where attrelid = 'public.inventario_documentos'::regclass and attname in ('assinatura', 'assinatura_kid') and not attisdropped) <> 2 then
    v_falhas := v_falhas || 'colunas_assinatura';
  end if;
  -- privilegios de execucao
  for v_f in select * from (values ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'service_role', true), ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'authenticated', false), ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text,text,text)', 'anon', false), ('public.inventario_documento_assinatura(uuid)', 'authenticated', true), ('public.inventario_documento_assinatura(uuid)', 'anon', false), ('public.inventario_documento_assinatura(uuid)', 'service_role', false), ('private.inventario_chave_valida()', 'service_role', false), ('private.inventario_chave_valida()', 'authenticated', false), ('private.inventario_chave_valida()', 'anon', false), ('private.inventario_bytes_num(bytea)', 'service_role', false), ('private.inventario_bytes_num(bytea)', 'authenticated', false), ('private.inventario_num_bytes(numeric,integer)', 'service_role', false), ('private.inventario_num_bytes(numeric,integer)', 'authenticated', false), ('private.inventario_modexp(numeric,numeric,numeric)', 'service_role', false), ('private.inventario_modexp(numeric,numeric,numeric)', 'authenticated', false), ('private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)', 'service_role', false), ('private.inventario_rsa_sha256_verifica(numeric,numeric,bytea,bytea)', 'authenticated', false), ('private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)', 'service_role', false), ('private.inventario_assinatura_mensagem(uuid,text,integer,text,text,text,text,bigint,text,text,text)', 'authenticated', false), ('private.inventario_assinatura_verifica(text,bytea,bytea)', 'service_role', false), ('private.inventario_assinatura_verifica(text,bytea,bytea)', 'authenticated', false), ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'service_role', false), ('private.inventario_documento_assinatura_estado(public.inventario_documentos)', 'authenticated', false), ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'service_role', true), ('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)', 'authenticated', false)) as t(fn, rol, esp) loop
    if to_regprocedure(v_f.fn) is null or coalesce(has_function_privilege(v_f.rol, to_regprocedure(v_f.fn), 'execute'), false) is distinct from v_f.esp then
      v_falhas := v_falhas || ('priv:' || v_f.fn || ':' || v_f.rol);
    end if;
  end loop;
  -- 2 triggers novos na tabela de chaves; contagem total do modulo: 113 funcoes, 44 triggers
  if (select count(*) from pg_trigger tg where tg.tgrelid = v_rel and not tg.tgisinternal) <> 2 then v_falhas := v_falhas || 'triggers_chaves'; end if;
  if (select count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
        and (p.proname like 'inventario%' or p.proname like '%\_inventario' or p.proname like 'registrar_documento%')) <> 113 then v_falhas := v_falhas || 'funcoes<>113'; end if;
  if (select count(*) from (select c.relname || '.' || tg.tgname as id, md5(pg_get_triggerdef(tg.oid)) as h from pg_trigger tg join pg_class c on c.oid = tg.tgrelid where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> 44 then v_falhas := v_falhas || 'triggers<>44'; end if;
  if (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || tg.tgname as id, md5(pg_get_triggerdef(tg.oid)) as h from pg_trigger tg join pg_class c on c.oid = tg.tgrelid where not tg.tgisinternal and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> 'eade41e6f9cf33f54510b0351e77232c' then v_falhas := v_falhas || 'triggers_md5'; end if;
  if (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || co.conname as id, md5(pg_get_constraintdef(co.oid)) as h from pg_constraint co join pg_class c on c.oid = co.conrelid where c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '8ec329a1dec7d816c7c627f06d5c6175' then v_falhas := v_falhas || 'constraints_md5'; end if;
  if (select md5(string_agg(id || h, ',' order by id)) from (select c.relname || '.' || a.attname as id, md5(format_type(a.atttypid, a.atttypmod) || a.attnotnull::text || coalesce(pg_get_expr(d.adbin, d.adrelid), '')) as h from pg_attribute a join pg_class c on c.oid = a.attrelid left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum where a.attnum > 0 and not a.attisdropped and c.relkind = 'r' and c.relname like 'inventario%' and c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)) x) <> '4aa88ecbdcdc83a3cc6c2084fa2eb90f' then v_falhas := v_falhas || 'colunas_md5'; end if;
  if cardinality(v_falhas) > 0 then
    raise exception 'Conferencia interna da M1 FALHOU (nada foi gravado): %', array_to_string(v_falhas, ', ');
  end if;
end $$;
-- Registro no histórico de migrations (equivalente ao que apply_migration faria)
insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261128100000', 'add_inventario_assinatura_chaves',
        array['-- aplicada manualmente pelo SQL Editor; fonte: supabase/migrations/20261128100000_add_inventario_assinatura_chaves.sql (LF, sha256 a44602daff415ce4ece78256163d22957e2556b3ca252e8a7783dfa0842d746d)'])
on conflict (version) do nothing;
commit;
