-- InvTec — M1: conferência SOMENTE LEITURA da chave pública ANTES de cadastrá-la (a linha é IMUTÁVEL e não pode ser apagada: só revogada).
-- Uso: gere o par com supabase/tools/gerar_chave_assinatura.mjs (terminal de confiança, arquivo da chave privada FORA do repositório). A ferramenta imprime
-- só material público: a impressão digital (SHA-256 do SPKI) e o INSERT. Cole abaixo, SEM mudar mais nada, os 3 valores impressos:
--   kid                 (ex.: edge-2026-1)
--   módulo decimal      (o número entre "values ('<kid>'," e "::numeric")
--   impressão digital   (64 hex, da 1ª linha do que a ferramenta imprimiu)
-- Resultado: "pode_cadastrar": true  => os valores colados são RSA-2048/e=65537, o kid é válido e livre e a impressão digital RECALCULADA aqui
-- (DER do SPKI montado a partir do módulo) é igual à impressa pela ferramenta. Só então rode o INSERT impresso pela ferramenta.
with p as (
  select 'COLE_O_KID'::text as kid,
         'COLE_O_MODULO_DECIMAL'::text as modulo_txt,
         'COLE_A_IMPRESSAO_DIGITAL_64_HEX'::text as digital
), c as (
  select p.*, case when p.modulo_txt ~ '^[0-9]+$' and length(p.modulo_txt) between 616 and 618 then p.modulo_txt::numeric end as modulo from p
), r as (
  select c.*,
         c.kid ~ '^[a-z0-9][a-z0-9._-]{0,39}$' as kid_valido,
         c.modulo is not null and c.modulo >= power(2::numeric, 2047::numeric) and c.modulo < power(2::numeric, 2048::numeric) and mod(c.modulo, 2) = 1 as rsa_2048,
         c.digital ~ '^[0-9a-f]{64}$' as digital_formato_ok,
         case when c.modulo is not null and c.modulo >= power(2::numeric, 2047::numeric) and c.modulo < power(2::numeric, 2048::numeric)
              then encode(sha256('\x30820122300d06092a864886f70d01010105000382010f003082010a0282010100'::bytea || decode((select string_agg(lpad(to_hex((mod((c.modulo - mod(c.modulo, power(256::numeric, g))) / power(256::numeric, g), 256))::int), 2, '0'), '' order by g desc) from generate_series(0, 255) g), 'hex') || '\x0203010001'::bytea), 'hex') end as digital_calculada
    from c
)
select jsonb_pretty(jsonb_build_object(
  'kid', kid, 'kid_valido', kid_valido, 'rsa_2048_e65537', rsa_2048,
  'kid_ja_existe', coalesce((select (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from private.inventario_chaves_assinatura where kid = %L', kid), false, true, '')))[1]::text::int > 0
                               where to_regclass('private.inventario_chaves_assinatura') is not null), false),
  'tabela_de_chaves_existe', to_regclass('private.inventario_chaves_assinatura') is not null,
  'impressao_digital_informada', digital, 'impressao_digital_recalculada', digital_calculada,
  'impressao_digital_confere', coalesce(digital_formato_ok and digital = digital_calculada, false),
  'pode_cadastrar', coalesce(kid_valido and rsa_2048 and digital_formato_ok and digital = digital_calculada
      and to_regclass('private.inventario_chaves_assinatura') is not null
      and not coalesce((select (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from private.inventario_chaves_assinatura where kid = %L', kid), false, true, '')))[1]::text::int > 0
                         where to_regclass('private.inventario_chaves_assinatura') is not null), false), false)
)) as conferencia_antes from r;
