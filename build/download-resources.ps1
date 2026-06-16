# Downloads all third-party resources needed to build the installer
# Run this once before building

param([string]$ResourceDir = "$PSScriptRoot\..\resources")

function Download-File {
    param($Url, $Dest, $Name)
    if (Test-Path $Dest) { Write-Host "[SKIP] $Name already exists"; return }
    Write-Host "[DOWN] Downloading $Name..."
    Invoke-WebRequest -Uri $Url -OutFile $Dest -UseBasicParsing
    Write-Host "[OK]   $Name downloaded"
}

# WinSW (Windows Service Wrapper)
$winswDir = "$ResourceDir\winsw"
if (-not (Test-Path $winswDir)) { New-Item -ItemType Directory $winswDir -Force | Out-Null }
Download-File `
    "https://github.com/winsw/winsw/releases/download/v3.0.0-alpha.11/WinSW-x64.exe" `
    "$winswDir\winsw.exe" `
    "WinSW 3.0"

# Liberica JRE 21 (full JRE, not JDK)
$jreDir = "$ResourceDir\jre"
if (-not (Test-Path $jreDir)) { New-Item -ItemType Directory $jreDir -Force | Out-Null }
$jreZip = "$ResourceDir\liberica-jre-21.zip"
Download-File `
    "https://download.bell-sw.com/java/21.0.3+12/bellsoft-jre21.0.3+12-windows-amd64.zip" `
    $jreZip `
    "Liberica JRE 21"
if (Test-Path $jreZip) {
    Write-Host "[EXTR] Extracting JRE..."
    Expand-Archive $jreZip $jreDir -Force
    # Move contents up one level (zip has a jre-21.x folder inside)
    $inner = Get-ChildItem $jreDir -Directory | Select-Object -First 1
    if ($inner) {
        Get-ChildItem $inner.FullName | Move-Item -Destination $jreDir
        Remove-Item $inner.FullName
    }
    Remove-Item $jreZip
    Write-Host "[OK]   JRE extracted to $jreDir"
}

Write-Host ""
Write-Host "NOTE: PostgreSQL 15 installer must be downloaded manually from:"
Write-Host "  https://www.enterprisedb.com/downloads/postgres-postgresql-downloads"
Write-Host "  Download: postgresql-15.x-windows-x64.exe"
Write-Host "  Save to: $ResourceDir\postgresql-installer\postgresql-15-installer.exe"
Write-Host ""
Write-Host "All resources ready. Run build\build.ps1 to create the installer."
