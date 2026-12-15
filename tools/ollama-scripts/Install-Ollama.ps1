#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Installs standalone Ollama as a Windows service (runs at boot, no login needed).

.DESCRIPTION
  Creates this layout:
    C:\ollama\versions\<x.y.z>\   one folder per release
    C:\ollama\current             junction -> active version (the service runs this)
    C:\ollama\models              OLLAMA_MODELS
    C:\ollama\logs                service logs (rotated by NSSM at service start)
    C:\ollama\Update-Ollama.ps1   copied here if found next to this script

  Safe to run again: it reuses what already exists and reapplies the settings.

.PARAMETER LanSubnet
  Subnet(s) allowed through the firewall to port 11434, e.g. 192.168.8.0/24 (the homelab LAN, so Mealie on lxc-tools can reach it).

.PARAMETER Models
  Models to pull after install, e.g. -Models qwen3-vl:8b-instruct,nomic-embed-text

.PARAMETER KeepAlive
  How long a model stays in VRAM after the last request (default 5m).

.PARAMETER DisableSleep
  Set AC sleep/hibernate timeouts to never.

.PARAMETER ScheduleUpdates
  Register a weekly scheduled task (Sunday 04:00, SYSTEM) running Update-Ollama.ps1.

.EXAMPLE
  .\Install-Ollama.ps1 -LanSubnet 192.168.8.0/24 -Models qwen3-vl:8b-instruct -DisableSleep -ScheduleUpdates
#>
param(
    [Parameter(Mandatory)][string[]]$LanSubnet,
    [string[]]$Models = @(),
    [string]$KeepAlive = '5m',
    [switch]$DisableSleep,
    [switch]$ScheduleUpdates
)

$ErrorActionPreference = 'Stop'
$root     = 'C:\ollama'
$versions = Join-Path $root 'versions'
$current  = Join-Path $root 'current'
$modelDir = Join-Path $root 'models'
$logDir   = Join-Path $root 'logs'
$service  = 'Ollama'
$port     = 11434
$api      = "http://localhost:$port"

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

# Native exes don't honour $ErrorActionPreference: check the exit code ourselves.
function Invoke-Nssm {
    $out = & $nssm @args 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "nssm $($args -join ' ') failed (exit $LASTEXITCODE): $($out -replace '\0', '')"
    }
}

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

# --- Pre-flight -------------------------------------------------------------
Step 'Checking for other Ollama instances'
$svcExists = [bool](Get-Service $service -ErrorAction SilentlyContinue)
$listener  = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
if ($listener -and -not $svcExists) {
    $proc = Get-Process -Id $listener[0].OwningProcess -ErrorAction SilentlyContinue
    throw "Port $port is already used by '$($proc.Path)'. Quit the Ollama tray app and remove it from startup (or uninstall it) first."
}
$trayStartup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Ollama.lnk'
if (Test-Path $trayStartup) {
    Write-Warning "Tray app autostart found ($trayStartup). Removing it so it won't fight the service at login."
    Remove-Item $trayStartup
}

