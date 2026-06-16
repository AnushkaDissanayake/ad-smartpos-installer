#Requires -Version 5.1
<#
.SYNOPSIS
    Master build script for AD SmartPOS installer.

.DESCRIPTION
    Orchestrates the full build pipeline:
      1. Build Spring Boot backend JAR  (Maven)
      2. Build React frontend           (npm)
      3. Package desktop app            (Electron or Tauri -- your choice)
      4. Stage required resources       (WinSW, JRE 21, PostgreSQL installer)
      5. Assemble build\output\         directory tree
      6. Compile Inno Setup installer   (iscc.exe)
      7. Report size, SHA-256, elapsed time

.PARAMETER Version
    Application version string. Default: "1.0.0"

.PARAMETER OutputDir
    Destination for the finished .exe. Default: "..\dist"

.PARAMETER PackageType
    Desktop packaging type: "Electron" or "Tauri".
    If omitted, the script prompts interactively.

.PARAMETER SkipFrontend
    Skip the React frontend build step.

.PARAMETER SkipBackend
    Skip the Spring Boot Maven build step.

.PARAMETER SkipDesktop
    Skip the desktop app packaging step (Electron or Tauri).

.PARAMETER SkipInno
    Skip final Inno Setup compilation (assemble output only).

.EXAMPLE
    .\build.ps1 -Version "1.0.0"
    .\build.ps1 -Version "1.0.0" -PackageType Electron
    .\build.ps1 -Version "1.0.0" -PackageType Tauri
    .\build.ps1 -Version "1.0.0" -PackageType Electron -SkipBackend -SkipFrontend
#>

[CmdletBinding()]
param(
    [string] $Version      = "1.0.0",
    [string] $OutputDir    = "..\dist",
    [ValidateSet("Electron", "Tauri", "None", "")]
    [string] $PackageType  = "",
    [switch] $SkipFrontend,
    [switch] $SkipBackend,
    [switch] $SkipDesktop,
    [switch] $SkipInno
)

# Keep legacy -SkipElectron alias working
if ($PSBoundParameters.ContainsKey('SkipElectron')) { $SkipDesktop = $true }

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ================================================================
#  Colour helpers
# ================================================================
function Write-Header([string]$Msg) {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host "  $Msg"                                    -ForegroundColor Cyan
    Write-Host "========================================`n" -ForegroundColor Cyan
}
function Write-Step([string]$Msg) { Write-Host "[STEP] $Msg" -ForegroundColor Yellow }
function Write-OK([string]$Msg)   { Write-Host "  [OK] $Msg" -ForegroundColor Green  }
function Write-Warn([string]$Msg) { Write-Host "[WARN] $Msg" -ForegroundColor DarkYellow }
function Write-Fail([string]$Msg) { Write-Host "[FAIL] $Msg" -ForegroundColor Red    }
function Write-Info([string]$Msg) { Write-Host "  -->  $Msg" -ForegroundColor Gray   }

# ================================================================
#  Paths
# ================================================================
$ScriptDir      = $PSScriptRoot                         # installer\build\
$InstallerRoot  = Split-Path $ScriptDir -Parent         # installer\
$RepoRoot       = Split-Path $InstallerRoot -Parent     # C:\Other\

# Source directories (actual names in the repo)
$BackendDir     = Join-Path $RepoRoot "point-of-sales-system-backend"
$FrontendDir    = Join-Path $RepoRoot "point-of-sales-system-frontend-v2"
$ElectronDir    = Join-Path $InstallerRoot "electron"
$ResourcesDir   = Join-Path $InstallerRoot "resources"
$InnoScript     = Join-Path $InstallerRoot "inno\AD-SmartPOS-Setup.iss"

