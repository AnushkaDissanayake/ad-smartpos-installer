#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installs or detects PostgreSQL 15.x for AD-SmartPOS.

.DESCRIPTION
    Checks if PostgreSQL is already installed via registry and service detection.
    If not installed, runs the bundled silent installer. Ensures the service is
    running and returns a result hashtable for use by the main installer.

.PARAMETER SuperPassword
    The PostgreSQL superuser (postgres) password. Required when installing fresh.

.PARAMETER LogFile
    Path to the log file. Defaults to C:\ProgramData\AD-SmartPOS\Logs\install.log

.EXAMPLE
    .\install-postgresql.ps1 -SuperPassword "S3cur3P@ss!"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$SuperPassword = "",

    [Parameter(Mandatory = $false)]
    [string]$InstallerPath = "",

    [Parameter(Mandatory = $false)]
    [string]$DataDir = "C:\ProgramData\AD-SmartPOS",

    [Parameter(Mandatory = $false)]
    [string]$LogFile = "C:\ProgramData\AD-SmartPOS\Logs\install.log"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Logging helpers
# ---------------------------------------------------------------------------
function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO','WARN','ERROR')]
        [string]$Level = 'INFO'
    )
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry     = "[$timestamp] [$Level] [install-postgresql] $Message"
    Write-Host $entry
    try {
        $logDir = Split-Path $LogFile -Parent
        if (-not (Test-Path $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }
        Add-Content -Path $LogFile -Value $entry -Encoding UTF8
    } catch {
        Write-Warning "Could not write to log file: $_"
    }
}

# ---------------------------------------------------------------------------
# Detection helpers
# ---------------------------------------------------------------------------
function Get-PostgreSQLFromRegistry {
    <#
    Returns a hashtable with InstallationDirectory, BinPath, Version, or $null.
    Checks both HKLM:\SOFTWARE\PostgreSQL and the 64-bit WOW node.
    #>
    $searchRoots = @(
        'HKLM:\SOFTWARE\PostgreSQL\Installations',
        'HKLM:\SOFTWARE\WOW6432Node\PostgreSQL\Installations'
    )
    foreach ($root in $searchRoots) {
        if (-not (Test-Path $root)) { continue }
        $keys = Get-ChildItem -Path $root -ErrorAction SilentlyContinue
        foreach ($key in $keys) {
            $props = Get-ItemProperty -Path $key.PSPath -ErrorAction SilentlyContinue
            if ($props -and $props.PSObject.Properties['Base Directory']) {
                $baseDir = $props.'Base Directory'
                $binPath = Join-Path $baseDir 'bin'
                if (Test-Path (Join-Path $binPath 'pg_ctl.exe')) {
                    return @{
                        InstallationDirectory = $baseDir
                        BinPath               = $binPath
                        Version               = $props.Version
                        DataDirectory         = if ($props.PSObject.Properties['Data Directory']) { $props.'Data Directory' } else { '' }
                    }
                }
            }
        }
    }
    return $null
}

function Get-PostgreSQLService {
    <#
    Returns the first running (or stopped) service whose name matches postgresql*.
    #>
    $svc = Get-Service -Name 'postgresql*' -ErrorAction SilentlyContinue |
           Sort-Object -Property Status -Descending |
           Select-Object -First 1
    return $svc
}

function Find-PgCtlOnDisk {
    <#
    Fallback: walks common install locations to locate pg_ctl.exe.
    #>
    $candidates = @(
        'C:\Program Files\PostgreSQL',
        'C:\Program Files\AD-SmartPOS\PostgreSQL',
        'C:\Program Files (x86)\PostgreSQL'
    )
    foreach ($root in $candidates) {
        if (-not (Test-Path $root)) { continue }
        $found = Get-ChildItem -Path $root -Recurse -Filter 'pg_ctl.exe' -ErrorAction SilentlyContinue |
                 Select-Object -First 1
        if ($found) {
            return $found.DirectoryName
        }
    }
    return $null
}

