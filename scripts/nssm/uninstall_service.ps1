<#
.SYNOPSIS
    Arrete et supprime proprement le service Windows ApotechSyncService via NSSM
    sans supprimer la configuration ni les logs dans C:\Apotech\data.
#>
[CmdletBinding()]
param(
    [string]$ServiceName = "ApotechSyncService",
    [string]$NssmPath = "nssm.exe"
)

$ErrorActionPreference = "Stop"

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Ce script doit etre execute en tant qu'Administrateur."
}

$svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "[INFO] Le service '$ServiceName' n'existe pas."
    exit 0
}

$nssmCmd = Get-Command $NssmPath -ErrorAction SilentlyContinue
if ($nssmCmd) {
    if ($svc.Status -ne "Stopped") {
        & $nssmCmd.Source stop $ServiceName
        Start-Sleep -Seconds 2
    }
    & $nssmCmd.Source remove $ServiceName confirm
} else {
    if ($svc.Status -ne "Stopped") {
        Stop-Service -Name $ServiceName -Force
    }
    sc.exe delete $ServiceName | Out-Null
}

Write-Host "[OK] Service '$ServiceName' supprime. Les donnees/logs dans C:\Apotech\data ont ete conserves." -ForegroundColor Green
