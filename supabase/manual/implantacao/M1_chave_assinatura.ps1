<#
.SYNOPSIS
  InvTec - procedimento da chave de assinatura RSA (M1 aplicada). Etapas: Gerar | ConferirAntes | Cadastrar | ConferirDepois | Secrets.

.DESCRIPTION
  * A chave PRIVADA (PKCS#8, base64, uma linha) e gravada SOMENTE em $Dir (padrao: %USERPROFILE%\invtec_chaves, fora do repositorio,
    com ACL restrita ao seu usuario). Nunca e impressa, nunca vai para argumento de linha de comando, log ou Git.
  * Tudo que e impresso/gravado alem da chave e material PUBLICO (kid, modulo, impressao digital).
  * Escritas em producao: SOMENTE as etapas 'Cadastrar' (1 INSERT da chave PUBLICA) e 'Secrets' (2 secrets da Edge Function),
    cada uma exige que voce DIGITE o kid. O script nao usa --yes: se a CLI pedir confirmacao, ela pergunta a voce.
  * Conferencias usam 'db query --read-only'. A CLI precisa estar autenticada (supabase login) e acessar o projeto $Ref.

.EXAMPLE
  .\M1_chave_assinatura.ps1 -Etapa Gerar            # gera o par, confere ANTES (somente leitura)
  .\M1_chave_assinatura.ps1 -Etapa Cadastrar        # INSERT da chave publica (pede o kid) + conferencia DEPOIS
  .\M1_chave_assinatura.ps1 -Etapa Secrets          # grava INVTEC_ASSINATURA_CHAVE_PKCS8 / INVTEC_ASSINATURA_KID (pede o kid)
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][ValidateSet('Gerar', 'ConferirAntes', 'Cadastrar', 'ConferirDepois', 'Secrets')][string]$Etapa,
  [string]$Kid = 'edge-2026-1',
  [string]$Ref = 'xbqjeztuizydtxliwooe',
  [string]$Cli,
  [ValidateSet('', 'auto', 'yes', 'no')][string]$Agente = '',
  [string]$Dir = (Join-Path $env:USERPROFILE 'invtec_chaves'),
  [switch]$SemBanco
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$Aqui = Split-Path -Parent $MyInvocation.MyCommand.Path
$SupabaseDir = (Resolve-Path (Join-Path $Aqui '..\..')).Path
$Tool = Join-Path $SupabaseDir 'tools\gerar_chave_assinatura.mjs'
$Helper = Join-Path $Aqui 'M1_chave_assinatura_helper.mjs'
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$KeyFile = Join-Path $Dir "$Kid.pkcs8.b64"
$F = @{
  Publico = Join-Path $Dir "$Kid.publico.txt"
  Antes   = Join-Path $Dir "$Kid.conferir_antes.sql"
  Insert  = Join-Path $Dir "$Kid.cadastrar.sql"
  Depois  = Join-Path $Dir "$Kid.conferir_depois.sql"
  TesteDb = Join-Path $Dir "$Kid.teste_banco.sql"
  Env     = Join-Path $Dir "$Kid.secrets.env"
}

if ($Kid -notmatch '^[a-z0-9][a-z0-9._-]{0,39}$') { throw "kid invalido (use ^[a-z0-9][a-z0-9._-]{0,39}`$): $Kid" }

function Resolve-Cli {
  if ($Cli) { return $Cli }
  $c = Get-Command supabase -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  $npx = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'npm-cache\_npx') -Recurse -Depth 4 -Filter 'supabase.cmd' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($npx) { return $npx.FullName }
  throw 'Supabase CLI nao encontrada. Informe -Cli <caminho do supabase.cmd/exe> (ela precisa estar autenticada: supabase login).'
}

