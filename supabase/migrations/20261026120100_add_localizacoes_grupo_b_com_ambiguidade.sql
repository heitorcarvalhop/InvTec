-- Grupo B das 165 localizações adicionais pendentes: as 35 linhas COM
-- alerta de ambiguidade, conforme classificação documentada em
-- `supabase/notas_internas/RELATORIO_consolidado_165_localizacoes.md`.
-- O Grupo A (130 linhas sem alerta) está em
-- `20261026120000_add_localizacoes_grupo_a_sem_ambiguidade.sql`. Esta
-- migration substitui, só para este grupo, a migration original
-- `20261026100000_add_localizacoes_adicionais_pendentes.sql` (marcada como
-- obsoleta/substituída nela mesma).
--
-- NENHUMA LINHA AQUI ESTÁ APROVADA. Cada linha carrega, em comentário, o
-- motivo objetivo do alerta (nunca omitido) para revisão individual antes
-- de qualquer decisão de aplicar. Três motivos ocorrem nesta lista:
--   1. "repete sigla/nome do próprio setor" (26 linhas) / "repete nome
--      completo do próprio setor" (1 linha) — a localização proposta, sem
--      qualificador de sala/andar/prédio, é idêntica ao nome ou sigla do
--      setor de destino; pode ser um placeholder administrativo da
--      planilha de origem, não um espaço físico distinto.
--   2. "grafia DEPÓSITO/DEPOSITO inconsistente" (5 linhas) — entradas com
--      e sem acento para a mesma unidade; podem ser o mesmo depósito
--      numerado duas vezes com acentuação diferente.
--   3. "possível duplicata" (3 linhas acima têm essa nota combinada com o
--      motivo 1; mais 2 linhas isoladas) — já existe outra localização
--      proposta para o mesmo setor que, após normalização, fica idêntica;
--      pode representar o mesmo espaço físico sob dois nomes.
--
-- Nomes copiados literalmente da fonte oficial (Fase 1/2); nenhum nome foi
-- inventado, abreviado ou reescrito por nenhum agente.
--
-- Dependência: a maior parte destas localizações pertence a uma das 58
-- gerências cadastradas por
-- `supabase/migrations/20261023160000_add_setores_oficiais_pendentes.sql`,
-- que precisa ser aplicada ANTES desta. O setor é resolvido por NOME
-- (comparação por lower(nome)), nunca por id fixo.
--
-- Unicidade respeitada: `localizacoes_setor_nome_key`, índice único em
-- (setor_id, lower(nome)) definido em
-- `supabase/migrations/20260914140000_add_localizacoes.sql`. O NOT EXISTS
-- abaixo replica essa mesma chave para proteção contra duplicidade.

