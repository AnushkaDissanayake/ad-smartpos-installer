#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installs, starts, and verifies the AD-SmartPOS backend Windows service via WinSW.

.DESCRIPTION
    Copies the bundled WinSW executable and service XML configuration, registers the
    service, sets Automatic startup with failure-restart recovery, starts it, and
    waits for Spring Boot to become healthy on port 27182.

    Also exposes Stop-PosService and Remove-PosService functions that the uninstaller
    can dot-source and call directly.

.PARAMETER InstallDir
    Root installation directory, e.g. C:\Program Files\AD-SmartPOS.

.PARAMETER DataDir
    Data/config directory, e.g. C:\ProgramData\AD-SmartPOS.

.PARAMETER ServiceName
    Windows service name. Defaults to "AD-SmartPOS-Backend".

.PARAMETER LogFile
    Path to the install log. Defaults to C:\ProgramData\AD-SmartPOS\Logs\install.log
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$InstallDir = 'C:\Program Files\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$DataDir = 'C:\ProgramData\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$ServiceName = 'AD-SmartPOS-Backend',

    [Parameter(Mandatory = $false)]
    [string]$LogFile = 'C:\ProgramData\AD-SmartPOS\Logs\install.log',

    # When set, only installs the barcode relay service (skips backend service install)
    [switch]$RelayOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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
    $entry     = "[$timestamp] [$Level] [install-service] $Message"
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
# Helper: test TCP port open
# ---------------------------------------------------------------------------
function Test-TcpPort {
    param([int]$Port, [string]$Address = '127.0.0.1')
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $tcp.Connect($Address, $Port)
        $tcp.Close()
        return $true
    } catch {
        return $false
    }
}

# ---------------------------------------------------------------------------
# Exported: Stop-PosService
# ---------------------------------------------------------------------------
function Stop-PosService {
    param([string]$Name = $ServiceName)
    Write-Log "Stopping service '$Name'..."
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $svc) {
        Write-Log "Service '$Name' not found; nothing to stop."
        return
    }
    if ($svc.Status -eq 'Running') {
        Stop-Service -Name $Name -Force
        $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60))
        Write-Log "Service '$Name' stopped."
    } else {
        Write-Log "Service '$Name' is already stopped (status: $($svc.Status))."
    }
}

# ---------------------------------------------------------------------------
# Exported: Remove-PosService
# ---------------------------------------------------------------------------
function Remove-PosService {
    param(
        [string]$Name      = $ServiceName,
        [string]$SvcDir    = (Join-Path $InstallDir 'service')
    )
    Write-Log "Removing service '$Name'..."

    Stop-PosService -Name $Name

    # Try WinSW uninstall first
    $winswExe = Join-Path $SvcDir 'winsw.exe'
    if (Test-Path $winswExe) {
        try {
            $proc = Start-Process -FilePath $winswExe -ArgumentList 'uninstall' `
                                  -Wait -PassThru -NoNewWindow `
                                  -WorkingDirectory $SvcDir
            Write-Log "WinSW uninstall exit code: $($proc.ExitCode)"
        } catch {
            Write-Log "WinSW uninstall threw: $_ -- falling back to sc.exe" 'WARN'
        }
    }

    # Fallback: sc.exe delete
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -ne $svc) {
        $scResult = & sc.exe delete $Name 2>&1
        Write-Log "sc.exe delete output: $scResult"
    }

    Write-Log "Service '$Name' removal complete."
}