# Build output tree (mirrors Inno Setup [Files] sources)
$BuildOutputDir = Join-Path $ScriptDir "output"
$DistDir        = [System.IO.Path]::GetFullPath((Join-Path $ScriptDir $OutputDir))
$OutBackend     = Join-Path $BuildOutputDir "backend"
$OutElectron    = Join-Path $BuildOutputDir "electron"
$OutJre         = Join-Path $BuildOutputDir "jre"
$OutService     = Join-Path $BuildOutputDir "service"
$OutResources   = Join-Path $BuildOutputDir "resources"
$OutScripts     = Join-Path $BuildOutputDir "scripts"
$OutConfig      = Join-Path $BuildOutputDir "config-templates"

# Resource source locations
$WinswSource       = Join-Path $ResourcesDir "winsw\winsw.exe"
$WinswXml          = Join-Path $InstallerRoot "service\AD-SmartPOS-Backend.xml"
$PgInstallerSource = Join-Path $ResourcesDir "postgresql-installer\postgresql-15-installer.exe"
$JreSource         = Join-Path $ResourcesDir "jre"
$ScriptsSource     = Join-Path $InstallerRoot "scripts"
$ConfigSource      = Join-Path $ResourcesDir "config-templates"

# ================================================================
#  Timing
# ================================================================
$BuildStart = Get-Date

# ================================================================
#  Banner
# ================================================================
Write-Header "AD SmartPOS Build Pipeline  v$Version"

# ================================================================
#  Resolve PackageType -- prompt if not supplied
# ================================================================
if (-not $SkipDesktop -and [string]::IsNullOrWhiteSpace($PackageType)) {
    Write-Host ""
    Write-Host "  Select desktop packaging type:" -ForegroundColor Cyan
    Write-Host "    [1] Electron  -- larger (~500 MB installer), no extra tooling needed" -ForegroundColor White
    Write-Host "    [2] Tauri     -- lightweight (~150 MB installer), requires Rust + Tauri CLI" -ForegroundColor White
    Write-Host ""
    do {
        $choice = Read-Host "  Enter choice (1 or 2)"
    } while ($choice -notin @('1','2'))
    $PackageType = if ($choice -eq '1') { 'Electron' } else { 'Tauri' }
    Write-Host ""
}
if ($SkipDesktop) { $PackageType = 'None' }

Write-Info "Repository   : $RepoRoot"
Write-Info "Build output : $BuildOutputDir"
Write-Info "Dist dir     : $DistDir"
Write-Info "Package type : $PackageType"
Write-Info "Skip flags   : Backend=$SkipBackend  Frontend=$SkipFrontend  Desktop=$SkipDesktop  Inno=$SkipInno"

# ================================================================
#  Helpers
# ================================================================
function Assert-ExitCode([int]$Code, [string]$Context) {
    if ($Code -ne 0) {
        Write-Fail "$Context failed with exit code $Code"
        throw "Build aborted: $Context"
    }
}

function Ensure-Dir([string]$Path) {
    if (-not (Test-Path $Path)) {
        New-Item -ItemType Directory -Force -Path $Path | Out-Null
        Write-Info "Created: $Path"
    }
}

function Find-Tool([string]$Name, [string[]]$ExtraPaths) {
    $found = Get-Command $Name -ErrorAction SilentlyContinue
    if ($found) {
        return $found.Source
    }
    foreach ($p in $ExtraPaths) {
        if (Test-Path $p) {
            return $p
        }
    }
    return $null
}