# O FORMATO do JSON da CLI depende do modo (detecao de agente):
#   * modo agente  : db query -> {"boundary":..,"rows":[..],"warning":..}   | secrets list -> {"secrets":[..],"message":..,"target":..}
#   * modo normal  : db query -> [ {linha}, ... ] (vazio: [])                | secrets list -> [ {name,value,updated_at}, ... ]
# O Windows PowerShell 5.1 ainda "desembrulha" array de 1 elemento (vira o proprio objeto). Este conversor aceita todos os formatos e
# NAO mascara erro: texto que nao seja JSON valido lanca excecao; erros de consulta chegam como codigo de saida != 0 (tratado por quem chama).
function ConvertFrom-CliJson([string]$Texto, [string]$Chave) {
  if ([string]::IsNullOrWhiteSpace($Texto)) { return @() }
  $o = $Texto | ConvertFrom-Json
  if ($null -eq $o) { return @() }
  if ($o -is [System.Array]) { return @($o) }
  $p = $o.PSObject.Properties[$Chave]
  if ($null -ne $p) { if ($null -eq $p.Value) { return @() } else { return @($p.Value) } }
  return @($o)
}

# executa a CLI capturando stdout (JSON) e guardando stderr em arquivo temporario; devolve @{Out; Code; Err}
function Invoke-CliCaptura([string[]]$CliArgs) {
  $cli = Resolve-Cli
  if ($Agente) { $CliArgs = $CliArgs + @('--agent', $Agente) }
  $errFile = [IO.Path]::GetTempFileName()
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $out = & $cli @CliArgs 2>$errFile; $code = $LASTEXITCODE } finally { $ErrorActionPreference = $prev }
  $err = ''; if (Test-Path $errFile) { $err = [IO.File]::ReadAllText($errFile); Remove-Item $errFile -Force }
  return @{ Out = ($out -join "`n"); Code = $code; Err = $err }
}

# consulta SOMENTE LEITURA no projeto; devolve a 1a linha (objeto) do resultado
function Invoke-SqlLeitura([string]$Arquivo) {
  if ($SemBanco) { throw 'modo -SemBanco: consulta ao banco nao executada' }
  $r = Invoke-CliCaptura @('db', 'query', "--remote=$Ref", '--read-only', '-o', 'json', '-f', $Arquivo)
  if ($r.Code -ne 0) { throw "falha na consulta somente-leitura (codigo $($r.Code)): $($r.Err) $($r.Out)" }
  $linhas = @(ConvertFrom-CliJson $r.Out 'rows')
  if ($linhas.Count -lt 1) { throw "a consulta nao devolveu nenhuma linha (esperava 1). Arquivo: $Arquivo" }
  return $linhas[0]
}

function Garantir-Pasta {
  if (-not (Test-Path $Dir)) { New-Item -ItemType Directory -Path $Dir | Out-Null }
  # somente o seu usuario (sem heranca)
  & icacls $Dir /inheritance:r /grant:r "$($env:USERNAME):(OI)(CI)F" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "nao foi possivel restringir a ACL de $Dir" }
}

function Apagar-Seguro([string]$Arquivo) {
  if (Test-Path $Arquivo) {
    $n = (Get-Item $Arquivo).Length
    [IO.File]::WriteAllBytes($Arquivo, (New-Object byte[] $n))
    Remove-Item $Arquivo -Force
  }
}

function Ler-Publico {
  if (-not (Test-Path $F.Publico)) { throw "faltam os dados publicos ($($F.Publico)); rode -Etapa Gerar" }
  $t = [IO.File]::ReadAllText($F.Publico)
  $d = [regex]::Match($t, 'digital \(SHA-256 do SPKI\): ([0-9a-f]{64})').Groups[1].Value
  $m = [regex]::Match($t, "values \('$([regex]::Escape($Kid))', (\d+)::numeric, 65537").Groups[1].Value
  if (-not $d -or -not $m) { throw 'nao consegui ler impressao digital/modulo dos dados publicos' }
  return @{ Digital = $d; Modulo = $m }
}

