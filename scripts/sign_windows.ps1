<#
.SYNOPSIS
    Signe un ou plusieurs binaires Windows (.exe) avec un certificat Authenticode (.pfx)
    via signtool.exe (SHA-256 + horodatage RFC 3161) et génère les fichiers .sha256.
.DESCRIPTION
    Utilisé à la fois en local (Windows) et dans GitHub Actions via les secrets :
      - WINDOWS_CERT_PFX_BASE64 : certificat .pfx encodé en Base64
      - WINDOWS_CERT_PASSWORD   : mot de passe du certificat .pfx
.EXAMPLE
    .\scripts\sign_windows.ps1 -Files @("dist\apotech_sync\apotech_sync.exe", "dist\Installation_Apotech_Kiosk.exe")
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string[]]$Files,
    [string]$PfxPath = "",
    [string]$TimestampUrl = "http://timestamp.digicert.com",
    [switch]$FailIfNoCert
)

$ErrorActionPreference = "Stop"

# Toujours générer les empreintes SHA-256 (utilisées par l'auto-updater Apotech Sync)
foreach ($f in $Files) {
    if (Test-Path $f) {
        $hash = (Get-FileHash -Path $f -Algorithm SHA256).Hash.ToLowerInvariant()
        $shaFile = "$f.sha256"
        "$hash  $(Split-Path -Leaf $f)" | Out-File -FilePath $shaFile -Encoding ascii -NoNewline
        Write-Host "[SHA256] $(Split-Path -Leaf $f) -> $hash" -ForegroundColor Cyan
    }
}

$tempPfx = ""
$certPassword = $env:WINDOWS_CERT_PASSWORD

if (-not $PfxPath -and $env:WINDOWS_CERT_PFX_BASE64) {
    $tempPfx = Join-Path $env:TEMP ("apotech_codesign_" + [guid]::NewGuid().ToString("N") + ".pfx")
    [System.IO.File]::WriteAllBytes($tempPfx, [System.Convert]::FromBase64String($env:WINDOWS_CERT_PFX_BASE64))
    $PfxPath = $tempPfx
}

if (-not $PfxPath -or -not (Test-Path $PfxPath)) {
    $msg = "Aucun certificat Authenticode configuré (WINDOWS_CERT_PFX_BASE64 / -PfxPath). Binaires non signés."
    if ($FailIfNoCert) {
        throw $msg
    }
    Write-Warning $msg
    exit 0
}

# Localisation automatique de signtool.exe dans Windows SDK
$signtool = (Get-Command signtool.exe -ErrorAction SilentlyContinue)?.Source
if (-not $signtool) {
    $sdkCandidates = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending
    if ($sdkCandidates) {
        $signtool = $sdkCandidates[0].FullName
    }
}

if (-not $signtool) {
    if ($tempPfx) { Remove-Item $tempPfx -Force -ErrorAction SilentlyContinue }
    throw "signtool.exe introuvable. Installez Windows 10/11 SDK."
}

try {
    foreach ($f in $Files) {
        if (-not (Test-Path $f)) {
            Write-Warning "Fichier introuvable (ignoré) : $f"
            continue
        }
        Write-Host "[SIGN] Signature Authenticode SHA-256 de $f..." -ForegroundColor Green
        $signArgs = @("sign", "/fd", "SHA256", "/tr", $TimestampUrl, "/td", "SHA256", "/f", $PfxPath)
        if ($certPassword) {
            $signArgs += @("/p", $certPassword)
        }
        $signArgs += $f
        & $signtool @signArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Echec signtool.exe (code $LASTEXITCODE) sur $f"
        }

        # Recalcul du SHA-256 après signature Authenticode
        $hash = (Get-FileHash -Path $f -Algorithm SHA256).Hash.ToLowerInvariant()
        "$hash  $(Split-Path -Leaf $f)" | Out-File -FilePath "$f.sha256" -Encoding ascii -NoNewline
        Write-Host "[SIGN OK] $(Split-Path -Leaf $f) signé (SHA-256=$hash)" -ForegroundColor Green
    }
} finally {
    if ($tempPfx -and (Test-Path $tempPfx)) {
        Remove-Item $tempPfx -Force -ErrorAction SilentlyContinue
    }
}