# ================================================================
#  STEP 1 -- Build Spring Boot backend
# ================================================================
if ($SkipBackend) {
    Write-Warn "Skipping backend build (-SkipBackend)."
} else {
    Write-Step "Building Spring Boot backend..."

    if (-not (Test-Path $BackendDir)) {
        Write-Fail "Backend directory not found: $BackendDir"
        throw "Backend directory missing"
    }

    $mvn = Find-Tool "mvn" @(
        "C:\Program Files\Apache\maven\bin\mvn.cmd",
        "C:\tools\maven\bin\mvn.cmd",
        "C:\ProgramData\chocolatey\bin\mvn.cmd"
    )
    if (-not $mvn) {
        Write-Fail "Maven (mvn) not found on PATH. Install Maven 3.8+ and retry."
        throw "Maven not found"
    }

    Push-Location $BackendDir
    try {
        Write-Info "Running: mvn clean package -DskipTests"
        & $mvn clean package -DskipTests
        Assert-ExitCode $LASTEXITCODE "Maven build"
    } finally {
        Pop-Location
    }

    $targetDir = Join-Path $BackendDir "target"
    $JarPath = Get-ChildItem -Path $targetDir -Filter "pos.jar" -ErrorAction SilentlyContinue |
               Select-Object -First 1
    if (-not $JarPath) {
        $JarPath = Get-ChildItem -Path $targetDir -Filter "*.jar" -ErrorAction SilentlyContinue |
                   Where-Object { $_.Name -notlike "*sources*" -and $_.Name -notlike "*javadoc*" } |
                   Sort-Object Length -Descending |
                   Select-Object -First 1
    }
    if (-not $JarPath) {
        Write-Fail "pos.jar not found in $targetDir after build."
        throw "Backend JAR not found"
    }

    Ensure-Dir $OutBackend
    Copy-Item $JarPath.FullName (Join-Path $OutBackend "pos.jar") -Force
    $sizeMb = [math]::Round($JarPath.Length / 1MB, 1)
    Write-OK "Backend JAR: $($JarPath.Name)  ($sizeMb MB)"

    # License public key -- actual location is backend\data\
    $licKeySrc = Join-Path $BackendDir "data\license-public.key"
    if (Test-Path $licKeySrc) {
        Ensure-Dir (Join-Path $OutBackend "data")
        Copy-Item $licKeySrc (Join-Path $OutBackend "data\license-public.key") -Force
        Write-OK "License public key copied."
    } else {
        Write-Warn "license-public.key not found at $licKeySrc"
    }
}

# ================================================================
#  STEP 2 -- Build React frontend
# ================================================================
if ($SkipFrontend) {
    Write-Warn "Skipping frontend build (-SkipFrontend)."
} else {
    Write-Step "Building React frontend..."

    if (-not (Test-Path $FrontendDir)) {
        Write-Fail "Frontend directory not found: $FrontendDir"
        throw "Frontend directory missing"
    }

    $npm = Find-Tool "npm" @("C:\Program Files\nodejs\npm.cmd")
    if (-not $npm) {
        Write-Fail "npm not found on PATH. Install Node.js 18+ and retry."
        throw "npm not found"
    }

    Push-Location $FrontendDir
    try {
        Write-Info "Running: npm install"
        & $npm install --prefer-offline --no-audit
        Assert-ExitCode $LASTEXITCODE "npm install (frontend)"

        Write-Info "Running: npm run build"
        & $npm run build
        Assert-ExitCode $LASTEXITCODE "npm build (frontend)"
    } finally {
        Pop-Location
    }

    Write-OK "React frontend build complete. Output: $FrontendDir\dist"
}

