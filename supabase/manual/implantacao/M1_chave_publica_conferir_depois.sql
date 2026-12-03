-- InvTec — M1: conferência SOMENTE LEITURA da chave pública DEPOIS de cadastrada (lê private.inventario_chaves_assinatura; só chaves PÚBLICAS).
-- Cole o kid e a impressão digital (64 hex) impressos pela ferramenta. Esperado: "confere": true, "rsa_2048": true, "expoente": "65537", "ativa": true,
-- "total_de_chaves_ativas": 1. A impressão digital é RECALCULADA a partir do módulo gravado no banco (DER do SPKI) — prova que o que está no banco é a
-- mesma chave que a ferramenta gerou (e cuja privada foi para os secrets).
with p as (select 'COLE_O_KID'::text as kid, 'COLE_A_IMPRESSAO_DIGITAL_64_HEX'::text as digital),
k as (
  select p.kid, p.digital, c.modulo, c.expoente, c.algoritmo, c.ativa_desde, c.revogada_em, c.comprometida_desde, c.criada_em, c.descricao
    from p left join private.inventario_chaves_assinatura c on c.kid = p.kid
), k2 as (
  select k.*, case when modulo is null then null else encode(sha256('\x30820122300d06092a864886f70d01010105000382010f003082010a0282010100'::bytea || decode((select string_agg(lpad(to_hex((mod((k.modulo - mod(k.modulo, power(256::numeric, g))) / power(256::numeric, g), 256))::int), 2, '0'), '' order by g desc) from generate_series(0, 255) g), 'hex') || '\x0203010001'::bytea), 'hex') end as calc from k
)
select jsonb_pretty(jsonb_build_object(
  'kid', kid, 'cadastrada', modulo is not null,
  'algoritmo', algoritmo, 'expoente', expoente::text,
  'rsa_2048', coalesce(modulo >= power(2::numeric, 2047::numeric) and modulo < power(2::numeric, 2048::numeric), false),
  'impressao_digital_informada', digital,
  'impressao_digital_recalculada', calc,
  'confere', coalesce(digital = calc, false),
  'modulo_decimal', modulo::text,
  'ativa', modulo is not null and revogada_em is null and comprometida_desde is null and ativa_desde <= now(),
  'ativa_desde', ativa_desde, 'revogada_em', revogada_em, 'comprometida_desde', comprometida_desde, 'descricao', descricao,
  'total_de_chaves_ativas', (select count(*) from private.inventario_chaves_assinatura where revogada_em is null and comprometida_desde is null and ativa_desde <= now()),
  'total_de_chaves', (select count(*) from private.inventario_chaves_assinatura)
)) as conferencia_depois from k2;
