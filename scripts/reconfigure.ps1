#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Reconfigures an existing AD-SmartPOS installation from stored credentials.

.DESCRIPTION
    Reads the encrypted db-credentials.json, regenerates application.properties,
    updates the WinSW service XML if paths have changed, restarts the backend
    service, and performs a health-check to confirm everything is working.

    Use this script when:
      - The installation directory was moved or restored from backup.
      - application.properties was accidentally deleted or corrupted.
      - The ProgramData directory was relocated to a different drive.
      - Support needs to verify or repair a customer's configuration.
      - The machine hostname/IP changed and the config needs refreshing.

.PARAMETER InstallDir
    Path to the application install directory.
    Defaults to "C:\Program Files\AD-SmartPOS".

.PARAMETER DataDir
    Path to the runtime data directory (config, logs, backups).
    Defaults to "C:\ProgramData\AD-SmartPOS".

.PARAMETER SkipServiceRestart
    If specified, rewrites config files but does not restart the Windows service.
    Useful when diagnosing config issues before committing to a restart.

.PARAMETER SkipHealthCheck
    If specified, skips the HTTP health-check after the service restarts.

.PARAMETER Verbose
    Passed through to Write-Verbose calls for detailed progress output.

.EXAMPLE
    # Standard repair with default paths
    .\reconfigure.ps1

.EXAMPLE
    # Custom paths (e.g. installation on D: drive)
    .\reconfigure.ps1 -InstallDir "D:\AD-SmartPOS" -DataDir "D:\AD-SmartPOS-Data"

.EXAMPLE
    # Rewrite config only, do not restart the service yet
    .\reconfigure.ps1 -SkipServiceRestart

.NOTES
    Requires Windows PowerShell 5.1 or PowerShell 7+.
    Must be run as Administrator (enforced by #Requires above).
    DPAPI decryption requires the same machine the credentials were generated on.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [string]$InstallDir = "C:\Program Files\AD-SmartPOS",

    [Parameter()]
    [string]$DataDir = "C:\ProgramData\AD-SmartPOS",

    [Parameter()]
    [switch]$SkipServiceRestart,

    [Parameter()]
    [switch]$SkipHealthCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Write-Step {
    param([string]$Message)
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Message)
    Write-Host "    [OK] $Message" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Message)
    Write-Host "    [WARN] $Message" -ForegroundColor Yellow
}

function Write-Fail {
    param([string]$Message)
    Write-Host "    [FAIL] $Message" -ForegroundColor Red
}

function Exit-WithError {
    param([string]$Message, [int]$Code = 1)
    Write-Fail $Message
    Write-Host "`nReconfiguration FAILED. Review the messages above." -ForegroundColor Red
    exit $Code
}

# ---------------------------------------------------------------------------
# Step 0 -- Validate preconditions
# ---------------------------------------------------------------------------

Write-Step "Validating preconditions"

if (-not (Test-Path $InstallDir)) {
    Exit-WithError "Install directory not found: $InstallDir`nPass -InstallDir to specify a custom path."
}
Write-Ok "InstallDir  : $InstallDir"

if (-not (Test-Path $DataDir)) {
    Exit-WithError "Data directory not found: $DataDir`nPass -DataDir to specify a custom path."
}
Write-Ok "DataDir     : $DataDir"

$credFile     = Join-Path $DataDir  "config\db-credentials.json"
$configFile   = Join-Path $DataDir  "config\application.properties"
$templateFile = Join-Path $InstallDir "config-templates\application.properties.tpl"
$serviceXml   = Join-Path $InstallDir "service\AD-SmartPOS-Service.xml"
$serviceExe   = Join-Path $InstallDir "service\AD-SmartPOS-Service.exe"
$javaExe      = Join-Path $InstallDir "backend\jre\bin\java.exe"
$backendJar   = Join-Path $InstallDir "backend\pos.jar"

foreach ($required in @($credFile, $templateFile, $serviceXml, $serviceExe, $javaExe, $backendJar)) {
    if (-not (Test-Path $required)) {
        Exit-WithError "Required file missing: $required"
    }
}
Write-Ok "All required files present."

# ---------------------------------------------------------------------------
# Step 1 -- Decrypt and read credentials
# ---------------------------------------------------------------------------

Write-Step "Reading credentials from db-credentials.json"