# ================================================================
#  STEP 3 -- Package desktop app (Electron or Tauri)
# ================================================================
if ($SkipDesktop) {
    Write-Warn "Skipping desktop packaging (-SkipDesktop)."
} elseif ($PackageType -eq 'Electron') {

    Write-Step "Packaging Electron application..."

    if (-not (Test-Path $ElectronDir)) {
        Write-Fail "Electron directory not found: $ElectronDir"
        throw "Electron directory missing"
    }

    $npm = Find-Tool "npm" @("C:\Program Files\nodejs\npm.cmd")
    if (-not $npm) { throw "npm not found" }

    # electron-builder v24 always downloads winCodeSign before checking sign:false.
    # The 7z archive has macOS symlinks Windows blocks without Developer Mode.
    # Pre-extract ourselves with 7za, stub the darwin symlinks as empty placeholders.
    Write-Info "Pre-populating winCodeSign cache..."
    $winCSVer    = "winCodeSign-2.6.0"
    $cacheRoot   = Join-Path $env:LOCALAPPDATA "electron-builder\Cache\winCodeSign"
    $cacheTarget = Join-Path $cacheRoot $winCSVer
    $signtool    = Join-Path $cacheTarget "windows\10\signtool.exe"
    if (-not (Test-Path $signtool)) {
        $sevenZa = Join-Path $ElectronDir "node_modules\7zip-bin\win\x64\7za.exe"
        if (-not (Test-Path $sevenZa)) {
            Write-Warn "7za.exe not found -- electron-builder will attempt its own extraction."
        } else {
            $winCSUrl = "https://github.com/electron-userland/electron-builder-binaries/releases/download/$winCSVer/$winCSVer.7z"
            $tempZip  = Join-Path $env:TEMP "$winCSVer.7z"
            if (-not (Test-Path $tempZip)) {
                Write-Info "Downloading $winCSVer.7z..."
                Invoke-WebRequest -Uri $winCSUrl -OutFile $tempZip -UseBasicParsing
            }
            New-Item -ItemType Directory -Force -Path $cacheTarget | Out-Null
            $proc = Start-Process $sevenZa -ArgumentList @('x', '-y', '-bsp0', '-bso0', $tempZip, "-o$cacheTarget") -Wait -PassThru -NoNewWindow
            $darwinLib = Join-Path $cacheTarget "darwin\10.12\lib"
            if (-not (Test-Path $darwinLib)) { New-Item -ItemType Directory -Force -Path $darwinLib | Out-Null }
            foreach ($sym in @("libcrypto.dylib", "libssl.dylib")) {
                $sp = Join-Path $darwinLib $sym
                if (-not (Test-Path $sp)) { New-Item -ItemType File -Path $sp -Force | Out-Null }
            }
            Write-OK "winCodeSign cache ready."
        }
    } else {
        Write-OK "winCodeSign cache already populated."
    }

    Push-Location $ElectronDir
    try {
        Write-Info "Running: npm install"
        & $npm install --prefer-offline --no-audit
        Assert-ExitCode $LASTEXITCODE "npm install (electron)"

        Write-Info "Running: npm run dist:win"
        $env:CSC_IDENTITY_AUTO_DISCOVERY = "false"
        $env:WIN_CSC_LINK = ""
        $env:CSC_LINK = ""
        & $npm run dist:win
        Remove-Item Env:\CSC_IDENTITY_AUTO_DISCOVERY -ErrorAction SilentlyContinue
        Remove-Item Env:\WIN_CSC_LINK -ErrorAction SilentlyContinue
        Remove-Item Env:\CSC_LINK -ErrorAction SilentlyContinue
        Assert-ExitCode $LASTEXITCODE "electron-builder dist:win"
    } finally {
        Pop-Location
    }

    $electronCandidates = @(
        (Join-Path $ElectronDir "dist-electron\win-unpacked"),
        (Join-Path $ElectronDir "dist\win-unpacked"),
        (Join-Path $ElectronDir "out\win-unpacked"),
        (Join-Path $RepoRoot "dist-electron\win-unpacked")
    )
    $DesktopOut = $null
    foreach ($c in $electronCandidates) {
        if (Test-Path $c) { $DesktopOut = $c; break }
    }
    if (-not $DesktopOut) {
        Write-Fail "Electron win-unpacked directory not found after build."
        throw "Electron output not found"
    }
    Ensure-Dir $OutElectron
    Copy-Item "$DesktopOut\*" $OutElectron -Recurse -Force
    Write-OK "Electron app staged from: $DesktopOut"

} elseif ($PackageType -eq 'Tauri') {

    Write-Step "Packaging Tauri application..."

    # Check Rust toolchain
    $cargo = Find-Tool "cargo" @("$env:USERPROFILE\.cargo\bin\cargo.exe")
    if (-not $cargo) {
        Write-Fail "Rust/Cargo not found. Install from https://rustup.rs and run: cargo install tauri-cli"
        throw "Rust not found"
    }
    # Check Tauri CLI
    $tauriCli = Find-Tool "cargo-tauri" @("$env:USERPROFILE\.cargo\bin\cargo-tauri.exe")
    if (-not $tauriCli) {
        Write-Warn "cargo-tauri not found -- attempting to install..."
        & $cargo install tauri-cli --locked
        Assert-ExitCode $LASTEXITCODE "cargo install tauri-cli"
        $tauriCli = Find-Tool "cargo-tauri" @("$env:USERPROFILE\.cargo\bin\cargo-tauri.exe")
    }
    Write-Info "Tauri CLI: $tauriCli"

    $npm = Find-Tool "npm" @("C:\Program Files\nodejs\npm.cmd")
    if (-not $npm) { throw "npm not found" }

    Push-Location $FrontendDir
    try {
        Write-Info "Running: npm install"
        & $npm install --prefer-offline --no-audit
        Assert-ExitCode $LASTEXITCODE "npm install (tauri)"

        Write-Info "Running: npm run tauri:build"
        & $npm run tauri:build
        Assert-ExitCode $LASTEXITCODE "tauri build"
    } finally {
        Pop-Location
    }

    # Tauri outputs to src-tauri\target\release\bundle\nsis\ or release\ (portable exe)
    $tauriRelease  = Join-Path $FrontendDir "src-tauri\target\release"
    $tauriPortable = Join-Path $tauriRelease "ad-smart-pos.exe"
    # Also check bundle output
    $tauriBundleDir = Join-Path $tauriRelease "bundle"

    $DesktopOut = $null
    # Prefer the plain .exe (portable, no NSIS needed -- Inno Setup wraps it)
    if (Test-Path $tauriPortable) {
        # Stage as a single-exe app in its own folder so Inno Setup copies it like Electron
        $tauriStageDir = Join-Path $ScriptDir "tauri-staged"
        Ensure-Dir $tauriStageDir
        Copy-Item $tauriPortable (Join-Path $tauriStageDir "AD SmartPOS.exe") -Force
        # Copy any required DLLs alongside the exe
        Get-ChildItem $tauriRelease -Filter "*.dll" | ForEach-Object {
            Copy-Item $_.FullName $tauriStageDir -Force
        }
        $DesktopOut = $tauriStageDir
    } elseif (Test-Path $tauriBundleDir) {
        # Fallback: find nsis or msi directory
        $nsisDir = Get-ChildItem $tauriBundleDir -Recurse -Filter "*.exe" |
                   Where-Object { $_.Name -notlike "*setup*" -and $_.Name -notlike "*install*" } |
                   Select-Object -First 1
        if ($nsisDir) {
            $tauriStageDir = Join-Path $ScriptDir "tauri-staged"
            Ensure-Dir $tauriStageDir
            Copy-Item $nsisDir.FullName (Join-Path $tauriStageDir "AD SmartPOS.exe") -Force
            $DesktopOut = $tauriStageDir
        }
    }

    if (-not $DesktopOut) {
        Write-Fail "Tauri build output not found in $tauriRelease"
        Write-Info "Expected: $tauriPortable"
        throw "Tauri output not found"
    }

    Ensure-Dir $OutElectron
    Copy-Item "$DesktopOut\*" $OutElectron -Recurse -Force
    Write-OK "Tauri app staged from: $DesktopOut"
}