# --- NSSM -------------------------------------------------------------------
Step 'Ensuring NSSM is installed'
$nssm = (Get-Command nssm.exe -ErrorAction SilentlyContinue).Source
if (-not $nssm) {
    winget install --id NSSM.NSSM -e --accept-source-agreements --accept-package-agreements | Out-Host
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
                [Environment]::GetEnvironmentVariable('Path', 'User') + ';' +
                (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links')
    $nssm = (Get-Command nssm.exe -ErrorAction SilentlyContinue).Source
}
if (-not $nssm) { throw 'nssm.exe not found after install. Install NSSM manually and re-run.' }
# Copy the real binary, not a launcher: winget's Links entry is a symlink, and
# Chocolatey's bin\nssm.exe is a shim that finds ..\lib\NSSM\tools\nssm.exe by relative path.
$item = Get-Item $nssm
if ($item.LinkType -and $item.Target) {
    $nssm = [IO.Path]::GetFullPath([IO.Path]::Combine($item.DirectoryName, @($item.Target)[0]))
}
$chocoRoot = if ($env:ChocolateyInstall) { $env:ChocolateyInstall } else { 'C:\ProgramData\chocolatey' }
$chocoNssm = Join-Path $chocoRoot 'lib\NSSM\tools\nssm.exe'
if ($nssm -like (Join-Path $chocoRoot 'bin\*') -and (Test-Path $chocoNssm)) { $nssm = $chocoNssm }
# Keep a copy next to Ollama so the service never depends on a per-user winget path.
$nssmLocal = Join-Path $root 'nssm.exe'
New-Item -ItemType Directory -Force -Path $root | Out-Null
# The running service locks nssm.exe (it is the service wrapper): only replace it
# when it differs, and stop the service first. The service step restarts it.
if ((Resolve-Path $nssm).Path -ne $nssmLocal) {
    $same = (Test-Path $nssmLocal) -and
            (Get-FileHash $nssm).Hash -eq (Get-FileHash $nssmLocal).Hash
    if (-not $same) {
        if ($svcExists) { Stop-OllamaService }
        Copy-Item $nssm $nssmLocal -Force
    }
}
$nssm = $nssmLocal

# --- Folders ----------------------------------------------------------------
Step 'Creating folders'
$versions, $modelDir, $logDir | ForEach-Object { New-Item -ItemType Directory -Force -Path $_ | Out-Null }

# --- Download Ollama --------------------------------------------------------
Step 'Fetching latest Ollama release'
$release = Invoke-RestMethod 'https://api.github.com/repos/ollama/ollama/releases/latest' `
    -Headers @{ 'User-Agent' = 'Install-Ollama' }
$latest = $release.tag_name.TrimStart('v')
$target = Join-Path $versions $latest
if (Test-Path (Join-Path $target 'ollama.exe')) {
    Write-Host "Version $latest already present."
} else {
    $asset = $release.assets | Where-Object name -eq 'ollama-windows-amd64.zip'
    if (-not $asset) { throw 'ollama-windows-amd64.zip not found in the latest release.' }
    $zip = Join-Path $env:TEMP "ollama-$latest.zip"
    Write-Host "Downloading $latest ($([math]::Round($asset.size / 1MB)) MB)"
    Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
    Expand-Archive $zip -DestinationPath $target -Force
    Remove-Item $zip
}

# --- Service ----------------------------------------------------------------
Step 'Configuring the service'
if ($svcExists) { Stop-OllamaService }
if (Test-Path $current) { (Get-Item $current).Delete() }   # junction only
New-Item -ItemType Junction -Path $current -Target $target | Out-Null

if (-not (Test-Path (Join-Path $current 'ollama.exe'))) { throw "ollama.exe not found in $target" }
if (-not $svcExists) { Invoke-Nssm install $service (Join-Path $current 'ollama.exe') serve }
Invoke-Nssm set $service Application (Join-Path $current 'ollama.exe')
Invoke-Nssm set $service AppParameters serve
Invoke-Nssm set $service AppDirectory $current
Invoke-Nssm set $service DisplayName 'Ollama'
Invoke-Nssm set $service Description 'Ollama LLM server (standalone, managed by Install/Update-Ollama.ps1)'
Invoke-Nssm set $service Start SERVICE_AUTO_START
Invoke-Nssm set $service AppEnvironmentExtra `
    "OLLAMA_HOST=0.0.0.0:$port" `
    "OLLAMA_MODELS=$modelDir" `
    "OLLAMA_KEEP_ALIVE=$KeepAlive"
Invoke-Nssm set $service AppStdout (Join-Path $logDir 'ollama.log')
Invoke-Nssm set $service AppStderr (Join-Path $logDir 'ollama.log')
Invoke-Nssm set $service AppRotateFiles 1
# Online rotation makes nssm hang in STOP_PENDING after it kills ollama.exe
# (seen with 2.24-101). Rotate at service start only.
Invoke-Nssm set $service AppRotateOnline 0
Invoke-Nssm set $service AppStopMethodSkip 0
Invoke-Nssm set $service AppRotateBytes 10485760
Invoke-Nssm set $service AppExit Default Restart
Invoke-Nssm set $service AppRestartDelay 5000

Start-Service $service

# --- PATH -------------------------------------------------------------------
# Put the CLI on the machine PATH so every user can run `ollama`. The junction
# keeps this entry valid across updates.
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
if (($machinePath -split ';' | ForEach-Object { $_.TrimEnd('\') }) -notcontains $current) {
    Step "Adding $current to the machine PATH"
    [Environment]::SetEnvironmentVariable('Path', $machinePath.TrimEnd(';') + ";$current", 'Machine')
}

# --- Firewall ---------------------------------------------------------------
Step "Allowing TCP $port from $($LanSubnet -join ', ')"
Get-NetFirewallRule -DisplayName 'Ollama LAN' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName 'Ollama LAN' -Direction Inbound -Protocol TCP `
    -LocalPort $port -RemoteAddress $LanSubnet -Action Allow -Profile Any | Out-Null

# --- Power ------------------------------------------------------------------
if ($DisableSleep) {
    Step 'Disabling sleep/hibernate on AC power'
    powercfg /change standby-timeout-ac 0
    powercfg /change hibernate-timeout-ac 0
}

# --- Health check -----------------------------------------------------------
Step 'Waiting for Ollama to answer'
$ok = $false
foreach ($i in 1..30) {
    Start-Sleep -Seconds 2
    try { $v = (Invoke-RestMethod "$api/api/version" -TimeoutSec 5).version; $ok = $true; break } catch {}
}
if (-not $ok) { throw "Ollama did not respond on $api. Check $logDir\ollama.log" }
Write-Host "Ollama $v is running."

# --- Update script & schedule -----------------------------------------------
$updateSrc = Join-Path $PSScriptRoot 'Update-Ollama.ps1'
$updateDst = Join-Path $root 'Update-Ollama.ps1'
if (Test-Path $updateSrc) {
    if ((Resolve-Path $updateSrc).Path -ne $updateDst) { Copy-Item $updateSrc $updateDst -Force }
} elseif ($ScheduleUpdates) {
    Write-Warning 'Update-Ollama.ps1 not found next to this script; skipping the scheduled task.'
    $ScheduleUpdates = $false
}
if ($ScheduleUpdates) {
    Step 'Registering weekly update task (Sunday 04:00)'
    $a = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$updateDst`" -UpdateModels"
    $t = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At 4am
    Register-ScheduledTask -TaskName 'OllamaUpdate' -Action $a -Trigger $t `
        -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
}

# --- Models -----------------------------------------------------------------
foreach ($m in $Models) {
    Step "Pulling $m"
    & (Join-Path $current 'ollama.exe') pull $m
}

# --- GPU check --------------------------------------------------------------
Step 'Done'
$lan = (Get-NetIPAddress -AddressFamily IPv4 |
        Where-Object { $_.PrefixOrigin -in 'Dhcp', 'Manual' -and $_.IPAddress -notlike '169.254*' } |
        Select-Object -First 1).IPAddress
Write-Host "API:    http://${lan}:$port"
Write-Host "Logs:   $logDir\ollama.log"
Write-Host "Models: $modelDir"
if (Select-String -Path (Join-Path $logDir 'ollama.log') -Pattern 'library=cuda' -Quiet) {
    Write-Host 'GPU:    CUDA detected' -ForegroundColor Green
} else {
    Write-Warning "No CUDA line found in the log yet. Check '$logDir\ollama.log' for 'inference compute' after the first request."
}
