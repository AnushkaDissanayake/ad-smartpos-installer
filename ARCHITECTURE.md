# AD SmartPOS Installer Architecture

## Overview

AD SmartPOS is a self-contained point-of-sale system distributed as a single Windows installer
executable (`AD-SmartPOS-Setup-<version>.exe`). The installer bundles all required components
and wires them together without internet access at install time.

**What gets installed:**

| Component | Technology | How it runs |
|-----------|------------|-------------|
| Desktop UI | React + Electron | Foreground application, auto-launched at login |
| Backend API | Spring Boot 3 / Java 21 | Windows Service (WinSW), starts at boot |
| Database | PostgreSQL 15 | Windows Service, starts at boot |
| JRE | Eclipse Temurin 21 (embedded) | Used exclusively by the backend service |

**Key design decisions:**

- **Zero internet requirement at install time.** All binaries (JRE, WinSW, PostgreSQL) are
  either bundled inside the installer or downloaded during the CI build step and embedded before
  Inno Setup packages them.
- **Single-machine deployment.** PostgreSQL and the backend both listen on `localhost`. The
  Electron shell connects to `http://localhost:8080`. Other devices on the LAN reach the
  backend through the host machine's IP on port 8080 (firewall rule opened during install).
- **Credentials are generated, never shipped.** Database passwords and JWT secrets are
  created fresh on each installation using `[System.Security.Cryptography.RNGCryptoServiceProvider]`
  and written to an encrypted JSON file. No default password exists in the codebase.
- **Non-destructive upgrades.** Running a newer installer over an existing installation
  preserves `C:\ProgramData\AD-SmartPOS\` (credentials, database data, backups) and only
  replaces the application binaries.

---

## Directory Structure

### Installer Source Tree (`C:\Other\installer\`)

```
installer/
│
├── inno/
│   └── AD-SmartPOS-Setup.iss          # Master Inno Setup script
│
├── electron/
│   ├── package.json                   # electron-builder config
│   ├── main.js                        # Electron main process
│   ├── preload.js                     # Context bridge
│   └── src/                           # Splash screen / update UI assets
│
├── scripts/                           # PowerShell scripts (bundled into installer)
│   ├── configure-system.ps1           # Dirs, firewall rules, environment
│   ├── generate-credentials.ps1       # Random passwords + JWT secret
│   ├── install-postgresql.ps1         # Detect or install PostgreSQL 15
│   ├── setup-database.ps1             # Create DB/user, apply schema
│   ├── install-service.ps1            # Register WinSW service, start
│   ├── uninstall.ps1                  # Clean removal (called by Inno uninstaller)
│   └── reconfigure.ps1                # Re-apply config from stored credentials
│
├── service/
│   └── AD-SmartPOS-Service.xml        # WinSW service definition
│
├── resources/
│   ├── config-templates/
│   │   └── application.properties.tpl # Spring Boot config template (placeholders)
│   ├── winsw/
│   │   └── winsw.exe                  # Windows Service Wrapper binary
│   └── jre/                           # Eclipse Temurin 21 JRE (downloaded by CI)
│       └── bin/java.exe
│
├── build/
│   ├── download-resources.ps1         # CI helper: fetches JRE + WinSW
│   └── output/                        # Staging area assembled by CI
│       ├── backend/
│       │   ├── pos.jar
│       │   └── data/
│       │       └── license-public.key
│       ├── frontend/                  # Electron win-unpacked output
│       ├── scripts/
│       ├── config-templates/
│       ├── service/
│       └── resources/
│           ├── jre/
│           └── winsw/
│
└── dist/                              # Final installer output (git-ignored)
    ├── AD-SmartPOS-Setup-<version>.exe
    └── AD-SmartPOS-Setup-<version>.exe.sha256
