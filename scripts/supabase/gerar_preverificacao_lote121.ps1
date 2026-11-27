<#
.SYNOPSIS
  Gera supabase/manual/patrimonio_tombamento_historico_lote121_preverificacao.sql
  a partir de Planilha_Comparação/Fase5_ImportacaoHistorico/lote_121_historico_aguardando_aprovacao.csv.

.DESCRIPTION
  Script de GERAÇÃO local — nunca conecta a nenhum banco, nunca escreve no
  CSV de origem. Produz um .sql final composto só de SELECT (CTEs + VALUES),
  sem CREATE TEMP TABLE/VIEW e sem INSERT, porque cada bloco do arquivo
  final precisa ser independente (rodável isoladamente no SQL Editor, sem
  depender de um bloco anterior ter sido executado antes).

  Reexecutar este gerador sempre que lote_121_historico_aguardando_aprovacao.csv
  mudar — nunca editar o .sql de saída manualmente.
#>

$ErrorActionPreference = 'Stop'
$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')

# Caminho com acento evitado de propósito aqui: o .ps1 é lido pelo Windows
# PowerShell 5.1 na codepage do sistema (sem BOM), que pode corromper um
# literal acentuado embutido no código-fonte. Resolvido via Get-ChildItem
# (nomes de arquivo no disco não têm esse problema).
$planilhaDir = Get-ChildItem -Path $repoRoot -Directory | Where-Object { $_.Name -like 'Planilha_Compara*' } | Select-Object -First 1
if (-not $planilhaDir) { throw "Pasta Planilha_Comparação não encontrada sob $repoRoot" }
$csvPath = Get-ChildItem -Path $planilhaDir.FullName -Recurse -Filter 'lote_121_historico_aguardando_aprovacao.csv' |
  Select-Object -First 1 -ExpandProperty FullName
if (-not $csvPath) { throw "lote_121_historico_aguardando_aprovacao.csv não encontrado sob $($planilhaDir.FullName)" }
$outPath = Join-Path $repoRoot 'supabase\manual\patrimonio_tombamento_historico_lote121_preverificacao.sql'

$lote = Import-Csv $csvPath
$qtdEsperada = $lote.Count

function Esc([string]$s) { return $s.Replace("'", "''") }

$linhasValues = foreach ($r in $lote) {
  "    ('$($r.patrimonio_id)'::uuid, '$(Esc $r.tombamento_atual)', '$(Esc $r.tombamento_anterior)')"
}
$valuesBloco = ($linhasValues -join ",`n")

# CTE compartilhada (repetida em cada bloco independente — ver requisito
# "não depender de estado entre execuções"). `normalizado` reimplementa,
# em SQL puro, a MESMA regra de public.normalizar_tombamento_chave
# (migration 20261014100000): zeros à esquerda removidos só para valores
# 100% numéricos; vazio/"somente zeros" -> NULL. Deliberadamente INLINE —
# funciona mesmo ANTES da 3A.4 ser aplicada (a função ainda não existe em
# produção hoje).
$cteHeader = @"
with candidatos (patrimonio_id, tombamento_atual_esperado, tombamento_anterior) as (
  values
$valuesBloco
),
normalizado as (
  select
    c.patrimonio_id,
    c.tombamento_atual_esperado,
    c.tombamento_anterior,
    case
      when trim(c.tombamento_atual_esperado) ~ '^[0-9]+$'
        then nullif(regexp_replace(trim(c.tombamento_atual_esperado), '^0+', ''), '')
      else upper(trim(c.tombamento_atual_esperado))
    end as chave_atual_esperada,
    case
      when trim(c.tombamento_anterior) ~ '^[0-9]+$'
        then nullif(regexp_replace(trim(c.tombamento_anterior), '^0+', ''), '')
      else upper(trim(c.tombamento_anterior))
    end as chave_anterior
  from candidatos c
)
"@

