'use strict';

const {
  app,
  BrowserWindow,
  Tray,
  Menu,
  ipcMain,
  shell,
  dialog,
  nativeImage,
  protocol,
  powerMonitor,
} = require('electron');
const path = require('path');
const fs = require('fs');
const http = require('http');
const https = require('https');
const os = require('os');

// Sub-modules (loaded after app is ready to avoid circular init issues)
let updater = null;
let backupBridge = null;
function loadSubModules() {
  try { updater = require('./updater'); } catch (e) { logger.warn(`updater.js not loaded: ${e.message}`); }
  try { backupBridge = require('./backup-bridge'); } catch (e) { logger.warn(`backup-bridge.js not loaded: ${e.message}`); }
}

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------
const APP_NAME = 'AD SmartPOS';
const CONFIG_PATH = 'C:\\ProgramData\\AD-SmartPOS\\config\\app-config.json';
const LOG_DIR = 'C:\\ProgramData\\AD-SmartPOS\\logs';
const LOG_FILE = path.join(LOG_DIR, 'electron.log');
const HEALTH_CHECK_INTERVAL_MS = 2000;
const HEALTH_CHECK_MAX_RETRIES = 60;
const DEFAULT_BACKEND_PORT = 27182;
const DEFAULT_WIN_WIDTH = 1366;
const DEFAULT_WIN_HEIGHT = 768;
const WIN_STATE_PATH = path.join(app.getPath('userData'), 'window-state.json');

const IS_DEV = process.argv.includes('--dev') || process.env.NODE_ENV === 'development';

// ---------------------------------------------------------------------------
// Logging
// ---------------------------------------------------------------------------
function ensureLogDir() {
  try {
    if (!fs.existsSync(LOG_DIR)) fs.mkdirSync(LOG_DIR, { recursive: true });
  } catch (_) {}
}

function log(level, message) {
  const ts = new Date().toISOString();
  const line = `[${ts}] [${level.toUpperCase()}] ${message}\n`;
  try {
    ensureLogDir();
    fs.appendFileSync(LOG_FILE, line, 'utf8');
  } catch (_) {}
  if (IS_DEV) {
    // eslint-disable-next-line no-console
    console.log(line.trim());
  }
}

const logger = {
  info: (m) => log('info', m),
  warn: (m) => log('warn', m),
  error: (m) => log('error', m),
};

// ---------------------------------------------------------------------------
// Single-instance lock
// ---------------------------------------------------------------------------
const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  logger.warn('Another instance is already running. Quitting.');
  app.quit();
  process.exit(0);
}

// ---------------------------------------------------------------------------
// Config helpers
// ---------------------------------------------------------------------------
/** @returns {{ backendPort: number, installedVersion: string, setupComplete: boolean, backendUrl: string } | null} */
function readConfig() {
  try {
    if (!fs.existsSync(CONFIG_PATH)) return null;
    const raw = fs.readFileSync(CONFIG_PATH, 'utf8');
    return JSON.parse(raw);
  } catch (err) {
    logger.error(`Failed to read config: ${err.message}`);
    return null;
  }
}

function writeConfig(data) {
  try {
    const dir = path.dirname(CONFIG_PATH);
    if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(CONFIG_PATH, JSON.stringify(data, null, 2), 'utf8');
  } catch (err) {
    logger.error(`Failed to write config: ${err.message}`);
  }
}

// ---------------------------------------------------------------------------
// Window state persistence
// ---------------------------------------------------------------------------
function loadWindowState() {
  try {
    if (fs.existsSync(WIN_STATE_PATH)) {
      return JSON.parse(fs.readFileSync(WIN_STATE_PATH, 'utf8'));
    }
  } catch (_) {}
  return { width: DEFAULT_WIN_WIDTH, height: DEFAULT_WIN_HEIGHT, x: undefined, y: undefined };
}

function saveWindowState(win) {
  try {
    if (win.isMaximized() || win.isMinimized()) return;
    const b = win.getBounds();
    fs.writeFileSync(WIN_STATE_PATH, JSON.stringify(b), 'utf8');
  } catch (_) {}
}