```

### Installed Application Files (`C:\Program Files\AD-SmartPOS\`)

```
C:\Program Files\AD-SmartPOS\
│
├── backend/
│   ├── pos.jar                        # Spring Boot fat JAR
│   ├── jre/                           # Embedded JRE (Java 21)
│   │   └── bin/java.exe
│   └── data/
│       └── license-public.key         # RSA public key for license verification
│
├── frontend/                          # Electron win-unpacked
│   ├── AD-SmartPOS.exe                # Main Electron executable
│   ├── resources/
│   │   └── app.asar                   # Bundled React app
│   └── (Chromium runtime files)
│
├── service/
│   ├── AD-SmartPOS-Service.exe        # WinSW renamed executable
│   └── AD-SmartPOS-Service.xml        # WinSW configuration
│
├── scripts/
│   ├── configure-system.ps1
│   ├── generate-credentials.ps1
│   ├── install-postgresql.ps1
│   ├── setup-database.ps1
│   ├── install-service.ps1
│   ├── uninstall.ps1
│   └── reconfigure.ps1
│
└── config-templates/
    └── application.properties.tpl
```

### Runtime Data Directory (`C:\ProgramData\AD-SmartPOS\`)

```
C:\ProgramData\AD-SmartPOS\
│
├── config/
│   ├── application.properties         # Active Spring Boot config (generated)
│   └── db-credentials.json            # DPAPI-encrypted credential store
│
├── logs/
│   ├── backend/
│   │   ├── pos-service.log            # WinSW wrapper log
│   │   └── pos-app.log                # Spring Boot application log
│   └── backup/
│       └── backup.log                 # pg_dump execution log
│
├── backups/
│   └── YYYY-MM-DD_HHMMSS.dump         # pg_dump custom-format backups
│
└── pgdata/                            # PostgreSQL data directory (if installed
    └── ...                            #   by the installer; absent if pre-existing
                                       #   PostgreSQL installation was detected)
```

---

## Component Diagram

```
 ┌─────────────────────────────────────────────────────────────────┐
 │                    Inno Setup Installer                         │
 │  AD-SmartPOS-Setup-<ver>.exe                                    │
 │                                                                 │
 │  [AfterInstall]  configure-system.ps1                          │
 │               ──► generate-credentials.ps1                     │
 │               ──► install-postgresql.ps1                       │
 │               ──► setup-database.ps1                           │
 │               ──► install-service.ps1                          │
 └────────────────────────────┬────────────────────────────────────┘
                              │ installs / configures
              ┌───────────────┼────────────────────┐
              ▼               ▼                    ▼
  ┌──────────────────┐  ┌──────────────┐  ┌───────────────────┐
  │  Electron Shell  │  │  WinSW Svc   │  │   PostgreSQL 15   │
  │  (frontend)      │  │  (backend)   │  │   Windows Service │
  │                  │  │              │  │                   │
  │  React SPA       │  │  pos.jar     │  │  posdb database   │
  │  loads in        │  │  Spring Boot │  │  posuser account  │
  │  Chromium        │  │  Java 21 JRE │  │                   │
  └────────┬─────────┘  └──────┬───────┘  └────────┬──────────┘
           │                   │                   │
           │  HTTP REST        │  JDBC             │
           │  localhost:8080   │  localhost:5432   │
           └──────────────────►│◄──────────────────┘
                               │
                    ┌──────────▼──────────┐
                    │  Scheduled Task     │
                    │  (Daily Backup)     │
                    │                     │
                    │  pg_dump ──► .dump  │
                    │  C:\ProgramData\    │
                    │  AD-SmartPOS\       │
                    │  backups\           │
                    └─────────────────────┘

 Update flow (future):
 ┌────────────────┐     HTTP poll      ┌────────────────────┐
 │  Electron app  │ ──────────────────► │  Update server     │
 │  (auto-updater)│ ◄────────────────── │  (GitHub Releases) │
 └───────┬────────┘   version manifest  └────────────────────┘
         │ download new installer
         ▼
  Prompt user → Run new installer (preserves ProgramData)
```

---

## Installation Flow

The following steps are performed in sequence when the user runs the installer as Administrator.

### Step 1 — Run AD-SmartPOS-Setup.exe (~30 seconds for file extraction)

- Inno Setup presents the standard wizard (license, install directory, shortcuts).
- Default install directory: `C:\Program Files\AD-SmartPOS\`.
- All bundled files are extracted to the install directory.
- Inno Setup calls the `[Run]` section scripts in order after extraction completes.

### Step 2 — configure-system.ps1 (~5 seconds)

Creates the runtime data directory tree:

```
C:\ProgramData\AD-SmartPOS\{config,logs\backend,logs\backup,backups}
```

Opens the Windows Firewall inbound rule:

```powershell
New-NetFirewallRule -DisplayName "AD-SmartPOS Backend" `
    -Direction Inbound -Protocol TCP -LocalPort 8080 `
    -Action Allow -Profile Any