# ================================================================
#  STEP 4 -- Stage WinSW
# ================================================================
Write-Step "Staging WinSW service wrapper..."

if (-not (Test-Path $WinswSource)) {
    Write-Warn "WinSW not found at $WinswSource -- attempting download..."
    Ensure-Dir (Split-Path $WinswSource -Parent)
    $winswUrl = "https://github.com/winsw/winsw/releases/download/v2.12.0/WinSW-x64.exe"
    try {
        Invoke-WebRequest -Uri $winswUrl -OutFile $WinswSource -UseBasicParsing
        Write-OK "WinSW downloaded."
    } catch {
        Write-Fail "Failed to download WinSW: $_"
        throw
    }
}

Ensure-Dir $OutService
Copy-Item $WinswSource (Join-Path $OutService "winsw.exe") -Force

if (Test-Path $WinswXml) {
    Copy-Item $WinswXml (Join-Path $OutService "AD-SmartPOS-Backend.xml") -Force
    Write-OK "WinSW and service XML staged."
} else {
    Write-Warn "WinSW service XML not found at $WinswXml"
    Write-OK "WinSW staged (XML missing)."
}

# ================================================================
#  STEP 5 -- Stage Bundled JRE 21
# ================================================================
Write-Step "Staging bundled JRE 21..."