// ---------------------------------------------------------------------------
// Health check
// ---------------------------------------------------------------------------
/**
 * Perform a single HTTP GET health check.
 * Resolves true on 2xx/3xx, rejects otherwise.
 */
function checkHealth(url) {
  return new Promise((resolve, reject) => {
    const mod = url.startsWith('https') ? https : http;
    const req = mod.get(url, { timeout: 3000 }, (res) => {
      if (res.statusCode >= 200 && res.statusCode < 400) {
        resolve(true);
      } else {
        reject(new Error(`HTTP ${res.statusCode}`));
      }
      res.resume(); // drain
    });
    req.on('error', reject);
    req.on('timeout', () => {
      req.destroy();
      reject(new Error('timeout'));
    });
  });
}

/**
 * Poll backend health until it responds or retries are exhausted.
 * @param {string} baseUrl  e.g. http://localhost:27182
 * @param {function(number, number):void} onProgress (attempt, max)
 * @returns {Promise<boolean>}
 */
async function waitForBackend(baseUrl, onProgress) {
  const urls = [
    `${baseUrl}/api/v1/health`,
    `${baseUrl}/actuator/health`,
    `${baseUrl}/health`,
  ];

  for (let attempt = 1; attempt <= HEALTH_CHECK_MAX_RETRIES; attempt++) {
    onProgress(attempt, HEALTH_CHECK_MAX_RETRIES);
    for (const url of urls) {
      try {
        await checkHealth(url);
        logger.info(`Backend healthy at ${url} (attempt ${attempt})`);
        return true;
      } catch (_) {}
    }
    if (attempt < HEALTH_CHECK_MAX_RETRIES) {
      await new Promise((r) => setTimeout(r, HEALTH_CHECK_INTERVAL_MS));
    }
  }
  logger.error('Backend did not become healthy within the timeout.');
  return false;
}

// ---------------------------------------------------------------------------
// Windows: build & manage
// ---------------------------------------------------------------------------
let splashWindow = null;
let mainWindow = null;
let setupWindow = null;
let tray = null;

function createSplashWindow() {
  splashWindow = new BrowserWindow({
    width: 520,
    height: 340,
    frame: false,
    transparent: false,
    resizable: false,
    center: true,
    alwaysOnTop: true,
    skipTaskbar: true,
    show: false,
    webPreferences: {
      nodeIntegration: false,
      contextIsolation: true,
    },
  });

  splashWindow.loadFile(path.join(__dirname, 'splash.html'));
  splashWindow.once('ready-to-show', () => splashWindow.show());
  splashWindow.on('closed', () => { splashWindow = null; });

  return splashWindow;
}

function updateSplashStatus(message, progress) {
  if (splashWindow && !splashWindow.isDestroyed()) {
    splashWindow.webContents.executeJavaScript(
      `(function(){
        var s=document.getElementById('status');
        if(s) s.textContent=${JSON.stringify(message)};
        var p=document.getElementById('progress-bar');
        if(p && ${progress} >= 0) p.style.width=${JSON.stringify(Math.min(100, progress)+'%')};
      })();`
    ).catch(() => {});
  }
}

function closeSplash() {
  if (splashWindow && !splashWindow.isDestroyed()) {
    splashWindow.close();
  }
}

function createSetupWindow() {
  setupWindow = new BrowserWindow({
    width: 600,
    height: 500,
    frame: true,
    resizable: false,
    center: true,
    title: `${APP_NAME} — Setup`,
    show: false,
    webPreferences: {
      nodeIntegration: false,
      contextIsolation: true,
      preload: path.join(__dirname, 'preload.js'),
    },
  });

  setupWindow.setMenuBarVisibility(false);
  setupWindow.loadFile(path.join(__dirname, 'setup-wizard.html'));
  setupWindow.once('ready-to-show', () => setupWindow.show());
  setupWindow.on('closed', () => { setupWindow = null; });

  return setupWindow;
}

