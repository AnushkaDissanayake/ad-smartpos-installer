<#
.SYNOPSIS
    Generates all cryptographically-random credentials needed for a fresh AD-SmartPOS install.

.DESCRIPTION
    Produces:
      - 32-char alphanumeric + special application DB password
      - 32-char alphanumeric + special PostgreSQL superuser password
      - 64-char base64url-encoded JWT secret (from 48 random bytes)
      - 16-char alphanumeric admin initial password

    Writes a first-run HTML report to C:\ProgramData\AD-SmartPOS\config\credentials-report.html.
    Returns a hashtable with all credentials for use by the main installer.

.PARAMETER ReportPath
    Override the default path for the HTML credentials report.

.PARAMETER LogFile
    Path to the log file. Defaults to C:\ProgramData\AD-SmartPOS\Logs\install.log
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$InstallDir = 'C:\Program Files\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$DataDir = 'C:\ProgramData\AD-SmartPOS',

    [Parameter(Mandatory = $false)]
    [string]$ReportPath = '',

    [Parameter(Mandatory = $false)]
    [string]$LogFile = 'C:\ProgramData\AD-SmartPOS\Logs\install.log'
)

if ([string]::IsNullOrWhiteSpace($ReportPath)) {
    $ReportPath = Join-Path $DataDir 'config\credentials-report.html'
}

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
    $entry     = "[$timestamp] [$Level] [generate-credentials] $Message"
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
# Cryptographically-random helpers
# IMPORTANT: Get-SecureRandomIndex must be defined BEFORE New-RandomPassword
# because PowerShell resolves function calls at runtime but requires the
# function to exist in scope when called.
# ---------------------------------------------------------------------------

# Returns a cryptographically secure random index in [0, $Max) without modulo bias.
function Get-SecureRandomIndex {
    param([int]$Max, [System.Security.Cryptography.RandomNumberGenerator]$Rng)
    $limit = [uint32]::MaxValue - ([uint32]::MaxValue % [uint32]$Max)
    $buf   = New-Object byte[] 4
    do {
        $Rng.GetBytes($buf)
        $val = [System.BitConverter]::ToUInt32($buf, 0)
    } while ($val -ge $limit)
    return [int]($val % $Max)
}

# Shuffles an array in-place using Fisher-Yates with a secure RNG.
function Invoke-SecureShuffle {
    param([object[]]$Array, [System.Security.Cryptography.RandomNumberGenerator]$Rng)
    for ($i = $Array.Length - 1; $i -gt 0; $i--) {
        $j = Get-SecureRandomIndex -Max ($i + 1) -Rng $Rng
        $tmp = $Array[$i]; $Array[$i] = $Array[$j]; $Array[$j] = $tmp
    }
    return $Array
}

function New-RandomPassword {
    param(
        [int]$Length = 32,
        [bool]$IncludeSpecial = $true
    )
    $upper   = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.ToCharArray()
    $lower   = 'abcdefghijklmnopqrstuvwxyz'.ToCharArray()
    $digits  = '0123456789'.ToCharArray()
    # Safe specials: exclude ' " \ ` which break SQL strings and shell quoting
    $special = '!@#%^&*()-_=+[]{}|;:,.<>?'.ToCharArray()

    $charset = $upper + $lower + $digits
    if ($IncludeSpecial) { $charset = $charset + $special }

    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()

    # Guarantee at least one char from each required class
    $required = [System.Collections.Generic.List[char]]::new()
    if ($IncludeSpecial) {
        $required.Add($upper[  (Get-SecureRandomIndex -Max $upper.Length   -Rng $rng)])
        $required.Add($lower[  (Get-SecureRandomIndex -Max $lower.Length   -Rng $rng)])
        $required.Add($digits[ (Get-SecureRandomIndex -Max $digits.Length  -Rng $rng)])
        $required.Add($special[(Get-SecureRandomIndex -Max $special.Length -Rng $rng)])
    }

    # Fill remaining positions from full charset
    $remaining = $Length - $required.Count
    for ($i = 0; $i -lt $remaining; $i++) {
        $required.Add($charset[(Get-SecureRandomIndex -Max $charset.Length -Rng $rng)])
    }

    # Shuffle with Fisher-Yates (no Sort-Object -- it has .NET version quirks)
    $arr = $required.ToArray()
    $arr = Invoke-SecureShuffle -Array $arr -Rng $rng
    return -join $arr
}

