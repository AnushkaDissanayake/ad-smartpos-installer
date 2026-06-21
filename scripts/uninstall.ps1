#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Completely uninstalls AD-SmartPOS from this machine.

.DESCRIPTION
    Removes:
      - AD-SmartPOS-Backend Windows service (via WinSW and/or sc.exe)
      - Windows Firewall rules
      - Scheduled tasks
      - Start Menu and Desktop shortcuts
      - Program Files installation directory (C:\Program Files\AD-SmartPOS)
      - Optionally ProgramData directory (C:\ProgramData\AD-SmartPOS)
      - Optionally PostgreSQL

.PARAMETER KeepDatabase
    If specified, PostgreSQL and the ProgramData\AD-SmartPOS directory are preserved.
    Equivalent to selecting "Keep my data" in a GUI uninstaller.

.PARAMETER KeepData
    Preserve C:\ProgramData\AD-SmartPOS (config, logs, backups) even when removing the app.

.PARAMETER Silent
    Do not prompt for confirmation on any step. Use with care.

.PARAMETER LogFile
    Uninstall log path. Defaults to C:\ProgramData\AD-SmartPOS\Logs\uninstall.log
    (written before ProgramData is removed).
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$KeepDatabase,
    [switch]$KeepData,
    [switch]$Silent,

    [Parameter(Mandatory = $false)]
    [string]$InstallDir = 'C:\Program Files\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$DataDir = 'C:\ProgramData\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$LogFile = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'   # keep going even if individual steps fail

$ServiceName  = 'AD-SmartPOS-Backend'
$ServiceDir   = Join-Path $InstallDir 'service'

# Default log file inside DataDir so it moves with the parameter
if ([string]::IsNullOrWhiteSpace($LogFile)) {
    $LogFile = Join-Path $DataDir 'Logs\uninstall.log'
}

$FirewallRules = @(
    'AD SmartPOS Backend',
    'AD SmartPOS DB Local',
    'AD SmartPOS Barcode Relay'
)
$ScheduledTasks = @(
    'AD-SmartPOS Daily Backup'
)
$RegistryPaths = @(
    'HKLM:\SOFTWARE\AD-SmartPOS',
    'HKCU:\SOFTWARE\AD-SmartPOS'
)
# Inno Setup uninstall key uses the AppId GUID
$InnoUninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}_is1'
$StartMenuDir   = [System.Environment]::GetFolderPath('CommonStartMenu') + '\Programs\AD-SmartPOS'
$DesktopLnkPath = [System.Environment]::GetFolderPath('CommonDesktopDirectory') + '\AD SmartPOS.lnk'

# ---------------------------------------------------------------------------
# Logging (must work even after DataDir is removed, so log to TEMP as fallback)
# ---------------------------------------------------------------------------
$script:logFallback = $false
function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO','WARN','ERROR')]
        [string]$Level = 'INFO'
    )
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry     = "[$timestamp] [$Level] [uninstall] $Message"
    Write-Host $entry

    $target = if ($script:logFallback) {
        Join-Path $env:TEMP 'AD-SmartPOS-uninstall.log'
    } else {
        $LogFile
    }

    try {
        $logDir = Split-Path $target -Parent
        if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        Add-Content -Path $target -Value $entry -Encoding UTF8
    } catch {
        # Last resort: stderr
        Write-Error "Cannot write to log: $_"
    }
}

# ---------------------------------------------------------------------------
# Confirmation helper
# ---------------------------------------------------------------------------
function Confirm-Step {
    param([string]$Question)
    if ($Silent) { return $true }
    $answer = Read-Host "$Question [Y/N]"
    return ($answer -match '^[Yy]')
}

