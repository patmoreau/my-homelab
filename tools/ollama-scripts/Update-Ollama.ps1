#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Updates the standalone Ollama install running as an NSSM service.

.DESCRIPTION
  Layout:
    C:\ollama\versions\<x.y.z>\   one folder per release
    C:\ollama\current             junction -> active version (NSSM points here)
    C:\ollama\models              models (OLLAMA_MODELS), never touched
    C:\ollama\logs                service logs

  Downloads the latest release, switches the junction to it, restarts the
  service, health-checks /api/version, and rolls back if the check fails.

.PARAMETER UpdateModels
  Also re-pull every installed model.

.PARAMETER Keep
  Number of old versions to keep for rollback (default 2).
#>
param(
    [switch]$UpdateModels,
    [int]$Keep = 2
)

$ErrorActionPreference = 'Stop'
$root     = 'C:\ollama'
$versions = Join-Path $root 'versions'
$current  = Join-Path $root 'current'
$service  = 'Ollama'
$api      = 'http://localhost:11434'

# Stop-Service blocks forever when the nssm wrapper hangs in STOP_PENDING.
# Wait 30s, then kill the service's process tree.
function Stop-OllamaService {
    $svc = Get-Service $service -ErrorAction SilentlyContinue
    if (-not $svc -or $svc.Status -eq 'Stopped') { return }
    try { $svc.Stop() } catch {}   # already stopping, or not accepting stop yet
    try {
        $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    } catch {
        $svcPid = (Get-CimInstance Win32_Service -Filter "Name='$service'").ProcessId
        Write-Warning "Service did not stop within 30s; killing process tree $svcPid."
        if ($svcPid) { taskkill /PID $svcPid /T /F | Out-Null }
        $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(15))
    }
}

function Get-RunningVersion {
    try { (Invoke-RestMethod "$api/api/version" -TimeoutSec 5).version } catch { $null }
}

function Wait-Healthy([string]$expected) {
    foreach ($i in 1..30) {
        Start-Sleep -Seconds 2
        $v = Get-RunningVersion
        if ($v -and (-not $expected -or $v -eq $expected)) { return $true }
    }
    return $false
}

function Switch-Version([string]$target) {
    Stop-OllamaService
    if (Test-Path $current) { (Get-Item $current).Delete() }   # removes the junction only, not its target
    New-Item -ItemType Junction -Path $current -Target $target | Out-Null
    Start-Service $service
}

# --- Check latest release --------------------------------------------------
$release = Invoke-RestMethod 'https://api.github.com/repos/ollama/ollama/releases/latest' `
    -Headers @{ 'User-Agent' = 'Update-Ollama' }
$latest = $release.tag_name.TrimStart('v')
$running = Get-RunningVersion
$active  = if (Test-Path $current) { Split-Path @((Get-Item $current).Target)[0] -Leaf } else { $null }
Write-Host "Running: $running   Active: $active   Latest: $latest"

if ($running -eq $latest) {
    Write-Host 'Already up to date.'
} elseif ($active -eq $latest) {
    # Already on the latest version but not answering: restart, don't "update".
    Write-Warning "Active version is $latest but the API is not answering; restarting the service."
    Stop-OllamaService
    Start-Service $service
    if (-not (Wait-Healthy $latest)) { throw "Ollama $latest did not come back; check C:\ollama\logs." }
    Write-Host "Ollama $latest is up."
} else {
    $asset = $release.assets | Where-Object name -eq 'ollama-windows-amd64.zip'
    if (-not $asset) { throw 'ollama-windows-amd64.zip not found in the latest release.' }

    # --- Download and extract into a versioned folder ----------------------
    $target = Join-Path $versions $latest
    if (-not (Test-Path $target)) {
        $zip = Join-Path $env:TEMP "ollama-$latest.zip"
        Write-Host "Downloading $($asset.browser_download_url)"
        Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
        Expand-Archive $zip -DestinationPath $target -Force
        Remove-Item $zip
    }

    $previous = if (Test-Path $current) { (Get-Item $current).Target } else { $null }

    # --- Switch and health-check -------------------------------------------
    Write-Host "Switching to $latest"
    Switch-Version $target

    if (Wait-Healthy $latest) {
        Write-Host "Ollama $latest is up."
    } elseif ($previous) {
        Write-Warning "Health check failed, rolling back to $previous"
        Switch-Version $previous
        if (-not (Wait-Healthy $null)) { throw 'Rollback also failed; check C:\ollama\logs.' }
        throw "Update to $latest failed; rolled back."
    } else {
        throw "Update to $latest failed and there is no previous version to roll back to."
    }

    # --- Prune old versions ------------------------------------------------
    $active = (Get-Item $current).Target
    Get-ChildItem $versions -Directory |
        Where-Object FullName -ne $active |
        Sort-Object { [version]$_.Name } -Descending |
        Select-Object -Skip $Keep |
        ForEach-Object { Write-Host "Removing old version $($_.Name)"; Remove-Item $_.FullName -Recurse -Force }
}

# --- Optionally refresh models ---------------------------------------------
if ($UpdateModels) {
    $models = (Invoke-RestMethod "$api/api/tags").models.name
    foreach ($m in $models) {
        Write-Host "Pulling $m"
        & (Join-Path $current 'ollama.exe') pull $m
    }
}
