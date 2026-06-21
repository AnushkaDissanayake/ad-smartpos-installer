#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Creates the AD-SmartPOS PostgreSQL database, user, and configuration files.

.DESCRIPTION
    Connects to a running PostgreSQL instance and provisions:
      - A dedicated application user
      - The point_of_sales database
      - Required extensions (uuid-ossp, pgcrypto)
    Writes Spring Boot application.properties and a DPAPI-encrypted credential
    store plus a plain-text app-config.json consumed by the Java application.

.PARAMETER PgBinPath
    Directory containing psql.exe, createuser.exe, etc.

.PARAMETER SuperPassword
    Password for the postgres superuser.

.PARAMETER DbName
    Database name. Defaults to "point_of_sales".

.PARAMETER DbUser
    Application database user. Defaults to "pos_user".

.PARAMETER DbPassword
    Password for the application database user.

.PARAMETER LogFile
    Path to the log file. Defaults to C:\ProgramData\AD-SmartPOS\Logs\install.log
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$PgBinPath = '',

    [Parameter(Mandatory = $false)]
    [string]$SuperPassword = '',

    [Parameter(Mandatory = $false)]
    [string]$DbName = '',

    [Parameter(Mandatory = $false)]
    [string]$DbUser = '',

    [Parameter(Mandatory = $false)]
    [string]$DbPassword = '',

    [Parameter(Mandatory = $false)]
    [string]$InstallDir = 'C:\Program Files\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$DataDir = 'C:\ProgramData\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$JwtSecret = '',

    [Parameter(Mandatory = $false)]
    [string]$LogFile = 'C:\ProgramData\AD-SmartPOS\Logs\install.log'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ConfigDir = 'C:\ProgramData\AD-SmartPOS\config'

# ConvertFrom-Json -AsHashtable requires PS 7+; this works on PS 5.1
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
    $entry     = "[$timestamp] [$Level] [setup-database] $Message"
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
# pg_hba.conf trust helper
# Temporarily adds a trust rule so we can connect as postgres without
# knowing the existing password. Works whether PostgreSQL was freshly
# installed by us (password known) or was already present (password unknown).
# ---------------------------------------------------------------------------
$script:HbaPath        = $null
$script:HbaOrigContent = $null

