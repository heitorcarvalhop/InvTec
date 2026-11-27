-- Cadastro das unidades oficiais da Semad ainda ausentes em public.setores.
--
-- Base: mapeamento oficial `InvTec_mapeamento_unidades_siglas_oficiais.csv`
-- (Fase1_Fase2_Fornecidos) cruzado com o export fresco de produção de
-- 23/10/2026 (`Planilha_Comparação/Export_Supabase_Atualizado/export_setores.csv`,
-- 4 linhas: CIMEHGO, GEASI, GESOL, GETEC) e com a reconciliação resultante em
-- `Planilha_Comparação/Reconciliacao_Producao_Atualizada/setores_oficiais_ausentes_no_supabase.csv`
-- (58 unidades oficiais sem correspondência no export). Nomes e siglas abaixo
-- são copiados literalmente dessas fontes; nenhum nome ou sigla foi inventado.
--
-- Decisão já confirmada pelo responsável: as 2 coordenações de unidade de
-- conservação (Estação e Parque Estadual) não têm sigla oficial publicada
-- pela Semad e ficam com sigla NULL; as siglas "CUCEE"/"CUCPE" citadas em
-- rodadas anteriores eram só sugestão não oficial e nunca foram adotadas.
--
-- Proteção contra duplicidade: o INSERT só considera linhas cujo nome e
-- sigla (quando não nula) ainda não existem em public.setores, cobrindo o
-- caso de alguma dessas unidades já ter sido cadastrada manualmente entre a
-- extração usada aqui e a aplicação real desta migration.
--
-- Esta migration precisa ser revalidada contra um export atualíssimo de
-- public.setores antes de qualquer aplicação em produção, pois pode ter
-- sido criada mais alguma unidade desde 23/10/2026. Nenhum UUID foi gerado
-- manualmente; o Postgres gera `id` via o default já existente da tabela.

