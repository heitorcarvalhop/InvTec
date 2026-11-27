-- InvTec — Inventário: ROLLBACK da migration 20261128100000_add_inventario_assinatura_chaves (M1).
--
-- STATUS: PREPARADO LOCALMENTE e testado em PostgreSQL local isolado (aplicar -> rollback -> reaplicar). NÃO executado em produção.
--
-- PRÉ-CONDIÇÃO: reverter M2 ANTES (supabase/manual/inventario_assinatura_rollback_m2.sql). Este script aborta se o RPC de 9 args não existir.
-- ATENÇÃO: depois deste rollback a Edge Function assinadora (RPC de 11 args) deixa de funcionar; reverta-a antes (a antiga usa 9 args).
--
-- NÃO destrutivo: preserva as colunas inventario_documentos.assinatura_kid / assinatura, TODAS as linhas e a tabela
-- private.inventario_chaves_assinatura (só chaves PÚBLICAS; inerte, imutável, sem privilégio algum). Remove o RPC de 11 args, a leitura de
-- auditoria e o verificador/construtor de mensagem, e devolve a private.inventario_documento_protege o corpo de 20261127100000.

begin;

do $$
begin
  if to_regprocedure('public.registrar_documento_oficial_inventario(uuid,text,text,bigint,text,text,text,integer,text)') is null then
    raise exception 'Reverta M2 antes (inventario_assinatura_rollback_m2.sql): o RPC de 9 argumentos não existe' using errcode = '55000';
  end if;
end $$;

drop function if exists public.registrar_documento_oficial_inventario(uuid, text, text, bigint, text, text, text, integer, text, text, text);
drop function if exists public.inventario_documento_assinatura(uuid);
drop function if exists private.inventario_documento_assinatura_estado(public.inventario_documentos);
drop function if exists private.inventario_assinatura_verifica(text, bytea, bytea);
drop function if exists private.inventario_assinatura_mensagem(uuid, text, integer, text, text, text, text, bigint, text, text, text);
drop function if exists private.inventario_rsa_sha256_verifica(numeric, numeric, bytea, bytea);
drop function if exists private.inventario_modexp(numeric, numeric, numeric);
drop function if exists private.inventario_num_bytes(numeric, integer);
drop function if exists private.inventario_bytes_num(bytea);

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

commit;
