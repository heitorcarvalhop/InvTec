-- Correção pontual: 2 tipos do catálogo oficial definido em
-- `20260911130000_update_tipos_patrimonio_catalog.sql` nunca chegaram a
-- existir em produção. Confirmado contra o export fresco de
-- `Planilha_Comparação/Export_Supabase_Atualizado/export_tipos_patrimonio.csv`
-- (16 linhas, 26/10/2026): nenhuma ocorrência de "software" ou "certificado"
-- (case-insensitive) em nenhuma das 16 linhas. A migration original aplicou
-- a desativação dos legados (Teclado/Mouse/Switch/Dock Station, hoje
-- `ativo = false` no export) e os demais 12 tipos do catálogo, mas estes 2
-- faltaram. Esta migration não reaplica a migration original (não repete a
-- desativação de legados); só cadastra os 2 tipos ausentes, com o mesmo nome
-- exato já definido no catálogo oficial.
--
-- Idempotente: comparação por lower(nome), igual ao índice único já
-- existente em public.tipos_patrimonio.

insert into public.tipos_patrimonio (nome)
select catalogo.nome
from (
  values
    ('Software / Licença'),
    ('Certificado Digital')
) as catalogo(nome)
where not exists (
  select 1
  from public.tipos_patrimonio t
  where lower(t.nome) = lower(catalogo.nome)
);