insert into public.setores (nome, sigla)
select v.nome, v.sigla
from (
  values
    ('GERÊNCIA DA OUVIDORIA SETORIAL', 'GEOSET'),
    ('GERÊNCIA DA SECRETARIA-GERAL', 'GESGE'),
    ('GERÊNCIA DE  SEGURANÇA DE BARRAGENS', 'GEISB'),
    ('GERÊNCIA DE ACOMPANHAMENTO DE CONTRATOS', 'GEACO'),
    ('GERÊNCIA DE APOIO ADMINISTRATIVO E LOGÍSTICO', 'GELOG'),
    ('GERÊNCIA DE APOIO AOS MUNICÍPIOS E CREDENCIAMENTO PARA O LICENCIAMENTO AMBIENTAL', 'GEAMU'),
    ('GERÊNCIA DE AUTOCOMPOSIÇÃO AMBIENTAL', 'GEAAM'),
    ('GERÊNCIA DE CADASTRO AMBIENTAL RURAL', 'GECAR'),
    ('GERÊNCIA DE CAPTAÇÃO, ARRECADAÇÃO E FUNDOS', 'GECAF'),
    ('GERÊNCIA DE COMPENSAÇÃO AMBIENTAL E CONVERSÃO DE MULTAS', 'GECAM'),
    ('GERÊNCIA DE COMPRAS GOVERNAMENTAIS', 'GECOM'),
    ('GERÊNCIA DE CONSERVAÇÃO, BIODIVERSIDADE E FAUNA', 'GEBIO'),
    ('GERÊNCIA DE CONTABILIDADE', 'GECOT'),
    ('GERÊNCIA DE CRIAÇÃO, REGULARIZAÇÃO FUNDIÁRIA E SUPORTE À GESTÃO DE UNIDADES DE CONSERVAÇÃO', 'GEREF'),
    ('GERÊNCIA DE DESENVOLVIMENTO E INOVAÇÃO AMBIENTAL', 'GEDIN'),
    ('GERÊNCIA DE ECONOMIA VERDE E CIRCULAR', 'GEVEC'),
    ('GERÊNCIA DE EDUCAÇÃO AMBIENTAL', 'GEDUC'),
    ('GERÊNCIA DE FISCALIZAÇÃO AMBIENTAL E INTELIGÊNCIA', 'GEFAI'),
    ('GERÊNCIA DE FORMULAÇÃO DE POLÍTICAS PÚBLICAS E RELAÇÕES INSTITUCIONAIS', 'GEPRI'),
    ('GERÊNCIA DE GEOPROCESSAMENTO E SENSORIAMENTO REMOTO', 'GEGEO'),
    ('GERÊNCIA DE GESTÃO E ALOCAÇÃO DOS USOS DE RECURSOS HÍDRICOS', 'GEURH'),
    ('GERÊNCIA DE GESTÃO E DESENVOLVIMENTO DE PESSOAS', 'GEGEP'),
    ('GERÊNCIA DE GESTÃO E FINANÇAS', 'GEFIN'),
    ('GERÊNCIA DE GESTÃO E PREVENÇÃO DE INCÊNDIOS FLORESTAIS E ACIDENTES AMBIENTAIS', 'GEGIA'),
    ('GERÊNCIA DE IMPLANTAÇÃO E MANEJO DE UNIDADES DE CONSERVAÇÃO', 'GEMUC'),
    ('GERÊNCIA DE INSTRUMENTOS E APOIO À POLÍTICA DE RESÍDUOS SÓLIDOS', 'GEARE'),
    ('GERÊNCIA DE LICENCIAMENTO DE ATIVIDADES INDUSTRIAIS, MINERÁRIAS E GESTÃO DE ÁREAS CONTAMINADAS', 'GEIMA'),
    ('GERÊNCIA DE LICENCIAMENTO DE INFRAESTRUTURA E DESENVOLVIMENTO URBANO', 'GEINF'),
    ('GERÊNCIA DE MANEJO DE BACIAS HIDROGRÁFICAS E SISTEMA DE INFORMAÇÕES DE RECURSOS HÍDRICOS', 'GESIS'),
    ('GERÊNCIA DE MUDANÇAS CLIMÁTICAS E SERVIÇOS ECOSSISTÊMICOS', 'GECLI'),
    ('GERÊNCIA DE OUTORGA DE RECURSOS HÍDRICOS', 'GEOUT'),
    ('GERÊNCIA DE PLANEJAMENTO DOS SERVIÇOS AMBIENTAIS E CONSELHOS', 'GEPLA'),
    ('GERÊNCIA DE PLANOS, ENQUADRAMENTO, COBRANÇA E APOIO AOS COLEGIADOS', 'GEPAC'),
    ('GERÊNCIA DE PROJETOS ESPECIAIS EM SUSTENTABILIDADE', 'GEPES'),
    ('GERÊNCIA DE PÓS-LICENÇA E PÓS-OUTORGA', 'GEPOS'),
    ('GERÊNCIA DE REGIONALIZAÇÃO DE RESÍDUOS SÓLIDOS', 'GEREG'),
    ('GERÊNCIA DE REGULARIZAÇÃO AMBIENTAL', 'GERAM'),
    ('GERÊNCIA DO CONTENCIOSO ADMINISTRATIVO', 'GECAD'),
    ('CENTRO DE ANÁLISES AMBIENTAIS E LABORATORIAIS', 'CEAMB'),
    ('CHEFIA DE GABINETE', 'CGAB'),
    ('COMUNICAÇÃO SETORIAL', 'COMSET'),
    ('COORDENAÇÃO DE UNIDADE DE CONSERVAÇÃO ESTAÇÃO', null),
    ('COORDENAÇÃO DE UNIDADE DE CONSERVAÇÃO PARQUE ESTADUAL', null),
    ('CORREGEDORIA SETORIAL', 'CORSET'),
    ('ESCOLA DE MEIO AMBIENTE E DESENVOLVIMENTO SUSTENTÁVEL', 'EMAGO'),
    ('ESCRITÓRIO DE PROJETOS SETORIAL', 'PROJSET'),
    ('PROCURADORIA SETORIAL', 'PROCSET'),
    ('SUBSECRETARIA DE BIODIVERSIDADE, UNIDADES DE CONSERVAÇÃO E SEGURANÇA HÍDRICA', 'SUBSURH'),
    ('SUBSECRETARIA DE LICENCIAMENTO, FISCALIZAÇÃO E CONTROLE AMBIENTAL', 'SUBLIFI'),
    ('SUBSECRETARIA DE PLANEJAMENTO, GESTÃO AMBIENTAL E DESENVOLVIMENTO SUSTENTÁVEL', 'SUBPLAN'),
    ('SUPERINTENDÊNCIA DE DESENVOLVIMENTO SUSTENTÁVEL E RESÍDUOS SÓLIDOS', 'SRS'),
    ('SUPERINTENDÊNCIA DE FISCALIZAÇÃO E CONTROLE', 'SUF'),
    ('SUPERINTENDÊNCIA DE GESTÃO AMBIENTAL', 'SGA'),
    ('SUPERINTENDÊNCIA DE GESTÃO INTEGRADA', 'SGI'),
    ('SUPERINTENDÊNCIA DE LICENCIAMENTO AMBIENTAL', 'SLA'),
    ('SUPERINTENDÊNCIA DE PLANEJAMENTO, FORMULAÇÃO E GESTÃO INSTITUCIONAL', 'SPG'),
    ('SUPERINTENDÊNCIA DE RECURSOS HÍDRICOS E INFORMAÇÕES AMBIENTAIS', 'SRH'),
    ('SUPERINTENDÊNCIA DE UNIDADES DE CONSERVAÇÃO, BIODIVERSIDADE E EMERGÊNCIAS AMBIENTAIS', 'SUC')
) as v(nome, sigla)
where not exists (
  select 1
  from public.setores s
  where lower(s.nome) = lower(v.nome)
     or (v.sigla is not null and s.sigla = v.sigla)
);
