# AD SmartPOS — Release & Update Guide

## Repository Overview

| Repo | URL | Contains |
|------|-----|---------|
| Backend | https://github.com/AnushkaDissanayake/point-of-sales-backend-v2 | Spring Boot API |
| Frontend | https://github.com/AnushkaDissanayake/point-of-sales-system-frontend-v2 | React + Mobile |
| Installer | https://github.com/AnushkaDissanayake/ad-smartpos-installer | PowerShell scripts, Electron, Inno Setup |
| License Tool | https://github.com/AnushkaDissanayake/pos-license-tool | Java Swing license signer |

---

## One-Time Setup (do this once)

### 1. Connect installer repo to GitHub

```powershell
cd C:\Other\installer
git remote add origin https://github.com/AnushkaDissanayake/ad-smartpos-installer.git
git push -u origin master
```

### 2. Push existing repos

```powershell
# Backend
git -C "C:\Other\point-of-sales-system-backend" push

# Frontend
git -C "C:\Other\point-of-sales-system-frontend-v2" push

# License tool
git -C "C:\Other\pos-license-tool" push
```

### 3. Download build resources (one-time)

```powershell
cd C:\Other\installer\build
.\download-resources.ps1
```

Then manually download PostgreSQL 15 installer from:
https://www.enterprisedb.com/downloads/postgres-postgresql-downloads

Save as:
```
C:\Other\installer\resources\postgresql-installer\postgresql-15-installer.exe
```

### 4. Install Inno Setup 6 (one-time)

Already installed at `C:\InnoSetup6`. If reinstalling:
https://jrsoftware.org/isinfo.php

---

## How Auto-Update Works

```
You push a GitHub Release with the new .exe
        ↓
Customer's Electron app checks GitHub API every 6 hours
        ↓
"Update Available" popup appears on customer's screen
        ↓
Customer clicks "Update Now"
        ↓
New installer downloads and runs silently in background
        ↓
Windows service restarts with new version automatically
```

---

## Full Release Process (every release)

### Step 1 — Make your code changes

Edit backend, frontend, installer scripts, or Electron app as needed.

---

### Step 2 — Commit and push all changed repos

**Backend changes:**
```powershell
git -C "C:\Other\point-of-sales-system-backend" add -A
git -C "C:\Other\point-of-sales-system-backend" commit -m "Describe what changed"
git -C "C:\Other\point-of-sales-system-backend" push
```

**Frontend changes:**
```powershell
git -C "C:\Other\point-of-sales-system-frontend-v2" add -A
git -C "C:\Other\point-of-sales-system-frontend-v2" commit -m "Describe what changed"
git -C "C:\Other\point-of-sales-system-frontend-v2" push
```

**Installer changes:**
```powershell
git -C "C:\Other\installer" add -A
git -C "C:\Other\installer" commit -m "Describe what changed"
git -C "C:\Other\installer" push
```

---

### Step 3 — Build the installer

```powershell
# Stop the backend service first — frees pos.jar for Maven to rebuild
Stop-Service "AD-SmartPOS-Backend" -ErrorAction SilentlyContinue

cd C:\Other\installer\build

# Full build (all steps: Maven + npm + Electron + Inno Setup)
.\build.ps1 -Version 1.2.0 -PackageType Electron
```

Output files created at:
```
C:\Other\installer\dist\AD-SmartPOS-Setup-1.2.0.exe
C:\Other\installer\dist\AD-SmartPOS-Setup-1.2.0.exe.sha256
```

#### Skip flags for faster incremental builds

| Scenario | Command |
|----------|---------|
| Only scripts/config changed | `.\build.ps1 -Version 1.2.0 -PackageType Electron -SkipBackend -SkipFrontend -SkipDesktop` |
| Only frontend changed | `.\build.ps1 -Version 1.2.0 -PackageType Electron -SkipBackend` |
| Only backend changed | `.\build.ps1 -Version 1.2.0 -PackageType Electron -SkipFrontend -SkipDesktop` |

---

### Step 4 — Test the installer

Before releasing to any customer, always test:

1. Uninstall any existing POS installation (see Uninstall section below)
2. Run `AD-SmartPOS-Setup-1.2.0.exe` as Administrator
3. Verify all 5 installation steps complete without errors
4. Open the app, log in, confirm the new feature or fix works
5. Check the log for errors:

```powershell
Get-Content "C:\ProgramData\AD-SmartPOS\Logs\install.log" -Tail 30
Get-Content "C:\ProgramData\AD-SmartPOS\Logs\backend.log" -Tail 30
```

---

### Step 5 — Create a GitHub Release

```powershell
cd C:\Other\installer

# Create and push the version tag
git tag v1.2.0
git push origin v1.2.0
```

Then go to:
**https://github.com/AnushkaDissanayake/ad-smartpos-installer/releases/new**

Fill in:

| Field | Value |
|-------|-------|
| Tag | `v1.2.0` |
| Title | `AD SmartPOS v1.2.0` |
| Description | What changed (customers see this in the update popup) |