Add-Type -AssemblyName System.Security

try {
    # Read the raw bytes -- the file may be stored as DPAPI-protected binary
    # or as plain JSON (plain JSON is used during development / fresh install
    # before the DPAPI-protect pass runs). We try DPAPI first, fall back to
    # plain JSON for forward-compatibility.
    $rawBytes = [System.IO.File]::ReadAllBytes($credFile)

    $decryptedBytes = $null
    try {
        $decryptedBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $rawBytes,
            $null,
            [System.Security.Cryptography.DataProtectionScope]::LocalMachine
        )
        Write-Verbose "Credentials decrypted via DPAPI (LocalMachine scope)."
    }
    catch {
        # Not DPAPI-protected -- treat as UTF-8 JSON directly (dev/migration path)
        Write-Warn "DPAPI decryption skipped (file is plain JSON). This is normal on first install or dev machines."
        $decryptedBytes = $rawBytes
    }

    $jsonText = [System.Text.Encoding]::UTF8.GetString($decryptedBytes)
    $creds    = $jsonText | ConvertFrom-Json
}
catch {
    Exit-WithError "Failed to read credentials: $_"
}
finally {
    # Zero out sensitive byte arrays
    if ($null -ne $decryptedBytes) { [Array]::Clear($decryptedBytes, 0, $decryptedBytes.Length) }
    if ($null -ne $rawBytes)       { [Array]::Clear($rawBytes,       0, $rawBytes.Length)       }
}

# Validate required fields
$requiredFields = @('db_host','db_port','db_name','db_user','db_password','jwt_secret')
foreach ($field in $requiredFields) {
    if (-not $creds.PSObject.Properties[$field] -or [string]::IsNullOrWhiteSpace($creds.$field)) {
        Exit-WithError "Credential field '$field' is missing or empty in db-credentials.json."
    }
}

Write-Ok "Credentials loaded:"
Write-Ok "  db_host : $($creds.db_host)"
Write-Ok "  db_port : $($creds.db_port)"
Write-Ok "  db_name : $($creds.db_name)"
Write-Ok "  db_user : $($creds.db_user)"
Write-Ok "  jwt_secret length: $($creds.jwt_secret.Length) chars"

# Resolve pg_bin_path (optional field -- may not be present on older installs)
$pgBin = $null
if ($creds.PSObject.Properties['pg_bin_path'] -and -not [string]::IsNullOrWhiteSpace($creds.pg_bin_path)) {
    $pgBin = $creds.pg_bin_path
} else {
    # Fallback: search common PostgreSQL 15 install locations
    $candidates = @(
        "C:\Program Files\PostgreSQL\15\bin",
        "C:\Program Files\PostgreSQL\16\bin",
        "C:\Program Files\PostgreSQL\17\bin"
    )
    foreach ($c in $candidates) {
        if (Test-Path (Join-Path $c "pg_isready.exe")) { $pgBin = $c; break }
    }
    if (-not $pgBin) {
        # Try PATH
        $pgIsReady = Get-Command pg_isready -ErrorAction SilentlyContinue
        if ($pgIsReady) { $pgBin = Split-Path $pgIsReady.Source }
    }
}

if ($pgBin) {
    Write-Ok "  pg_bin  : $pgBin"
} else {
    Write-Warn "PostgreSQL bin directory could not be determined. Backup script may not function."
}

# ---------------------------------------------------------------------------
# Step 2 -- Verify PostgreSQL connectivity
# ---------------------------------------------------------------------------

Write-Step "Verifying PostgreSQL connectivity"

if ($pgBin) {
    $pgIsReadyExe = Join-Path $pgBin "pg_isready.exe"
    if (Test-Path $pgIsReadyExe) {
        $pgResult = & $pgIsReadyExe -h $creds.db_host -p $creds.db_port 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Ok "PostgreSQL is accepting connections on $($creds.db_host):$($creds.db_port)."
        } else {
            Write-Warn "pg_isready returned non-zero exit: $pgResult"
            Write-Warn "PostgreSQL may not be running. The service will still be reconfigured."
        }
    } else {
        Write-Warn "pg_isready.exe not found at $pgIsReadyExe -- skipping connectivity check."
    }
} else {
    Write-Warn "Skipping PostgreSQL connectivity check (pg_bin not resolved)."
}

