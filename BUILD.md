# AD-SmartPOS Build Commands

## Full Build (from scratch)

```powershell
cd C:\Other\installer\build
.\build.ps1 -Version 1.0.0
```

The script will prompt you to choose the desktop packaging type:

```
  Select desktop packaging type:
    [1] Electron  -- larger (~500 MB installer), no extra tooling needed
    [2] Tauri     -- lightweight (~150 MB installer), requires Rust + Tauri CLI

  Enter choice (1 or 2):
```

Or skip the prompt by passing `-PackageType` directly:

```powershell
.\build.ps1 -Version 1.0.0 -PackageType Electron
.\build.ps1 -Version 1.0.0 -PackageType Tauri
```

Runs all steps: Maven → npm → Desktop packaging → Stage resources → Inno Setup → EXE.

---

## Output

```
C:\Other\installer\dist\AD-SmartPOS-Setup-{version}.exe
C:\Other\installer\dist\AD-SmartPOS-Setup-{version}.exe.sha256
```

---

## Releasing a New Version

```powershell
.\build.ps1 -Version 1.1.0 -PackageType Electron
```

---

## Skip Flags (Incremental Builds)

| Command | When to use |
|---------|-------------|
| `.\build.ps1 -Version 1.0.0 -PackageType Electron -SkipBackend` | Only frontend/Electron changed |
| `.\build.ps1 -Version 1.0.0 -PackageType Electron -SkipBackend -SkipFrontend` | Only Electron or scripts changed |
| `.\build.ps1 -Version 1.0.0 -PackageType Electron -SkipBackend -SkipFrontend -SkipDesktop` | Only .iss script or PS scripts changed (fastest) |
| `.\build.ps1 -Version 1.0.0 -SkipInno` | Stage files only, no EXE output |

`-SkipElectron` still works as a legacy alias for `-SkipDesktop`.

---

## If the Backend Service is Running

Stop it first or Maven cannot delete the locked JAR:

```powershell
Stop-Service "AD-SmartPOS-Backend" -ErrorAction SilentlyContinue
.\build.ps1 -Version 1.0.0 -PackageType Electron
```

---

## Electron vs Tauri Comparison

| | Electron | Tauri |
|-|----------|-------|
| Installer size | ~500 MB | ~150 MB |
| RAM usage | ~400-500 MB | ~50-100 MB |
| Extra tooling | None (Node.js only) | Rust + Tauri CLI |
| Frontend code | No changes | No changes |
| IPC bridge | `window.electronAPI` | `window.__TAURI__` |
| Current status | **Working** | Needs `src-tauri/` setup |

---

## Tauri Prerequisites (first time only)

```powershell
# 1. Install Rust
winget install Rustlang.Rustup
# OR download from https://rustup.rs

# 2. Install Tauri CLI
cargo install tauri-cli --locked

# 3. Install required Visual Studio Build Tools (if not already installed)
winget install Microsoft.VisualStudio.2022.BuildTools
```

Then add `src-tauri/` folder to the frontend directory (see ARCHITECTURE.md).

After that, the build command is the same:

```powershell
.\build.ps1 -Version 1.0.0 -PackageType Tauri
```

---

## First-Time Setup

Run once before the first build to download WinSW and Liberica JRE 21:

```powershell
cd C:\Other\installer\build
.\download-resources.ps1
```

Then manually place the PostgreSQL 15 installer:
```
C:\Other\installer\resources\postgresql-installer\postgresql-15-installer.exe
```
Download from: https://www.enterprisedb.com/downloads/postgres-postgresql-downloads

---

## Prerequisites

| Tool | Required for | Install |
|------|-------------|---------|
| JDK 21 | Maven backend build | https://bell-sw.com/pages/downloads/ |
| Maven 3.8+ | Backend build | https://maven.apache.org/download.cgi |
| Node.js 20+ | Frontend + Electron/Tauri build | https://nodejs.org |
| Inno Setup 6 | Compile installer EXE | Installed at `C:\InnoSetup6` |
| Rust + cargo | Tauri builds only | https://rustup.rs |
| Tauri CLI | Tauri builds only | `cargo install tauri-cli --locked` |

---

## Ports Used

| Service | Port |
|---------|------|
| Backend API (Spring Boot) | 27182 |
| Barcode relay (WebSocket) | 27183 |
| PostgreSQL | 5432 |