function Enable-PgTrust {
    # Find pg_hba.conf via pg_config or common data dirs
    $pgConfig = Join-Path $PgBinPath 'pg_config.exe'
    if (Test-Path $pgConfig) {
        $dataDir = (& $pgConfig --sysconfdir 2>$null) | Out-String
        $dataDir = $dataDir.Trim()
    }
    # Fallback: ask psql for the data directory (may fail if password wrong -- ignore)
    $candidates = @(
        'C:\ProgramData\AD-SmartPOS\PostgreSQL\data',
        'C:\Program Files\PostgreSQL\18\data',
        'C:\Program Files\PostgreSQL\17\data',
        'C:\Program Files\PostgreSQL\16\data',
        'C:\Program Files\PostgreSQL\15\data'
    )
    foreach ($c in $candidates) {
        if (Test-Path (Join-Path $c 'pg_hba.conf')) {
            $script:HbaPath = Join-Path $c 'pg_hba.conf'
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($script:HbaPath)) {
        Write-Log "Could not locate pg_hba.conf -- will try password auth as-is." 'WARN'
        return $false
    }
    Write-Log "Patching pg_hba.conf at: $($script:HbaPath)"
    $script:HbaOrigContent = Get-Content $script:HbaPath -Raw
    # Prepend trust rules for all local IPv4/IPv6 connections
    $trustLines = "# --- AD-SmartPOS installer temporary trust ---`r`n" +
                  "host    all             all             127.0.0.1/32            trust`r`n" +
                  "host    all             all             ::1/128                 trust`r`n" +
                  "local   all             all                                     trust`r`n" +
                  "# --- end temporary trust ---`r`n"
    $newContent = $trustLines + $script:HbaOrigContent
    # MUST write without BOM -- PostgreSQL rejects files with UTF-8 BOM.
    # Set-Content -Encoding UTF8 on PS 5.1 writes a BOM, so use .NET directly.
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($script:HbaPath, $newContent, $utf8NoBom)
    # Reload PostgreSQL config -- ignore errors (stale PID from crashed process is common)
    $pgCtl = Join-Path $PgBinPath 'pg_ctl.exe'
    $svc   = Get-Service -Name 'postgresql*' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $svc) {
        $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $result = & $pgCtl reload -D (Split-Path $script:HbaPath) 2>&1
        $ErrorActionPreference = $prev
        $reloadOk = $result -notmatch 'No such process|could not send'
        Write-Log "pg_ctl reload: $($result -join ' | ')"

        if (-not $reloadOk) {
            # Stale PID -- pg_ctl cannot signal the process. Restart the service
            # so PostgreSQL re-reads pg_hba.conf from disk.
            Write-Log "Stale PID detected -- restarting PostgreSQL service to apply pg_hba.conf." 'WARN'
            try {
                Restart-Service -Name $svc.Name -Force
                Write-Log "PostgreSQL service restarted."
            } catch {
                Write-Log "Restart-Service failed: $_ -- trying stop/start." 'WARN'
                Stop-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 3
                Start-Service -Name $svc.Name -ErrorAction SilentlyContinue
            }
            # Wait for PostgreSQL to accept connections again
            $ready = $false
            for ($i = 0; $i -lt 12; $i++) {
                Start-Sleep -Seconds 3
                try {
                    $tcp = New-Object System.Net.Sockets.TcpClient
                    $tcp.Connect('127.0.0.1', 5432); $tcp.Close()
                    $ready = $true; break
                } catch {}
            }
            if (-not $ready) { Write-Log "PostgreSQL did not come back up after restart." 'WARN' }
        }
    }
    Start-Sleep -Seconds 1
    return $true
}

function Disable-PgTrust {
    if ([string]::IsNullOrWhiteSpace($script:HbaPath) -or $null -eq $script:HbaOrigContent) { return }
    Write-Log "Restoring pg_hba.conf"
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($script:HbaPath, $script:HbaOrigContent, $utf8NoBom)
    $pgCtl = Join-Path $PgBinPath 'pg_ctl.exe'
    try {
        $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $result = & $pgCtl reload -D (Split-Path $script:HbaPath) 2>&1
        $ErrorActionPreference = $prev
        Write-Log "pg_ctl reload (restore): $($result -join ' | ')"
    } catch {
        Write-Log "pg_ctl reload (restore) failed -- ignored." 'WARN'
    }
    Start-Sleep -Seconds 1
}

# ---------------------------------------------------------------------------
# psql helper -- no password needed after Enable-PgTrust
# ---------------------------------------------------------------------------
function Invoke-Psql {
    param(
        [string]$Sql,
        [string]$Database = 'postgres',
        [string]$User     = 'postgres'
    )
    $psqlExe = Join-Path $PgBinPath 'psql.exe'
    $tmpSql  = [System.IO.Path]::GetTempFileName() + '.sql'
    $utf8NoBomTmp = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($tmpSql, $Sql, $utf8NoBomTmp)
    try {
        $env:PGPASSWORD        = ''
        $env:PGCONNECT_TIMEOUT = '15'
        # Use -ErrorAction SilentlyContinue on the call itself AND temporarily
        # set preference to Continue so PostgreSQL NOTICE/WARNING on stderr
        # does NOT throw a terminating error ($ErrorActionPreference='Stop' at
        # script level would otherwise treat any stderr output as fatal).
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $output = & $psqlExe -U $User -d $Database -f $tmpSql --no-psqlrc 2>&1
        $rc = $LASTEXITCODE
        $ErrorActionPreference = $prev
        # Filter out NOTICE/WARNING lines from log (they are not errors)
        $filtered = $output | Where-Object { $_ -notmatch 'NOTICE:|WARNING:' }
        if ($filtered) { Write-Log "psql output: $($filtered -join ' | ')" }
        return $rc
    } finally {
        $ErrorActionPreference = $prev  # restore even if exception thrown
        Remove-Item $tmpSql -ErrorAction SilentlyContinue
        $env:PGPASSWORD        = $null
        $env:PGCONNECT_TIMEOUT = $null
    }
}

