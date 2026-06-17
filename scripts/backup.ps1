#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Backup, restore, list, and cleanup AD-SmartPOS database backups.

.PARAMETER Action
    One of: Backup | Restore | List | Cleanup

.PARAMETER BackupFile
    Full path to a .dump file. Required for Restore action.

.PARAMETER PgBinPath
    Directory containing pg_dump, pg_restore, psql, etc.
    If omitted, the script attempts to read from app-config.json or auto-detect.

.PARAMETER DbName
    Database name. If omitted, read from db-credentials.json (default: point_of_sales).

.PARAMETER DbUser
    Application DB user. If omitted, read from db-credentials.json.

.PARAMETER DbPassword
    Application DB user password. If omitted, read from db-credentials.json.

.PARAMETER RetentionDays
    Number of days to keep backups for the Cleanup action. Default: 30.

.PARAMETER LogFile
    Path to the log file. Defaults to C:\ProgramData\AD-SmartPOS\Logs\backup.log
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Backup','Restore','List','Cleanup')]
    [string]$Action,

    [Parameter(Mandatory = $false)]
    [string]$BackupFile,

    [Parameter(Mandatory = $false)]
    [string]$PgBinPath,

    [Parameter(Mandatory = $false)]
    [string]$DbName,

    [Parameter(Mandatory = $false)]
    [string]$DbUser,

    [Parameter(Mandatory = $false)]
    [string]$DbPassword,

    [Parameter(Mandatory = $false)]
    [int]$RetentionDays = 30,

    [Parameter(Mandatory = $false)]
    [string]$LogFile = 'C:\ProgramData\AD-SmartPOS\Logs\backup.log'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BackupDir   = 'C:\ProgramData\AD-SmartPOS\Backups'
$ConfigDir   = 'C:\ProgramData\AD-SmartPOS\config'
$ServiceName = 'AD-SmartPOS-Backend'

function ConvertTo-Hashtable {
    param([Parameter(ValueFromPipeline)][object]$InputObject)
    $ht = @{}
    if ($null -eq $InputObject) { return $ht }
    $InputObject.PSObject.Properties | ForEach-Object { $ht[$_.Name] = $_.Value }
    return $ht
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO','WARN','ERROR')]
        [string]$Level = 'INFO'
    )
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry     = "[$timestamp] [$Level] [backup/$Action] $Message"
    Write-Host $entry
    try {
        $logDir = Split-Path $LogFile -Parent
        if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        Add-Content -Path $LogFile -Value $entry -Encoding UTF8
    } catch {
        Write-Warning "Could not write to log: $_"
    }
}

# ---------------------------------------------------------------------------
# Load credentials from db-credentials.json (DPAPI-decrypted)
# ---------------------------------------------------------------------------
function Get-StoredCredentials {
    $credPath = Join-Path $ConfigDir 'db-credentials.json'
    if (-not (Test-Path $credPath)) {
        Write-Log "db-credentials.json not found at $credPath" 'WARN'
        return $null
    }
    try {
        $creds = Get-Content $credPath -Raw | ConvertFrom-Json
        # Decrypt DPAPI-protected password
        $secureDb    = $creds.dbPasswordEncrypted    | ConvertTo-SecureString
        $secureSuper = $creds.superPasswordEncrypted | ConvertTo-SecureString
        $bstrDb    = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureDb)
        $bstrSuper = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureSuper)
        return @{
            DbName         = $creds.dbName
            DbUser         = $creds.dbUser
            DbPassword     = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstrDb)
            SuperPassword  = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstrSuper)
        }
    } catch {
        Write-Log "Failed to decrypt stored credentials: $_" 'WARN'
        return $null
    }
}

# ---------------------------------------------------------------------------
# Resolve runtime parameters (CLI > credentials file > defaults)
# ---------------------------------------------------------------------------
function Resolve-Parameters {
    $stored = Get-StoredCredentials

    if ([string]::IsNullOrWhiteSpace($script:DbName)) {
        $script:DbName = if ($null -ne $stored -and $stored.DbName) { $stored.DbName } else { 'point_of_sales' }
    }
    if ([string]::IsNullOrWhiteSpace($script:DbUser)) {
        $script:DbUser = if ($null -ne $stored -and $stored.DbUser) { $stored.DbUser } else { 'pos_user' }
    }
    if ([string]::IsNullOrWhiteSpace($script:DbPassword)) {
        $script:DbPassword = if ($null -ne $stored) { $stored.DbPassword } else { '' }
    }

    # Resolve PgBinPath from app-config.json or known default
    if ([string]::IsNullOrWhiteSpace($script:PgBinPath)) {
        $defaultBin = 'C:\Program Files\AD-SmartPOS\PostgreSQL\bin'
        if (Test-Path (Join-Path $defaultBin 'pg_dump.exe')) {
            $script:PgBinPath = $defaultBin
        } else {
            # Search common locations
            $candidates = Get-ChildItem 'C:\Program Files\PostgreSQL' -Filter 'pg_dump.exe' -Recurse -ErrorAction SilentlyContinue |
                          Select-Object -First 1
            if ($null -ne $candidates) {
                $script:PgBinPath = $candidates.DirectoryName
            }
        }
    }

    Write-Log "Resolved: DbName=$($script:DbName)  DbUser=$($script:DbUser)  PgBinPath=$($script:PgBinPath)"
}