$cabecalho = @"
-- InvTec 4.0 — Fase 5: pré-verificação SOMENTE LEITURA do lote de $qtdEsperada
-- candidatos a histórico de tombamento.
--
-- GERADO AUTOMATICAMENTE por scripts/supabase/gerar_preverificacao_lote121.ps1
-- a partir de
-- Planilha_Comparação/Fase5_ImportacaoHistorico/lote_121_historico_aguardando_aprovacao.csv
-- (fora do Git) — NUNCA editar este arquivo manualmente; reexecutar o
-- gerador se o CSV mudar.
--
-- NENHUM destes blocos foi executado por mim. Composto 100% de SELECT —
-- nenhum CREATE TEMP TABLE/VIEW, nenhum INSERT/UPDATE/DELETE, nenhuma
-- escrita de qualquer tipo. Cada bloco é uma consulta INDEPENDENTE e
-- completa (repete a própria CTE de candidatos) — pode ser copiado e
-- rodado isoladamente no SQL Editor, em qualquer ordem, sem exigir que um
-- bloco anterior tenha sido executado antes na mesma sessão.
--
-- Nenhuma credencial, token ou segredo aparece em nenhum bloco. Os UUIDs e
-- tombamentos abaixo são preservados exatamente como TEXTO no CSV de
-- origem (nunca convertidos para número) — só comparados via a chave
-- normalizada calculada em 'normalizado', nunca gravados em lugar nenhum.
--
-- Blocos A-F não dependem de nenhuma migration aplicada. Blocos G-H só
-- fazem sentido DEPOIS da migration 20261014100000 (3A.4) estar aplicada
-- (dependem de public.patrimonio_tombamentos_historico existir) — rodar
-- antes disso dá erro "relation does not exist", esperado e inofensivo
-- (nenhuma escrita é tentada).

"@

$blocoA = @"
-- =============================================================================
-- BLOCO A — contagem exata. Esperado: $qtdEsperada.
-- =============================================================================
$cteHeader
select count(*) as total_candidatos from candidatos;

"@

$blocoB = @"
-- =============================================================================
-- BLOCO B — duplicidade interna: a MESMA linha (patrimônio + anterior)
-- aparece mais de uma vez no lote. Esperado: 0 linhas.
-- =============================================================================
$cteHeader
select
  patrimonio_id,
  tombamento_atual_esperado,
  tombamento_anterior,
  count(*) as qtd_repeticoes
from candidatos
group by patrimonio_id, tombamento_atual_esperado, tombamento_anterior
having count(*) > 1;

"@