function Invoke-PsqlQuery {
    param([string]$Query, [string]$Database = 'postgres', [string]$User = 'postgres')
    $psqlExe = Join-Path $PgBinPath 'psql.exe'
    $env:PGPASSWORD        = ''
    $env:PGCONNECT_TIMEOUT = '15'
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $result = & $psqlExe -U $User -d $Database --no-psqlrc -tAc $Query 2>&1
    $ErrorActionPreference = $prev
    $env:PGPASSWORD        = $null
    $env:PGCONNECT_TIMEOUT = $null
    return $result
}

function Test-PgRoleExists {
    param([string]$RoleName)
    $result = Invoke-PsqlQuery -Query "SELECT 1 FROM pg_roles WHERE rolname='$RoleName';"
    return (($result | Out-String).Trim() -eq '1')
}

function Test-PgDatabaseExists {
    param([string]$DatabaseName)
    $result = Invoke-PsqlQuery -Query "SELECT 1 FROM pg_database WHERE datname='$DatabaseName';"
    return (($result | Out-String).Trim() -eq '1')
}

# ---------------------------------------------------------------------------
# Credential persistence helpers
# ---------------------------------------------------------------------------
function ConvertTo-DpapiBase64 {
    param([string]$PlainText)
    $secure    = ConvertTo-SecureString -String $PlainText -AsPlainText -Force
    $encrypted = ConvertFrom-SecureString -SecureString $secure   # DPAPI ciphertext
    return $encrypted   # already a hex/base64 string that PS understands
}

