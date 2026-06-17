# AD-SmartPOS Build Commands

## Architecture Summary

```
Frontend (React/Vite)
    ↓ npm run build → dist/
    ↓ copied into Spring Boot static/
Backend (Spring Boot)
    ↓ mvn package → pos.jar  (includes frontend static files)
    ↓ serves frontend at http://localhost:27182/
    ↓ serves API at http://localhost:27182/api/v1/
Desktop Wrapper — SERVER (Electron or Tauri)
    ↓ opens window → loads http://localhost:27182
    ↓ handles tray, health monitoring, service restart
Desktop Wrapper — CLIENT (Tauri only, lightweight)
    ↓ first run: enter server IP once
    ↓ subsequent runs: opens server URL directly
Installer — Server (Inno Setup)
    ↓ bundles pos.jar + desktop app + PostgreSQL + Node.js + scripts
    ↓ AD-SmartPOS-Setup-{version}.exe        (~490MB Electron / ~50MB Tauri)
Installer — Client (Inno Setup)
    ↓ bundles only the Tauri client exe + WebView2 check
    ↓ AD-SmartPOS-Client-Setup-{version}.exe (~15MB)
```

**Important:** Frontend must build BEFORE backend — the build script handles this automatically.

---

## Two Installers

| | Server Installer | Client Installer |
|--|--|--|
| File | `AD-SmartPOS-Setup-{ver}.exe` | `AD-SmartPOS-Client-Setup-{ver}.exe` |
| Size | ~490MB (Electron) / ~50MB (Tauri) | ~15MB |
| Installs on | Main server PC | Cashier/staff PCs |
| Includes | Spring Boot, PostgreSQL, JRE, scripts | Tauri exe only |
| First run | Full 5-step setup wizard | Enter server IP once |
| Admin required | Yes | No |
| Updates | Full reinstall or auto-update | Reinstall (small/fast) |

---

## First-Time Setup (run once on your dev machine)

### 1. Download build resources

```powershell
cd C:\Other\installer\build
.\download-resources.ps1
```

Downloads: WinSW, Liberica JRE 21. Node.js LTS is auto-downloaded during the first build.

### 2. Place PostgreSQL 15 installer manually

Download from: https://www.enterprisedb.com/downloads/postgres-postgresql-downloads

Save as:
```
C:\Other\installer\resources\postgresql-installer\postgresql-15-installer.exe
```

### 3. Inno Setup 6 (already installed at `C:\InnoSetup6`)

If reinstalling: https://jrsoftware.org/isinfo.php

### 4. For Tauri builds only (one-time, in order)

**Step 1 — Install Rust:**
```powershell
winget install Rustlang.Rustup
```
> After this completes, **close PowerShell and open a new one** so `cargo` is in PATH.

**Step 2 — Install Visual Studio Build Tools** (Rust requires a C++ linker on Windows):
```powershell
winget install Microsoft.VisualStudio.2022.BuildTools --override "--quiet --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
```
> This takes ~5-10 minutes. Wait for it to fully complete.

**Step 3 — Install Tauri CLI:**
```powershell
cargo install tauri-cli --locked
```
> First run compiles from source — takes ~3-5 minutes.

**Step 4 — Fix HTTP/2 network issues** (if cargo fails with curl/HTTP2 error):
```powershell
$cargoConfigDir = "$env:USERPROFILE\.cargo"
if (-not (Test-Path $cargoConfigDir)) { New-Item -ItemType Directory $cargoConfigDir -Force }
Add-Content "$cargoConfigDir\config.toml" "`n[http]`nmultiplexing = false`n"
```

**Verify everything is ready:**
```powershell
cargo --version       # should print: cargo 1.xx.x
cargo tauri --version # should print: tauri-cli x.x.x
```

---

## Build Commands

### Server installer

```powershell
# Stop backend service first (frees pos.jar for Maven)
Stop-Service "AD-SmartPOS-Backend" -ErrorAction SilentlyContinue

cd C:\Other\installer\build

# Full build — prompts for Electron or Tauri
.\build.ps1 -Version 1.2.3

# Electron explicitly
.\build.ps1 -Version 1.2.3 -PackageType Electron