$blocoC = @"
-- =============================================================================
-- BLOCO C — tombamento anterior inválido (vazio, só espaços, ou "somente
-- zeros" — nunca produz chave de comparação válida). Esperado: 0 linhas.
-- =============================================================================
$cteHeader
select patrimonio_id, tombamento_atual_esperado, tombamento_anterior
from normalizado
where chave_anterior is null;

"@

$blocoD = @"
-- =============================================================================
-- BLOCO D — colisão ENTRE candidatos do próprio lote: o mesmo tombamento
-- anterior normalizado reivindicado por patrimônios DIFERENTES dentro dos
-- $qtdEsperada. Esperado: 0 linhas.
-- =============================================================================
$cteHeader
select
  chave_anterior,
  count(distinct patrimonio_id) as qtd_patrimonios_diferentes,
  array_agg(distinct patrimonio_id) as patrimonio_ids
from normalizado
where chave_anterior is not null
group by chave_anterior
having count(distinct patrimonio_id) > 1;

"@

$blocoE = @"
-- =============================================================================
-- BLOCO E — contra a PRODUÇÃO real (nunca contra a exportação local):
-- (1) o patrimônio ainda existe? (2) o tombamento atual real ainda bate
-- com o esperado? Qualquer linha aqui = candidato desatualizado desde a
-- Fase 2, revisar manualmente antes de importar. Esperado: 0 linhas.
-- =============================================================================
$cteHeader
select
  n.patrimonio_id,
  n.tombamento_atual_esperado as esperado,
  p.numero_patrimonio as real_em_producao,
  case when p.id is null then 'PATRIMONIO_NAO_ENCONTRADO'
       else 'TOMBAMENTO_ATUAL_DIVERGENTE'
  end as problema
from normalizado n
left join public.patrimonios p on p.id = n.patrimonio_id
where p.id is null
   or (
        case
          when trim(p.numero_patrimonio) ~ '^[0-9]+$'
            then nullif(regexp_replace(trim(p.numero_patrimonio), '^0+', ''), '')
          else upper(trim(p.numero_patrimonio))
        end
      ) is distinct from n.chave_atual_esperada;

"@

$blocoF = @"
-- =============================================================================
-- BLOCO F — algum dos $qtdEsperada "anteriores" já é, HOJE em produção, o
-- tombamento ATUAL de outro patrimônio (diferente do próprio candidato)?
-- Cobre especificamente "produção mudou depois da Fase 2". Qualquer linha
-- aqui = BLOQUEADO, nunca importar sem resolver manualmente. Esperado: 0
-- linhas.
-- =============================================================================
$cteHeader
select
  n.patrimonio_id as candidato_id,
  n.tombamento_atual_esperado,
  n.tombamento_anterior,
  p.id as colide_com_patrimonio_id,
  p.numero_patrimonio as colide_com_numero_atual
from normalizado n
join public.patrimonios p
  on p.id <> n.patrimonio_id
 and (
       case
         when trim(p.numero_patrimonio) ~ '^[0-9]+$'
           then nullif(regexp_replace(trim(p.numero_patrimonio), '^0+', ''), '')
         else upper(trim(p.numero_patrimonio))
       end
     ) = n.chave_anterior;

"@

$blocoG = @"
-- =============================================================================
-- BLOCO G — (SÓ DEPOIS da migration 3A.4 aplicada) algum dos $qtdEsperada
-- "anteriores" já está registrado no HISTÓRICO de OUTRO patrimônio
-- (nunca o do próprio candidato)? Qualquer linha aqui = conflito genuíno,
-- nunca importar sem resolver manualmente. Esperado: 0 linhas.
-- =============================================================================
$cteHeader
select
  n.patrimonio_id as candidato_id,
  n.tombamento_anterior,
  h.patrimonio_id as colide_com_patrimonio_id_no_historico,
  h.origem as origem_da_colisao
from normalizado n
join public.patrimonio_tombamentos_historico h
  on h.patrimonio_id <> n.patrimonio_id
 and (h.numero_anterior_normalizado = n.chave_anterior or h.numero_novo_normalizado = n.chave_anterior);

"@

$blocoH = @"
-- =============================================================================
-- BLOCO H — (SÓ DEPOIS da migration 3A.4 aplicada) quais dos $qtdEsperada
-- candidatos JÁ estão registrados — para o MESMO patrimônio, origem
-- IMPORTACAO_PLANILHA — e portanto não precisam (nem devem) ser enviados
-- de novo à RPC. Informativo, nunca um erro: reenviar um já registrado é
-- seguro (a RPC é idempotente), mas saber disso ANTES economiza chamadas
-- e deixa claro o que falta no lote.
-- =============================================================================
$cteHeader
select
  n.patrimonio_id,
  n.tombamento_atual_esperado,
  n.tombamento_anterior,
  h.sequencia,
  h.registrado_em
from normalizado n
join public.patrimonio_tombamentos_historico h
  on h.patrimonio_id = n.patrimonio_id
 and h.numero_anterior_normalizado = n.chave_anterior
 and h.origem = 'IMPORTACAO_PLANILHA';
"@

$conteudo = $cabecalho + $blocoA + $blocoB + $blocoC + $blocoD + $blocoE + $blocoF + $blocoG + $blocoH

Set-Content -Path $outPath -Value $conteudo -Encoding utf8 -NoNewline
Write-Host "Gerado: $outPath"
Write-Host "Candidatos embutidos: $qtdEsperada"