function createMainWindow(config) {
  const state = loadWindowState();

  mainWindow = new BrowserWindow({
    width: state.width || DEFAULT_WIN_WIDTH,
    height: state.height || DEFAULT_WIN_HEIGHT,
    x: state.x,
    y: state.y,
    minWidth: DEFAULT_WIN_WIDTH,
    minHeight: DEFAULT_WIN_HEIGHT,
    title: APP_NAME,
    show: false,
    webPreferences: {
      nodeIntegration: false,
      contextIsolation: true,
      preload: path.join(__dirname, 'preload.js'),
      webSecurity: !IS_DEV,
    },
  });

  mainWindow.setMenuBarVisibility(false);

  if (IS_DEV) {
    logger.info('DEV mode: loading http://localhost:5500');
    mainWindow.loadURL('http://localhost:5500');
    mainWindow.webContents.openDevTools();
  } else {
    const webRoot = path.join(process.resourcesPath, 'web', 'index.html');
    logger.info(`Loading frontend from: ${webRoot}`);
    mainWindow.loadFile(webRoot);
  }

  mainWindow.once('ready-to-show', () => {
    closeSplash();
    mainWindow.show();
    mainWindow.focus();
  });

  // Persist window position/size
  ['resize', 'move'].forEach((evt) => {
    mainWindow.on(evt, () => saveWindowState(mainWindow));
  });

  mainWindow.on('close', (e) => {
    if (tray) {
      e.preventDefault();
      mainWindow.hide();
    }
  });

  mainWindow.on('closed', () => { mainWindow = null; });

  // Intercept navigation away from the local file
  mainWindow.webContents.on('will-navigate', (e, url) => {
    if (!IS_DEV && !url.startsWith('file://')) {
      e.preventDefault();
      logger.warn(`Blocked navigation to: ${url}`);
    }
  });

  // Open external links in default browser
  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    shell.openExternal(url);
    return { action: 'deny' };
  });

  return mainWindow;
}

// ---------------------------------------------------------------------------
// System tray
// ---------------------------------------------------------------------------
function buildTrayMenu() {
  return Menu.buildFromTemplate([
    {
      label: 'Open POS',
      click: () => {
        if (mainWindow) {
          mainWindow.show();
          mainWindow.focus();
        }
      },
    },
    { type: 'separator' },
    {
      label: 'Backend Status',
      click: () => {
        const config = readConfig();
        const port = config?.backendPort || DEFAULT_BACKEND_PORT;
        checkHealth(`http://localhost:${port}/api/v1/health`)
          .then(() => dialog.showMessageBox({ type: 'info', title: 'Backend Status', message: 'Backend is running and healthy.' }))
          .catch(() => dialog.showMessageBox({ type: 'warning', title: 'Backend Status', message: 'Backend is not responding.' }));
      },
    },
    {
      label: 'Backup Now',
      click: () => {
        if (mainWindow) {
          mainWindow.webContents.send('trigger-backup');
        }
        performBackup();
      },
    },
    { type: 'separator' },
    {
      label: 'Settings',
      click: () => {
        if (mainWindow) {
          mainWindow.show();
          mainWindow.focus();
          mainWindow.webContents.send('navigate-to', '/settings');
        }
      },
    },
    {
      label: 'Check for Updates',
      click: () => handleCheckUpdate(),
    },
    {
      label: 'Open Logs',
      click: () => shell.openPath(LOG_DIR),
    },
    { type: 'separator' },
    {
      label: 'Quit',
      click: () => {
        tray = null;
        app.quit();
      },
    },
  ]);
}

function createTray() {
  // Use a built-in fallback icon if assets/icon.ico is missing
  let iconPath = path.join(__dirname, '..', 'assets', 'icon.ico');
  let trayIcon;

  if (fs.existsSync(iconPath)) {
    trayIcon = nativeImage.createFromPath(iconPath);
  } else {
    // 16x16 transparent fallback
    trayIcon = nativeImage.createEmpty();
  }

  tray = new Tray(trayIcon);
  tray.setToolTip(APP_NAME);
  tray.setContextMenu(buildTrayMenu());

  tray.on('double-click', () => {
    if (mainWindow) {
      mainWindow.show();
      mainWindow.focus();
    }
  });

  return tray;
}

