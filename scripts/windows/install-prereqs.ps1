<#
.SYNOPSIS
  Windows prerequisites for the ROSA lab: installs only what is missing.

.DESCRIPTION
  Ansible cannot run as a control node on native Windows. The lab therefore
  runs inside WSL2 (Ubuntu), where the Bash scripts, Ansible, jq, Terraform,
  aws, rosa and oc are installed by scripts/install-prereqs.sh.

  This script:
    1. installs jq natively with winget (handy in PowerShell), if missing;
    2. enables WSL2 and installs Ubuntu, if missing (a reboot may be needed);
    3. runs scripts/install-prereqs.sh inside Ubuntu to install Ansible, jq
       and the other lab tools, again only if they are missing.

.EXAMPLE
  # From the repository root, in PowerShell (as Administrator the first time):
  Set-ExecutionPolicy -Scope Process Bypass
  .\scripts\windows\install-prereqs.ps1
#>
[CmdletBinding()]
param(
  [string]$Distro = "Ubuntu",
  [switch]$SkipWsl
)

$ErrorActionPreference = "Stop"

function Write-Ok($m)   { Write-Host "[ OK ] $m" -ForegroundColor Green }
function Write-Info($m) { Write-Host "[INFO] $m" -ForegroundColor Cyan }
function Write-Warn($m) { Write-Host "[WARN] $m" -ForegroundColor Yellow }

function Test-Command($name) { [bool](Get-Command $name -ErrorAction SilentlyContinue) }

function Test-Admin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---------- 1. jq on Windows ----------
if (Test-Command jq) {
  Write-Ok "jq already installed: $(jq --version)"
} elseif (Test-Command winget) {
  Write-Info "Installing jq with winget"
  winget install --id jqlang.jq --exact --silent --accept-source-agreements --accept-package-agreements
  Write-Ok "jq installed (open a new terminal to refresh PATH)"
} elseif (Test-Command choco) {
  Write-Info "Installing jq with Chocolatey"
  choco install jq -y
  Write-Ok "jq installed"
} else {
  Write-Warn "Neither winget nor choco found: install jq from https://jqlang.org/download/"
}

if ($SkipWsl) { Write-Info "SkipWsl set: stopping here"; exit 0 }

# ---------- 2. WSL2 + Ubuntu ----------
$wslReady = $false
if (Test-Command wsl) {
  $distros = (wsl --list --quiet 2>$null) -replace "`0", "" | Where-Object { $_ -and $_.Trim() }
  if ($distros -contains $Distro) { $wslReady = $true }
}

if ($wslReady) {
  Write-Ok "WSL distribution '$Distro' already installed"
} else {
  if (-not (Test-Admin)) {
    throw "WSL or '$Distro' is missing: run this script once in an elevated PowerShell (Run as Administrator)."
  }
  Write-Info "Installing WSL2 with '$Distro'"
  wsl --install -d $Distro
  Write-Warn "If Windows asks for a reboot: reboot, open '$Distro' once to create your Linux user, then run this script again."
  exit 0
}

wsl --set-default-version 2 | Out-Null

# ---------- 3. Lab tools inside WSL ----------
$repoWin = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$repoWsl = (wsl -d $Distro wslpath -a ($repoWin -replace '\\', '/')).Trim()
Write-Info "Running scripts/install-prereqs.sh inside $Distro ($repoWsl)"
wsl -d $Distro -- bash -lc "cd '$repoWsl' && bash scripts/install-prereqs.sh"
if ($LASTEXITCODE -ne 0) { throw "install-prereqs.sh failed inside WSL" }

Write-Ok "Prerequisites ready. Run the lab from WSL:"
Write-Host "    wsl -d $Distro"
Write-Host "    cd '$repoWsl'"
Write-Host "    ./scripts/00-check-prereqs.sh"
