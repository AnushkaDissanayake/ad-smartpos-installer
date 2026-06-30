#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Configures the Windows environment for AD-SmartPOS.

.DESCRIPTION
    - Creates required data directories with correct ACLs
    - Opens Windows Firewall rules for backend (27182), DB (5432 local), barcode relay (27183)
    - Detects the machine's primary local IPv4 address
    - Generates app-config.json
    - Registers a daily scheduled task for database backup at 02:00

.PARAMETER Version
    Application version string to embed in app-config.json. Defaults to "1.0.0".

.PARAMETER DbName
    Database name to embed in app-config.json. Defaults to "point_of_sales".

.PARAMETER DbUser
    Database user to embed in app-config.json. Defaults to "pos_user".

.PARAMETER LogFile
    Path to install log. Defaults to C:\ProgramData\AD-SmartPOS\Logs\install.log
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$InstallDir = 'C:\Program Files\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$DataDir = 'C:\ProgramData\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$Version = '1.0.0',

    [Parameter(Mandatory = $false)]
    [string]$DbName = 'point_of_sales',

    [Parameter(Mandatory = $false)]
    [string]$DbUser = 'pos_user',

    [Parameter(Mandatory = $false)]
    [string]$LogFile = 'C:\ProgramData\AD-SmartPOS\Logs\install.log'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$DataRoot  = 'C:\ProgramData\AD-SmartPOS'
