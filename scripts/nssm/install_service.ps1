<#
.SYNOPSIS
    Installe et configure le service Windows ApotechSyncService via NSSM.
.DESCRIPTION
    - Deploie le dossier de donnees dans C:\Apotech\data (modifiable via -DataDir)
    - Redirige stdout/stderr NSSM vers nssm_stdout.log / nssm_stderr.log (AUCUN conflit avec apotech_sync.log)
    - Configure l'encodage UTF-8 (PYTHONUTF8=1), l'arret propre (SIGINT/Ctrl-C) et le redemarrage automatique
    - Permet de specifier un compte Windows dedie (-ServiceAccount) pour Windows Auth SQL Server
.EXAMPLE
    .\install_service.ps1 -AppExe "C:\Apotech\apotech_sync\apotech_sync.exe"
.EXAMPLE
    .\install_service.ps1 -AppExe "C:\Apotech\apotech_sync\apotech_sync.exe" -ServiceAccount ".\svc_apotech"
#>
[CmdletBinding()]
param(
    [string]$ServiceName = "ApotechSyncService",
    [string]$AppExe = "",
    [string]$DataDir = "C:\Apotech\data",
    [string]$NssmPath = "nssm.exe",
    [string]$ServiceAccount = "",
    [switch]$ReadOnly,
    [switch]$SkipCheck
)

$ErrorActionPreference = "Stop"

# Verification privileges Administrateur
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Ce script doit etre execute en tant qu'Administrateur (PowerShell eleve)."
}

# Resolution automatique de l'executable si non fourni
if (-not $AppExe) {
    $candidates = @(
        "C:\Apotech\apotech_sync\apotech_sync.exe",
        (Join-Path $PSScriptRoot "..\..\apotech_sync\apotech_sync.exe"),
        (Join-Path $PSScriptRoot "..\..\dist\apotech_sync\apotech_sync.exe"),
        (Join-Path $PSScriptRoot "..\..\kapsul_workflow\kapsul_workflow.exe")
    )
    foreach ($cand in $candidates) {
        if (Test-Path $cand) {
            $AppExe = (Resolve-Path $cand).Path
            break
        }
    }
}

if (-not $AppExe -or -not (Test-Path $AppExe)) {
    throw "Executable apotech_sync.exe introuvable. Passez -AppExe 'C:\Apotech\apotech_sync\apotech_sync.exe'."
}

$AppDir = Split-Path -Parent $AppExe
$LogsDir = Join-Path $DataDir "logs"

# Verification de NSSM
$nssmCmd = Get-Command $NssmPath -ErrorAction SilentlyContinue
if (-not $nssmCmd) {
    throw "nssm.exe introuvable ('$NssmPath'). Placez nssm.exe dans le PATH ou passez -NssmPath."
}
$Nssm = $nssmCmd.Source

# Creation des dossiers de donnees/logs
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
New-Item -ItemType Directory -Force -Path $LogsDir | Out-Null

$configFile = Join-Path $DataDir "apotech_config.json"
$legacyConfigFile = Join-Path $DataDir "kapsul_config.json"
$hasConfig = (Test-Path $configFile) -or (Test-Path $legacyConfigFile)
if (-not $hasConfig) {
    Write-Warning "Fichier $configFile introuvable. Copiez apotech_config.example.json ou lancez :"
    Write-Warning "  `"$AppExe`" --configure --data-dir `"$DataDir`""
}

# Diagnostic prealable en lecture seule
if (-not $SkipCheck -and $hasConfig) {
    Write-Host "[1/4] Execution du diagnostic prealable (--check)..." -ForegroundColor Cyan
    & $AppExe --check --data-dir $DataDir
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Le diagnostic --check a remonte une erreur (code $LASTEXITCODE)."
        Write-Warning "Si le service utilise un compte Windows different (-ServiceAccount), verifiez a nouveau apres installation."
    }
}