if (Test-Path $JreSource) {
    $jreContents = Get-ChildItem $JreSource | Measure-Object
    if ($jreContents.Count -gt 0) {
        Ensure-Dir $OutJre
        Copy-Item "$JreSource\*" $OutJre -Recurse -Force
        Write-OK "JRE staged from resources\jre\"
    } else {
        Write-Warn "resources\jre\ exists but is empty. Run download-resources.ps1 first."
        throw "JRE directory is empty"
    }
} elseif ($env:JAVA_HOME -and (Test-Path $env:JAVA_HOME)) {
    Write-Warn "resources\jre\ not found -- copying from JAVA_HOME: $env:JAVA_HOME"
    Ensure-Dir $OutJre
    Copy-Item "$env:JAVA_HOME\*" $OutJre -Recurse -Force
    Write-OK "JRE staged from JAVA_HOME."
} else {
    Write-Fail "No JRE found in resources\jre\ and JAVA_HOME is not set."
    Write-Info "Run: .\download-resources.ps1  to download Liberica JRE 21 automatically."
    throw "JRE 21 not available"
}

$JavaExe = Join-Path $OutJre "bin\java.exe"
if (-not (Test-Path $JavaExe)) {
    Write-Fail "Staged JRE does not contain bin\java.exe -- check the JRE directory structure."
    throw "JRE bin\java.exe missing"
}
Write-OK "JRE verified: bin\java.exe present."

# ================================================================
#  STEP 6 -- Stage PostgreSQL installer
# ================================================================
Write-Step "Staging PostgreSQL 15 installer..."

if (Test-Path $PgInstallerSource) {
    Ensure-Dir $OutResources
    Copy-Item $PgInstallerSource (Join-Path $OutResources "postgresql-15-installer.exe") -Force
    $pgSize = [math]::Round((Get-Item $PgInstallerSource).Length / 1MB, 0)
    Write-OK "PostgreSQL installer staged ($pgSize MB)."
} else {
    Write-Fail "PostgreSQL 15 installer not found at: $PgInstallerSource"
    Write-Info "Download the Windows x64 installer from:"
    Write-Info "  https://www.enterprisedb.com/downloads/postgres-postgresql-downloads"
    Write-Info "Save as: $PgInstallerSource"
    throw "PostgreSQL installer not found"
}

# ================================================================
#  STEP 7 -- Stage PowerShell scripts
# ================================================================
Write-Step "Staging PowerShell scripts..."

if (Test-Path $ScriptsSource) {
    Ensure-Dir $OutScripts
    Copy-Item "$ScriptsSource\*.ps1" $OutScripts -Force
    $scriptCount = (Get-ChildItem $OutScripts -Filter "*.ps1").Count
    Write-OK "$scriptCount PowerShell scripts staged."
} else {
    Write-Warn "Scripts directory not found: $ScriptsSource"
}

# ================================================================
#  STEP 8 -- Stage config templates
# ================================================================
Write-Step "Staging config templates..."

if (Test-Path $ConfigSource) {
    Ensure-Dir $OutConfig
    Copy-Item "$ConfigSource\*" $OutConfig -Recurse -Force
    Write-OK "Config templates staged."
} else {
    Write-Warn "Config templates not found: $ConfigSource"
}

# Also copy SQL init scripts
$SqlSource = Join-Path $ResourcesDir "sql"
$OutSql    = Join-Path $BuildOutputDir "resources\sql"
if (Test-Path $SqlSource) {
    Ensure-Dir $OutSql
    Copy-Item "$SqlSource\*" $OutSql -Force
    Write-OK "SQL init scripts staged."
}