# Tauri explicitly
.\build.ps1 -Version 1.2.3 -PackageType Tauri
```

### Client installer (Tauri only, ~15MB)

```powershell
cd C:\Other\installer\build

# Client only (no server build — fast)
.\build.ps1 -Version 1.2.3 -BuildClient

# Both server + client in one run
.\build.ps1 -Version 1.2.3 -PackageType Electron -BuildClient
.\build.ps1 -Version 1.2.3 -PackageType Tauri -BuildClient
```

> **Note:** Client build requires Rust installed (same as Tauri server build).
> First client build takes ~3-5 minutes. Subsequent builds are fast (Rust caches compiled crates).

---

## Output Files

```
C:\Other\installer\dist\
├── AD-SmartPOS-Setup-{version}.exe          ← server installer
├── AD-SmartPOS-Setup-{version}.exe.sha256
├── AD-SmartPOS-Client-Setup-{version}.exe   ← client installer (with -BuildClient)
└── AD-SmartPOS-Client-Setup-{version}.exe.sha256
```

---

## Skip Flags (Incremental Builds)

Use these to skip steps that haven't changed — saves significant build time.

| Scenario | Command |
|----------|---------|
| Only installer scripts / `.iss` changed | `-SkipBackend -SkipFrontend -SkipDesktop` |
| Only Electron/Tauri wrapper changed | `-SkipBackend -SkipFrontend` |
| Only frontend changed | `-SkipBackend` |
| Only backend Java changed | `-SkipFrontend -SkipDesktop` |
| Stage files only, no EXE | `-SkipInno` |
| Client only (skips all server steps) | `-BuildClient` (no `-PackageType`) |

Examples:
```powershell
# Fastest — only recompile installer (scripts/iss changed)
.\build.ps1 -Version 1.2.3 -PackageType Electron -SkipBackend -SkipFrontend -SkipDesktop

# After manual JAR copy
Copy-Item "..\..\point-of-sales-system-backend\target\pos.jar" "output\backend\pos.jar"
.\build.ps1 -Version 1.2.3 -PackageType Electron -SkipBackend -SkipFrontend -SkipDesktop
```

`-SkipElectron` is a legacy alias for `-SkipDesktop`.

---

## Releasing a New Version

```powershell
Stop-Service "AD-SmartPOS-Backend" -ErrorAction SilentlyContinue
cd C:\Other\installer\build
.\build.ps1 -Version 1.3.0 -PackageType Electron -BuildClient
```

Then create a GitHub Release — see `RELEASE-GUIDE.md` for full steps.

---

## Electron vs Tauri (Server App)

| | Electron | Tauri |
|--|----------|-------|
| Installer size | ~490 MB | ~50 MB |
| RAM usage | ~300-400 MB | ~30-80 MB |
| Window engine | Bundled Chromium | OS WebView (Edge on Windows) |
| Extra tooling | None | Rust + Tauri CLI |
| Frontend code | No changes needed | No changes needed |
| IPC bridge | `window.electronAPI` | `window.__TAURI__` (auto-detected) |
| Status | **Ready** | **Ready** |

Both load the app from `http://localhost:27182` — same frontend, same API.

---

## Client App Details

The client app (`src-tauri-client/`) is a **separate minimal Tauri app**:
- No backend, no JAR, no PostgreSQL, no JRE
- First launch: shows IP entry screen → user enters server PC's IP (e.g. `192.168.1.10`)
- Saves IP to `C:\ProgramData\AD-SmartPOS-Client\config.json`
- Every subsequent launch: opens server URL directly — no IP entry needed
- Tray menu: **Change Server** to update IP if server moves to a different machine
- Requires WebView2 (Edge) — pre-installed on Windows 10/11, bootstrapper included for older systems

---

## How Frontend Serving Works

The React app is **bundled inside `pos.jar`** and served by Spring Boot:

```
Browser/Electron/Tauri → http://localhost:27182/        → index.html (React app)
                       → http://localhost:27182/assets/  → JS/CSS files
                       → http://localhost:27182/api/v1/  → API controllers
                       → http://localhost:27182/login    → index.html (SPA fallback)
```

**LAN access:** Any device opens `http://192.168.x.x:27182` — gets the full POS app.

---

## Services Installed