function Save-Credentials {
    param(
        [string]$DbNameVal,
        [string]$DbUserVal,
        [string]$DbPasswordVal,
        [string]$SuperPasswordVal
    )

    if (-not (Test-Path $ConfigDir)) {
        New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
    }

    # DPAPI-encrypted form (only usable on this machine, by the installing user/SYSTEM)
    $credObj = @{
        dbName              = $DbNameVal
        dbUser              = $DbUserVal
        dbPasswordEncrypted = ConvertTo-DpapiBase64 $DbPasswordVal
        superPasswordEncrypted = ConvertTo-DpapiBase64 $SuperPasswordVal
        createdAt           = (Get-Date -Format 'o')
        note                = 'Passwords encrypted with Windows DPAPI. Use ConvertTo-SecureString to decrypt.'
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false

    $credPath = Join-Path $ConfigDir 'db-credentials.json'
    [System.IO.File]::WriteAllText($credPath, ($credObj | ConvertTo-Json -Depth 5), $utf8NoBom)
    Write-Log "Encrypted credentials saved to $credPath"

    # app-config.json for Java (Spring Boot reads plain values at startup)
    $appCfgPath = Join-Path $ConfigDir 'app-config.json'
    $existing   = @{}
    if (Test-Path $appCfgPath) {
        try { $existing = Get-Content $appCfgPath -Raw | ConvertFrom-Json | ConvertTo-Hashtable }
        catch { $existing = @{} }
    }
    $existing['dbName']     = $DbNameVal
    $existing['dbUser']     = $DbUserVal
    $existing['dbPassword'] = $DbPasswordVal   # plain -- Java app needs this
    [System.IO.File]::WriteAllText($appCfgPath, ($existing | ConvertTo-Json -Depth 5), $utf8NoBom)
    Write-Log "app-config.json updated at $appCfgPath"
}

function Write-ApplicationProperties {
    param(
        [string]$DbNameVal,
        [string]$DbUserVal,
        [string]$DbPasswordVal,
        [string]$JwtSecretVal,
        [string]$PgSuperPasswordVal
    )

    $installDir  = 'C:\Program Files\AD-SmartPOS'
    $licKeyPath  = "$installDir\backend\data\license-public.key"
    # Use forward slashes for Spring Boot property values
    $licKeyPathFwd = $licKeyPath.Replace('\','/')

    $content = @"
# AD-SmartPOS Backend Configuration
# Generated by installer on $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
# DO NOT edit manually. To reconfigure run: reconfigure.ps1

# DataSource
spring.datasource.url=jdbc:postgresql://localhost:5432/$($DbNameVal)?sslmode=disable
spring.datasource.username=$DbUserVal
spring.datasource.password=$DbPasswordVal
spring.datasource.driver-class-name=org.postgresql.Driver

# JPA / Hibernate
spring.jpa.hibernate.ddl-auto=update
spring.jpa.database-platform=org.hibernate.dialect.PostgreSQLDialect
spring.jpa.show-sql=false
spring.jpa.open-in-view=false

# JWT
pos.jwt.secret=$JwtSecretVal
pos.jwt.expirationMs=600000000

# License / Subscription
pos.license.public-key-file=$licKeyPathFwd
pos.subscription.default-offline-grace-days=7

# OTP
pos.otp.email-ttl-minutes=30
pos.otp.approval-ttl-hours=48
pos.otp.subscription-activation-ttl-days=7
pos.otp.subscription-request-cooldown-minutes=5

# App owner (receives subscription activation emails)
pos.app-owner.email=anushka.dmam@gmail.com
pos.app-owner.name=Anushka Dissanayake
pos.installer.pg-super-password=$PgSuperPasswordVal

# Email (Gmail SMTP)
spring.mail.host=smtp.gmail.com
spring.mail.port=587
spring.mail.username=sopapplication981@gmail.com
spring.mail.password=ftikukdgtwhqbnpa
spring.mail.properties.mail.smtp.auth=true
spring.mail.properties.mail.smtp.starttls.enable=true

# File upload
spring.servlet.multipart.max-file-size=10MB
spring.servlet.multipart.max-request-size=10MB

# Server
server.port=27182
server.address=0.0.0.0

# Actuator
management.endpoints.web.exposure.include=health,info
management.endpoint.health.show-details=never
management.server.port=27182
management.server.address=127.0.0.1

# Logging
logging.file.name=C:/ProgramData/AD-SmartPOS/Logs/backend.log
logging.logback.rollingpolicy.max-file-size=10MB
logging.logback.rollingpolicy.max-history=5
logging.level.root=WARN
logging.level.lk.codewiz=INFO
logging.level.lk.codewiz.pos.controller=DEBUG
"@

    $propsPath = Join-Path $ConfigDir 'application.properties'
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($propsPath, $content, $utf8NoBom)
    Write-Log "application.properties written to $propsPath"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
function Setup-Database {
    Write-Log "Starting database setup. DbName=$DbName  DbUser=$DbUser"

    if (-not (Test-Path $PgBinPath)) {
        $msg = "PgBinPath does not exist: $PgBinPath"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    if (-not (Test-Path $ConfigDir)) {
        New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
    }

    # ---- 1. Create application role ----
    if (Test-PgRoleExists -RoleName $DbUser) {
        Write-Log "Role '$DbUser' already exists; updating password."
        $sql = "ALTER USER `"$DbUser`" WITH PASSWORD '$($DbPassword -replace "'","''")';"
        $rc  = Invoke-Psql -Sql $sql
        if ($rc -ne 0) {
            $msg = "Failed to update password for role '$DbUser' (exit $rc)."
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg }
        }
    } else {
        Write-Log "Creating role '$DbUser'."
        $safePassword = $DbPassword -replace "'", "''"
        $sql = "CREATE USER `"$DbUser`" WITH PASSWORD '$safePassword' NOSUPERUSER NOCREATEDB NOCREATEROLE LOGIN;"
        $rc  = Invoke-Psql -Sql $sql
        if ($rc -ne 0) {
            $msg = "Failed to create role '$DbUser' (exit $rc)."
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg }
        }
        Write-Log "Role '$DbUser' created."
    }

    # ---- 2. Create database ----
    if (Test-PgDatabaseExists -DatabaseName $DbName) {
        Write-Log "Database '$DbName' already exists; skipping creation."
    } else {
        Write-Log "Creating database '$DbName'."
        # Use template0 with no explicit locale -- inherits from the cluster default.
        # LC_COLLATE 'en-US' is Linux syntax; Windows PostgreSQL uses different locale names.
        $sql = "CREATE DATABASE `"$DbName`" OWNER `"$DbUser`" ENCODING 'UTF8' TEMPLATE template0;"
        $rc  = Invoke-Psql -Sql $sql
        if ($rc -ne 0) {
            $msg = "Failed to create database '$DbName' (exit $rc)."
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg }
        }
        Write-Log "Database '$DbName' created."
    }

    # ---- 3. Grants ----
    # Run DB-level grant against 'postgres' db, schema grants against target db separately.
    # Never use \connect inside -f files -- it resets the connection mid-script and can hang.
    Write-Log "Applying privilege grants on '$DbName'."
    $rc = Invoke-Psql -Sql "GRANT ALL PRIVILEGES ON DATABASE `"$DbName`" TO `"$DbUser`";" -Database 'postgres'
    if ($rc -ne 0) { Write-Log "DB-level grant returned $rc -- continuing." 'WARN' }

    $schemaSql = @"
GRANT USAGE                             ON SCHEMA public TO "$DbUser";
GRANT ALL PRIVILEGES ON SCHEMA public  TO "$DbUser";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES    TO "$DbUser";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO "$DbUser";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON FUNCTIONS TO "$DbUser";
"@
    $rc = Invoke-Psql -Sql $schemaSql -Database $DbName
    if ($rc -ne 0) { Write-Log "Schema grants returned $rc -- continuing." 'WARN' }

    # ---- 4. Extensions ----
    Write-Log "Creating extensions in '$DbName'."
    $extSql = @"
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
"@
    $rc = Invoke-Psql -Sql $extSql -Database $DbName
    if ($rc -ne 0) {
        $msg = "Failed to create extensions in '$DbName' (exit $rc)."
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }
    Write-Log "Extensions uuid-ossp and pgcrypto created."

    # ---- 5. Verify connection as app user ----
    Write-Log "Verifying application user can connect to '$DbName'."
    $psqlExe = Join-Path $PgBinPath 'psql.exe'
    $env:PGPASSWORD        = $DbPassword
    $env:PGCONNECT_TIMEOUT = '15'
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $verifyResult = & $psqlExe -U $DbUser -d $DbName --no-psqlrc -tAc 'SELECT current_database();' -w 2>&1
    $verifyRc = $LASTEXITCODE
    $ErrorActionPreference = $prev
    $env:PGPASSWORD        = $null
    $env:PGCONNECT_TIMEOUT = $null

    $verifyStr = ($verifyResult | Out-String).Trim()
    if ($verifyRc -ne 0 -or $verifyStr -ne $DbName) {
        $msg = "Verification failed -- app user could not connect. Exit=$verifyRc Output: $verifyStr"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }
    Write-Log "Connection verification passed. current_database()=$verifyStr"

    # ---- 6. Persist credentials and config ----
    Save-Credentials -DbNameVal $DbName -DbUserVal $DbUser `
                     -DbPasswordVal $DbPassword -SuperPasswordVal $SuperPassword
    Write-ApplicationProperties -DbNameVal $DbName -DbUserVal $DbUser `
                                -DbPasswordVal $DbPassword -JwtSecretVal $JwtSecret `
                                -PgSuperPasswordVal $SuperPassword

    Write-Log "Database setup completed successfully."
    return @{ Success = $true; DbName = $DbName; DbUser = $DbUser }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
try {
    # Load credentials from installer-credentials.json if params not explicitly passed
    $credFile = Join-Path $DataDir 'config\installer-credentials.json'
    if (Test-Path $credFile) {
        $creds = Get-Content $credFile -Raw | ConvertFrom-Json
        if ([string]::IsNullOrWhiteSpace($SuperPassword)) { $SuperPassword = $creds.pgSuperPassword }
        if ([string]::IsNullOrWhiteSpace($DbPassword))    { $DbPassword    = $creds.dbPassword }
        if ([string]::IsNullOrWhiteSpace($DbUser))        { $DbUser        = $creds.dbUser }
        if ([string]::IsNullOrWhiteSpace($DbName))        { $DbName        = $creds.dbName }
        if ([string]::IsNullOrWhiteSpace($JwtSecret))     { $JwtSecret     = $creds.jwtSecret }
        Write-Log "Loaded credentials from $credFile"
    } else {
        # Apply defaults if still empty
        if ([string]::IsNullOrWhiteSpace($DbUser)) { $DbUser = 'pos_user' }
        if ([string]::IsNullOrWhiteSpace($DbName)) { $DbName = 'point_of_sales' }
    }

    # Load PgBinPath from installer-state.json if not passed
    if ([string]::IsNullOrWhiteSpace($PgBinPath)) {
        $stateFile = Join-Path $DataDir 'config\installer-state.json'
        if (Test-Path $stateFile) {
            $state = Get-Content $stateFile -Raw | ConvertFrom-Json
            if ($state.PSObject.Properties['pgBinPath']) { $PgBinPath = $state.pgBinPath }
        }
    }
    # Final fallback: search common locations
    if ([string]::IsNullOrWhiteSpace($PgBinPath) -or -not (Test-Path (Join-Path $PgBinPath 'psql.exe'))) {
        $candidates = @(
            'C:\Program Files\AD-SmartPOS\PostgreSQL\bin',
            'C:\Program Files\PostgreSQL\15\bin',
            'C:\Program Files\PostgreSQL\16\bin',
            'C:\Program Files\PostgreSQL\17\bin',
            'C:\Program Files\PostgreSQL\18\bin',
            'C:\Program Files\PostgreSQL\14\bin'
        )
        foreach ($c in $candidates) { if (Test-Path (Join-Path $c 'psql.exe')) { $PgBinPath = $c; break } }
    }

    if ([string]::IsNullOrWhiteSpace($PgBinPath) -or -not (Test-Path (Join-Path $PgBinPath 'psql.exe'))) {
        Write-Log "psql.exe not found in any known location. Cannot setup database." 'ERROR'
        exit 1
    }

    Write-Log "Using PgBinPath: $PgBinPath"

    # Temporarily trust local connections so we can connect regardless of the
    # existing postgres superuser password (handles both fresh installs and
    # machines where PostgreSQL was already installed with a different password).
    $trusted = Enable-PgTrust

    try {
        $result = Setup-Database
    } finally {
        # Always restore pg_hba.conf even if Setup-Database throws
        if ($trusted) { Disable-PgTrust }
    }

    Write-Log "setup-database.ps1 finished. Success=$($result.Success)"
    if (-not $result.Success) { exit 1 }
    exit 0
} catch {
    Write-Log "Unhandled exception in setup-database.ps1: $_" 'ERROR'
    # Ensure pg_hba.conf is restored on unexpected exception
    try { if ($script:HbaOrigContent) { Disable-PgTrust } } catch {}
    exit 1
}
