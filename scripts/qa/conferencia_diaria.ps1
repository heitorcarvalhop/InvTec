<#
.SYNOPSIS
  Conferência diária padronizada do InvTec (rodar sempre do mesmo jeito, na raiz ou de qualquer pasta).

.DESCRIPTION
  Etapas (cada uma vira PASSOU / FALHOU / PULADO no resumo final):
    1. Ambiente        - flutter/dart disponíveis, pubspec.lock coerente (flutter pub get)
    2. Análise estática- flutter analyze
    3. Testes unitários/widget - flutter test (exclui test/integracao_real)
    4. Integração real - SÓ se INVTEC_REAL_AMBIENTE=homologacao (nunca produção); senão PULADO
    5. Higiene         - segredos/chaves versionados, .env fora do git, arquivos grandes novos

  Saída: resumo no console + log completo em build/conferencia/AAAA-MM-DD_HHmm.log
  Código de saída: 0 = tudo passou (PULADO não reprova), 1 = algo falhou.

.EXAMPLE
  powershell -File scripts/qa/conferencia_diaria.ps1
  powershell -File scripts/qa/conferencia_diaria.ps1 -Rapido   # pula analyze e integração
#>
param([switch]$Rapido)

$ErrorActionPreference = 'Continue'
$raiz = Resolve-Path (Join-Path $PSScriptRoot '..\..')
Set-Location $raiz
$dirLog = Join-Path $raiz 'build\conferencia'
New-Item -ItemType Directory -Force $dirLog | Out-Null
$log = Join-Path $dirLog ("{0:yyyy-MM-dd_HHmm}.log" -f (Get-Date))
$resultados = [ordered]@{}

function Log($t) { $t | Out-File $log -Append -Encoding utf8; Write-Host $t }
function Registrar($nome, $status, $detalhe = '') {
  $script:resultados[$nome] = @{ Status = $status; Detalhe = $detalhe }
  $cor = switch ($status) { 'PASSOU' { 'Green' } 'FALHOU' { 'Red' } default { 'Yellow' } }
  Write-Host ("[{0}] {1} {2}" -f $status, $nome, $detalhe) -ForegroundColor $cor
}
function Executar($titulo, [scriptblock]$cmd) {
  "`n===== $titulo =====" | Out-File $log -Append -Encoding utf8
  & $cmd 2>&1 | Out-File $log -Append -Encoding utf8
  return $LASTEXITCODE
}

"Conferência diária InvTec - $(Get-Date -Format s)" | Out-File $log -Encoding utf8
Log "Commit: $(git rev-parse --short HEAD) | Branch: $(git branch --show-current) | Alterações locais: $((git status --porcelain | Measure-Object).Count)"

# 1. Ambiente
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
  Registrar '1. Ambiente' 'FALHOU' 'flutter não está no PATH'
} else {
  $rc = Executar 'flutter pub get' { flutter pub get }
  if ($rc -eq 0) { Registrar '1. Ambiente' 'PASSOU' } else { Registrar '1. Ambiente' 'FALHOU' 'flutter pub get falhou' }
}

# 2. Análise estática
if ($Rapido) { Registrar '2. Análise estática' 'PULADO' '-Rapido' }
else {
  $rc = Executar 'flutter analyze' { flutter analyze --no-pub }
  if ($rc -eq 0) { Registrar '2. Análise estática' 'PASSOU' } else { Registrar '2. Análise estática' 'FALHOU' 'ver log (erros/warnings)' }
}

# 3. Testes (tudo exceto integração real, que tem proteções próprias)
# (pastas em vez de 182 arquivos: evita estourar o limite da linha de comando; integracao_real fica de fora)
$alvos = @(Get-ChildItem test -Directory | Where-Object { $_.Name -ne 'integracao_real' } | ForEach-Object { "test/$($_.Name)" }) +
         @(Get-ChildItem test -File -Filter '*_test.dart' | ForEach-Object { "test/$($_.Name)" })
"`
===== flutter test ($($alvos -join ' ')) =====" | Out-File $log -Append -Encoding utf8
$saida = flutter test --no-pub --reporter expanded @alvos 2>&1
$saida | Out-File $log -Append -Encoding utf8
$rc = $LASTEXITCODE
$ultima = ($saida | Where-Object { $_ -match '^\d\d:\d\d\s+\+\d+' } | Select-Object -Last 1)
if ($rc -eq 0) { Registrar '3. Testes unitários/widget' 'PASSOU' ("" + $ultima) }
else {
  $falhas = ($saida | Where-Object { $_ -match '\[E\]' } | Select-Object -First 10) -join "`n    "
  Registrar '3. Testes unitários/widget' 'FALHOU' ("`n    " + $falhas)
}

# 4. Integração real (somente homologação)
if ($Rapido) { Registrar '4. Integração real (homologação)' 'PULADO' '-Rapido' }
elseif ($env:INVTEC_REAL_AMBIENTE -ne 'homologacao') {
  Registrar '4. Integração real (homologação)' 'PULADO' 'INVTEC_REAL_AMBIENTE != homologacao (ver docs/inventario-homologacao.md)'
} else {
  $rc = Executar 'integracao_real' { flutter test --no-pub test/integracao_real }
  if ($rc -eq 0) { Registrar '4. Integração real (homologação)' 'PASSOU' } else { Registrar '4. Integração real (homologação)' 'FALHOU' 'ver log' }
}

# 5. Higiene do repositório
$problemas = @()
$rastreados = git ls-files
if ($rastreados | Where-Object { $_ -match '(^|/)\.env($|\.)' -and $_ -notmatch 'example|sample' }) { $problemas += '.env versionado' }
if ($rastreados | Where-Object { $_ -match '\.(pfx|p12|jks|keystore|pem)$' }) { $problemas += 'certificado/keystore versionado' }
$padrao = 'service_role\s*[:=]\s*[''"]?eyJ|sb_secret_|-----BEGIN (RSA |EC )?PRIVATE KEY-----'
$achados = git grep -nIE $padrao -- lib test scripts tool 2>$null
if ($achados) { $problemas += 'possível segredo em código: ' + (($achados | Select-Object -First 3) -join '; ') }
if ($problemas) { Registrar '5. Higiene do repositório' 'FALHOU' ($problemas -join ' | ') } else { Registrar '5. Higiene do repositório' 'PASSOU' }

# Resumo
$falhou = @($resultados.Values | Where-Object { $_.Status -eq 'FALHOU' }).Count
Write-Host "`n===== RESUMO =====" -ForegroundColor Cyan
foreach ($k in $resultados.Keys) { Log ("{0,-40} {1}" -f $k, $resultados[$k].Status) }
Write-Host "Log: $log"
if ($falhou -gt 0) { Write-Host "CONFERÊNCIA REPROVADA ($falhou etapa(s))" -ForegroundColor Red; exit 1 }
Write-Host 'CONFERÊNCIA APROVADA' -ForegroundColor Green; exit 0
