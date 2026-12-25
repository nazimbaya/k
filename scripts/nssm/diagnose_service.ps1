<#
.SYNOPSIS
    Diagnostique rapidement le service ApotechSyncService sur un poste officine sans SSMS ni sqlcmd.
#>
[CmdletBinding()]
param(
    [string]$ServiceName = "ApotechSyncService",
    [string]$AppExe = "",
    [string]$DataDir = "C:\Apotech\data",
    [int]$TailLines = 30
)

$ErrorActionPreference = "Continue"

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " DIAGNOSTIC SERVICE APOTECH SYNC ($ServiceName)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

# 1. Etat du service Windows & compte d'execution
$svc = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'" -ErrorAction SilentlyContinue
if ($svc) {
    Write-Host "[SERVICE] Nom=$($svc.Name) | Etat=$($svc.State) | Demarrage=$($svc.StartMode) | Compte=$($svc.StartName)"
    Write-Host "[SERVICE] Commande=$($svc.PathName)"
} else {
    Write-Warning "[SERVICE] Service Windows '$ServiceName' non trouve."
}

# 2. Instances SQL Server detectees localement (sans SSMS ni sqlcmd)
Write-Host "`n[SQL] Services SQL Server locaux :" -ForegroundColor Cyan
Get-Service -Name "*SQL*" -ErrorAction SilentlyContinue | Format-Table Name, DisplayName, Status -AutoSize

# 3. Diagnostic applicatif --check (lecture seule)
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

if ($AppExe -and (Test-Path $AppExe)) {
    Write-Host "`n[CHECK] Execution de apotech_sync.exe --check --data-dir `"$DataDir`"..." -ForegroundColor Cyan
    & $AppExe --check --data-dir $DataDir
} else {
    Write-Warning "apotech_sync.exe introuvable. Passez -AppExe."
}

# 4. Dernieres lignes des logs
$appLog = Join-Path $DataDir "logs\apotech_sync.log"
if (-not (Test-Path $appLog)) {
    $legacyLog = Join-Path $DataDir "logs\kapsul_service.log"
    if (Test-Path $legacyLog) { $appLog = $legacyLog }
}
$errLog = Join-Path $DataDir "logs\nssm_stderr.log"

if (Test-Path $appLog) {
    Write-Host "`n[LOG] Dernieres $TailLines lignes de $appLog :" -ForegroundColor Cyan
    Get-Content -Path $appLog -Tail $TailLines -Encoding UTF8
} else {
    Write-Warning "Fichier log applicatif introuvable : $appLog"
}

if ((Test-Path $errLog) -and ((Get-Item $errLog).Length -gt 0)) {
    Write-Host "`n[NSSM STDERR] Dernieres $TailLines lignes de $errLog :" -ForegroundColor Yellow
    Get-Content -Path $errLog -Tail $TailLines -Encoding UTF8
}