function Etapa-Gerar {
  Garantir-Pasta
  if (Test-Path $KeyFile) { throw "ja existe uma chave para este kid ($KeyFile). Use outro -Kid; a ferramenta nao sobrescreve chaves." }
  Write-Host "Gerando par RSA-2048 (kid=$Kid). A chave privada vai SOMENTE para $KeyFile"
  try { [Console]::OutputEncoding = $Utf8 } catch { }
  $saida = & node $Tool $Kid $KeyFile
  if ($LASTEXITCODE -ne 0) { throw 'a ferramenta de geracao falhou' }
  $texto = ($saida -join "`n")
  $chave = ([IO.File]::ReadAllText($KeyFile)).Trim()
  if ($chave.Length -lt 1000 -or $texto.Contains($chave)) { Apagar-Seguro $KeyFile; throw 'verificacao de seguranca falhou (chave ausente ou presente na saida); chave removida' }
  [IO.File]::WriteAllText($F.Publico, $texto + "`n", $Utf8)
  $pub = Ler-Publico
  $insert = ($saida | Where-Object { $_ -match '^(insert into|values)' }) -join "`n"
  [IO.File]::WriteAllText($F.Insert, $insert + "`n", $Utf8)
  foreach ($par in @(@('M1_chave_publica_conferir_antes.sql', $F.Antes), @('M1_chave_publica_conferir_depois.sql', $F.Depois))) {
    $sql = [IO.File]::ReadAllText((Join-Path $Aqui $par[0]), $Utf8)
    $sql = $sql.Replace('COLE_O_KID', $Kid).Replace('COLE_O_MODULO_DECIMAL', $pub.Modulo).Replace('COLE_A_IMPRESSAO_DIGITAL_64_HEX', $pub.Digital)
    [IO.File]::WriteAllText($par[1], $sql, $Utf8)
  }
  Write-Host ''
  Write-Host "kid                 : $Kid"
  Write-Host "impressao digital   : $($pub.Digital)   (SHA-256 do SPKI; material PUBLICO)"
  Write-Host "chave privada       : $KeyFile   (NAO abra, NAO cole em lugar nenhum; guarde copia no cofre de senhas)"
  Write-Host "arquivos publicos   : $Dir  (.publico.txt, .conferir_antes.sql, .cadastrar.sql, .conferir_depois.sql)"
  if (-not $SemBanco) { Write-Host ''; Etapa-ConferirAntes | Out-Null }
}

function Etapa-ConferirAntes {
  $r = Invoke-SqlLeitura $F.Antes
  $j = $r.conferencia_antes | ConvertFrom-Json
  Write-Host "ANTES (somente leitura): pode_cadastrar=$($j.pode_cadastrar) | digital confere=$($j.impressao_digital_confere) | RSA-2048/e65537=$($j.rsa_2048_e65537) | kid valido=$($j.kid_valido) | kid ja existe=$($j.kid_ja_existe)"
  if (-not $j.pode_cadastrar) { Write-Warning 'NAO cadastre: a conferencia ANTES nao passou.' }
  return [bool]$j.pode_cadastrar
}

function Etapa-ConferirDepois {
  $r = Invoke-SqlLeitura $F.Depois
  $j = $r.conferencia_depois | ConvertFrom-Json
  Write-Host "DEPOIS (somente leitura): cadastrada=$($j.cadastrada) | confere=$($j.confere) | rsa_2048=$($j.rsa_2048) | expoente=$($j.expoente) | ativa=$($j.ativa) | chaves ativas=$($j.total_de_chaves_ativas)"
  $okBanco = $j.cadastrada -and $j.confere -and $j.rsa_2048 -and ($j.expoente -eq '65537') -and $j.ativa
  if (-not $okBanco) { Write-Warning 'A conferencia DEPOIS nao passou.'; return $false }
  if (-not (Test-Path $KeyFile)) { throw "chave privada ausente ($KeyFile): nao da para testar a assinatura" }
  $h = & node $Helper verificar $KeyFile $j.modulo_decimal $j.expoente $Kid $F.TesteDb
  $hj = ($h -join "`n") | ConvertFrom-Json
  Write-Host "TESTE DE ASSINATURA: privada corresponde a publica do banco=$($hj.chave_privada_corresponde_a_publica_do_banco) | assinatura verificada com a publica do banco=$($hj.assinatura_verificada_com_a_publica_do_banco) | mensagem alterada recusada=$($hj.mensagem_alterada_recusada)"
  if (-not $hj.ok) { Write-Warning 'O teste de assinatura FALHOU.'; return $false }
  Write-Host "Opcional (verificador SQL do proprio banco): rode no SQL Editor o SELECT de $($F.TesteDb) -> ok_esperado='OK', adulterada_esperado='ASSINATURA_INVALIDA'."
  return $true
}