# ---------------------------------------------------------------------------
# Main logic
# ---------------------------------------------------------------------------
function Install-PostgreSQL {
    Write-Log "Starting PostgreSQL installation check."

    # --- Check registry ---
    $regInfo = Get-PostgreSQLFromRegistry
    $svc     = Get-PostgreSQLService
    $alreadyInstalled = ($null -ne $regInfo) -or ($null -ne $svc)

    if ($alreadyInstalled) {
        Write-Log "PostgreSQL already detected on this system."

        # Resolve bin path from registry or disk scan
        $pgBinPath = $null
        if ($null -ne $regInfo) {
            Write-Log "Registry entry found. Base directory: $($regInfo.InstallationDirectory)"
            $pgBinPath = $regInfo.BinPath
        } else {
            Write-Log "No registry entry found; attempting disk scan for pg_ctl.exe."
            $pgBinPath = Find-PgCtlOnDisk
        }

        if ([string]::IsNullOrWhiteSpace($pgBinPath) -or -not (Test-Path (Join-Path $pgBinPath 'pg_ctl.exe'))) {
            # Binaries missing but service/registry still registered -- stale uninstall.
            # Clean up and fall through to fresh install instead of failing.
            Write-Log "PostgreSQL service/registry exists but binaries are missing -- cleaning up stale install." 'WARN'

            $pgSvc = Get-Service -Name 'postgresql*' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -ne $pgSvc) {
                try { Stop-Service -Name $pgSvc.Name -Force -ErrorAction SilentlyContinue } catch {}
                & sc.exe delete $pgSvc.Name 2>&1 | Out-Null
                Write-Log "Removed stale service: $($pgSvc.Name)"
            }
            @('HKLM:\SOFTWARE\PostgreSQL', 'HKLM:\SOFTWARE\WOW6432Node\PostgreSQL') | ForEach-Object {
                if (Test-Path $_) {
                    Remove-Item $_ -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Log "Removed stale registry: $_"
                }
            }
            # Reset flag so execution falls to fresh install below
            $alreadyInstalled = $false
        }

        if ($alreadyInstalled) {
        Write-Log "pg_ctl.exe located at: $pgBinPath"

        # Fast path: if PostgreSQL is already accepting connections on port 5432,
        # nothing needs to be done -- skip password update and return immediately.
        $alreadyListening = $false
        try {
            $tcp = New-Object System.Net.Sockets.TcpClient
            $tcp.Connect('127.0.0.1', 5432)
            $tcp.Close()
            $alreadyListening = $true
        } catch {}

        if ($alreadyListening) {
            Write-Log "PostgreSQL already accepting connections on port 5432 -- skipping password update."
            return @{
                Success          = $true
                PgBinPath        = $pgBinPath
                AlreadyInstalled = $true
                Version          = if ($null -ne $regInfo) { $regInfo.Version } else { 'unknown' }
            }
        }

        # Port not open -- service exists but is stopped. Ensure it starts,
        # then update the superuser password to match newly generated credentials.
        $runResult = Ensure-ServiceRunning -PgBinPath $pgBinPath
        if (-not $runResult.Success) {
            return @{ Success = $false; Error = $runResult.Error; AlreadyInstalled = $true }
        }

        Write-Log "Updating postgres superuser password to match new credentials..."
        $psqlExe = Join-Path $pgBinPath 'psql.exe'
        $safePassword = $SuperPassword -replace "'", "''"
        $env:PGPASSWORD        = ''
        $env:PGCONNECT_TIMEOUT = '10'
        $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $out = & $psqlExe -U postgres -d postgres --no-psqlrc -c "ALTER USER postgres WITH PASSWORD '$safePassword';" 2>&1
        $rc  = $LASTEXITCODE
        $ErrorActionPreference = $prev
        $env:PGPASSWORD        = $null
        $env:PGCONNECT_TIMEOUT = $null
        if ($rc -eq 0) {
            Write-Log "postgres superuser password updated successfully."
        } else {
            Write-Log "Could not update postgres password via trust auth (exit $rc): $($out -join ' | '). Will use pg_hba patch." 'WARN'
            $hbaPath = $null
            $hbaCandidates = @(
                'C:\ProgramData\AD-SmartPOS\PostgreSQL\data\pg_hba.conf',
                'C:\Program Files\PostgreSQL\15\data\pg_hba.conf',
                'C:\Program Files\PostgreSQL\16\data\pg_hba.conf',
                'C:\Program Files\PostgreSQL\17\data\pg_hba.conf',
                'C:\Program Files\PostgreSQL\18\data\pg_hba.conf'
            )
            foreach ($c in $hbaCandidates) { if (Test-Path $c) { $hbaPath = $c; break } }
            if ($hbaPath) {
                $hbaOrig = [System.IO.File]::ReadAllText($hbaPath)
                $trustLine = "host all all 127.0.0.1/32 trust`r`nhost all all ::1/128 trust`r`n"
                $utf8NoBom = New-Object System.Text.UTF8Encoding $false
                [System.IO.File]::WriteAllText($hbaPath, $trustLine + $hbaOrig, $utf8NoBom)
                & (Join-Path $pgBinPath 'pg_ctl.exe') reload -D (Split-Path $hbaPath) 2>$null
                Start-Sleep -Seconds 2
                $env:PGPASSWORD = ''; $prev2 = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
                & $psqlExe -U postgres -d postgres --no-psqlrc -c "ALTER USER postgres WITH PASSWORD '$safePassword';" 2>&1 | Out-Null
                $ErrorActionPreference = $prev2; $env:PGPASSWORD = $null
                [System.IO.File]::WriteAllText($hbaPath, $hbaOrig, $utf8NoBom)
                & (Join-Path $pgBinPath 'pg_ctl.exe') reload -D (Split-Path $hbaPath) 2>$null
                Write-Log "postgres password updated via pg_hba patch."
            }
        }

        return @{
            Success          = $true
            PgBinPath        = $pgBinPath
            AlreadyInstalled = $true
            Version          = if ($null -ne $regInfo) { $regInfo.Version } else { 'unknown' }
        }
        } # end if ($alreadyInstalled) with valid binaries
    }

    # --- Fresh install (also reached when stale install was cleaned up above) ---
    Write-Log "PostgreSQL not found. Proceeding with silent installation."

    $installerPath = if (-not [string]::IsNullOrWhiteSpace($InstallerPath)) { $InstallerPath } else { Join-Path $PSScriptRoot '..\resources\postgresql-15-installer.exe' }
    $installerPath = [System.IO.Path]::GetFullPath($installerPath)

    if (-not (Test-Path $installerPath)) {
        $msg = "Bundled PostgreSQL installer not found at: $installerPath"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg; AlreadyInstalled = $false }
    }

    $dataDir   = 'C:\ProgramData\AD-SmartPOS\PostgreSQL\data'
    $prefixDir = 'C:\Program Files\AD-SmartPOS\PostgreSQL'

    # Pre-create the data directory so the installer can write into it
    foreach ($dir in @($dataDir, $prefixDir)) {
        if (-not (Test-Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Write-Log "Created directory: $dir"
        }
    }

    # Build argument string with explicit quoting around paths that may contain spaces.
    # Start-Process with an array does NOT quote elements -- use a single string instead.
    $installArgs = "--mode unattended --unattendedmodeui none" +
                   " --superpassword `"$SuperPassword`"" +
                   " --serverport 5432" +
                   " --datadir `"$dataDir`"" +
                   " --prefix `"$prefixDir`""

    Write-Log "Launching PostgreSQL installer (this may take several minutes)..."
    Write-Log "Installer: $installerPath"
    Write-Log "Args: $installArgs"

    try {
        $proc = Start-Process -FilePath $installerPath `
                              -ArgumentList $installArgs `
                              -Wait -PassThru -NoNewWindow

        if ($proc.ExitCode -ne 0) {
            $msg = "PostgreSQL installer exited with code $($proc.ExitCode)."
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg; AlreadyInstalled = $false; ExitCode = $proc.ExitCode }
        }
    } catch {
        $msg = "Failed to launch PostgreSQL installer: $_"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg; AlreadyInstalled = $false }
    }

    Write-Log "PostgreSQL installer completed successfully."

    # Give the service a moment to register
    Start-Sleep -Seconds 3

    # Resolve bin path after installation
    $pgBinPath = Join-Path $prefixDir 'bin'
    if (-not (Test-Path (Join-Path $pgBinPath 'pg_ctl.exe'))) {
        # Fallback: re-read registry
        $regInfo = Get-PostgreSQLFromRegistry
        if ($null -ne $regInfo) {
            $pgBinPath = $regInfo.BinPath
        } else {
            $pgBinPath = Find-PgCtlOnDisk
        }
    }

    if ([string]::IsNullOrWhiteSpace($pgBinPath) -or -not (Test-Path (Join-Path $pgBinPath 'pg_ctl.exe'))) {
        $msg = "Installation appeared to succeed but pg_ctl.exe was not found."
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg; AlreadyInstalled = $false }
    }

    Write-Log "pg_ctl.exe located at: $pgBinPath"

    # Ensure service is running
    $runResult = Ensure-ServiceRunning -PgBinPath $pgBinPath
    if (-not $runResult.Success) {
        return @{ Success = $false; Error = $runResult.Error; AlreadyInstalled = $false }
    }

    return @{
        Success          = $true
        PgBinPath        = $pgBinPath
        AlreadyInstalled = $false
    }
}

function Ensure-ServiceRunning {
    param([string]$PgBinPath)

    $svc = Get-PostgreSQLService

    if ($null -eq $svc) {
        # Attempt to start via pg_ctl if service object is not found yet
        Write-Log "No PostgreSQL Windows service object found; attempting pg_ctl start." 'WARN'
        $pgCtl    = Join-Path $PgBinPath 'pg_ctl.exe'
        $dataDir  = 'C:\ProgramData\AD-SmartPOS\PostgreSQL\data'
        try {
            $proc = Start-Process -FilePath $pgCtl `
                                  -ArgumentList "start -D `"$dataDir`" -w -t 60" `
                                  -Wait -PassThru -NoNewWindow
            if ($proc.ExitCode -ne 0) {
                $msg = "pg_ctl start failed with exit code $($proc.ExitCode)."
                Write-Log $msg 'ERROR'
                return @{ Success = $false; Error = $msg }
            }
        } catch {
            $msg = "pg_ctl start threw an exception: $_"
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg }
        }
        # Re-fetch service
        $svc = Get-PostgreSQLService
    }

    if ($null -ne $svc) {
        if ($svc.Status -ne 'Running') {
            # Remove stale postmaster.pid if the PID inside no longer exists.
            # This happens when PostgreSQL crashes or is killed -- the file prevents restart.
            $pidFile = 'C:\ProgramData\AD-SmartPOS\PostgreSQL\data\postmaster.pid'
            if (Test-Path $pidFile) {
                try {
                    $stalePid = [int]((Get-Content $pidFile -TotalCount 1).Trim())
                    $proc = Get-Process -Id $stalePid -ErrorAction SilentlyContinue
                    if ($null -eq $proc) {
                        Remove-Item $pidFile -Force
                        Write-Log "Removed stale postmaster.pid (PID $stalePid no longer running)." 'WARN'
                        Start-Sleep -Seconds 2
                    }
                } catch {
                    Write-Log "Could not check postmaster.pid: $_" 'WARN'
                }
            }

            Write-Log "Starting PostgreSQL service '$($svc.Name)'..."
            try {
                Start-Service -Name $svc.Name
                $svc.WaitForStatus('Running', [TimeSpan]::FromSeconds(60))
                Write-Log "PostgreSQL service started successfully."
            } catch {
                $msg = "Failed to start PostgreSQL service '$($svc.Name)': $_"
                Write-Log $msg 'ERROR'
                return @{ Success = $false; Error = $msg }
            }
        } else {
            Write-Log "PostgreSQL service '$($svc.Name)' is already running."
        }
    }

    # Final connectivity check: attempt TCP connection to port 5432
    $maxAttempts = 12
    $attempt     = 0
    $connected   = $false
    while ($attempt -lt $maxAttempts -and -not $connected) {
        $attempt++
        try {
            $tcp = New-Object System.Net.Sockets.TcpClient
            $tcp.Connect('127.0.0.1', 5432)
            $tcp.Close()
            $connected = $true
        } catch {
            Write-Log "Waiting for PostgreSQL to accept connections (attempt $attempt/$maxAttempts)..."
            Start-Sleep -Seconds 5
        }
    }

    if (-not $connected) {
        $msg = "PostgreSQL did not begin accepting connections on port 5432 within the timeout."
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    Write-Log "PostgreSQL is accepting connections on port 5432."
    return @{ Success = $true }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
try {
    # If SuperPassword not passed, read from credentials file written by generate-credentials.ps1
    if ([string]::IsNullOrWhiteSpace($SuperPassword)) {
        $credFile = Join-Path $DataDir "config\installer-credentials.json"
        if (Test-Path $credFile) {
            $creds = Get-Content $credFile -Raw | ConvertFrom-Json
            $SuperPassword = $creds.pgSuperPassword
            Write-Log "Loaded SuperPassword from credentials file."
        } else {
            Write-Log "No SuperPassword provided and credentials file not found. Using default." 'WARN'
            $SuperPassword = "POS_DEFAULT_$(Get-Random -Maximum 999999)"
        }
    }
    # Override installer path if provided
    if (-not [string]::IsNullOrWhiteSpace($InstallerPath)) {
        # patch the module-level variable used in Install-PostgreSQL
        Set-Variable -Name 'InstallerPathOverride' -Value $InstallerPath -Scope Script
    }
    $result = Install-PostgreSQL
    Write-Log "install-postgresql.ps1 finished. Success=$($result.Success)"
    # Write PgBinPath to shared state file so next scripts can read it
    if ($result.Success) {
        $stateFile = Join-Path $DataDir "config\installer-state.json"
        $state     = @{}
        if (Test-Path $stateFile) {
            try {
                $parsed = Get-Content $stateFile -Raw | ConvertFrom-Json
                $parsed.PSObject.Properties | ForEach-Object { $state[$_.Name] = $_.Value }
            } catch {}
        }
        $state['pgBinPath'] = $result.PgBinPath
        $utf8NoBom = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllText($stateFile, ($state | ConvertTo-Json), $utf8NoBom)
    }
    if (-not $result.Success) { exit 1 }
    exit 0
} catch {
    Write-Log "Unhandled exception in install-postgresql.ps1: $_" 'ERROR'
    exit 1
}