```

Sets a machine-level environment variable `AD_SMARTPOS_DATA` pointing to
`C:\ProgramData\AD-SmartPOS` so scripts and the service can locate the data directory
without hardcoding the path.

### Step 3 — generate-credentials.ps1 (~1 second)

Generates cryptographically random values:

| Secret | Format | Length |
|--------|--------|--------|
| `db_password` | Base64 (URL-safe) | 32 bytes → 44 chars |
| `db_admin_password` | Base64 (URL-safe) | 32 bytes → 44 chars |
| `jwt_secret` | Hex | 64 bytes → 128 chars |

Writes `C:\ProgramData\AD-SmartPOS\config\db-credentials.json`:

```json
{
  "db_host": "localhost",
  "db_port": "5432",
  "db_name": "posdb",
  "db_user": "posuser",
  "db_password": "<generated>",
  "jwt_secret": "<generated>"
}
```

The file ACL is locked to `SYSTEM` and the local `Administrators` group (read/write).
Standard users have no access.

Credentials are additionally protected with DPAPI (machine-scope) so the raw JSON
cannot be read by copying the file to another machine:

```powershell
$json = Get-Content $credFile | ConvertFrom-Json
$protected = [System.Security.Cryptography.ProtectedData]::Protect(
    [Text.Encoding]::UTF8.GetBytes($rawJson),
    $null,
    [System.Security.Cryptography.DataProtectionScope]::LocalMachine
)
```

### Step 4 — install-postgresql.ps1 (~2–3 minutes if installing; ~3 seconds if detected)

1. Checks whether `pg_isready` (PostgreSQL 15+) is already on `PATH` or installed under
   `C:\Program Files\PostgreSQL\15\`.
2. **If found:** validates the version is >= 15, records the `bin` path, exits.
3. **If not found:** runs the embedded PostgreSQL 15 silent installer:

   ```
   postgresql-15-windows-x64.exe --mode unattended
       --superpassword <db_admin_password>
       --datadir "C:\ProgramData\AD-SmartPOS\pgdata"
       --servicename postgresql-15
   ```

4. Waits for `pg_isready -h localhost -p 5432` to return exit code 0 (polls up to 60 s).
5. Writes the resolved `pg_bin_path` to `db-credentials.json` so subsequent scripts
   can locate `psql` and `pg_dump` without relying on PATH.

### Step 5 — setup-database.ps1 (~10 seconds)

Uses credentials from `db-credentials.json` to:

1. Create the database role:

   ```sql
   CREATE ROLE posuser WITH LOGIN PASSWORD '<db_password>';
   ```

2. Create the database:

   ```sql
   CREATE DATABASE posdb OWNER posuser ENCODING 'UTF8';
   ```

3. Apply the schema from `backend/data/schema.sql` (shipped inside `pos.jar` and
   extracted at this step via `jar xf pos.jar BOOT-INF/classes/db/schema.sql`).

4. Grant minimal privileges (`CONNECT`, `USAGE ON SCHEMA public`,
   `SELECT/INSERT/UPDATE/DELETE ON ALL TABLES`).

### Step 6 — install-service.ps1 (~20 seconds)

1. Reads the `application.properties.tpl` template, substitutes all `{{PLACEHOLDER}}`
   tokens with values from `db-credentials.json`, and writes the active
   `C:\ProgramData\AD-SmartPOS\config\application.properties`.

2. Copies `winsw.exe` to `AD-SmartPOS-Service.exe` in the `service\` directory
   (WinSW uses the executable filename as the service identity).

3. Fills in `AD-SmartPOS-Service.xml`:

   ```xml
   <executable>C:\Program Files\AD-SmartPOS\backend\jre\bin\java.exe</executable>
   <arguments>-jar "C:\Program Files\AD-SmartPOS\backend\pos.jar"
       --spring.config.location=
       "C:\ProgramData\AD-SmartPOS\config\application.properties"
   </arguments>
   <logpath>C:\ProgramData\AD-SmartPOS\logs\backend</logpath>
   ```

4. Registers the service:

   ```
   AD-SmartPOS-Service.exe install
   sc.exe config AD-SmartPOS-Service start= auto
   sc.exe start  AD-SmartPOS-Service
   ```

5. Polls `http://localhost:8080/actuator/health` every 2 seconds for up to 60 seconds.
   If health returns `{"status":"UP"}`, the installation continues. If it times out,
   the installer logs the backend log tail to the Inno Setup log and displays a warning
   (does not roll back — the service will likely start once PostgreSQL finishes
   initialising on first boot).

