-- InvTec — M2: PROVA DE RECUSA pos-aplicacao. UM unico bloco que SEMPRE termina em erro proposital, logo NADA e gravado.
-- Requer autorizacao propria (nao roda em --read-only). Sucesso = mensagem "M2_PROVA ... falhas=0" (o erro e o relatorio).
do $$
declare
  v_d public.inventario_documentos%rowtype; v_n public.inventario_documentos%rowtype; r text[] := '{}'; f integer := 0; v_m text;
begin
  select * into v_d from public.inventario_documentos where natureza = 'OFICIAL_SERVIDOR' and tipo = 'RELATORIO_GERAL' order by registrado_em limit 1;
  if not found then raise exception 'M2_PROVA sem documento oficial para servir de base'; end if;
  -- 1) RPC antigo de 9 argumentos
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  begin
    execute 'select public.registrar_documento_oficial_inventario($1,$2,$3,$4::bigint,$5,$6,$7,$8::integer,$9)'
      using v_d.inventario_id, v_d.tipo, 'prova/m2.pdf', 1, repeat('0', 64), v_d.resultado_hash, v_d.dossie_sha256, v_d.revisao + 1, v_d.gerador;
    f := f + 1; r := r || 'rpc9=ACEITOU'::text;
  exception when undefined_function then r := r || 'rpc9=INEXISTENTE'::text;
    when others then f := f + 1; r := r || ('rpc9=erro_inesperado:' || sqlstate);
  end;
  -- 2) RPC de 11 argumentos com assinatura falsa
  begin
    perform public.registrar_documento_oficial_inventario(v_d.inventario_id, v_d.tipo, v_d.inventario_id || '/' || v_d.tipo || '/' || repeat('0', 64) || '.pdf', 1::bigint, repeat('0', 64),
      v_d.resultado_hash, v_d.dossie_sha256, v_d.revisao + 1, v_d.gerador, v_d.assinatura_kid, repeat('0', 512));
    f := f + 1; r := r || 'assinatura_falsa=ACEITOU'::text;
  exception when others then get stacked diagnostics v_m = pg_exception_hint; r := r || ('assinatura_falsa=RECUSADA:' || sqlstate || ':' || coalesce(v_m, ''));
  end;
  -- 3) insercao direta (ate como dono do banco) de documento oficial sem assinatura
  v_n := v_d; v_n.id := gen_random_uuid(); v_n.revisao := v_d.revisao + 1; v_n.assinatura := null; v_n.assinatura_kid := null; v_n.status := 'REGISTRADO';
  v_n.storage_path := 'prova/' || v_n.id || '.pdf';
  begin
    insert into public.inventario_documentos select v_n.*;
    f := f + 1; r := r || 'insert_sem_assinatura=ACEITOU'::text;
  exception when others then get stacked diagnostics v_m = constraint_name; r := r || ('insert_sem_assinatura=RECUSADO:' || sqlstate || ':' || coalesce(v_m, ''));
  end;
  -- 4) verificador: adulterado e sem assinatura
  v_n := v_d; v_n.sha256 := repeat('0', 64);
  if private.inventario_documento_assinatura_estado(v_n) = 'OK' then f := f + 1; end if;
  r := r || ('adulterado=' || private.inventario_documento_assinatura_estado(v_n));
  v_n := v_d; v_n.assinatura := null; v_n.assinatura_kid := null;
  if private.inventario_documento_assinatura_estado(v_n) <> 'SEM_ASSINATURA' then f := f + 1; end if;
  r := r || ('sem_assinatura=' || private.inventario_documento_assinatura_estado(v_n));
  raise exception 'M2_PROVA (nada gravado) falhas=% | %', f, array_to_string(r, ' | ');
end $$;