# ---------------------------------------------------------------------------
# Update lastBackup in app-config.json
# ---------------------------------------------------------------------------
function Update-LastBackupTimestamp {
    param([string]$BackupFilePath)
    $appCfg = Join-Path $ConfigDir 'app-config.json'
    if (-not (Test-Path $appCfg)) { return }
    try {
        $cfg = Get-Content $appCfg -Raw | ConvertFrom-Json | ConvertTo-Hashtable
        $cfg['lastBackup'] = (Get-Date -Format 'o')
        $cfg['lastBackupFile'] = $BackupFilePath
        $utf8NoBom = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllText($appCfg, ($cfg | ConvertTo-Json -Depth 5), $utf8NoBom)
        Write-Log "Updated lastBackup timestamp in app-config.json."
    } catch {
        Write-Log "Failed to update app-config.json: $_" 'WARN'
    }
}

# ---------------------------------------------------------------------------
# ACTION: Backup
# ---------------------------------------------------------------------------
function Invoke-Backup {
    Write-Log "Starting backup of database '$DbName'."

    if (-not (Test-Path $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }

    $timestamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupFile = Join-Path $BackupDir "POS-Backup-$timestamp.dump"
    $pgDump     = Join-Path $PgBinPath 'pg_dump.exe'

    if (-not (Test-Path $pgDump)) {
        $msg = "pg_dump.exe not found at: $pgDump"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    $env:PGPASSWORD        = $DbPassword
    $env:PGCONNECT_TIMEOUT = '15'
    try {
        # Use & operator to avoid Start-Process pipe-buffer deadlock
        $dumpOut = & $pgDump -U $DbUser -h 127.0.0.1 -p 5432 `
                             -d $DbName -Fc --compress=9 -f $backupFile 2>&1
        $dumpRc  = $LASTEXITCODE
        if ($dumpOut) { Write-Log "pg_dump output: $($dumpOut -join ' | ')" }
        if ($dumpRc -ne 0) {
            $msg = "pg_dump failed with exit code $dumpRc."
            Write-Log $msg 'ERROR'
            Remove-Item $backupFile -ErrorAction SilentlyContinue
            return @{ Success = $false; Error = $msg }
        }
    } finally {
        $env:PGPASSWORD        = $null
        $env:PGCONNECT_TIMEOUT = $null
    }

    $fileInfo = Get-Item $backupFile
    $sizeMB   = [math]::Round($fileInfo.Length / 1MB, 2)
    Write-Log "Backup completed: $backupFile  ($sizeMB MB)"

    Update-LastBackupTimestamp -BackupFilePath $backupFile

    return @{ Success = $true; BackupFile = $backupFile; SizeMB = $sizeMB }
}

# ---------------------------------------------------------------------------
# ACTION: Restore
# ---------------------------------------------------------------------------
function Invoke-Restore {
    if ([string]::IsNullOrWhiteSpace($BackupFile)) {
        $msg = "-BackupFile is required for the Restore action."
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }
    if (-not (Test-Path $BackupFile)) {
        $msg = "Backup file not found: $BackupFile"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    Write-Log "Starting restore from: $BackupFile"

    $psqlExe      = Join-Path $PgBinPath 'psql.exe'
    $pgRestoreExe = Join-Path $PgBinPath 'pg_restore.exe'
    $superPwd     = (Get-StoredCredentials).SuperPassword

    # ---- Stop backend service ----
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -ne $svc -and $svc.Status -eq 'Running') {
        Write-Log "Stopping service '$ServiceName'..."
        Stop-Service -Name $ServiceName -Force
        $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60))
        Write-Log "Service stopped."
    }

    $env:PGPASSWORD = $superPwd
    try {
        # ---- Terminate existing connections ----
        Write-Log "Terminating active connections to '$DbName'..."
        $terminateSql = "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$DbName' AND pid <> pg_backend_pid();"
        & $psqlExe -U postgres -d postgres --no-psqlrc -c $terminateSql | Out-Null

        # ---- Drop and recreate database ----
        Write-Log "Dropping database '$DbName'..."
        & $psqlExe -U postgres -d postgres --no-psqlrc -c "DROP DATABASE IF EXISTS `"$DbName`";" | Out-Null

        Write-Log "Recreating database '$DbName'..."
        & $psqlExe -U postgres -d postgres --no-psqlrc `
            -c "CREATE DATABASE `"$DbName`" OWNER `"$DbUser`" ENCODING 'UTF8' TEMPLATE template0;" | Out-Null

        # ---- Run pg_restore ----
        Write-Log "Running pg_restore..."
        $env:PGPASSWORD = $superPwd
        $proc = Start-Process -FilePath $pgRestoreExe `
            -ArgumentList @('-U', 'postgres', '-h', '127.0.0.1', '-p', '5432',
                            '-d', $DbName, '--no-password', '--verbose', $BackupFile) `
            -Wait -PassThru -NoNewWindow `
            -RedirectStandardError "$BackupFile.restore.log"

        $restoreLog = if (Test-Path "$BackupFile.restore.log") { Get-Content "$BackupFile.restore.log" -Raw } else { '' }
        Remove-Item "$BackupFile.restore.log" -ErrorAction SilentlyContinue
        if ($restoreLog) { Write-Log "pg_restore output: $restoreLog" }

        # pg_restore exits 1 for warnings; treat only exit 2+ as error
        if ($proc.ExitCode -ge 2) {
            $msg = "pg_restore failed with exit code $($proc.ExitCode)."
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg }
        }
    } finally {
        $env:PGPASSWORD = $null
    }

    # ---- Re-grant privileges ----
    Write-Log "Re-applying privileges..."
    $env:PGPASSWORD = $superPwd
    & $psqlExe -U postgres -d $DbName --no-psqlrc `
        -c "GRANT ALL ON SCHEMA public TO `"$DbUser`";" | Out-Null
    $env:PGPASSWORD = $null

    # ---- Restart backend service ----
    if ($null -ne $svc) {
        Write-Log "Restarting service '$ServiceName'..."
        Start-Service -Name $ServiceName
        Start-Sleep -Seconds 5
        $svc.Refresh()
        if ($svc.Status -ne 'Running') {
            Write-Log "Service did not start immediately; it may still be initialising." 'WARN'
        }
    }

    # ---- Verify restore ----
    Write-Log "Verifying restored database..."
    $env:PGPASSWORD = $DbPassword
    $verifyResult = & $psqlExe -U $DbUser -d $DbName --no-psqlrc -tAc 'SELECT current_database();' 2>&1
    $env:PGPASSWORD = $null

    if ($LASTEXITCODE -ne 0) {
        $msg = "Post-restore verification failed. Output: $verifyResult"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    Write-Log "Restore completed and verified. Database: $($verifyResult.Trim())"
    return @{ Success = $true; RestoredFrom = $BackupFile }
}

# ---------------------------------------------------------------------------
# ACTION: List
# ---------------------------------------------------------------------------
function Invoke-List {
    if (-not (Test-Path $BackupDir)) {
        Write-Log "Backup directory does not exist: $BackupDir"
        return @{ Success = $true; Backups = @() }
    }

    $files = Get-ChildItem -Path $BackupDir -Filter 'POS-Backup-*.dump' |
             Sort-Object LastWriteTime -Descending |
             ForEach-Object {
                 [PSCustomObject]@{
                     FileName  = $_.Name
                     FullPath  = $_.FullName
                     SizeMB    = [math]::Round($_.Length / 1MB, 2)
                     CreatedAt = $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
                 }
             }

    Write-Log "Found $($files.Count) backup file(s) in $BackupDir."
    $files | Format-Table -AutoSize | Out-String | Write-Host

    return @{ Success = $true; Backups = $files }
}

# ---------------------------------------------------------------------------
# ACTION: Cleanup
# ---------------------------------------------------------------------------
function Invoke-Cleanup {
    Write-Log "Starting cleanup of backups older than $RetentionDays days."

    if (-not (Test-Path $BackupDir)) {
        Write-Log "Backup directory not found; nothing to clean."
        return @{ Success = $true; RemovedCount = 0 }
    }

    $cutoff  = (Get-Date).AddDays(-$RetentionDays)
    $toDelete = Get-ChildItem -Path $BackupDir -Filter 'POS-Backup-*.dump' |
                Where-Object { $_.LastWriteTime -lt $cutoff }

    $count = 0
    foreach ($file in $toDelete) {
        try {
            Remove-Item $file.FullName -Force
            Write-Log "Deleted old backup: $($file.Name) ($('{0:yyyy-MM-dd}' -f $file.LastWriteTime))"
            $count++
        } catch {
            Write-Log "Failed to delete '$($file.FullName)': $_" 'WARN'
        }
    }

    Write-Log "Cleanup complete. Removed $count backup(s)."
    return @{ Success = $true; RemovedCount = $count }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
try {
    Resolve-Parameters

    if ([string]::IsNullOrWhiteSpace($PgBinPath) -and $Action -ne 'List') {
        $msg = "Could not determine PgBinPath. Supply -PgBinPath explicitly."
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    $result = switch ($Action) {
        'Backup'  { Invoke-Backup  }
        'Restore' { Invoke-Restore }
        'List'    { Invoke-List    }
        'Cleanup' { Invoke-Cleanup }
    }

    Write-Log "backup.ps1 [$Action] finished. Success=$($result.Success)"
    if ($result -and -not $result.Success) { exit 1 }
    exit 0
} catch {
    Write-Log "Unhandled exception in backup.ps1 [$Action]: $_" 'ERROR'
    exit 1
}