# ---------------------------------------------------------------------------
# Step 3 -- Rewrite application.properties
# ---------------------------------------------------------------------------

Write-Step "Regenerating application.properties"

try {
    $template = Get-Content -Path $templateFile -Raw

    # Replace all {{PLACEHOLDER}} tokens
    $properties = $template `
        -replace '\{\{DB_HOST\}\}',       $creds.db_host `
        -replace '\{\{DB_PORT\}\}',       $creds.db_port `
        -replace '\{\{DB_NAME\}\}',       $creds.db_name `
        -replace '\{\{DB_USER\}\}',       $creds.db_user `
        -replace '\{\{DB_PASSWORD\}\}',   $creds.db_password `
        -replace '\{\{JWT_SECRET\}\}',    $creds.jwt_secret `
        -replace '\{\{DATA_DIR\}\}',      ($DataDir -replace '\\', '/') `
        -replace '\{\{INSTALL_DIR\}\}',   ($InstallDir -replace '\\', '/')

    # Ensure the config directory exists
    $configDir = Split-Path $configFile
    if (-not (Test-Path $configDir)) {
        New-Item -ItemType Directory -Path $configDir -Force | Out-Null
    }

    if ($PSCmdlet.ShouldProcess($configFile, "Overwrite application.properties")) {
        $utf8NoBom = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllText($configFile, $properties, $utf8NoBom)

        # Restrict ACL: SYSTEM (Full), Administrators (Full), others: no access
        $acl = Get-Acl -Path $configFile
        $acl.SetAccessRuleProtection($true, $false)
        $acl.Access | ForEach-Object { $acl.RemoveAccessRule($_) | Out-Null }
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
            "SYSTEM", "FullControl", "Allow")))
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
            "Administrators", "FullControl", "Allow")))
        Set-Acl -Path $configFile -AclObject $acl
    }

    Write-Ok "Written: $configFile"
}
catch {
    Exit-WithError "Failed to write application.properties: $_"
}
finally {
    # Clear sensitive string from memory (best-effort -- GC may have copies)
    $properties = $null
    $creds       = $null
}

# ---------------------------------------------------------------------------
# Step 4 -- Update WinSW service XML (paths may have changed)
# ---------------------------------------------------------------------------

Write-Step "Updating WinSW service XML"

try {
    [xml]$xml = Get-Content -Path $serviceXml -Raw

    $execNode = $xml.SelectSingleNode("//executable")
    $argsNode = $xml.SelectSingleNode("//arguments")
    $logNode  = $xml.SelectSingleNode("//logpath")

    if ($execNode) {
        $execNode.InnerText = $javaExe
        Write-Verbose "  executable => $javaExe"
    }

    if ($argsNode) {
        $argsNode.InnerText = "-jar `"$backendJar`" --spring.config.location=`"$configFile`""
        Write-Verbose "  arguments updated"
    }

    if ($logNode) {
        $logPath = Join-Path $DataDir "logs\backend"
        $logNode.InnerText = $logPath
        Write-Verbose "  logpath => $logPath"
    }

    if ($PSCmdlet.ShouldProcess($serviceXml, "Overwrite service XML")) {
        $xml.Save($serviceXml)
    }

    Write-Ok "Service XML updated: $serviceXml"
}
catch {
    # Non-fatal: log a warning and continue -- the old XML may still work
    Write-Warn "Could not update service XML: $_"
    Write-Warn "You may need to edit $serviceXml manually."
}

# ---------------------------------------------------------------------------
# Step 5 -- Restart the Windows service
# ---------------------------------------------------------------------------

$serviceName = "AD-SmartPOS-Service"