# ---------------------------------------------------------------------------
# Step 1: Stop and remove the backend service
# ---------------------------------------------------------------------------
function Remove-BackendService {
    Write-Log "--- Step 1: Remove backend service ---"

    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -eq $svc) {
        Write-Log "Service '$ServiceName' not found; skipping."
        return
    }

    # Stop
    if ($svc.Status -eq 'Running') {
        Write-Log "Stopping service '$ServiceName'..."
        try {
            Stop-Service -Name $ServiceName -Force
            $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60))
            Write-Log "Service stopped."
        } catch {
            Write-Log "Stop-Service threw: $_ -- attempting taskkill fallback." 'WARN'
            $procs = Get-WmiObject Win32_Service -Filter "Name='$ServiceName'" -ErrorAction SilentlyContinue
            if ($null -ne $procs -and $procs.ProcessId -gt 0) {
                taskkill /PID $procs.ProcessId /F 2>$null
            }
        }
    }

    # WinSW uninstall -- must run from service directory so it finds winsw.xml
    $winswExe = Join-Path $ServiceDir 'winsw.exe'
    if (Test-Path $winswExe) {
        Write-Log "Running WinSW uninstall..."
        try {
            Push-Location $ServiceDir
            $winswOut = & $winswExe uninstall 2>&1
            $winswRc  = $LASTEXITCODE
            Pop-Location
            Write-Log "WinSW uninstall exit code: $winswRc  output: $($winswOut -join ' | ')"
        } catch {
            if ((Get-Location).Path -eq $ServiceDir) { Pop-Location }
            Write-Log "WinSW uninstall threw: $_" 'WARN'
        }
    }

    # sc.exe delete (belt-and-suspenders -- removes service if WinSW left it behind)
    Start-Sleep -Seconds 2
    $remaining = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -ne $remaining) {
        $scOut = & sc.exe delete $ServiceName 2>&1
        Write-Log "sc.exe delete: $scOut"
    } else {
        Write-Log "Service '$ServiceName' no longer exists after WinSW uninstall."
    }

    # Also remove barcode relay service
    $relaySvcName = 'AD-SmartPOS-Relay'
    $relayWinsw   = Join-Path $ServiceDir 'winsw-relay.exe'
    $relaySvc     = Get-Service -Name $relaySvcName -ErrorAction SilentlyContinue
    if ($null -ne $relaySvc) {
        Write-Log "Stopping and removing barcode relay service..."
        Stop-Service -Name $relaySvcName -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        if (Test-Path $relayWinsw) {
            Push-Location $ServiceDir
            & $relayWinsw uninstall 2>&1 | Out-Null
            Pop-Location
        }
        $relayRemaining = Get-Service -Name $relaySvcName -ErrorAction SilentlyContinue
        if ($null -ne $relayRemaining) {
            & sc.exe delete $relaySvcName 2>&1 | Out-Null
        }
        Write-Log "Barcode relay service removed."
    }
}

# ---------------------------------------------------------------------------
# Step 2: Optionally remove PostgreSQL
# ---------------------------------------------------------------------------
function Remove-PostgreSQL {
    Write-Log "--- Step 2: Remove PostgreSQL ---"

    if ($KeepDatabase) {
        Write-Log "KeepDatabase flag set; skipping PostgreSQL removal."
        return
    }

    if (-not $Silent) {
        if (-not (Confirm-Step "Remove PostgreSQL and ALL database data? This cannot be undone.")) {
            Write-Log "User chose to keep PostgreSQL."
            return
        }
    }

    # Stop PostgreSQL service
    $pgSvc = Get-Service -Name 'postgresql*' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $pgSvc -and $pgSvc.Status -eq 'Running') {
        Write-Log "Stopping PostgreSQL service '$($pgSvc.Name)'..."
        try { Stop-Service -Name $pgSvc.Name -Force }
        catch { Write-Log "Failed to stop PostgreSQL service: $_" 'WARN' }
    }

    # Locate uninstaller
    $uninstSearch = @(
        'C:\Program Files\AD-SmartPOS\PostgreSQL',
        'C:\Program Files\PostgreSQL'
    )
    $uninstExe = $null
    foreach ($root in $uninstSearch) {
        $found = Get-ChildItem -Path $root -Filter 'uninstall-postgresql.exe' -Recurse -ErrorAction SilentlyContinue |
                 Select-Object -First 1
        if ($null -ne $found) { $uninstExe = $found.FullName; break }
    }

    if ($null -ne $uninstExe) {
        Write-Log "Running PostgreSQL uninstaller: $uninstExe"
        $proc = Start-Process -FilePath $uninstExe `
                              -ArgumentList '--mode unattended --unattendedmodeui none' `
                              -Wait -PassThru -NoNewWindow
        Write-Log "PostgreSQL uninstaller exit code: $($proc.ExitCode)"
    } else {
        Write-Log "PostgreSQL uninstaller not found; removing data directory manually." 'WARN'
        $pgDataDir = 'C:\ProgramData\AD-SmartPOS\PostgreSQL'
        if (Test-Path $pgDataDir) {
            Remove-Item $pgDataDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log "Removed PostgreSQL data directory: $pgDataDir"
        }
        $pgBinDir = 'C:\Program Files\AD-SmartPOS\PostgreSQL'
        if (Test-Path $pgBinDir) {
            Remove-Item $pgBinDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log "Removed PostgreSQL bin directory: $pgBinDir"
        }
    }
}