Example description:
```
## What's new in v1.2.0

- Added daily sales report export
- Fixed barcode scanner disconnect issue
- Improved startup time

## Installation
Run as Administrator and follow the setup wizard.
```

**Attach these two files:**
- `C:\Other\installer\dist\AD-SmartPOS-Setup-1.2.0.exe`
- `C:\Other\installer\dist\AD-SmartPOS-Setup-1.2.0.exe.sha256`

Click **Publish release**.

---

### Step 6 — Customer receives the update

Within 6 hours (or on next app launch) the customer sees:

```
┌─────────────────────────────────────────┐
│  Update Available                        │
│                                          │
│  AD SmartPOS 1.2.0 is available.        │
│                                          │
│  What's new:                             │
│  - Added daily sales report export       │
│  - Fixed barcode scanner issue           │
│                                          │
│  [Update Now]          [Later]           │
└─────────────────────────────────────────┘
```

**Update Now** — downloads and installs silently, service restarts automatically.  
**Later** — reminded again in 6 hours.

---

## Version Numbering

Use `MAJOR.MINOR.PATCH` format:

| Change type | Example | Version bump |
|-------------|---------|-------------|
| Bug fix | Fixed price calculation error | `1.0.0` → `1.0.1` |
| New feature | Added customer loyalty points | `1.0.1` → `1.1.0` |
| Major change | Database restructure, breaking change | `1.1.0` → `2.0.0` |

---

## Release Checklist

```
□ 1. Make and test code changes locally
□ 2. Commit and push all changed repos
□ 3. Run: .\build.ps1 -Version X.X.X -PackageType Electron
□ 4. Test installer on a clean machine or VM
□ 5. git tag vX.X.X && git push origin vX.X.X
□ 6. Go to GitHub Releases → Draft new release
□ 7. Upload AD-SmartPOS-Setup-X.X.X.exe and .sha256
□ 8. Write release notes describing what changed
□ 9. Click Publish release
□ 10. Done — customers auto-update within 6 hours
```

---

## Manual Update (no internet / no Electron)

If a customer cannot use auto-update, send them the `.exe` directly. They run it manually — all data is preserved.

---

## Uninstalling (for testing / clean install)

Run in elevated PowerShell:

```powershell
# Stop and remove service
Stop-Service "AD-SmartPOS-Backend" -Force -ErrorAction SilentlyContinue
sc.exe delete "AD-SmartPOS-Backend"

# Remove firewall rules
Remove-NetFirewallRule -DisplayName "AD SmartPOS Backend" -ErrorAction SilentlyContinue
Remove-NetFirewallRule -DisplayName "AD SmartPOS DB Local" -ErrorAction SilentlyContinue
Remove-NetFirewallRule -DisplayName "AD SmartPOS Barcode Relay" -ErrorAction SilentlyContinue

# Remove scheduled task
Unregister-ScheduledTask -TaskName "AD-SmartPOS Daily Backup" -Confirm:$false -ErrorAction SilentlyContinue

# Remove program files and data
Remove-Item "C:\Program Files\AD-SmartPOS" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "C:\ProgramData\AD-SmartPOS" -Recurse -Force -ErrorAction SilentlyContinue

# Remove registry
Remove-Item "HKLM:\SOFTWARE\AD-SmartPOS" -Recurse -Force -ErrorAction SilentlyContinue
```

If PostgreSQL was installed by the POS:
```powershell
Stop-Service "postgresql-x64-15" -Force -ErrorAction SilentlyContinue
Remove-Item "C:\Program Files\AD-SmartPOS\PostgreSQL" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "C:\ProgramData\AD-SmartPOS\PostgreSQL" -Recurse -Force -ErrorAction SilentlyContinue
```

---

## Checking Update Status on Customer Machine

```powershell
# Check current installed version
Get-Content "C:\ProgramData\AD-SmartPOS\config\app-config.json" | ConvertFrom-Json | Select installedVersion

# Manually trigger update check
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\check-update.ps1"

# View update log
Get-Content "C:\ProgramData\AD-SmartPOS\Logs\update.log" -Tail 20
```

---

## Backup and Restore

```powershell
# Manual backup now
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\backup.ps1" -Action Backup

# List available backups
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\backup.ps1" -Action List

# Restore from a backup
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\backup.ps1" -Action Restore -BackupFile "C:\ProgramData\AD-SmartPOS\Backups\POS-Backup-20260616-020000.dump"
```

Automatic backups run daily at 2:00 AM. If the PC was off, backup runs on next startup.
Backups are kept for 30 days at: `C:\ProgramData\AD-SmartPOS\Backups\`

---

## Credentials Location

All credentials generated during installation are saved at:
```
C:\ProgramData\AD-SmartPOS\config\credentials-report.html
```
Open in browser. Contains database password, postgres password, JWT secret.

Also emailed to `anushka.dmam@gmail.com` when the first shop registers.

---

## Ports Used

| Service | Port |
|---------|------|
| Spring Boot backend API | 27182 |
| Barcode relay (WebSocket) | 27183 |
| PostgreSQL | 5432 |

LAN access URL: `http://<local-ip>:27182`
