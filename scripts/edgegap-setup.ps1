# Sets up the Edgegap side of Fish Game through the Edgegap API:
#   registry (idempotent) -> short-lived credentials -> docker push -> app (idempotent) -> app version.
# Reads EDGEGAP_API_TOKEN (keep the "token " prefix). Prints the values for nakama/.env at the end.
#
# Usage: .\scripts\edgegap-setup.ps1            (builds server/Dockerfile, pushes, creates the version)
param(
  [string]$Image = $env:IMAGE,                                   # use this local image instead of building server/Dockerfile
  [string]$App = $(if ($env:EDGEGAP_APP) { $env:EDGEGAP_APP } else { 'fishgame-godot' }),
  [string]$Version = $(if ($env:EDGEGAP_VERSION) { $env:EDGEGAP_VERSION } else { (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmm') })
)
$ErrorActionPreference = 'Stop'
if (-not $env:EDGEGAP_API_TOKEN) { throw "Set EDGEGAP_API_TOKEN (the value starts with 'token ')" }
$Api = if ($env:EDGEGAP_API_URL) { $env:EDGEGAP_API_URL } else { 'https://api.edgegap.com' }
$H = @{ Authorization = $env:EDGEGAP_API_TOKEN }
$PortName = 'gameport'
$Icon = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
Set-Location (Join-Path $PSScriptRoot '..')

function Call($Method, $Path, $Body) {
  $p = @{ Method = $Method; Uri = "$Api$Path"; Headers = $H }
  if ($Body) { $p.Body = ($Body | ConvertTo-Json -Depth 6); $p.ContentType = 'application/json' }
  Invoke-RestMethod @p
}

$reg = Call POST '/v3/container-registry' $null
Write-Host "Registry: $($reg.registry_host)/$($reg.project)"

try { Call POST '/v1/app' @{ name = $App; is_active = $true; image = $Icon } | Out-Null }
catch { if ($_.Exception.Response.StatusCode.value__ -ne 409) { throw } }
Write-Host "App: $App"

if (-not $Image) {
  $Image = "fishgame-server:$Version"
  docker build --platform linux/amd64 -f server/Dockerfile -t $Image .
  if ($LASTEXITCODE) { throw 'docker build failed' }
}

$cred = Call POST '/v3/container-registry/short-lived-credentials' @{ label = 'fishgame-setup' }
try {
  $remote = "$($reg.registry_host)/$($reg.project)/${App}:$Version"
  docker tag $Image $remote; if ($LASTEXITCODE) { throw 'docker tag failed' }
  # A fresh credential can be refused on the first try, so retry.
  $ok = $false
  foreach ($i in 1..4) {
    $cred.secret | docker login $reg.registry_host --username $cred.username --password-stdin | Out-Null
    if ($LASTEXITCODE -eq 0) { docker push $remote; if ($LASTEXITCODE -eq 0) { $ok = $true; break } }
    Write-Warning "Push attempt $i failed, retrying..."; Start-Sleep 5
  }
  if (-not $ok) { throw 'docker push failed' }
} finally {
  try { Call DELETE "/v3/container-registry/short-lived-credentials/$($cred.id)" $null | Out-Null } catch {}
  docker logout $reg.registry_host | Out-Null
}

# 0.5 vCPU, 512 MB, UDP 7777 named gameport, 30 minutes max
Call POST "/v1/app/$App/version" @{
  name = $Version; is_active = $true; docker_repository = $reg.registry_host; registry_profile = 'Edgegap'
  docker_image = "$($reg.project)/$App"; docker_tag = $Version; req_cpu = 512; req_memory = 512; req_video = 0; max_duration = 30
  ports = @(@{ port = 7777; protocol = 'UDP'; to_check = $false; tls_upgrade = $false; name = $PortName })
} | Out-Null
Write-Host "Version: $Version"

Write-Host "`nPut these in nakama/.env:"
Write-Host "  EDGEGAP_APPLICATION=$App"
Write-Host "  INITIAL_EDGEGAP_VERSION=$Version"
Write-Host "  EDGEGAP_PORT_NAME=$PortName"
Write-Host 'EDGEGAP_API_TOKEN stays in your environment (and in nakama/.env, which is not committed).'