### Step 7 — Electron auto-launch and health check

Inno Setup creates a `[Run]` entry that launches `AD-SmartPOS.exe` after scripts complete.
The Electron main process:

1. Shows a splash screen.
2. Polls `http://localhost:8080/actuator/health` (same check as above).
3. Once the backend is healthy, navigates the `BrowserWindow` to `http://localhost:8080`.
4. The React app presents the login screen.

A Windows startup shortcut is created in
`%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\` so the Electron shell
launches automatically at user login.

---

## Security Model

### Password Generation

All secrets use `[System.Security.Cryptography.RNGCryptoServiceProvider]` — the same
Windows CNG PRNG used by .NET's `RandomNumberGenerator.GetBytes()`. The entropy is
adequate for database passwords and HMAC-SHA256 JWT signing keys.

Secrets are never:
- Hardcoded in the installer binary or source code.
- Transmitted over the network during installation.
- Written to Windows Event Log or any log file.

### DPAPI Encryption

`db-credentials.json` is encrypted at rest using Windows DPAPI with
`DataProtectionScope.LocalMachine`. This binds the ciphertext to the machine's hardware
identity (derived from the machine SID and hardware fingerprint). The file cannot be
decrypted on a different machine even if physically copied.

The `reconfigure.ps1` script and the install scripts decrypt in memory, use the values,
then immediately discard the plaintext objects (`$creds = $null`).

### Firewall Rules

Only one inbound rule is created:

| Rule | Port | Protocol | Profile |
|------|------|----------|---------|
| AD-SmartPOS Backend | 8080 | TCP | Any (Domain, Private, Public) |

PostgreSQL port 5432 is **not** opened externally — it is `localhost`-only. The Spring
Boot service is the only external-facing endpoint.

### Service Account

The WinSW service runs as `LocalSystem` by default. A future hardening step would
create a dedicated `NT SERVICE\AD-SmartPOS` virtual account with:
- Read access to `C:\Program Files\AD-SmartPOS\`
- Read/Write access to `C:\ProgramData\AD-SmartPOS\`
- `SeServiceLogonRight`

---

## Credential Flow

```
generate-credentials.ps1
        │
        │  writes plaintext
        ▼
db-credentials.json (DPAPI-encrypted, ACL-locked)
        │
        ├──► install-postgresql.ps1  (reads db_admin_password to init cluster)
        │
        ├──► setup-database.ps1      (reads db_password to create posuser)
        │
        ├──► install-service.ps1     (reads all fields to render
        │                             application.properties)
        │
        └──► reconfigure.ps1         (reads all fields to re-render config
                                      after manual changes or relocation)

application.properties (plaintext, ACL-locked to SYSTEM + Administrators)
        │
        └──► pos.jar (Spring Boot reads at startup via
                      --spring.config.location argument in WinSW XML)
