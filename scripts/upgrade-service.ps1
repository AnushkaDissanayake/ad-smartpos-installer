#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Upgrades the AD-SmartPOS backend service with a new JAR without touching
    PostgreSQL, credentials, or database. Used during software updates.
#>
[CmdletBinding()]
param(
    [string]$InstallDir  = 'C:\Program Files\AD-SmartPOS',
    [string]$DataDir     = 'C:\ProgramData\AD-SmartPOS',
    [string]$ServiceName = 'AD-SmartPOS-Backend',
    [string]$LogFile     = 'C:\ProgramData\AD-SmartPOS\Logs\install.log'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $entry = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [$Level] [upgrade-service] $Message"
    Write-Host $entry
    try {
        $logDir = Split-Path $LogFile -Parent
        if (-not (Test-Path $logDir)) { New-Item -ItemType Directory $logDir -Force | Out-Null }
        Add-Content $LogFile $entry -Encoding UTF8
    } catch {}
}

try {
    Write-Log "Starting service upgrade. InstallDir=$InstallDir"

    $svcDir   = Join-Path $InstallDir 'service'
    $winswExe = Join-Path $svcDir 'winsw.exe'
    $svc      = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue

    # ---- Stop existing service ----
    if ($null -ne $svc -and $svc.Status -eq 'Running') {
        Write-Log "Stopping service '$ServiceName'..."
        Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue
        $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60))
        Write-Log "Service stopped."
    }

    # ---- Regenerate WinSW XML with updated paths ----
    # The JAR path stays the same (pos.jar) but paths/JVM args may have changed.
    $jarPath  = Join-Path $InstallDir 'backend\pos.jar'
    $appProps = Join-Path $DataDir 'config\application.properties'
    $logDir2  = Join-Path $DataDir 'Logs'
    $jvmOpts     = '-Xms256m -Xmx1024m -XX:+UseG1GC -Dfile.encoding=UTF-8'
    $javaExe     = Join-Path $InstallDir 'jre\bin\java.exe'
    if (-not (Test-Path $javaExe)) { $javaExe = 'java' }
    $appPropsUri = 'file:///' + $appProps.Replace('\', '/')

    $xmlContent = @"
<?xml version="1.0" encoding="UTF-8"?>
<service>
  <id>$ServiceName</id>
  <name>AD SmartPOS Backend</name>
  <description>AD-SmartPOS point-of-sale backend service (Spring Boot)</description>
  <executable>$javaExe</executable>
  <arguments>$jvmOpts -jar "$jarPath" --spring.config.location=$appPropsUri</arguments>
  <startmode>Automatic</startmode>
  <log mode="roll-by-size">
    <logpath>$logDir2</logpath>
    <sizeThreshold>10240</sizeThreshold>
    <keepFiles>10</keepFiles>
  </log>
  <onfailure action="restart" delay="60 sec"/>
  <onfailure action="restart" delay="60 sec"/>
  <onfailure action="restart" delay="120 sec"/>
  <resetfailure>1 hour</resetfailure>
  <!-- SPRING_PROFILES_ACTIVE intentionally not set: application.properties controls datasource -->
  <stopparentprocessfirst>true</stopparentprocessfirst>
  <waithint>30 sec</waithint>
  <sleeptime>1 sec</sleeptime>
</service>
"@
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText((Join-Path $svcDir 'winsw.xml'), $xmlContent, $utf8NoBom)
    Write-Log "WinSW XML updated."

    # ---- If service does not exist, register it ----
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -eq $svc) {
        Write-Log "Service not found -- registering via WinSW..."
        Push-Location $svcDir
        $out = & $winswExe install 2>&1
        $rc  = $LASTEXITCODE
        Pop-Location
        Write-Log "WinSW install: rc=$rc  $($out -join ' | ')"
        if ($rc -ne 0) { Write-Log "WinSW install failed but continuing..." 'WARN' }
    }

    # ---- Wait for service to fully stop before starting ----
    # The installer stops the service before copying files; wait for Stopped (not just not-Running)
    # so we don't try to start a service that is still in StopPending state.
    $waited = 0
    while ($waited -lt 30) {
        $svcState = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
        if ($null -eq $svcState -or $svcState.Status -eq 'Stopped') { break }
        Start-Sleep -Seconds 2
        $waited += 2
    }
    $svcCheck = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    Write-Log "Service state before start: $(if ($svcCheck) { $svcCheck.Status } else { 'not found' })"

    # ---- Start service ----
    # Use WinSW to start (more reliable than Start-Service during installer context)
    Write-Log "Starting service '$ServiceName' via WinSW..."
    Push-Location $svcDir
    $startOut = & $winswExe start 2>&1
    $startRc  = $LASTEXITCODE
    Pop-Location
    Write-Log "WinSW start: rc=$startRc  $($startOut -join ' | ')"

    # Fallback to Start-Service if WinSW start failed
    if ($startRc -ne 0) {
        Write-Log "WinSW start failed, trying Start-Service..." 'WARN'
        Start-Sleep -Seconds 3
        try {
            Start-Service -Name $ServiceName -ErrorAction Stop
            Write-Log "Service started via Start-Service."
        } catch {
            Write-Log "Start-Service also failed: $_ -- service may start on its own." 'WARN'
        }
    } else {
        Write-Log "Service started."
    }

    # ---- Wait for Spring Boot health ----
    Write-Log "Waiting for backend on port 27182 (timeout 120s)..."
    $deadline = [DateTime]::UtcNow.AddSeconds(120)
    $healthy  = $false
    while ([DateTime]::UtcNow -lt $deadline -and -not $healthy) {
        Start-Sleep -Seconds 5
        try {
            $tcp = New-Object System.Net.Sockets.TcpClient
            $tcp.Connect('127.0.0.1', 27182)
            $tcp.Close()
            $healthy = $true
        } catch {}
    }

    if ($healthy) {
        Write-Log "Backend is healthy on port 27182."
    } else {
        Write-Log "Backend did not respond within 120s -- check backend.log" 'WARN'
    }

    # ---- Update version in app-config.json ----
    $cfgFile = Join-Path $DataDir 'config\app-config.json'
    if (Test-Path $cfgFile) {
        try {
            $cfg = Get-Content $cfgFile -Raw | ConvertFrom-Json
            $ht  = @{}
            $cfg.PSObject.Properties | ForEach-Object { $ht[$_.Name] = $_.Value }
            # Version is passed via env var from Inno Setup or defaults to existing
            $newVer = if ($env:ADPOS_NEW_VERSION) { $env:ADPOS_NEW_VERSION } else { $ht['installedVersion'] }
            $ht['installedVersion'] = $newVer
            $ht['lastUpdated']      = (Get-Date -Format 'o')
            $utf8NoBom2 = New-Object System.Text.UTF8Encoding $false
            [System.IO.File]::WriteAllText($cfgFile, ($ht | ConvertTo-Json -Depth 5), $utf8NoBom2)
            Write-Log "app-config.json updated. Version=$newVer"
        } catch {
            Write-Log "Could not update app-config.json: $_" 'WARN'
        }
    }

    Write-Log "Upgrade completed successfully."
    exit 0
} catch {
    Write-Log "Upgrade failed: $_" 'ERROR'
    exit 1
}