// ---------------------------------------------------------------------------
// Backup helper
// ---------------------------------------------------------------------------
function performBackup() {
  logger.info('Manual backup triggered via tray');
  if (backupBridge) {
    backupBridge.performBackupWithDialog().catch((err) => {
      logger.error(`Backup failed: ${err.message}`);
    });
    return;
  }
  // Fallback: call the API endpoint
  const config = readConfig();
  const port = config?.backendPort || DEFAULT_BACKEND_PORT;
  const req = http.request(
    { hostname: '127.0.0.1', port, path: '/api/v1/backup', method: 'POST', timeout: 30000 },
    (res) => {
      logger.info(`Backup response: ${res.statusCode}`);
      const ok = res.statusCode >= 200 && res.statusCode < 300;
      dialog.showMessageBox({ type: ok ? 'info' : 'warning', title: 'Backup', message: ok ? 'Backup completed.' : `Backup returned status ${res.statusCode}.` });
      res.resume();
    }
  );
  req.on('error', (err) => {
    logger.error(`Backup error: ${err.message}`);
    dialog.showMessageBox({ type: 'error', title: 'Backup Failed', message: `Could not perform backup: ${err.message}` });
  });
  req.end();
}

// ---------------------------------------------------------------------------
// Update check
// ---------------------------------------------------------------------------
function handleCheckUpdate() {
  logger.info('Check for updates requested');
  if (updater) {
    // ipc-check-update handler is registered by updater.js — trigger it directly
    updater.checkForUpdates(false).then((update) => {
      if (update) {
        const choice = dialog.showMessageBoxSync({
          type: 'question', title: 'Update Available',
          message: `AD SmartPOS ${update.version} is available.\nInstall now?`,
          buttons: ['Update Now', 'Later'], defaultId: 0,
        });
        if (choice === 0) updater.downloadAndApplyUpdate ? updater.downloadAndApplyUpdate(update) : null;
      }
    }).catch(() => {});
    return;
  }
  dialog.showMessageBox({
    type: 'info', title: 'Check for Updates',
    message: `AD SmartPOS v${app.getVersion()}\n\nUpdate checking is not configured yet.`,
  });
}

// ---------------------------------------------------------------------------
// IPC handlers
// ---------------------------------------------------------------------------
function registerIpcHandlers() {
  ipcMain.handle('ipc-get-config', async () => {
    return readConfig() || {};
  });

  ipcMain.handle('ipc-backend-status', async () => {
    const config = readConfig();
    const port = config?.backendPort || DEFAULT_BACKEND_PORT;
    try {
      await checkHealth(`http://localhost:${port}/api/v1/health`);
      return { healthy: true, port };
    } catch (err) {
      try {
        await checkHealth(`http://localhost:${port}/actuator/health`);
        return { healthy: true, port };
      } catch (_) {
        return { healthy: false, port, error: err.message };
      }
    }
  });

  ipcMain.handle('ipc-backup-now', async () => {
    performBackup();
    return { triggered: true };
  });

  ipcMain.handle('ipc-open-logs', async () => {
    try {
      await shell.openPath(LOG_DIR);
      return { success: true };
    } catch (err) {
      return { success: false, error: err.message };
    }
  });

  // NOTE: ipc-check-update is handled by updater.js when loaded.
  // Register a fallback only if updater module is unavailable.
  if (!updater) {
    ipcMain.handle('ipc-check-update', async () => {
      handleCheckUpdate();
      return { checked: true };
    });
  }

  ipcMain.handle('ipc-get-local-ip', async () => {
    const interfaces = os.networkInterfaces();
    for (const name of Object.keys(interfaces)) {
      for (const iface of interfaces[name]) {
        if (iface.family === 'IPv4' && !iface.internal) {
          return iface.address;
        }
      }
    }
    return '127.0.0.1';
  });

  ipcMain.handle('ipc-get-version', async () => app.getVersion());

  // Setup wizard → main process comms
  ipcMain.on('setup-complete', (_event, data) => {
    logger.info('Setup completed via wizard');
    const config = readConfig() || {};
    Object.assign(config, { setupComplete: true }, data || {});
    writeConfig(config);
    if (setupWindow && !setupWindow.isDestroyed()) {
      setupWindow.close();
    }
    startMainFlow();
  });

  ipcMain.on('setup-error', (_event, message) => {
    logger.error(`Setup wizard reported error: ${message}`);
  });
}

