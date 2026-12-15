# Ollama on MorindinWays (Windows service)

Standalone Ollama running as a Windows service (via NSSM) on the gaming PC, so it is available at boot without anyone logging in.

| Path | Purpose |
|---|---|
| `C:\ollama\versions\<x.y.z>\` | One folder per release |
| `C:\ollama\current` | Junction → active version (the service runs this); on the machine `PATH` |
| `C:\ollama\models` | `OLLAMA_MODELS` |
| `C:\ollama\logs\ollama.log` | Service log (rotated past 10 MB, at service start) |

## Install

From an elevated PowerShell, in this folder:

```powershell
.\Install-Ollama.ps1 -LanSubnet 192.168.8.0/24 -Models qwen3-vl:8b-instruct -DisableSleep -ScheduleUpdates
```

Quit and uninstall the Ollama tray app first if it's installed. Running the script again is safe.
NSSM from winget or Chocolatey both work: the script copies the real `nssm.exe` (not the shim) to `C:\ollama`.

## Update

```powershell
C:\ollama\Update-Ollama.ps1               # latest Ollama, rolls back if the health check fails
C:\ollama\Update-Ollama.ps1 -UpdateModels # also re-pull installed models
```

`-ScheduleUpdates` registers the `OllamaUpdate` task (Sundays 04:00, SYSTEM).

If the service is already on the latest version but not answering, the update script restarts it instead. Both scripts kill the service's process tree if a stop hangs for more than 30 s.

## Rollback

```powershell
Stop-Service Ollama
(Get-Item C:\ollama\current).Delete()
New-Item -ItemType Junction -Path C:\ollama\current -Target C:\ollama\versions\<previous>
Start-Service Ollama
```

## Day to day

```powershell
nssm stop Ollama    # free the GPU for gaming
nssm start Ollama
Get-Content C:\ollama\logs\ollama.log -Tail 50 -Wait
ollama run qwen3-vl:8b-instruct   # any user, new terminal; the CLI talks to the service
```

Never run `ollama serve` or the tray app as a user: they fight the service for port 11434.

Clients (Mealie, Home Assistant): `http://<pc-ip>:11434`. There is no login, so keep it on the LAN or behind Traefik + Pocket ID.