# ---------------------------------------------------------------------------
# Step 3: Remove firewall rules
# ---------------------------------------------------------------------------
function Remove-FirewallRules {
    Write-Log "--- Step 3: Remove firewall rules ---"
    foreach ($ruleName in $FirewallRules) {
        $existing = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
        if ($null -ne $existing) {
            try {
                Remove-NetFirewallRule -DisplayName $ruleName
                Write-Log "Removed firewall rule: '$ruleName'"
            } catch {
                Write-Log "Failed to remove firewall rule '$ruleName': $_" 'WARN'
            }
        } else {
            Write-Log "Firewall rule '$ruleName' not found; skipping."
        }
    }
}

# ---------------------------------------------------------------------------
# Step 4: Remove scheduled tasks
# ---------------------------------------------------------------------------
function Remove-ScheduledTasks {
    Write-Log "--- Step 4: Remove scheduled tasks ---"
    foreach ($taskName in $ScheduledTasks) {
        $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        if ($null -ne $task) {
            try {
                Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
                Write-Log "Removed scheduled task: '$taskName'"
            } catch {
                Write-Log "Failed to remove scheduled task '$taskName': $_" 'WARN'
            }
        } else {
            Write-Log "Scheduled task '$taskName' not found; skipping."
        }
    }
}

# ---------------------------------------------------------------------------
# Step 5: Remove shortcuts
# ---------------------------------------------------------------------------
function Remove-Shortcuts {
    Write-Log "--- Step 5: Remove shortcuts ---"

    if (Test-Path $DesktopLnkPath) {
        try {
            Remove-Item $DesktopLnkPath -Force
            Write-Log "Removed desktop shortcut: $DesktopLnkPath"
        } catch {
            Write-Log "Failed to remove desktop shortcut: $_" 'WARN'
        }
    }

    if (Test-Path $StartMenuDir) {
        try {
            Remove-Item $StartMenuDir -Recurse -Force
            Write-Log "Removed Start Menu folder: $StartMenuDir"
        } catch {
            Write-Log "Failed to remove Start Menu folder: $_" 'WARN'
        }
    }
}

# ---------------------------------------------------------------------------
# Step 6: Remove ProgramData (optional)
# ---------------------------------------------------------------------------
function Remove-ProgramData {
    Write-Log "--- Step 6: Remove ProgramData ---"

    if ($KeepData -or $KeepDatabase) {
        Write-Log "KeepData/KeepDatabase flag set; preserving $DataDir."
        return
    }

    if (-not $Silent) {
        if (-not (Confirm-Step "Remove all AD-SmartPOS data (logs, backups, config) from $DataDir?")) {
            Write-Log "User chose to keep ProgramData."
            return
        }
    }

    # Switch log to TEMP before deleting the directory that contains the log
    $script:logFallback = $true
    Write-Log "Switching log to TEMP before removing $DataDir."

    if (Test-Path $DataDir) {
        try {
            Remove-Item $DataDir -Recurse -Force
            Write-Log "Removed: $DataDir"
        } catch {
            Write-Log "Failed to fully remove '$DataDir': $_" 'WARN'
            # Try item-by-item
            Get-ChildItem $DataDir -Recurse | Sort-Object FullName -Descending |
                ForEach-Object {
                    try { Remove-Item $_.FullName -Force -Recurse } catch {}
                }
        }
    } else {
        Write-Log "$DataDir not found; skipping."
    }
}

# ---------------------------------------------------------------------------
# Step 7: Remove Program Files installation directory
# ---------------------------------------------------------------------------
function Remove-InstallDirectory {
    Write-Log "--- Step 7: Remove Program Files directory ---"

    # Kill Electron/AD SmartPOS process if still running -- it locks files in the install dir
    $electronProcs = Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -match 'AD SmartPOS|electron' -or
        ($_.MainWindowTitle -match 'AD SmartPOS') -or
        ($_.Path -like "*AD-SmartPOS*")
    }
    foreach ($proc in $electronProcs) {
        try {
            Write-Log "Killing process: $($proc.Name) (PID $($proc.Id))"
            $proc.Kill()
            $proc.WaitForExit(5000)
        } catch {
            Write-Log "Could not kill process $($proc.Name): $_" 'WARN'
        }
    }
    # Also kill by executable name patterns
    @('AD SmartPOS', 'adsmartpos') | ForEach-Object {
        Stop-Process -Name $_ -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2

    if (Test-Path $InstallDir) {
        try {
            Start-Sleep -Seconds 2

            if ($KeepDatabase) {
                # Delete everything except the PostgreSQL subdirectory --
                # its binaries are needed to run the service after reinstall.
                $pgSubDir = Join-Path $InstallDir 'PostgreSQL'
                Get-ChildItem $InstallDir -Force | Where-Object { $_.FullName -ne $pgSubDir } | ForEach-Object {
                    try { Remove-Item $_.FullName -Recurse -Force } catch {
                        Write-Log "Could not remove '$($_.FullName)': $_" 'WARN'
                    }
                }
                Write-Log "Removed install directory contents (PostgreSQL binaries preserved at $pgSubDir)."
            } else {
                Remove-Item $InstallDir -Recurse -Force
                Write-Log "Removed: $InstallDir"
            }
        } catch {
            Write-Log "Failed to fully remove '$InstallDir': $_" 'WARN'
            Get-ChildItem $InstallDir -Recurse | Sort-Object FullName -Descending |
                ForEach-Object {
                    try { Remove-Item $_.FullName -Force -Recurse } catch {}
                }
        }
    } else {
        Write-Log "$InstallDir not found; skipping."
    }
}

