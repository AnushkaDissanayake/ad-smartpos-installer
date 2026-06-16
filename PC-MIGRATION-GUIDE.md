# AD SmartPOS — PC Migration Guide

Moving AD SmartPOS from one PC to another.

---

## Overview

```
Old PC  →  Backup database  →  Copy files  →  New PC  →  Install  →  Restore  →  Done
```

Total time: approximately 30-60 minutes depending on database size.

---

## Step 1 — On the OLD PC: Take a fresh backup

Open PowerShell as Administrator:

```powershell
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\backup.ps1" -Action Backup
```

This creates a file like:
```
C:\ProgramData\AD-SmartPOS\Backups\POS-Backup-20260616-143000.dump
```

---

## Step 2 — On the OLD PC: Collect files to copy

Copy these to a USB drive or shared folder:

| What | Location |
|------|----------|
| Latest backup file | `C:\ProgramData\AD-SmartPOS\Backups\POS-Backup-YYYYMMDD-HHmmss.dump` |
| Credentials report | `C:\ProgramData\AD-SmartPOS\config\credentials-report.html` |
| App config | `C:\ProgramData\AD-SmartPOS\config\app-config.json` |
| DB credentials | `C:\ProgramData\AD-SmartPOS\config\db-credentials.json` |
| application.properties | `C:\ProgramData\AD-SmartPOS\config\application.properties` |
| Installer EXE | The latest `AD-SmartPOS-Setup-X.X.X.exe` |

**Quickest way — copy the entire config folder:**
```powershell
Copy-Item "C:\ProgramData\AD-SmartPOS" "E:\AD-SmartPOS-Migration" -Recurse
```
Replace `E:\` with your USB drive letter.

---

## Step 3 — On the NEW PC: Install AD SmartPOS

1. Copy the installer EXE to the new PC
2. Right-click → **Run as Administrator**
3. Complete the full installation (all 5 steps)
4. Wait for it to finish — a new database with empty data will be created

---

## Step 4 — On the NEW PC: Restore the database from backup

Open PowerShell as Administrator:

```powershell
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\backup.ps1" `
  -Action Restore `
  -BackupFile "E:\AD-SmartPOS-Migration\Backups\POS-Backup-20260616-143000.dump"
```

Replace the path with your actual backup file location.

This will:
- Stop the backend service
- Drop the empty newly-created database
- Restore all your data from the backup
- Restart the backend service

---

## Step 5 — On the NEW PC: Fix credentials mismatch

The new PC generated new random passwords during installation, but the backup contains data that was using the OLD passwords. The `application.properties` needs to point to the new credentials.

The restore script handles this automatically — it uses the credentials that were generated during installation on the new PC, so no manual fix is needed.

**Verify it works:**
```powershell
# Check backend is running
Get-Service "AD-SmartPOS-Backend"

# Check backend log for errors
Get-Content "C:\ProgramData\AD-SmartPOS\Logs\backend.log" -Tail 30
```

Open the app and log in. All your data should be there.

---

## Step 6 — On the OLD PC: Uninstall (optional)

Once confirmed working on the new PC:

```powershell
# Or use Windows Settings → Apps → AD SmartPOS → Uninstall
```

---

## Important Notes

### License / subscription

The license token is **machine-bound** — it is tied to the Windows Machine GUID of the old PC.

On the new PC you will need to request a new license activation:
1. Log in on the new PC
2. Go to Settings → Subscription
3. Request activation
4. You (the app owner) will receive an email — issue a new license token

### Network URL changes

The new PC will have a different LAN IP address. Update any devices (phones, tablets) that connect to the POS:

```powershell
# Find the new PC's IP
Get-Content "C:\ProgramData\AD-SmartPOS\config\app-config.json" | ConvertFrom-Json | Select localIp, localNetworkUrl
```

Update the IP in the mobile app settings on all connected phones/tablets.

### All historical backups

If you want all historical backups on the new PC too, copy the entire Backups folder:
```
E:\AD-SmartPOS-Migration\Backups\  →  C:\ProgramData\AD-SmartPOS\Backups\
```

---

## Quick Reference Checklist

```
OLD PC
  □ Run fresh backup
  □ Copy Backups\ folder to USB
  □ Copy config\ folder to USB
  □ Note down the LAN IP of new PC for mobile devices

NEW PC
  □ Run AD-SmartPOS-Setup-X.X.X.exe as Administrator
  □ Wait for all 5 steps to complete
  □ Run restore script with backup file from USB
  □ Verify backend log has no errors
  □ Open app and confirm data is present
  □ Request new license activation
  □ Update IP on all mobile devices / tablets

OLD PC (after confirming new PC works)
  □ Uninstall AD SmartPOS
```

---

## Troubleshooting

**Backend fails to start after restore:**
```powershell
Get-Content "C:\ProgramData\AD-SmartPOS\Logs\backend.log" -Tail 50
```
Most common cause: database connection issue. Check `application.properties`:
```powershell
Get-Content "C:\ProgramData\AD-SmartPOS\config\application.properties"
```

**Restore fails with "database in use" error:**
```powershell
# Stop the service first, then restore
Stop-Service "AD-SmartPOS-Backend" -Force
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\backup.ps1" `
  -Action Restore -BackupFile "E:\...\POS-Backup-....dump"
```

**Cannot find backup file:**
```powershell
# List all available backups
powershell -ExecutionPolicy Bypass -File "C:\Program Files\AD-SmartPOS\scripts\backup.ps1" -Action List
```