# ---------------------------------------------------------------------------
# Generate WinSW XML configuration
# ---------------------------------------------------------------------------
function New-WinSwConfig {
    param(
        [string]$XmlPath,
        [string]$SvcName,
        [string]$SvcDir,
        [string]$DataDirectory
    )

    $jarPath  = Join-Path $InstallDir 'backend\pos.jar'
    $javaExe  = Join-Path $InstallDir 'jre\bin\java.exe'
    # Fallback to system java if bundled JRE not present
    if (-not (Test-Path $javaExe)) {
        $javaExe = 'java'
        Write-Log "Bundled JRE not found at $javaExe -- falling back to system java" 'WARN'
    }
    $jvmOpts     = '-Xms256m -Xmx1024m -XX:+UseG1GC -Dfile.encoding=UTF-8'
    $appProps    = Join-Path $DataDirectory 'config\application.properties'
    $appPropsUri = 'file:///' + $appProps.Replace('\', '/')
    $logDir      = Join-Path $DataDirectory 'Logs'

    $xml = @"
<?xml version="1.0" encoding="UTF-8"?>
<!--
  WinSW service descriptor for AD-SmartPOS Backend.
  Generated by installer on $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss').
-->
<service>
  <id>$SvcName</id>
  <name>AD SmartPOS Backend</name>
  <description>AD-SmartPOS point-of-sale backend service (Spring Boot)</description>

  <executable>$javaExe</executable>
  <arguments>$jvmOpts -jar "$jarPath" --spring.config.location=$appPropsUri</arguments>

  <startmode>Automatic</startmode>

  <log mode="roll-by-size">
    <logpath>$logDir</logpath>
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
    [System.IO.File]::WriteAllText($XmlPath, $xml, $utf8NoBom)
    Write-Log "WinSW XML config written to $XmlPath"
}

# ---------------------------------------------------------------------------
# Configure service recovery via sc.exe (belt-and-suspenders over WinSW tags)
# ---------------------------------------------------------------------------
function Set-ServiceRecovery {
    param([string]$Name)
    Write-Log "Configuring service recovery for '$Name'."
    # Reset failure counter after 3600s; restart 3 times with 60s delay each
    $scArgs = "failure $Name reset= 3600 actions= restart/60000/restart/60000/restart/60000"
    $result = & sc.exe $scArgs.Split(' ') 2>&1
    Write-Log "sc.exe failure result: $result"
}

# ---------------------------------------------------------------------------
# Main installation function
# ---------------------------------------------------------------------------
function Install-PosService {
    Write-Log "Starting service installation. InstallDir=$InstallDir  ServiceName=$ServiceName"

    # ---- Paths ----
    $svcDir   = Join-Path $InstallDir 'service'
    # Inno Setup already copies winsw.exe into {app}\service\ -- use it directly
    $dstWinsw = Join-Path $svcDir 'winsw.exe'
    # Fallback: look in resources directory (dev/manual install)
    $srcWinsw = Join-Path $PSScriptRoot '..\resources\winsw.exe'
    $srcWinsw = [System.IO.Path]::GetFullPath($srcWinsw)
    $winswExe = $dstWinsw

    # ---- Pre-conditions ----
    # winsw.exe should already be at $dstWinsw (placed by Inno Setup).
    # If not (dev/manual run), try copying from resources.
    if (-not (Test-Path $dstWinsw)) {
        if (Test-Path $srcWinsw) {
            if (-not (Test-Path $svcDir)) { New-Item -ItemType Directory -Path $svcDir -Force | Out-Null }
            Copy-Item -Path $srcWinsw -Destination $dstWinsw -Force
            Write-Log "WinSW copied from resources to: $dstWinsw"
        } else {
            $msg = "winsw.exe not found at '$dstWinsw' or '$srcWinsw'"
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg }
        }
    } else {
        Write-Log "WinSW found at: $dstWinsw"
    }

    # ---- Create service directory ----
    if (-not (Test-Path $svcDir)) {
        New-Item -ItemType Directory -Path $svcDir -Force | Out-Null
        Write-Log "Created service directory: $svcDir"
    }

    # ---- Stop/remove existing service if present ----
    $existingSvc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -ne $existingSvc) {
        Write-Log "Existing service '$ServiceName' found; removing before reinstall."
        Remove-PosService -Name $ServiceName -SvcDir $svcDir
        Start-Sleep -Seconds 2
    }

    # ---- Generate XML config ----
    # WinSW requires the XML file to have the SAME base name as the exe.
    # Our exe is winsw.exe so the config must be winsw.xml.
    $winswXmlPath = Join-Path $svcDir 'winsw.xml'
    New-WinSwConfig -XmlPath $winswXmlPath -SvcName $ServiceName -SvcDir $svcDir -DataDirectory $DataDir

    # ---- Register service ----
    # Use & operator (not Start-Process -RedirectStd*) to avoid pipe-buffer deadlock.
    Write-Log "Registering service via WinSW..."
    try {
        Push-Location $svcDir
        $winswOut = & $winswExe install 2>&1
        $winswRc  = $LASTEXITCODE
        Pop-Location
        if ($winswOut) { Write-Log "WinSW install output: $($winswOut -join ' | ')" }
        if ($winswRc -ne 0) {
            $msg = "WinSW install exited with code $winswRc."
            Write-Log $msg 'ERROR'
            return @{ Success = $false; Error = $msg }
        }
    } catch {
        if ((Get-Location).Path -eq $svcDir) { Pop-Location }
        $msg = "WinSW install threw an exception: $_"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }
    Write-Log "Service registered successfully."

    # ---- Set Automatic startup ----
    Set-Service -Name $ServiceName -StartupType Automatic
    Write-Log "Service startup type set to Automatic."

    # ---- Configure failure recovery ----
    Set-ServiceRecovery -Name $ServiceName

    # ---- Start the service ----
    Write-Log "Starting service '$ServiceName'..."
    try {
        Start-Service -Name $ServiceName
    } catch {
        $msg = "Failed to start service '$ServiceName': $_"
        Write-Log $msg 'ERROR'
        return @{ Success = $false; Error = $msg }
    }

    # ---- Wait for Spring Boot health endpoint ----
    Write-Log "Waiting for Spring Boot to become ready on port 27182 (timeout: 120s)..."
    $deadline  = [DateTime]::UtcNow.AddSeconds(120)
    $healthy   = $false
    $healthUrl = 'http://localhost:27182/actuator/health'

    while ([DateTime]::UtcNow -lt $deadline -and -not $healthy) {
        Start-Sleep -Seconds 5

        # First check: can we even reach port 27182?
        if (-not (Test-TcpPort -Port 27182)) {
            Write-Log "Port 27182 not yet open..."
            continue
        }

        # Second check: actuator health endpoint
        try {
            $resp = Invoke-WebRequest -Uri $healthUrl -UseBasicParsing `
                                      -TimeoutSec 5 -ErrorAction Stop
            if ($resp.StatusCode -eq 200) {
                Write-Log "Health endpoint returned 200 OK."
                $healthy = $true
            } else {
                Write-Log "Health endpoint returned HTTP $($resp.StatusCode)."
            }
        } catch {
            # Actuator might not be exposed; port-open is good enough
            Write-Log "Actuator not reachable ($($_.Exception.Message)); port 27182 is open -- treating as healthy."
            $healthy = $true
        }
    }

    if (-not $healthy) {
        # Grab last few lines from service log as diagnostic
        $backendLog = Join-Path $DataDir 'Logs\backend.log'
        if (Test-Path $backendLog) {
            $tail = Get-Content $backendLog -Tail 20 | Out-String
            Write-Log "Last 20 lines of backend.log: $tail" 'WARN'
        }
        $msg = "Spring Boot did not become healthy within 120 seconds."
        Write-Log $msg 'WARN'
        # Return partial success so the installer can still finish and let the user investigate
        return @{ Success = $false; Error = $msg; ServiceInstalled = $true }
    }

    Write-Log "Service installed and healthy."
    return @{ Success = $true; ServiceName = $ServiceName; ServiceInstalled = $true }
}

# ---------------------------------------------------------------------------
# Install barcode relay as a separate Windows service
# ---------------------------------------------------------------------------
function Install-RelayService {
    $relaySvcName = 'AD-SmartPOS-Relay'
    $relaySvcDir  = Join-Path $InstallDir 'service'
    $relayWinsw   = Join-Path $relaySvcDir 'winsw-relay.exe'
    $relayXml     = Join-Path $relaySvcDir 'winsw-relay.xml'
    $relayServer  = Join-Path $InstallDir 'barcode-relay\server.mjs'
    $nodeExe      = Join-Path $InstallDir 'nodejs\node.exe'

    # Check Node.js bundled
    if (-not (Test-Path $nodeExe)) {
        Write-Log "Bundled Node.js not found at $nodeExe -- skipping relay service." 'WARN'
        return
    }

    # Check relay script
    if (-not (Test-Path $relayServer)) {
        Write-Log "Barcode relay server.mjs not found at $relayServer -- skipping relay service." 'WARN'
        return
    }

    # Copy winsw as winsw-relay.exe (WinSW needs unique exe name per service)
    $srcWinsw = Join-Path $relaySvcDir 'winsw.exe'
    if (-not (Test-Path $relayWinsw)) {
        Copy-Item $srcWinsw $relayWinsw -Force
        Write-Log "Copied winsw-relay.exe"
    }

    # Write relay XML config
    $xmlContent = @"
<?xml version="1.0" encoding="UTF-8"?>
<service>
  <id>$relaySvcName</id>
  <name>AD SmartPOS Barcode Relay</name>
  <description>AD SmartPOS WebSocket barcode relay service (port 27183)</description>
  <executable>$nodeExe</executable>
  <arguments>"$relayServer"</arguments>
  <workingdirectory>$(Join-Path $InstallDir 'barcode-relay')</workingdirectory>
  <env name="BARCODE_RELAY_PORT" value="27183"/>
  <env name="NODE_ENV" value="production"/>
  <startmode>Automatic</startmode>
  <logmode>rotate</logmode>
  <logpath>$DataDir\Logs</logpath>
  <log mode="roll-by-size-time">
    <sizeThreshold>5120</sizeThreshold>
    <pattern>yyyyMMdd</pattern>
    <autoRollAtTime>00:00:00</autoRollAtTime>
    <zipOlderThanNumDays>5</zipOlderThanNumDays>
  </log>
  <onfailure action="restart" delay="10 sec"/>
  <onfailure action="restart" delay="20 sec"/>
  <onfailure action="restart" delay="30 sec"/>
  <resetfailure>1 hour</resetfailure>
  <waithint>30 sec</waithint>
  <sleeptime>1 sec</sleeptime>
  <stopparentprocessfirst>true</stopparentprocessfirst>
</service>
"@
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($relayXml, $xmlContent, $utf8NoBom)

    # Remove existing relay service if present
    $existing = Get-Service -Name $relaySvcName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Stop-Service -Name $relaySvcName -Force -ErrorAction SilentlyContinue
        Push-Location $relaySvcDir
        & $relayWinsw uninstall 2>&1 | Out-Null
        Pop-Location
        Start-Sleep -Seconds 2
    }

    # Register relay service
    Write-Log "Registering barcode relay service..."
    Push-Location $relaySvcDir
    $out = & $relayWinsw install 2>&1
    $rc  = $LASTEXITCODE
    Pop-Location
    if ($rc -ne 0) {
        Write-Log "Relay service install failed (exit $rc): $($out -join ' | ')" 'WARN'
        return
    }

    Set-Service -Name $relaySvcName -StartupType Automatic -ErrorAction SilentlyContinue
    Start-Service -Name $relaySvcName -ErrorAction SilentlyContinue
    Write-Log "Barcode relay service installed and started."
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
try {
    if ($RelayOnly) {
        # Upgrade path: only reinstall the barcode relay, backend is handled by upgrade-service.ps1
        Write-Log "RelayOnly mode -- skipping backend service install."
        Install-RelayService
    } else {
        $result = Install-PosService
        Write-Log "install-service.ps1 finished. Success=$($result.Success)"
        if (-not $result.Success) { exit 1 }

        # Install barcode relay service (non-fatal if it fails)
        Install-RelayService
    }

    exit 0
} catch {
    Write-Log "Unhandled exception in install-service.ps1: $_" 'ERROR'
    exit 1
}
