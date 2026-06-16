#Requires -Version 5.1
<#
.SYNOPSIS  Checks for AD-SmartPOS updates from GitHub Releases and downloads if available.
#>
[CmdletBinding()]
param(
    [string]$GitHubRepo = "YOUR_USERNAME/ad-smartpos",
    [string]$DataDir    = "C:\ProgramData\AD-SmartPOS",
    [string]$InstallDir = "C:\Program Files\AD-SmartPOS",
    [switch]$AutoApply
)

$UpdateUrl  = "https://api.github.com/repos/$GitHubRepo/releases/latest"
$configFile = Join-Path $DataDir "config\app-config.json"
$logFile    = Join-Path $DataDir "Logs\update.log"

function Write-Log { param($m, $l = 'INFO')
    $e = "[$(Get-Date -f 'yyyy-MM-dd HH:mm:ss')] [$l] $m"
    Add-Content $logFile $e -Encoding UTF8
    Write-Host $e
}

function Compare-Version {
    param([string]$a, [string]$b)
    $va = [Version]$a; $vb = [Version]$b
    if ($va -gt $vb) { return 1 } elseif ($va -lt $vb) { return -1 } else { return 0 }
}

try {
    $config = if (Test-Path $configFile) { Get-Content $configFile -Raw | ConvertFrom-Json } else { $null }
    $currentVersion = if ($config -and $config.installedVersion) { $config.installedVersion } else { "1.0.0" }
    Write-Log "Current version: $currentVersion"

    # Fetch latest release from GitHub API (requires User-Agent header)
    $headers  = @{ 'User-Agent' = 'AD-SmartPOS-Updater'; 'Accept' = 'application/vnd.github.v3+json' }
    $ghRelease = Invoke-RestMethod -Uri $UpdateUrl -Headers $headers -TimeoutSec 15 -ErrorAction Stop

    # Parse version (tag_name is "v1.2.0" -- strip leading "v")
    $latestVersion = $ghRelease.tag_name -replace '^v', ''
    Write-Log "Latest version on GitHub: $latestVersion"

    if ((Compare-Version $latestVersion $currentVersion) -le 0) {
        Write-Log "Already up to date."
        exit 0
    }

    Write-Log "Update available: $latestVersion"

    # Find Windows installer asset
    $asset = $ghRelease.assets | Where-Object { $_.name -match 'AD-SmartPOS-Setup.*\.exe$' } | Select-Object -First 1
    if (-not $asset) {
        Write-Log "No Windows installer found in GitHub release assets." 'ERROR'
        exit 1
    }

    $downloadUrl  = $asset.browser_download_url
    $releaseNotes = $ghRelease.body

    $tempDir = Join-Path $env:TEMP "ad-smartpos-updates"
    if (-not (Test-Path $tempDir)) { New-Item -ItemType Directory $tempDir -Force | Out-Null }
    $outFile = Join-Path $tempDir "AD-SmartPOS-Setup-$latestVersion.exe"

    Write-Log "Downloading from $downloadUrl"
    Invoke-WebRequest -Uri $downloadUrl -OutFile $outFile -UseBasicParsing

    Write-Log "Download complete: $([math]::Round((Get-Item $outFile).Length/1MB, 0)) MB"

    if ($AutoApply) {
        Write-Log "Applying update silently..."
        Start-Process $outFile -ArgumentList "/VERYSILENT /NORESTART /CLOSEAPPLICATIONS" -Wait
        Write-Log "Update applied."
        exit 0
    } else {
        $pending = @{ version = $latestVersion; installer = $outFile; releaseNotes = $releaseNotes }
        $utf8NoBom = New-Object System.Text.UTF8Encoding $false
        [System.IO.File]::WriteAllText((Join-Path $DataDir "config\pending-update.json"),
            ($pending | ConvertTo-Json), $utf8NoBom)
        Write-Log "Update downloaded and ready: $outFile"
        exit 2   # exit 2 = update ready, not applied
    }
} catch {
    Write-Log "Update check failed: $_" 'ERROR'
    exit 1
}
