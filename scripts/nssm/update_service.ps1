<#
.SYNOPSIS
    Met a jour les binaires kapsul_workflow (--onedir) sans perte de configuration ni logs,
    avec sauvegarde automatique, verification --check et rollback en cas d'echec.
.EXAMPLE
    .\update_service.ps1 -SourceDir "E:\Kit_Kapsul_v2\kapsul_workflow"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SourceDir,
    [string]$ServiceName = "KapsulSync",
    [string]$TargetDir = "C:\Program Files\Kapsul Borne\kapsul_workflow",
    [string]$DataDir = "C:\ProgramData\KapsulSync",
    [string]$NssmPath = "nssm.exe",
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Ce script doit etre execute en tant qu'Administrateur."
}

$resolvedSource = (Resolve-Path $SourceDir).Path
$sourceExe = Join-Path $resolvedSource "kapsul_workflow.exe"
if (-not (Test-Path $sourceExe)) {
    throw "kapsul_workflow.exe introuvable dans '$resolvedSource'."
}

$nssmCmd = Get-Command $NssmPath -ErrorAction SilentlyContinue
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$backupDir = "${TargetDir}_backup_${timestamp}"

# 1. Arret propre du service Windows
$svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -ne "Stopped") {
    Write-Host "[1/5] Arret propre du service '$ServiceName'..." -ForegroundColor Cyan
    if ($nssmCmd) {
        & $nssmCmd.Source stop $ServiceName | Out-Null
    } else {
        Stop-Service -Name $ServiceName -Force
    }
    Start-Sleep -Seconds 3
}

# 2. Sauvegarde de l'ancienne version des binaires (ProgramData jamais touche !)
if (Test-Path $TargetDir) {
    Write-Host "[2/5] Sauvegarde des binaires actuels vers '$backupDir'..." -ForegroundColor Cyan
    Move-Item -Path $TargetDir -Destination $backupDir
}

try {
    # 3. Deploiement des nouveaux binaires (--onedir)
    Write-Host "[3/5] Copie de la nouvelle version vers '$TargetDir'..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null
    Copy-Item -Path (Join-Path $resolvedSource "*") -Destination $TargetDir -Recurse -Force

    # 4. Controle prealable lecture seule (--check)
    $newExe = Join-Path $TargetDir "kapsul_workflow.exe"
    Write-Host "[4/5] Verification pre-demarrage (--check --data-dir `"$DataDir`")..." -ForegroundColor Cyan
    & $newExe --check --data-dir $DataDir
    if ($LASTEXITCODE -ne 0 -and -not $Force) {
        throw "Le diagnostic --check a echoue (code $LASTEXITCODE). Rollback automatique declenche."
    }

    # 5. Redemarrage du service
    Write-Host "[5/5] Redemarrage du service '$ServiceName'..." -ForegroundColor Cyan
    if ($svc) {
        if ($nssmCmd) {
            & $nssmCmd.Source start $ServiceName | Out-Null
        } else {
            Start-Service -Name $ServiceName
        }
        Start-Sleep -Seconds 2
        $status = (Get-Service -Name $ServiceName).Status
        if ($status -ne "Running") {
            throw "Le service '$ServiceName' n'est pas en etat Running apres redemarrage (etat=$status)."
        }
    }

    Write-Host "[OK] Mise a jour reussie ! Configuration conservee dans '$DataDir'." -ForegroundColor Green
    Write-Host "     Sauvegarde precedente disponible dans '$backupDir'."
} catch {
    Write-Error "[FAIL] $_"
    Write-Warning "Restauration automatique de la version precedente..."
    if (Test-Path $TargetDir) {
        Remove-Item -Path $TargetDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $backupDir) {
        Move-Item -Path $backupDir -Destination $TargetDir
    }
    if ($svc) {
        if ($nssmCmd) {
            & $nssmCmd.Source start $ServiceName | Out-Null
        } else {
            Start-Service -Name $ServiceName -ErrorAction SilentlyContinue
        }
    }
    exit 1
}