if ($SkipServiceRestart) {
    Write-Step "Skipping service restart (-SkipServiceRestart specified)"
    Write-Warn "Changes will not take effect until the service is manually restarted."
    Write-Warn "Run:  Restart-Service -Name '$serviceName'"
} else {
    Write-Step "Restarting Windows service: $serviceName"

    $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-Warn "Service '$serviceName' not found. Attempting to register it."

        if ($PSCmdlet.ShouldProcess($serviceExe, "Install WinSW service")) {
            try {
                & $serviceExe install 2>&1 | ForEach-Object { Write-Verbose "  winsw: $_" }
                Start-Sleep -Seconds 2
                & sc.exe config $serviceName start= auto | Out-Null
                Write-Ok "Service registered."
            }
            catch {
                Exit-WithError "Failed to register service: $_"
            }
        }
        $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    }

    if ($svc) {
        if ($PSCmdlet.ShouldProcess($serviceName, "Restart service")) {
            try {
                if ($svc.Status -ne 'Stopped') {
                    Write-Verbose "  Stopping $serviceName..."
                    Stop-Service -Name $serviceName -Force -ErrorAction Stop
                    # Wait for the process to fully terminate
                    $timeout = [DateTime]::UtcNow.AddSeconds(30)
                    while ((Get-Service -Name $serviceName).Status -ne 'Stopped') {
                        if ([DateTime]::UtcNow -gt $timeout) {
                            Exit-WithError "Service did not stop within 30 seconds."
                        }
                        Start-Sleep -Milliseconds 500
                    }
                    Write-Ok "Service stopped."
                }

                Write-Verbose "  Starting $serviceName..."
                Start-Service -Name $serviceName -ErrorAction Stop
                Write-Ok "Service started."
            }
            catch {
                Exit-WithError "Failed to restart service '$serviceName': $_"
            }
        }
    } else {
        Write-Warn "Service '$serviceName' still not found after registration attempt."
        Write-Warn "Start the service manually after reviewing the configuration."
    }
}

# ---------------------------------------------------------------------------
# Step 6 -- Health check
# ---------------------------------------------------------------------------

if ($SkipHealthCheck) {
    Write-Step "Skipping health check (-SkipHealthCheck specified)"
} else {
    Write-Step "Waiting for backend health check"

    $healthUrl    = "http://localhost:27182/actuator/health"
    $maxAttempts  = 30   # 30 × 2s = 60 seconds max
    $attempt      = 0
    $healthy      = $false

    Write-Host "    Polling $healthUrl (up to 60 s)..." -NoNewline

    while ($attempt -lt $maxAttempts) {
        $attempt++
        try {
            $response = Invoke-RestMethod -Uri $healthUrl `
                                          -Method Get `
                                          -TimeoutSec 3 `
                                          -ErrorAction Stop
            if ($response.status -eq "UP") {
                $healthy = $true
                break
            }
        }
        catch {
            # Service still starting -- suppress the error and keep polling
        }

        Write-Host "." -NoNewline
        Start-Sleep -Seconds 2
    }

    Write-Host ""  # end the dotted progress line

    if ($healthy) {
        Write-Ok "Backend is healthy ($healthUrl -> UP)."
    } else {
        Write-Fail "Backend did not become healthy within 60 seconds."
        Write-Warn "Check the service log at: $(Join-Path $DataDir 'logs\backend')"
        Write-Warn "You can re-run the health check manually:"
        Write-Warn "  Invoke-RestMethod http://localhost:27182/actuator/health"

        # Show the last 20 lines of the most recent log file to aid diagnosis
        $logDir  = Join-Path $DataDir "logs\backend"
        $logFile = Get-ChildItem -Path $logDir -Filter "*.log" -ErrorAction SilentlyContinue |
                   Sort-Object LastWriteTime -Descending |
                   Select-Object -First 1

        if ($logFile) {
            Write-Host "`n    ---- Last 20 lines of $($logFile.Name) ----" -ForegroundColor Yellow
            Get-Content -Path $logFile.FullName -Tail 20 |
                ForEach-Object { Write-Host "    $_" -ForegroundColor DarkYellow }
            Write-Host "    ---- End of log excerpt ----`n" -ForegroundColor Yellow
        }

        # Exit with a non-zero code so callers (CI, scripts) can detect failure
        exit 2
    }
}

# ---------------------------------------------------------------------------
# Step 7 -- Final summary
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  AD-SmartPOS reconfiguration completed successfully." -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  InstallDir : $InstallDir"
Write-Host "  DataDir    : $DataDir"
Write-Host "  Config     : $configFile"
Write-Host "  Service    : $serviceName"
if (-not $SkipHealthCheck) {
    Write-Host "  Health     : http://localhost:27182/actuator/health [UP]"
}
Write-Host ""
Write-Host "  To open the application, run:"
Write-Host "    `"$InstallDir\frontend\AD-SmartPOS.exe`""
Write-Host ""