# ---------------------------------------------------------------------------
# Step 8: Remove registry entries
# ---------------------------------------------------------------------------
function Remove-RegistryEntries {
    Write-Log "--- Step 8: Remove registry entries ---"

    # App-specific keys
    foreach ($path in $RegistryPaths) {
        if (Test-Path $path) {
            try {
                Remove-Item $path -Recurse -Force
                Write-Log "Removed registry key: $path"
            } catch {
                Write-Log "Failed to remove registry key '$path': $_" 'WARN'
            }
        }
    }

    # Inno Setup uninstall key (GUID-based) -- this removes the entry from Control Panel
    if (Test-Path $InnoUninstallKey) {
        try {
            Remove-Item $InnoUninstallKey -Recurse -Force
            Write-Log "Removed Inno Setup uninstall registry key."
        } catch {
            Write-Log "Failed to remove Inno uninstall key: $_" 'WARN'
        }
    }

    # PostgreSQL registry entries for our installation
    if (-not $KeepDatabase) {
        $pgRegPaths = @(
            'HKLM:\SOFTWARE\PostgreSQL',
            'HKLM:\SOFTWARE\WOW6432Node\PostgreSQL'
        )
        foreach ($path in $pgRegPaths) {
            $ourKey = Join-Path $path 'Installations\postgresql-AD-SmartPOS-15'
            if (Test-Path $ourKey) {
                try {
                    Remove-Item $ourKey -Recurse -Force
                    Write-Log "Removed PostgreSQL registry entry: $ourKey"
                } catch {
                    Write-Log "Failed to remove '$ourKey': $_" 'WARN'
                }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Main uninstall orchestrator
# ---------------------------------------------------------------------------
function Start-Uninstall {
    Write-Log "========================================="
    Write-Log "AD-SmartPOS Uninstaller started"
    Write-Log "KeepDatabase=$KeepDatabase  KeepData=$KeepData  Silent=$Silent"
    Write-Log "========================================="

    if (-not $Silent) {
        Write-Host ""
        Write-Host "This will remove AD-SmartPOS from your computer." -ForegroundColor Yellow
        if (-not $KeepDatabase) {
            Write-Host "WARNING: All database data will be permanently deleted." -ForegroundColor Red
        }
        Write-Host ""
        if (-not (Confirm-Step "Proceed with uninstall?")) {
            Write-Log "Uninstall cancelled by user."
            return @{ Success = $false; Reason = 'Cancelled' }
        }
    }

    $steps = @(
        { Remove-BackendService },
        { Remove-PostgreSQL },
        { Remove-FirewallRules },
        { Remove-ScheduledTasks },
        { Remove-Shortcuts },
        { Remove-ProgramData },
        { Remove-InstallDirectory },
        { Remove-RegistryEntries }
    )

    $errors = 0
    foreach ($step in $steps) {
        try {
            & $step
        } catch {
            Write-Log "Step failed: $_" 'ERROR'
            $errors++
        }
    }

    if ($errors -eq 0) {
        Write-Log "Uninstall completed successfully."
        Write-Host ""
        Write-Host "AD-SmartPOS has been removed from this computer." -ForegroundColor Green
        if ($KeepData -or $KeepDatabase) {
            Write-Host "Your data has been preserved in $DataDir." -ForegroundColor Cyan
        }
        return @{ Success = $true; ErrorCount = 0 }
    } else {
        Write-Log "Uninstall completed with $errors error(s). Some items may require manual removal." 'WARN'
        Write-Host ""
        Write-Host "Uninstall finished with $errors warning(s). Check the log for details." -ForegroundColor Yellow
        return @{ Success = $true; ErrorCount = $errors }
    }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
try {
    $result = Start-Uninstall
    if ($result -and $result.Success -eq $false) { exit 1 }
    exit 0
} catch {
    Write-Log "Fatal unhandled exception: $_" 'ERROR'
    exit 1
}