$ConfigDir = "$DataRoot\config"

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
    $entry     = "[$timestamp] [$Level] [configure-system] $Message"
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
# 1. Create directories with ACLs
# ---------------------------------------------------------------------------
function Initialize-Directories {
    $dirs = @(
        "$DataRoot\Logs",
        "$DataRoot\Backups",
        "$DataRoot\config",
        "$DataRoot\PostgreSQL\data"
    )

    foreach ($dir in $dirs) {
        if (-not (Test-Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Write-Log "Created directory: $dir"
        } else {
            Write-Log "Directory already exists: $dir"
        }

        # Apply ACL: SYSTEM and Administrators = FullControl, Users = ReadAndExecute
        try {
            $acl = Get-Acl -Path $dir

            # Disable ACL inheritance and copy existing entries
            $acl.SetAccessRuleProtection($true, $false)

            # Remove all existing rules (snapshot first to avoid modifying collection during iteration)
            $existingRules = @($acl.Access)
            foreach ($rule in $existingRules) { $acl.RemoveAccessRule($rule) | Out-Null }

            $inherit  = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'
            $propagate = [System.Security.AccessControl.PropagationFlags]::None
            $allow    = [System.Security.AccessControl.AccessControlType]::Allow

            $rules = @(
                New-Object System.Security.AccessControl.FileSystemAccessRule(
                    'NT AUTHORITY\SYSTEM', 'FullControl', $inherit, $propagate, $allow),
                New-Object System.Security.AccessControl.FileSystemAccessRule(
                    'BUILTIN\Administrators', 'FullControl', $inherit, $propagate, $allow),
                New-Object System.Security.AccessControl.FileSystemAccessRule(
                    'BUILTIN\Users', 'ReadAndExecute', $inherit, $propagate, $allow)
            )

            foreach ($rule in $rules) { $acl.AddAccessRule($rule) }
            Set-Acl -Path $dir -AclObject $acl
            Write-Log "ACL applied to: $dir"
        } catch {
            Write-Log "Failed to set ACL on '$dir': $_" 'WARN'
        }
    }
}

# ---------------------------------------------------------------------------
# 2. Firewall rules
# ---------------------------------------------------------------------------
function Set-FirewallRules {
    Write-Log "Configuring Windows Firewall rules."

    $rules = @(
        @{
            Name        = 'AD SmartPOS Backend'
            DisplayName = 'AD SmartPOS Backend'
            Port        = 27182
            Protocol    = 'TCP'
            Description = 'AD-SmartPOS Spring Boot backend API'
            LocalSubnet = $false
        },
        @{
            Name        = 'AD SmartPOS DB Local'
            DisplayName = 'AD SmartPOS DB Local'
            Port        = 5432
            Protocol    = 'TCP'
            Description = 'AD-SmartPOS PostgreSQL (local subnet only)'
            LocalSubnet = $true
        },
        @{
            Name        = 'AD SmartPOS Barcode Relay'
            DisplayName = 'AD SmartPOS Barcode Relay'
            Port        = 27183
            Protocol    = 'TCP'
            Description = 'AD-SmartPOS barcode relay service'
            LocalSubnet = $false
        },
        @{
            Name        = 'AD SmartPOS Auto-Discovery'
            DisplayName = 'AD SmartPOS Auto-Discovery'
            Port        = 27188
            Protocol    = 'UDP'
            Description = 'AD-SmartPOS mobile auto-discovery service'
            LocalSubnet = $false
        },
        @{
            Name        = 'AD SmartPOS mDNS Resolution'
            DisplayName = 'AD SmartPOS mDNS Resolution'
            Port        = 5353
            Protocol    = 'UDP'
            Description = 'AD-SmartPOS mDNS service'
            LocalSubnet = $false
        }
    )

    foreach ($r in $rules) {
        # Remove existing rule with same name to avoid duplicates
        $existing = Get-NetFirewallRule -DisplayName $r.DisplayName -ErrorAction SilentlyContinue
        if ($null -ne $existing) {
            Remove-NetFirewallRule -DisplayName $r.DisplayName
            Write-Log "Removed existing firewall rule '$($r.DisplayName)'."
        }

        $params = @{
            Name        = $r.Name
            DisplayName = $r.DisplayName
            Description = $r.Description
            Direction   = 'Inbound'
            Protocol    = $r.Protocol
            LocalPort   = $r.Port
            Action      = 'Allow'
            Enabled     = 'True'
            Profile     = 'Any'
        }

        if ($r.LocalSubnet) {
            $params['RemoteAddress'] = 'LocalSubnet'
        }

        New-NetFirewallRule @params | Out-Null
        Write-Log "Created firewall rule '$($r.DisplayName)' for port $($r.Port)$(if($r.LocalSubnet){' (local subnet only)'})."
    }
}

# ---------------------------------------------------------------------------
# 3. Detect local IP
# ---------------------------------------------------------------------------
function Get-LocalIPv4 {
    $adapters = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object {
                    $_.InterfaceAlias -notmatch 'Loopback' -and
                    $_.IPAddress -ne '127.0.0.1' -and
                    # Exclude APIPA (169.254.x.x)
                    $_.IPAddress -notmatch '^169\.254\.' -and
                    $_.PrefixOrigin -ne 'WellKnown'
                } |
                Sort-Object -Property { $_.IPAddress -match '^(10\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.)' } -Descending

    if ($null -ne $adapters) {
        return ($adapters | Select-Object -First 1).IPAddress
    }
    return '127.0.0.1'
}

# ---------------------------------------------------------------------------
# 4. Generate app-config.json
# ---------------------------------------------------------------------------
function Write-AppConfig {
    param([string]$LocalIp)

    $appCfgPath = Join-Path $ConfigDir 'app-config.json'

    # Merge with existing file if present (preserves dbPassword etc. written by setup-database)
    $existing = @{}
    if (Test-Path $appCfgPath) {
        try {
            $raw      = Get-Content $appCfgPath -Raw | ConvertFrom-Json
            # Convert PSCustomObject to hashtable
            $raw.PSObject.Properties | ForEach-Object { $existing[$_.Name] = $_.Value }
        } catch {
            Write-Log "Could not parse existing app-config.json; will overwrite. Error: $_" 'WARN'
        }
    }

    # Use individual key assignment instead of hashtable + operator.
    # The + operator throws if a key already exists in $existing (reinstall scenario).
    $existing['installedVersion']    = $Version
    $existing['installDate']         = (Get-Date -Format 'o')
    $existing['backendPort']         = 27182
    $existing['backendUrl']          = 'http://localhost:27182'
    $existing['localNetworkUrl']     = "http://${LocalIp}:27182"
    $existing['localIp']             = $LocalIp
    $existing['setupComplete']       = $true
    $existing['dbName']              = $DbName
    $existing['dbUser']              = $DbUser
    $existing['autoBackup']          = $true
    $existing['backupRetentionDays'] = 30
    $existing['updateCheckUrl']      = 'https://updates.adsmartpos.com/api/latest'
    if (-not $existing.ContainsKey('lastBackup')) { $existing['lastBackup'] = $null }

    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    $json = $existing | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($appCfgPath, $json, $utf8NoBom)
    Write-Log "app-config.json written to $appCfgPath  (localIp=$LocalIp)"
}

# ---------------------------------------------------------------------------
# 5. Scheduled task: daily backup at 02:00
# ---------------------------------------------------------------------------
function Register-BackupTask {
    $taskName    = 'AD-SmartPOS Daily Backup'
    $scriptPath  = Join-Path $PSScriptRoot 'backup.ps1'
    $backupArgs  = "-Action Backup -PgBinPath `"C:\Program Files\AD-SmartPOS\PostgreSQL\bin`""

    # Remove if already exists
    $existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($null -ne $existingTask) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Write-Log "Removed existing scheduled task '$taskName'."
    }

    $trigger  = New-ScheduledTaskTrigger -Daily -At '02:00'
    $action   = New-ScheduledTaskAction `
                    -Execute 'powershell.exe' `
                    -Argument "-NonInteractive -ExecutionPolicy Bypass -File `"$scriptPath`" $backupArgs"
    $settings = New-ScheduledTaskSettingsSet `
                    -ExecutionTimeLimit (New-TimeSpan -Hours 2) `
                    -StartWhenAvailable `
                    -MultipleInstances IgnoreNew `
                    -RunOnlyIfNetworkAvailable:$false

    # Run as SYSTEM so no password is needed
    $principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' `
                                            -LogonType ServiceAccount `
                                            -RunLevel Highest

    Register-ScheduledTask -TaskName $taskName `
                           -Trigger $trigger `
                           -Action $action `
                           -Settings $settings `
                           -Principal $principal `
                           -Description 'Daily automatic backup of AD-SmartPOS database' | Out-Null

    Write-Log "Scheduled task '$taskName' registered (daily at 02:00, runs as SYSTEM)."
}

# ---------------------------------------------------------------------------
# 6. Detect execution context (SYSTEM vs interactive user)
# ---------------------------------------------------------------------------
function Get-ExecutionContext {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $isSystem = $identity.IsSystem
    $isAdmin  = (New-Object System.Security.Principal.WindowsPrincipal($identity)).IsInRole(
                    [System.Security.Principal.WindowsBuiltInRole]::Administrator)
    Write-Log "Running as: $($identity.Name)  IsSystem=$isSystem  IsAdmin=$isAdmin"
    return @{ IsSystem = $isSystem; IsAdmin = $isAdmin; UserName = $identity.Name }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
function Configure-System {
    Write-Log "Starting system configuration."

    $ctx = Get-ExecutionContext
    if (-not $ctx.IsAdmin) {
        $msg = "Script must run as Administrator. Current user: $($ctx.UserName)"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    # Ensure config dir exists before writing anything
    if (-not (Test-Path $ConfigDir)) {
        New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
    }

    # 1. Directories
    Initialize-Directories

    # 2. Firewall
    Set-FirewallRules

    # 3. Detect IP
    $localIp = Get-LocalIPv4
    Write-Log "Detected local IP: $localIp"

    # 4. app-config.json
    Write-AppConfig -LocalIp $localIp

    # 5. Scheduled backup task
    try {
        Register-BackupTask
    } catch {
        Write-Log "Failed to register scheduled task: $_" 'WARN'
        # Non-fatal: system is still usable without auto-backup
    }

    Write-Log "System configuration completed successfully."
    return @{ Success = $true; LocalIp = $localIp; ExecutionContext = $ctx }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
try {
    $result = Configure-System
    Write-Log "configure-system.ps1 finished. Success=$($result.Success)"
    if (-not $result.Success) { exit 1 }
    exit 0
} catch {
    Write-Log "Unhandled exception in configure-system.ps1: $_" 'ERROR'
    exit 1
}