```

The credential file is the single source of truth. `application.properties` is a
derived artifact and can always be regenerated by `reconfigure.ps1` without knowing
the original secrets (they are read from the encrypted JSON).

---

## Update Architecture

Updates are distributed as new full installer executables published to GitHub Releases.

### Detection

The Electron main process checks for updates on startup using `electron-updater`
configured against the GitHub Releases feed:

```js
// electron/main.js
autoUpdater.setFeedURL({
  provider: 'github',
  owner: 'your-org',
  repo: 'AD-SmartPOS'
});
autoUpdater.checkForUpdatesAndNotify();
```

The `latest.yml` manifest published alongside the installer by `electron-builder`
contains the version string and SHA-512 hash. `electron-updater` compares the manifest
version against the running version and, if newer, downloads the full installer in the
background.

### Delivery

Because the installer is a traditional Inno Setup `.exe` (not an NSIS delta updater),
`electron-updater` is configured to download the new installer and prompt the user:

```
"AD SmartPOS 1.2.0 is available. Restart to update."
[Update Now]  [Later]
```

Clicking "Update Now" launches the new installer with `/SILENT` and `/NORESTART` flags,
which:

1. Stops the WinSW service gracefully (`sc stop`).
2. Overwrites binaries in `C:\Program Files\AD-SmartPOS\`.
3. Skips `generate-credentials.ps1` (detects existing `db-credentials.json`).
4. Skips `install-postgresql.ps1` (PostgreSQL already present).
5. Re-runs `install-service.ps1` to refresh `application.properties` and restart
   the service.
6. Does **not** touch `C:\ProgramData\AD-SmartPOS\` data or backups.

The Electron shell itself is replaced as part of the Inno file copy step and relaunches
after the installer exits.

### Rollback

No automatic rollback is implemented. Inno Setup's uninstaller for the previous version
is overwritten by the new installer. Manual rollback requires:
1. Uninstalling via Add/Remove Programs.
2. Re-running the older installer (preserving ProgramData).

---

## Backup Architecture

### Scheduled Task

Created during installation by `configure-system.ps1`:

```powershell
$action  = New-ScheduledTaskAction `
    -Execute "powershell.exe" `
    -Argument "-NonInteractive -File `"C:\Program Files\AD-SmartPOS\scripts\backup.ps1`""
$trigger = New-ScheduledTaskTrigger -Daily -At "02:00"
$settings = New-ScheduledTaskSettingsSet `
    -StartWhenAvailable `
    -RunOnlyIfNetworkAvailable:$false
Register-ScheduledTask `
    -TaskName "AD-SmartPOS Daily Backup" `
    -Action $action -Trigger $trigger `
    -Settings $settings `
    -RunLevel Highest `
    -User "SYSTEM"
```

Running as `SYSTEM` ensures the task runs even when no user is logged in and that it
has read access to the DPAPI-encrypted credentials (machine-scope DPAPI is accessible
to SYSTEM).

### Execution (`backup.ps1`)

1. Reads `db-credentials.json` to obtain `pg_bin_path`, `db_name`, `db_user`,
   `db_password`.
2. Sets `PGPASSWORD` environment variable in process scope only.
3. Runs `pg_dump`:

   ```powershell
   $timestamp = Get-Date -Format "yyyy-MM-dd_HHmmss"
   $outFile = "C:\ProgramData\AD-SmartPOS\backups\$timestamp.dump"
   & "$pgBin\pg_dump.exe" `
       -h localhost -p 5432 `
       -U $dbUser -d $dbName `
       -F custom -Z 6 `
       -f $outFile
   ```

   Custom format (`-F custom`) with compression level 6 produces compact,
   restore-ready archives (use `pg_restore` to recover).

4. Clears `PGPASSWORD`.
5. Applies retention policy: deletes `.dump` files older than **30 days**.
6. Appends a one-line summary to `C:\ProgramData\AD-SmartPOS\logs\backup\backup.log`:

   ```
   2025-06-15 02:00:31 | SUCCESS | posdb | 4.2 MB | retained: 12 files
   ```

### Retention Policy

| Condition | Action |
|-----------|--------|
| File age <= 30 days | Kept |
| File age > 30 days | Deleted |
| Backup fails (pg_dump exit != 0) | Error logged; old files NOT deleted |

The backup task is idempotent: if it misses a scheduled run (machine was off), it runs
immediately on the next available opportunity (`-StartWhenAvailable`).

### Manual Backup

Users can trigger an immediate backup from an elevated PowerShell prompt:

```powershell
& "C:\Program Files\AD-SmartPOS\scripts\backup.ps1"
```

Or via the Electron settings panel (calls the same script via a privileged IPC channel).