| Service | Name | Port | Purpose |
|---------|------|------|---------|
| Spring Boot backend | `AD-SmartPOS-Backend` | 27182 | API + serves frontend |
| Barcode relay | `AD-SmartPOS-Relay` | 27183 | WebSocket relay for mobile scanner |

Both services start automatically with Windows and restart on failure.

---

## Ports Used

| Service | Port |
|---------|------|
| Backend API + Frontend | 27182 |
| Barcode relay (WebSocket) | 27183 |
| PostgreSQL | 5432 |

---

## Prerequisites Summary

| Tool | Required for | Notes |
|------|-------------|-------|
| JDK 21 | Backend build | https://bell-sw.com/pages/downloads/ |
| Maven 3.8+ | Backend build | https://maven.apache.org/download.cgi |
| Node.js 20+ | Frontend + Electron build | https://nodejs.org |
| Inno Setup 6 | Compile installer EXE | `C:\InnoSetup6\ISCC.exe` |
| Rust + cargo | Tauri server + client builds | `winget install Rustlang.Rustup` |
| Tauri CLI | Tauri server + client builds | `cargo install tauri-cli --locked` |
| VS Build Tools | Tauri server + client builds | `winget install Microsoft.VisualStudio.2022.BuildTools` |

Node.js LTS (portable, for barcode relay service) is **auto-downloaded** by `build.ps1`.

---

## Troubleshooting Common Build Errors

| Error | Cause | Fix |
|-------|-------|-----|
| `Failed to delete target/pos.jar` | Backend service has JAR locked | `Stop-Service "AD-SmartPOS-Backend"` first |
| `readObjectStart: expect { found ﻿` | UTF-8 BOM in `package.json` | `git checkout installer/electron/package.json` |
| `winCodeSign symlink errors` | Darwin symlinks blocked on Windows | Harmless — build continues |
| `ISCC.exe not found` | Inno Setup not at `C:\InnoSetup6` | Install Inno Setup 6 |
| `Rust/Cargo not found` | Rust not installed | `winget install Rustlang.Rustup` then reopen PowerShell |
| `link.exe not found` | VS Build Tools missing C++ workload | Install VS Build Tools with VCTools workload |
| `curl failed: HTTP2 framing layer` | Network/curl HTTP2 issue | Set `[http] multiplexing = false` in `~\.cargo\config.toml` |
| `image must be at least 256x256` | Small icon in `electron/assets/icon.ico` | Regenerate from `pos.png` |
| `duplicate key` in `Cargo.toml` | Duplicate `features` field | Remove duplicate, keep one `features = [...]` |
| `can't find library` in `Cargo.toml` | `[lib]` without `src/lib.rs` | Remove `[lib]` section from `Cargo.toml` |

---

## Key File Locations

| What | Location |
|------|----------|
| Build script | `C:\Other\installer\build\build.ps1` |
| Server Inno Setup script | `C:\Other\installer\inno\AD-SmartPOS-Setup.iss` |
| Client Inno Setup script | `C:\Other\installer\inno\AD-SmartPOS-Client-Setup.iss` |
| Electron main | `C:\Other\installer\electron\src\main.js` |
| Tauri server main | `C:\Other\point-of-sales-system-frontend-v2\src-tauri\src\main.rs` |
| Tauri client main | `C:\Other\point-of-sales-system-frontend-v2\src-tauri-client\src\main.rs` |
| PowerShell install scripts | `C:\Other\installer\scripts\` |
| Build output (server) | `C:\Other\installer\build\output\` |
| Build output (client) | `C:\Other\installer\build\output-client\` |
| Final EXEs | `C:\Other\installer\dist\` |
| Backend source | `C:\Other\point-of-sales-system-backend\` |
| Frontend source | `C:\Other\point-of-sales-system-frontend-v2\` |
| application.properties (installed) | `C:\ProgramData\AD-SmartPOS\config\application.properties` |
| Client config (installed) | `C:\ProgramData\AD-SmartPOS-Client\config.json` |
| Install logs | `C:\ProgramData\AD-SmartPOS\Logs\install.log` |
| Backend logs | `C:\ProgramData\AD-SmartPOS\Logs\backend.log` |
| Credentials report | `C:\ProgramData\AD-SmartPOS\config\credentials-report.html` |