// ---------------------------------------------------------------------------
// Protocol
// ---------------------------------------------------------------------------
function registerProtocol() {
  protocol.registerHttpProtocol('adsmartpos', (request, callback) => {
    logger.info(`Protocol invoked: ${request.url}`);
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
    }
    callback({ url: request.url });
  });
}

// ---------------------------------------------------------------------------
// Auto-launch (simple registry approach via app.setLoginItemSettings)
// ---------------------------------------------------------------------------
function applyAutoLaunch(enabled) {
  try {
    app.setLoginItemSettings({
      openAtLogin: !!enabled,
      name: APP_NAME,
      path: process.execPath,
    });
  } catch (err) {
    logger.warn(`Auto-launch setting failed: ${err.message}`);
  }
}

// ---------------------------------------------------------------------------
// Main application flow
// ---------------------------------------------------------------------------
async function startMainFlow() {
  logger.info('Starting main application flow');

  const config = readConfig();
  const port = config?.backendPort || DEFAULT_BACKEND_PORT;
  const backendBase = config?.backendUrl || `http://localhost:${port}`;

  // Apply auto-launch if configured
  if (config?.autoLaunch !== undefined) {
    applyAutoLaunch(config.autoLaunch);
  }

  // Show splash and wait for backend
  const splash = createSplashWindow();
  updateSplashStatus('Waiting for backend services…', 0);

  logger.info(`Waiting for backend at ${backendBase}`);

  const healthy = await waitForBackend(backendBase, (attempt, max) => {
    const pct = Math.round((attempt / max) * 90);
    updateSplashStatus(
      `Starting backend services… (${attempt}/${max})`,
      pct
    );
  });

  if (!healthy) {
    closeSplash();
    const choice = dialog.showMessageBoxSync({
      type: 'error',
      title: 'Backend Not Available',
      message: 'The AD SmartPOS backend service could not be reached.\n\nWould you like to view the logs or quit?',
      buttons: ['View Logs', 'Quit'],
      defaultId: 0,
    });
    if (choice === 0) shell.openPath(LOG_DIR);
    app.quit();
    return;
  }

  updateSplashStatus('Loading application…', 95);
  createTray();
  createMainWindow(config);
}

// ---------------------------------------------------------------------------
// App lifecycle
// ---------------------------------------------------------------------------
app.on('second-instance', () => {
  if (mainWindow) {
    if (mainWindow.isMinimized()) mainWindow.restore();
    mainWindow.show();
    mainWindow.focus();
  }
});

app.whenReady().then(async () => {
  logger.info(`AD SmartPOS v${app.getVersion()} starting (dev=${IS_DEV})`);

  // Load sub-modules now that app is ready and logger is available
  loadSubModules();

  // Register protocol before any window opens
  if (!app.isDefaultProtocolClient('adsmartpos')) {
    app.setAsDefaultProtocolClient('adsmartpos');
  }

  registerIpcHandlers();
  registerProtocol();

  const config = readConfig();

  if (!config || config.setupComplete === false) {
    logger.info('Config missing or setup not complete — showing setup wizard');
    createSetupWindow();
    return;
  }

  await startMainFlow();

  // Start auto-update checks after main window is ready
  if (updater && updater.startAutoUpdateCheck) {
    updater.startAutoUpdateCheck();
  }
});

app.on('window-all-closed', () => {
  // On macOS keep running; on Windows/Linux quit only if tray is gone
  if (process.platform !== 'darwin' && !tray) {
    app.quit();
  }
});

app.on('activate', () => {
  // macOS: re-create window when dock icon clicked
  if (BrowserWindow.getAllWindows().length === 0) {
    startMainFlow();
  } else if (mainWindow) {
    mainWindow.show();
  }
});

app.on('before-quit', () => {
  logger.info('Application quitting');
  if (mainWindow && !mainWindow.isDestroyed()) {
    saveWindowState(mainWindow);
  }
  tray = null;
});

// Handle crashes
process.on('uncaughtException', (err) => {
  logger.error(`Uncaught exception: ${err.stack || err.message}`);
});

process.on('unhandledRejection', (reason) => {
  logger.error(`Unhandled rejection: ${reason}`);
});