# ================================================================
#  STEP 9 -- Compile Inno Setup installer
# ================================================================
if ($SkipInno) {
    Write-Warn "Skipping Inno Setup compilation (-SkipInno)."
    $InstallerExe = $null
} else {
    Write-Step "Compiling Inno Setup installer..."

    if (-not (Test-Path $InnoScript)) {
        Write-Fail "Inno Setup script not found: $InnoScript"
        throw "Inno Setup script missing"
    }

    $iscc = Find-Tool "iscc" @(
        "C:\InnoSetup6\ISCC.exe",
        "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
        "C:\Program Files\Inno Setup 6\ISCC.exe",
        "C:\InnoSetup\ISCC.exe",
        "C:\ProgramData\chocolatey\bin\iscc.exe"
    )
    if (-not $iscc) {
        Write-Fail "ISCC.exe (Inno Setup 6 compiler) not found."
        Write-Info "Install from: https://jrsoftware.org/isinfo.php"
        throw "Inno Setup not found"
    }
    Write-Info "Using ISCC: $iscc"

    Ensure-Dir $DistDir

    & $iscc $InnoScript "/DMyAppVersion=$Version" "/O$DistDir"
    Assert-ExitCode $LASTEXITCODE "Inno Setup compilation"

    $InstallerExe = Join-Path $DistDir "AD-SmartPOS-Setup-$Version.exe"
    if (-not (Test-Path $InstallerExe)) {
        $found = Get-ChildItem $DistDir -Filter "AD-SmartPOS-Setup-*.exe" -Recurse -ErrorAction SilentlyContinue |
                 Sort-Object LastWriteTime -Descending |
                 Select-Object -First 1
        if ($found) {
            $InstallerExe = $found.FullName
        }
    }

    if (Test-Path $InstallerExe) {
        Write-OK "Installer compiled: $InstallerExe"
    } else {
        Write-Fail "Installer EXE not found in $DistDir after compilation."
        throw "Inno Setup output not found"
    }
}

# ================================================================
#  STEP 10 -- Build Summary
# ================================================================
$BuildEnd   = Get-Date
$Elapsed    = $BuildEnd - $BuildStart
$ElapsedMin = [math]::Floor($Elapsed.TotalSeconds / 60)
$ElapsedSec = [math]::Floor($Elapsed.TotalSeconds % 60)
$ElapsedFmt = "$($ElapsedMin.ToString().PadLeft(2,'0')):$($ElapsedSec.ToString().PadLeft(2,'0'))"

Write-Header "Build Summary"

if ($InstallerExe -and (Test-Path $InstallerExe)) {
    $exeItem = Get-Item $InstallerExe
    $sizeMB  = [math]::Round($exeItem.Length / 1MB, 2)

    try {
        $hash = (Get-FileHash $InstallerExe -Algorithm SHA256).Hash
    } catch {
        $hash = "(unavailable)"
    }

    Write-Host ""
    Write-Host "  Output file  : $InstallerExe"  -ForegroundColor Green
    Write-Host "  File size    : $sizeMB MB"      -ForegroundColor Green
    Write-Host "  SHA-256      : $hash"            -ForegroundColor Green

    $checksumFile = "$InstallerExe.sha256"
    "$hash  AD-SmartPOS-Setup-$Version.exe" | Out-File -FilePath $checksumFile -Encoding ASCII
    Write-Host "  Checksum file: $checksumFile"   -ForegroundColor Green

} elseif ($SkipInno) {
    Write-Host "  Build output staged in: $BuildOutputDir" -ForegroundColor Yellow
    Write-Host "  Installer compilation was skipped."      -ForegroundColor Yellow
} else {
    Write-Host "  No installer EXE produced." -ForegroundColor Red
}

Write-Host ""
Write-Host "  Build time   : $ElapsedFmt (mm:ss)" -ForegroundColor Cyan
Write-Host "  Completed at : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor Cyan
Write-Host ""
Write-OK "Build pipeline finished."