# Arret / suppression propre si le service existe deja
$existing = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "[2/4] Service '$ServiceName' deja present : arret et mise a jour..." -ForegroundColor Yellow
    if ($existing.Status -ne "Stopped") {
        & $Nssm stop $ServiceName | Out-Null
        Start-Sleep -Seconds 2
    }
    & $Nssm remove $ServiceName confirm | Out-Null
}

Write-Host "[3/4] Installation et configuration du service '$ServiceName' via NSSM..." -ForegroundColor Cyan
$appParams = "--data-dir `"$DataDir`""
if ($ReadOnly) {
    $appParams = "$appParams --read-only"
}

& $Nssm install $ServiceName $AppExe $appParams
& $Nssm set $ServiceName DisplayName "Apotech Sync Service (XpertPharm <-> Cloud)"
& $Nssm set $ServiceName Description "Synchronisation temps reel catalogue, stocks/prix et commandes entre XpertPharm 5 et Apotech Cloud."
& $Nssm set $ServiceName AppDirectory $AppDir
& $Nssm set $ServiceName Start SERVICE_AUTO_START

# Encodage UTF-8 force pour eviter cp1252 sous Windows
& $Nssm set $ServiceName AppEnvironmentExtra "PYTHONUTF8=1" "PYTHONIOENCODING=utf-8"

# Logs NSSM strictement separes de apotech_sync.log (evite WinError 32 lors de la rotation)
$nssmStdout = Join-Path $LogsDir "nssm_stdout.log"
$nssmStderr = Join-Path $LogsDir "nssm_stderr.log"
& $Nssm set $ServiceName AppStdout $nssmStdout
& $Nssm set $ServiceName AppStderr $nssmStderr
& $Nssm set $ServiceName AppStdoutCreationDisposition 4
& $Nssm set $ServiceName AppStderrCreationDisposition 4
& $Nssm set $ServiceName AppRotateFiles 1
& $Nssm set $ServiceName AppRotateOnline 1
& $Nssm set $ServiceName AppRotateBytes 5242880

# Politique de redemarrage resiliente (anti-boucle folle)
& $Nssm set $ServiceName AppExit Default Restart
& $Nssm set $ServiceName AppRestartDelay 5000
& $Nssm set $ServiceName AppThrottle 10000

# Arret propre (laisse 15s au handler SIGINT/CTRL_C pour fermer SQL + Firestore + heartbeat offline)
& $Nssm set $ServiceName AppStopMethodSkip 0
& $Nssm set $ServiceName AppStopMethodConsole 15000
& $Nssm set $ServiceName AppStopMethodWindow 5000
& $Nssm set $ServiceName AppStopMethodThreads 5000

# Compte de service Windows configurable (recommande pour Windows Auth SQL Server)
if ($ServiceAccount) {
    Write-Host "Configuration du compte Windows de service : $ServiceAccount" -ForegroundColor Cyan
    $cred = Get-Credential -UserName $ServiceAccount -Message "Mot de passe du compte Windows de service pour $ServiceName"
    $plainPwd = $cred.GetNetworkCredential().Password
    & $Nssm set $ServiceName ObjectName $ServiceAccount $plainPwd
    # Octroie les droits Modify sur DataDir au compte de service
    icacls $DataDir /grant "${ServiceAccount}:(OI)(CI)M" /T /Q | Out-Null
}

Write-Host "[4/4] Demarrage du service '$ServiceName'..." -ForegroundColor Cyan
& $Nssm start $ServiceName
Start-Sleep -Seconds 2
Get-Service -Name $ServiceName | Format-Table Name, Status, StartType -AutoSize

Write-Host "[OK] Service '$ServiceName' installe." -ForegroundColor Green
Write-Host "     Logs applicatifs : $(Join-Path $LogsDir 'apotech_sync.log')"
Write-Host "     Logs NSSM        : $nssmStdout / $nssmStderr"