insert into public.localizacoes (setor_id, nome)
select s.id, v.nome
from (
  values
    ('GERÊNCIA DA SECRETARIA-GERAL', 'GESGE'), -- repete sigla/nome do próprio setor
    ('SUPERINTENDÊNCIA DE FISCALIZAÇÃO E CONTROLE', 'SUF'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE GESTÃO E PREVENÇÃO DE INCÊNDIOS FLORESTAIS E ACIDENTES AMBIENTAIS', 'GEGIA'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE GEOPROCESSAMENTO E SENSORIAMENTO REMOTO', 'GEGEO'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE FISCALIZAÇÃO AMBIENTAL E INTELIGÊNCIA', 'GEFAI'), -- repete sigla/nome do próprio setor
    ('CENTRO DE INFORMAÇÕES METEOROLÓGICAS E HIDROLÓGICAS DE GOIÁS', 'DEPOSITO 3'), -- grafia DEPÓSITO/DEPOSITO inconsistente nesta unidade
    ('GERÊNCIA DE CONSERVAÇÃO, BIODIVERSIDADE E FAUNA', 'GEBIO'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE LICENCIAMENTO DE ATIVIDADES AGROPECUÁRIAS E DE CONVERSÃO DO USO DO SOLO', 'GESOL'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE PÓS-LICENÇA E PÓS-OUTORGA', 'GEPOS'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE CRIAÇÃO, REGULARIZAÇÃO FUNDIÁRIA E SUPORTE À GESTÃO DE UNIDADES DE CONSERVAÇÃO', 'GEREF'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE IMPLANTAÇÃO E MANEJO DE UNIDADES DE CONSERVAÇÃO', 'GEMUC'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE MANEJO DE BACIAS HIDROGRÁFICAS E SISTEMA DE INFORMAÇÕES DE RECURSOS HÍDRICOS', 'GESIS'), -- repete sigla/nome do próprio setor
    ('ESCOLA DE MEIO AMBIENTE E DESENVOLVIMENTO SUSTENTÁVEL', 'EMAGO'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE REGULARIZAÇÃO AMBIENTAL', 'GERAM'), -- repete sigla/nome do próprio setor
    ('SUBSECRETARIA DE LICENCIAMENTO, FISCALIZAÇÃO E CONTROLE AMBIENTAL', 'SUBLIFI'), -- repete sigla/nome do próprio setor
    ('SUPERINTENDÊNCIA DE UNIDADES DE CONSERVAÇÃO, BIODIVERSIDADE E EMERGÊNCIAS AMBIENTAIS', 'SUC'), -- repete sigla do setor; possível duplicata de 'SUC - PARQUE AMAZÔNIA'
    ('GERÊNCIA DE LICENCIAMENTO DE ATIVIDADES ESTRATÉGICAS E DE SIGNIFICATIVO IMPACTO', 'GEASI'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE CADASTRO AMBIENTAL RURAL', 'GECAR'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE LICENCIAMENTO DE INFRAESTRUTURA E DESENVOLVIMENTO URBANO', 'GEINF'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE REGIONALIZAÇÃO DE RESÍDUOS SÓLIDOS', 'GEREG'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE PLANOS, ENQUADRAMENTO, COBRANÇA E APOIO AOS COLEGIADOS', 'GEPAC'), -- repete sigla/nome do próprio setor
    ('SUPERINTENDÊNCIA DE LICENCIAMENTO AMBIENTAL', 'SLA'), -- repete sigla/nome do próprio setor
    ('CENTRO DE INFORMAÇÕES METEOROLÓGICAS E HIDROLÓGICAS DE GOIÁS', 'DEPÓSITO 2'), -- grafia DEPÓSITO/DEPOSITO inconsistente nesta unidade
    ('GERÊNCIA DE GESTÃO E ALOCAÇÃO DOS USOS DE RECURSOS HÍDRICOS', 'GEURH'), -- repete sigla/nome do próprio setor
    ('CENTRO DE INFORMAÇÕES METEOROLÓGICAS E HIDROLÓGICAS DE GOIÁS', 'DEPÓSITO 1'), -- grafia DEPÓSITO/DEPOSITO inconsistente nesta unidade
    ('SUPERINTENDÊNCIA DE RECURSOS HÍDRICOS E INFORMAÇÕES AMBIENTAIS', 'SRH'), -- repete sigla do setor; possível duplicata de 'SRHIA'
    ('SUBSECRETARIA DE BIODIVERSIDADE, UNIDADES DE CONSERVAÇÃO E SEGURANÇA HÍDRICA', 'SUBSURH'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE DESENVOLVIMENTO E INOVAÇÃO AMBIENTAL', 'GEDIN'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE FORMULAÇÃO DE POLÍTICAS PÚBLICAS E RELAÇÕES INSTITUCIONAIS', 'GEPRI'), -- repete sigla/nome do próprio setor
    ('GERÊNCIA DE CONTABILIDADE', 'GERÊNCIA DE CONTABILIDADE'), -- repete nome completo do próprio setor
    ('CENTRO DE INFORMAÇÕES METEOROLÓGICAS E HIDROLÓGICAS DE GOIÁS', 'DEPOSITO 4'), -- grafia DEPÓSITO/DEPOSITO inconsistente nesta unidade
    ('SUPERINTENDÊNCIA DE PLANEJAMENTO, FORMULAÇÃO E GESTÃO INSTITUCIONAL', 'SPG'), -- repete sigla/nome do próprio setor
    ('CENTRO DE ANÁLISES AMBIENTAIS E LABORATORIAIS', 'DEPÓSITO 1'), -- grafia DEPÓSITO/DEPOSITO inconsistente nesta unidade
    ('SUPERINTENDÊNCIA DE RECURSOS HÍDRICOS E INFORMAÇÕES AMBIENTAIS', 'SRHIA'), -- possível duplicata de 'SRH' (grafia alternativa da sigla)
    ('SUPERINTENDÊNCIA DE UNIDADES DE CONSERVAÇÃO, BIODIVERSIDADE E EMERGÊNCIAS AMBIENTAIS', 'SUC - PARQUE AMAZÔNIA') -- possível duplicata de 'SUC' (sufixo de local removido)
) as v(setor_nome, nome)
join public.setores s
  on lower(s.nome) = lower(v.setor_nome)
where not exists (
  select 1
  from public.localizacoes l
  where l.setor_id = s.id
    and lower(l.nome) = lower(v.nome)
);