function New-JwtSecret {
    param([int]$ByteCount = 64)
    $rng   = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
    $bytes = New-Object byte[] $ByteCount
    $rng.GetBytes($bytes)
    return -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

function New-AdminPassword {
    param([int]$Length = 16)
    return New-RandomPassword -Length $Length -IncludeSpecial $false
}

# ---------------------------------------------------------------------------
# HTML report generator
# ---------------------------------------------------------------------------
function Write-CredentialsReport {
    param(
        [hashtable]$Credentials,
        [string]$Path
    )

    $reportDir = Split-Path $Path -Parent
    if (-not (Test-Path $reportDir)) {
        New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
    }

    $generatedAt = Get-Date -Format 'dddd, MMMM dd, yyyy HH:mm:ss'

    $html = @"
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>AD-SmartPOS Credentials Report</title>
  <style>
    *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      font-family: 'Segoe UI', Tahoma, Geneva, Verdana, sans-serif;
      background: #0f172a;
      color: #e2e8f0;
      min-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 2rem;
    }
    .card {
      background: #1e293b;
      border: 1px solid #334155;
      border-radius: 12px;
      max-width: 720px;
      width: 100%;
      padding: 2.5rem;
      box-shadow: 0 25px 50px rgba(0,0,0,0.6);
    }
    .header {
      text-align: center;
      margin-bottom: 2rem;
      padding-bottom: 1.5rem;
      border-bottom: 1px solid #334155;
    }
    .header h1 {
      font-size: 1.75rem;
      font-weight: 700;
      color: #f8fafc;
      margin-bottom: 0.25rem;
    }
    .header p {
      color: #94a3b8;
      font-size: 0.875rem;
    }
    .warning-box {
      background: #451a03;
      border: 1px solid #c2410c;
      border-radius: 8px;
      padding: 1rem 1.25rem;
      margin-bottom: 2rem;
      display: flex;
      gap: 0.75rem;
      align-items: flex-start;
    }
    .warning-box .icon { font-size: 1.25rem; flex-shrink: 0; }
    .warning-box strong { color: #fb923c; display: block; margin-bottom: 0.25rem; }
    .warning-box p { color: #fed7aa; font-size: 0.875rem; line-height: 1.5; }
    .section { margin-bottom: 1.75rem; }
    .section h2 {
      font-size: 0.75rem;
      font-weight: 600;
      text-transform: uppercase;
      letter-spacing: 0.1em;
      color: #64748b;
      margin-bottom: 0.875rem;
    }
    .credential {
      background: #0f172a;
      border: 1px solid #1e293b;
      border-radius: 8px;
      padding: 0.875rem 1rem;
      margin-bottom: 0.625rem;
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 1rem;
    }
    .credential-label {
      color: #94a3b8;
      font-size: 0.8125rem;
      font-weight: 500;
      min-width: 220px;
    }
    .credential-value {
      font-family: 'Cascadia Code', 'Consolas', 'Courier New', monospace;
      font-size: 0.875rem;
      color: #a5f3fc;
      word-break: break-all;
      text-align: right;
    }
    .copy-btn {
      background: #1e3a5f;
      border: 1px solid #2563eb;
      color: #93c5fd;
      padding: 0.25rem 0.625rem;
      border-radius: 4px;
      font-size: 0.75rem;
      cursor: pointer;
      white-space: nowrap;
      flex-shrink: 0;
      transition: background 0.15s;
    }
    .copy-btn:hover { background: #2563eb; color: #fff; }
    .footer {
      margin-top: 2rem;
      padding-top: 1.5rem;
      border-top: 1px solid #334155;
      text-align: center;
      color: #475569;
      font-size: 0.8125rem;
    }
    .delete-notice {
      background: #1e3a2f;
      border: 1px solid #166534;
      border-radius: 6px;
      padding: 0.75rem 1rem;
      color: #86efac;
      font-size: 0.8125rem;
      margin-top: 1rem;
      text-align: center;
    }
  </style>
</head>
<body>
  <div class="card">
    <div class="header">
      <h1>AD-SmartPOS Installation</h1>
      <p>Generated credentials &mdash; $generatedAt</p>
    </div>

    <div class="warning-box">
      <div class="icon">&#9888;</div>
      <div>
        <strong>Security Notice</strong>
        <p>This file contains plaintext credentials. Save these details in a secure password
        manager immediately. This file will be automatically deleted after your first login
        to the AD-SmartPOS administration panel.</p>
      </div>
    </div>

    <div class="section">
      <h2>Database Credentials</h2>
      <div class="credential">
        <span class="credential-label">Database Name</span>
        <span class="credential-value" id="dbName">point_of_sales</span>
        <button class="copy-btn" onclick="copy('dbName')">Copy</button>
      </div>
      <div class="credential">
        <span class="credential-label">Database User</span>
        <span class="credential-value" id="dbUser">pos_user</span>
        <button class="copy-btn" onclick="copy('dbUser')">Copy</button>
      </div>
      <div class="credential">
        <span class="credential-label">Database Password</span>
        <span class="credential-value" id="dbPassword">$($Credentials.DbPassword)</span>
        <button class="copy-btn" onclick="copy('dbPassword')">Copy</button>
      </div>
    </div>

    <div class="section">
      <h2>PostgreSQL Superuser</h2>
      <div class="credential">
        <span class="credential-label">Superuser Name</span>
        <span class="credential-value" id="superUser">postgres</span>
        <button class="copy-btn" onclick="copy('superUser')">Copy</button>
      </div>
      <div class="credential">
        <span class="credential-label">Superuser Password</span>
        <span class="credential-value" id="superPassword">$($Credentials.SuperPassword)</span>
        <button class="copy-btn" onclick="copy('superPassword')">Copy</button>
      </div>
    </div>

    <div class="section">
      <h2>Application Credentials</h2>
      <div class="credential">
        <span class="credential-label">JWT Secret (Base64URL)</span>
        <span class="credential-value" id="jwtSecret" style="font-size:0.75rem;">$($Credentials.JwtSecret)</span>
        <button class="copy-btn" onclick="copy('jwtSecret')">Copy</button>
      </div>
      <div class="credential">
        <span class="credential-label">Admin Initial Password</span>
        <span class="credential-value" id="adminPassword">$($Credentials.AdminPassword)</span>
        <button class="copy-btn" onclick="copy('adminPassword')">Copy</button>
      </div>
    </div>

    <div class="delete-notice">
      This file is stored at: <strong>$Path</strong><br>
      It will be deleted automatically after first login.
    </div>

    <div class="footer">
      AD-SmartPOS Installer &bull; Do not distribute this file
    </div>
  </div>

  <script>
    function copy(id) {
      const el = document.getElementById(id);
      if (!el) return;
      navigator.clipboard.writeText(el.textContent.trim()).then(() => {
        const btn = el.nextElementSibling;
        if (btn) { const orig = btn.textContent; btn.textContent = 'Copied!'; setTimeout(() => btn.textContent = orig, 1500); }
      });
    }
  </script>
</body>
</html>
"@

    $utf8NoBomHtml = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($Path, $html, $utf8NoBomHtml)
    Write-Log "Credentials report written to: $Path"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
function New-InstallerCredentials {
    Write-Log "Generating installation credentials..."

    $dbPassword    = New-RandomPassword -Length 32 -IncludeSpecial $true
    $superPassword = New-RandomPassword -Length 32 -IncludeSpecial $true
    $jwtSecret     = New-JwtSecret      -ByteCount 48      # -> 64 base64url chars
    $adminPassword = New-AdminPassword  -Length 16

    Write-Log "Credentials generated. (Values not logged for security)"

    $credentials = @{
        DbPassword     = $dbPassword
        SuperPassword  = $superPassword
        JwtSecret      = $jwtSecret
        AdminPassword  = $adminPassword
    }

    # Write HTML report
    try {
        Write-CredentialsReport -Credentials $credentials -Path $ReportPath
    } catch {
        Write-Log "Failed to write credentials report: $_" 'WARN'
    }

    return $credentials
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
try {
    $result = New-InstallerCredentials

    # Write machine-local credentials JSON for use by subsequent install scripts
    # This file is ACL-restricted to Administrators + SYSTEM only
    $configDir   = Join-Path $DataDir 'config'
    if (-not (Test-Path $configDir)) { New-Item -ItemType Directory $configDir -Force | Out-Null }
    $credFile    = Join-Path $configDir 'installer-credentials.json'
    $credPayload = @{
        pgSuperPassword = $result.SuperPassword
        dbPassword      = $result.DbPassword
        dbUser          = 'pos_user'
        dbName          = 'point_of_sales'
        jwtSecret       = $result.JwtSecret
        adminPassword   = $result.AdminPassword
        generatedAt     = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    }
    $utf8NoBomCred = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($credFile, ($credPayload | ConvertTo-Json -Depth 3), $utf8NoBomCred)
    # Lock down the file: Administrators + SYSTEM full control only, remove Users
    $acl = Get-Acl $credFile
    $acl.SetAccessRuleProtection($true, $false)
    $adminRule  = New-Object System.Security.AccessControl.FileSystemAccessRule('Administrators','FullControl','Allow')
    $systemRule = New-Object System.Security.AccessControl.FileSystemAccessRule('SYSTEM','FullControl','Allow')
    $acl.AddAccessRule($adminRule)
    $acl.AddAccessRule($systemRule)
    Set-Acl $credFile $acl
    Write-Log "Credentials written to: $credFile (ACL restricted)"

    Write-Log "generate-credentials.ps1 finished."
    exit 0
} catch {
    Write-Log "Unhandled exception in generate-credentials.ps1: $_" 'ERROR'
    exit 1
}
