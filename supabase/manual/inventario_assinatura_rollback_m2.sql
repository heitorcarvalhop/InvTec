-- InvTec — Inventário: ROLLBACK da migration 20261128110000_enforce_inventario_assinatura_documentos (M2).
--
-- STATUS: PREPARADO LOCALMENTE e testado em PostgreSQL local isolado (aplicar -> rollback -> reaplicar). NÃO executado em produção.
--
-- ATENÇÃO — REABRE O S28: sem M2 volta a existir o RPC oficial de 9 argumentos, com o qual quem detém só a chave de serviço
-- (service_role) registra um PDF qualquer como OFICIAL_SERVIDOR. O RPC de 11 argumentos (assinado, de M1) continua existindo.
-- A Edge Function assinadora (que usa o RPC de 11 args) continua funcionando.
--
-- NÃO destrutivo: nenhuma linha, coluna, assinatura ou chave é removida. Remove só a constraint de assinatura e devolve ao corpo
-- de 20261127100000 (copiado byte a byte) as funções:
--   * public.registrar_documento_oficial_inventario (9 args)  <- recriada
--   * private.inventario_documento_decidivel                 <- sem a verificação da assinatura
--   * public.inventario_dossie_oficial                       <- sem a checagem da assinatura ao reaproveitar documento existente

begin;

alter table public.inventario_documentos drop constraint if exists inventario_documentos_assinatura;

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
revoke all on function public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text) from public, anon, authenticated;
grant execute on function public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text) to service_role;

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
revoke all on function public.inventario_dossie_oficial(uuid, text, text) from public, anon, authenticated;
grant execute on function public.inventario_dossie_oficial(uuid, text, text) to service_role;

commit;
