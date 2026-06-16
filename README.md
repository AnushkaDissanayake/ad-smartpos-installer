# AD-SmartPOS Installer — Developer Guide

This document covers everything needed to build, sign, and distribute the AD-SmartPOS
Windows installer from source.

---

## Table of Contents

1. [Prerequisites](#prerequisites)
2. [Directory Structure](#directory-structure)
3. [Quick Build Steps](#quick-build-steps)
4. [Credentials and Secret Passing](#credentials-and-secret-passing)
5. [Downloading Third-Party Resources](#downloading-third-party-resources)
6. [Code Signing](#code-signing)
7. [How the Update Server Works](#how-the-update-server-works)
8. [Environment Variables](#environment-variables)
9. [Troubleshooting](#troubleshooting)

---

## Prerequisites

Install the following tools before attempting a build. All version requirements are
minimums; newer patch releases are generally fine.

| Tool | Required Version | Purpose | Download |
|---|---|---|---|
| Inno Setup | 6.2+ | Compile the `.iss` script into a Setup `.exe` | https://jrsoftware.org/isdl.php |
| Node.js | 20 LTS+ | Build the Electron shell (`npm run build`) | https://nodejs.org |
| Maven | 3.9+ | Build the Spring Boot backend JAR | https://maven.apache.org/download.cgi |
| JDK | 21 (Temurin or Liberica) | Compile and run the Java backend | https://adoptium.net |
| PostgreSQL client tools | 15.x | `pg_dump` / `psql` used by backup scripts | Bundled with the PostgreSQL installer below |
| PowerShell | 5.1+ | Build and update scripts | Ships with Windows 10/11 |

Inno Setup must be on `PATH` or its install directory added:

```
C:\Program Files (x86)\Inno Setup 6
```

Verify with:

```powershell
iscc /?
```

---

## Directory Structure

```
installer\
  build\
    build.ps1                  # Master build script — orchestrates everything
    download-resources.ps1     # Downloads WinSW, JRE, prompts for PostgreSQL
    sign-installer.ps1         # Signs the final .exe with signtool
  electron\
    package.json
    src\
      main.js                  # Electron entry point
      updater.js               # Auto-update module (this repo)
      backup-bridge.js         # Calls backup.ps1 from Electron IPC
      preload.js               # Context bridge for renderer
    renderer\                  # React/Vue frontend bundle
  inno\
    ad-smartpos.iss            # Inno Setup script
    license.txt
    app-icon.ico
  resources\
    winsw\
      winsw.exe                # Downloaded by download-resources.ps1
    jre\                       # Extracted Liberica JRE 21 (downloaded)
    postgresql-installer\
      postgresql-15-installer.exe   # Downloaded manually (see below)
  scripts\
    backup.ps1                 # Database backup/restore script
    check-update.ps1           # Standalone update checker
    install-service.ps1        # Registers the backend Windows service
  backend\
    target\
      ad-smartpos-backend.jar  # Produced by `mvn package`
  README.md                    # This file
```

---

## Quick Build Steps

### 1. Download third-party resources

```powershell
cd installer\build
.\download-resources.ps1
```

This downloads WinSW and the Liberica JRE automatically. It will print instructions
for the PostgreSQL installer which must be downloaded manually (EDB requires a browser
session for the download).

### 2. Build the backend JAR

```powershell
cd installer\backend
mvn clean package -DskipTests
# Output: target\ad-smartpos-backend.jar
```

### 3. Build the Electron shell

```powershell
cd installer\electron
npm ci
npm run build        # Webpack / Vite bundle
npm run package      # electron-builder → dist\win-unpacked\
```

### 4. Compile the Inno Setup installer

```powershell
cd installer\build
.\build.ps1
# Output: installer\output\AD-SmartPOS-Setup-<version>.exe
```

`build.ps1` calls `iscc` with preprocessor defines so the version number is read
from `electron\package.json` automatically:

```powershell
$version = (Get-Content ..\electron\package.json | ConvertFrom-Json).version
iscc /DAppVersion=$version ..\inno\ad-smartpos.iss
```

### 5. Sign the installer (release builds only)

```powershell
.\sign-installer.ps1 -InstallerPath ..\output\AD-SmartPOS-Setup-$version.exe
```

See [Code Signing](#code-signing) for certificate setup.

---

## Credentials and Secret Passing

The installer must configure PostgreSQL with a generated password for the `adsmartpos`
database user. The flow is:

1. **Generation** — `ad-smartpos.iss` calls a Pascal Script function during
   `[Code]` section execution that generates a random 24-character alphanumeric
   password at install time:

   ```pascal
   function GeneratePassword(Len: Integer): String;
   ```

2. **PostgreSQL init** — The Inno Setup `[Run]` section invokes
   `install-service.ps1 -DbPassword {generated}` which calls `psql` to create the
   role and database:

   ```sql
   CREATE ROLE adsmartpos LOGIN PASSWORD '<generated>';
   CREATE DATABASE adsmartpos OWNER adsmartpos;
   ```

3. **Config file** — The password is written to
   `C:\ProgramData\AD-SmartPOS\config\app-config.json` with ACL restricted to
   `SYSTEM` and `Administrators` only (set via `icacls` in the install script).

4. **Backend reads config** — The Spring Boot backend reads
   `app-config.json` at startup via `AppConfigLoader` and injects the JDBC URL
   and credentials into `DataSource` without ever touching `application.properties`
   on disk.

5. **Electron reads config** — `electron\src\config.js` reads the same JSON file
   (Node `fs.readFileSync`) and stores credentials only in memory for the lifetime
   of the process.

**No credentials are ever stored in the installer binary, in source control, or
in plain-text environment variables.**

For CI/CD builds the signing certificate password is passed via the
`CODESIGN_PASSWORD` environment variable (see [Environment Variables](#environment-variables)).

---

## Downloading Third-Party Resources

### PostgreSQL 15 Installer (EDB)

The EnterpriseDB installer cannot be automated because the download page requires
a form submission.

1. Go to: https://www.enterprisedb.com/downloads/postgres-postgresql-downloads
2. Select **Version 15.x**, Platform **Windows x86-64**.
3. Download the file (named `postgresql-15.x-windows-x64.exe`).
4. Save it to:

   ```
   installer\resources\postgresql-installer\postgresql-15-installer.exe
   ```

The Inno Setup script references this exact path. The filename must remain
`postgresql-15-installer.exe` (version-independent name) because the `.iss` script
uses a fixed `Source:` directive.

### Bundled JRE — BellSoft Liberica

`download-resources.ps1` downloads Liberica JRE 21 automatically. If you need to
do it manually:

1. Go to: https://bell-sw.com/pages/downloads/#jre-17-lts (select JRE 21, Windows, x86 64-bit, ZIP)
2. Direct URL pattern:
   ```
   https://download.bell-sw.com/java/21.0.3+12/bellsoft-jre21.0.3+12-windows-amd64.zip
   ```
3. Extract the ZIP so that `java.exe` is at:
   ```
   installer\resources\jre\bin\java.exe
   ```
   (The ZIP contains a top-level `jre-21.x.x` folder; move its contents up one level.)

### WinSW (Windows Service Wrapper)

`download-resources.ps1` downloads WinSW automatically. Manual download:

1. Go to: https://github.com/winsw/winsw/releases
2. Download `WinSW-x64.exe` from the latest stable v3.x release.
3. Save as:
   ```
   installer\resources\winsw\winsw.exe
   ```

WinSW is used to register the Spring Boot JAR as a Windows service named
`AD-SmartPOS-Backend`. Its XML configuration is generated by `install-service.ps1`
and written to `C:\Program Files\AD-SmartPOS\service\ad-smartpos-svc.xml`.

---

## Code Signing

Release installers must be Authenticode-signed or Windows SmartScreen will block
the download and show an "unknown publisher" warning.

### Certificate requirements

- An **Extended Validation (EV) code signing certificate** is strongly recommended.
  Standard OV certificates now show SmartScreen warnings until reputation is built.
- Issued to the legal entity name that should appear in UAC prompts.
- Stored as a `.pfx` / `.p12` file (PKCS#12), password-protected.

### Signing procedure

`build\sign-installer.ps1` wraps `signtool.exe` from the Windows SDK:

```powershell
.\sign-installer.ps1 `
    -InstallerPath ..\output\AD-SmartPOS-Setup-1.0.0.exe `
    -CertPath C:\certs\adsmartpos-ev.pfx `
    -CertPassword $env:CODESIGN_PASSWORD `
    -TimestampUrl "http://timestamp.digicert.com"
```

The script runs:

```
signtool sign
    /fd SHA256
    /td SHA256
    /tr <TimestampUrl>
    /f  <CertPath>
    /p  <CertPassword>
    <InstallerPath>
```

Then verifies with:

```
signtool verify /pa /v <InstallerPath>
```

### CI/CD signing

In GitHub Actions / Azure Pipelines, store the `.pfx` as a base64-encoded secret,
decode it to a temp file, and pass the password via `CODESIGN_PASSWORD`. Never
commit the `.pfx` to the repository.

---

## How the Update Server Works

The update system uses a simple static-JSON endpoint. No server-side logic is
required beyond hosting a file.

### Endpoint

```
GET https://updates.adsmartpos.com/api/v1/latest
```

### Response schema

```json
{
  "version": "1.1.0",
  "releaseDate": "2024-06-01",
  "releaseNotes": "Bug fixes and performance improvements.",
  "mandatory": false,
  "windows": {
    "x64": {
      "url": "https://updates.adsmartpos.com/releases/AD-SmartPOS-Setup-1.1.0.exe",
      "sha256": "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
      "size": 125000000
    }
  }
}
```

### Client behaviour

| Client | File | Check interval |
|---|---|---|
| Electron app | `electron\src\updater.js` | 30 s after start, then every 6 h |
| Scheduled task (headless) | `scripts\check-update.ps1` | Configured by installer (daily at 03:00) |

Both clients:
1. Compare `version` in the manifest against the installed version (semver).
2. Download the installer to `%TEMP%\ad-smartpos-updates\` if newer.
3. Verify SHA-256 before offering to install.
4. Launch with `/VERYSILENT /NORESTART /CLOSEAPPLICATIONS`.

### Hosting the update server (placeholder)

Currently the update URL is a placeholder. To implement:

- **Option A (simplest):** Host `latest.json` as a static file on S3, Azure Blob,
  or any CDN. Update it manually after each release. Set appropriate `Cache-Control`
  headers (e.g. `max-age=3600`) to avoid stale responses.
- **Option B:** A minimal API (Node/Express, Azure Function, etc.) that reads from
  a release database and returns the schema above.

---

## Environment Variables

| Variable | Required | Description |
|---|---|---|
| `CODESIGN_PASSWORD` | Release only | Password for the `.pfx` code signing certificate |
| `UPDATE_SERVER_URL` | Override only | Override the default update check URL (useful for staging) |
| `ADSMARTPOS_BUILD_VERSION` | CI only | Overrides version read from `package.json` |
| `JAVA_HOME` | Build | Path to JDK 21 (Maven uses this) |
| `INNO_SETUP_DIR` | Optional | Path to Inno Setup 6 if not on `PATH` |

Set these in your CI pipeline secrets / variable groups. Do not set them in
`.env` files committed to the repository.

---

## Troubleshooting

### `iscc` not found

Add Inno Setup to `PATH`, or set the `INNO_SETUP_DIR` environment variable:

```powershell
$env:PATH += ";C:\Program Files (x86)\Inno Setup 6"
```

### Maven build fails — `JAVA_HOME` not set

```powershell
$env:JAVA_HOME = "C:\Program Files\Eclipse Adoptium\jdk-21.0.3.9-hotspot"
```

### PostgreSQL installer missing

Follow the manual download steps in
[Downloading Third-Party Resources](#downloading-third-party-resources).
The EDB installer cannot be automated.

### Electron `npm run package` fails on ASAR

Ensure Node.js 20+ is active and `electron-builder` is listed in `devDependencies`.
Run `npm ci` (not `npm install`) to use the lockfile exactly.

### Installer shows SmartScreen warning

The binary is either unsigned or signed with an OV certificate that has not yet
built SmartScreen reputation. Use an EV certificate, or submit the binary to
Microsoft's malware portal for manual reputation seeding.

### Backend service fails to start after install

1. Check `C:\ProgramData\AD-SmartPOS\Logs\backend.log` and
   `C:\ProgramData\AD-SmartPOS\Logs\service.log`.
2. Verify PostgreSQL service is running:
   ```powershell
   Get-Service postgresql*
   ```
3. Verify the bundled JRE is present:
   ```
   C:\Program Files\AD-SmartPOS\jre\bin\java.exe -version
   ```
4. Re-run the service installer manually:
   ```powershell
   powershell -File "C:\Program Files\AD-SmartPOS\scripts\install-service.ps1" -Reinstall
   ```

### Auto-update silently fails

Check `C:\ProgramData\AD-SmartPOS\Logs\updater.log` for detailed diagnostics.
Common causes:

- Network proxy blocking `updates.adsmartpos.com` — configure proxy in system settings.
- Antivirus quarantining the downloaded installer — add the update temp dir to AV exclusions.
- Checksum mismatch — CDN may have served a partial file; retry or download manually.

### `check-update.ps1` exits with code 1

The script logs to `C:\ProgramData\AD-SmartPOS\Logs\update.log`. Exit codes:

| Code | Meaning |
|---|---|
| 0 | Already up to date, or update applied (with `-AutoApply`) |
| 1 | Error (network failure, checksum mismatch, etc.) |
| 2 | Update downloaded and pending — not yet applied |