function Confirmar-Kid([string]$Acao) {
  $digitado = Read-Host "Para $Acao em PRODUCAO ($Ref) digite exatamente o kid [$Kid]"
  if ($digitado -ne $Kid) { throw 'confirmacao diferente do kid: nada foi alterado.' }
}

function Etapa-Cadastrar {
  if ($SemBanco) { throw 'Cadastrar nao funciona com -SemBanco' }
  if (-not (Test-Path $F.Insert)) { throw "falta $($F.Insert); rode -Etapa Gerar" }
  if (-not (Etapa-ConferirAntes)) { throw 'conferencia ANTES nao passou: nada foi alterado.' }
  $pub = Ler-Publico
  Write-Host ''
  Write-Host "ESCRITA em producao: 1 INSERT em private.inventario_chaves_assinatura (kid=$Kid, impressao digital $($pub.Digital)). A linha e IMUTAVEL (so pode ser revogada)."
  Confirmar-Kid 'cadastrar a chave PUBLICA'
  $cli = Resolve-Cli
  & $cli db query "--remote=$Ref" -f $F.Insert
  if ($LASTEXITCODE -ne 0) { throw "o INSERT falhou (codigo $LASTEXITCODE); rode -Etapa ConferirDepois para ver o estado." }
  Write-Host ''
  if (-not (Etapa-ConferirDepois)) { throw 'cadastro feito, mas a conferencia DEPOIS nao passou: pare e me envie a saida.' }
}

function Etapa-Secrets {
  if ($SemBanco) { throw 'Secrets nao funciona com -SemBanco' }
  if (-not (Etapa-ConferirDepois)) { throw 'chave nao conferida: nenhum secret foi gravado.' }
  $chave = ([IO.File]::ReadAllText($KeyFile)).Trim()
  Write-Host ''
  Write-Host "ESCRITA em producao: 2 secrets da Edge Function (INVTEC_ASSINATURA_CHAVE_PKCS8 = conteudo do arquivo da chave privada; INVTEC_ASSINATURA_KID = $Kid). Nenhum valor sera exibido."
  Confirmar-Kid 'gravar os secrets da Edge Function'
  [IO.File]::WriteAllText($F.Env, "INVTEC_ASSINATURA_CHAVE_PKCS8=$chave`nINVTEC_ASSINATURA_KID=$Kid`n", $Utf8)
  try {
    $cli = Resolve-Cli
    & $cli secrets set "--remote=$Ref" --env-file $F.Env
    if ($LASTEXITCODE -ne 0) { throw "supabase secrets set falhou (codigo $LASTEXITCODE)" }
  } finally { Apagar-Seguro $F.Env }
  Write-Host 'Arquivo temporario de secrets apagado (sobrescrito e removido).'
  # conferencia: a CLI lista o DIGEST (SHA-256) do valor, nunca o valor
  $r = Invoke-CliCaptura @('secrets', 'list', "--remote=$Ref", '-o', 'json')
  if ($r.Code -ne 0) { throw "nao consegui listar os secrets: $($r.Err)" }
  $lista = @(ConvertFrom-CliJson $r.Out 'secrets')
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $dig = { param($s) ([BitConverter]::ToString($sha.ComputeHash($Utf8.GetBytes($s))) -replace '-', '').ToLower() }
  foreach ($par in @(@('INVTEC_ASSINATURA_CHAVE_PKCS8', $chave), @('INVTEC_ASSINATURA_KID', $Kid))) {
    $s = $lista | Where-Object { $_.name -eq $par[0] }
    if (-not $s) { Write-Warning "$($par[0]): NAO aparece na lista de secrets"; continue }
    $confere = ($s.value -eq (& $dig $par[1]))
    Write-Host "$($par[0]): presente | atualizado em $($s.updated_at) | digest confere com o valor enviado: $confere"
  }
  Write-Host ''
  Write-Host 'Proximo: NAO apague a chave privada local ate guardar uma copia no cofre de senhas (o Supabase nao devolve o valor do secret).'
}

switch ($Etapa) {
  'Gerar'          { Etapa-Gerar }
  'ConferirAntes'  { Etapa-ConferirAntes | Out-Null }
  'Cadastrar'      { Etapa-Cadastrar }
  'ConferirDepois' { Etapa-ConferirDepois | Out-Null }
  'Secrets'        { Etapa-Secrets }
}
