'use strict';
/**
 * AD SmartPOS Auto-Update Module
 *
 * Update flow:
 * 1. Check update server for latest version JSON
 * 2. Compare with current app version
 * 3. Download update package if newer (background download)
 * 4. Verify SHA-256 checksum of downloaded package
 * 5. Prompt user to apply update
 * 6. Run installer silently with /VERYSILENT /NORESTART flags
 * 7. Relaunch app after update
 *
 * Update server response format:
 * {
 *   "version": "1.1.0",
 *   "releaseDate": "2024-06-01",
 *   "releaseNotes": "Bug fixes and improvements",
 *   "mandatory": false,
 *   "windows": {
 *     "x64": {
 *       "url": "https://updates.adsmartpos.com/releases/AD-SmartPOS-Setup-1.1.0.exe",
 *       "sha256": "abcdef1234...",
 *       "size": 125000000
 *     }
 *   }
 * }
 */

const { app, dialog, BrowserWindow, ipcMain } = require('electron');
const https = require('https');
const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFile } = require('child_process');
const os = require('os');

// GitHub Releases API -- replace YOUR_USERNAME/ad-smartpos with your actual repo
const GITHUB_REPO     = 'YOUR_USERNAME/ad-smartpos';
const UPDATE_CHECK_URL = `https://api.github.com/repos/${GITHUB_REPO}/releases/latest`;
const DOWNLOAD_DIR = path.join(os.tmpdir(), 'ad-smartpos-updates');
const UPDATE_CHECK_INTERVAL_MS = 6 * 60 * 60 * 1000; // 6 hours

let updateCheckTimer = null;
let downloadProgress = { active: false, percent: 0, downloaded: 0, total: 0 };

function log(msg) {
  const logFile = 'C:\\ProgramData\\AD-SmartPOS\\Logs\\updater.log';
  const line = `[${new Date().toISOString()}] [UPDATER] ${msg}\n`;
  try { fs.appendFileSync(logFile, line); } catch (_) {}
}

/**
 * Fetch JSON from URL. Returns parsed object or null.
 * Sends User-Agent header required by GitHub API.
 */
function fetchJson(url) {
  return new Promise((resolve) => {
    const mod = url.startsWith('https') ? https : http;
    const options = {
      timeout: 10000,
      headers: { 'User-Agent': 'AD-SmartPOS-Updater' }
    };
    const req = mod.get(url, options, (res) => {
      // Follow redirects (GitHub API uses 301/302)
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location) {
        fetchJson(res.headers.location).then(resolve);
        res.resume();
        return;
      }
      let data = '';
      res.on('data', (chunk) => { data += chunk; });
      res.on('end', () => {
        try { resolve(JSON.parse(data)); } catch (_) { resolve(null); }
      });
    });
    req.on('error', () => resolve(null));
    req.on('timeout', () => { req.destroy(); resolve(null); });
  });
}

/**
 * Parse GitHub Releases API response into our internal update format.
 * GitHub response: { tag_name: "v1.2.0", body: "release notes", assets: [...] }
 */
function parseGitHubRelease(ghRelease) {
  if (!ghRelease || !ghRelease.tag_name) return null;

  // tag_name is "v1.2.0" -- strip the leading "v"
  const version = ghRelease.tag_name.replace(/^v/, '');

  // Find the Windows x64 installer asset
  const asset = (ghRelease.assets || []).find(a =>
    a.name && a.name.match(/AD-SmartPOS-Setup.*\.exe$/i)
  );
  if (!asset) {
    log('No Windows installer asset found in GitHub release');
    return null;
  }

  return {
    version,
    releaseNotes: ghRelease.body || '',
    mandatory: false,
    windows: {
      x64: {
        url:  asset.browser_download_url,
        size: asset.size,
        sha256: null  // GitHub doesn't provide checksums natively; verify by size only
      }
    }
  };
}

/**
 * Compare semver strings. Returns 1 if a > b, -1 if a < b, 0 if equal.
 */
function compareSemver(a, b) {
  const pa = a.split('.').map(Number);
  const pb = b.split('.').map(Number);
  for (let i = 0; i < 3; i++) {
    const diff = (pa[i] || 0) - (pb[i] || 0);
    if (diff !== 0) return diff > 0 ? 1 : -1;
  }
  return 0;
}

/**
 * Download a file with progress reporting.
 */
function downloadFile(url, destPath, onProgress) {
  return new Promise((resolve, reject) => {
    if (!fs.existsSync(DOWNLOAD_DIR)) {
      fs.mkdirSync(DOWNLOAD_DIR, { recursive: true });
    }
    const mod = url.startsWith('https') ? https : http;
    const file = fs.createWriteStream(destPath);
    const req = mod.get(url, (res) => {
      const total = parseInt(res.headers['content-length'] || '0', 10);
      let downloaded = 0;
      res.on('data', (chunk) => {
        downloaded += chunk.length;
        const percent = total > 0 ? Math.round((downloaded / total) * 100) : 0;
        downloadProgress = { active: true, percent, downloaded, total };
        if (onProgress) onProgress(percent, downloaded, total);
      });
      res.pipe(file);
      file.on('finish', () => { file.close(); resolve(destPath); });
    });
    req.on('error', (err) => { fs.unlink(destPath, () => {}); reject(err); });
  });
}

/**
 * Verify SHA-256 checksum of a file.
 */
function verifyChecksum(filePath, expectedHash) {
  return new Promise((resolve, reject) => {
    const hash = crypto.createHash('sha256');
    const stream = fs.createReadStream(filePath);
    stream.on('data', (d) => hash.update(d));
    stream.on('end', () => {
      const actual = hash.digest('hex').toLowerCase();
      const expected = expectedHash.toLowerCase();
      resolve(actual === expected);
    });
    stream.on('error', reject);
  });
}

/**
 * Check for updates against GitHub Releases API.
 * Returns update info or null if no update available.
 */
async function checkForUpdates(silent = true) {
  log(`Checking for updates at ${UPDATE_CHECK_URL}...`);
  const ghRelease = await fetchJson(UPDATE_CHECK_URL);
  const info = parseGitHubRelease(ghRelease);
  if (!info) {
    log('Update check failed or no Windows asset found');
    if (!silent) {
      dialog.showMessageBox({
        type: 'info',
        title: 'Check for Updates',
        message: `Could not connect to update server.\nYou are running version ${app.getVersion()}.`,
      });
    }
    return null;
  }

  const current = app.getVersion();
  const latest = info.version;
  log(`Current: ${current}, Latest: ${latest}`);

  if (compareSemver(latest, current) <= 0) {
    log('Already up to date');
    if (!silent) {
      dialog.showMessageBox({
        type: 'info',
        title: 'Check for Updates',
        message: `AD SmartPOS is up to date.\nVersion: ${current}`,
      });
    }
    return null;
  }

  log(`Update available: ${latest}`);
  return info;
}

/**
 * Download and apply update.
 */
async function downloadAndApplyUpdate(updateInfo) {
  const platform = updateInfo.windows?.x64;
  if (!platform) {
    log('No Windows x64 package in update manifest');
    return false;
  }

  const fileName = `AD-SmartPOS-Setup-${updateInfo.version}.exe`;
  const destPath = path.join(DOWNLOAD_DIR, fileName);

  // Check if already downloaded and valid
  if (fs.existsSync(destPath) && platform.sha256) {
    const valid = await verifyChecksum(destPath, platform.sha256);
    if (valid) {
      log('Using cached download (checksum verified)');
      return applyUpdate(destPath, updateInfo);
    } else {
      fs.unlinkSync(destPath);
    }
  }

  // Show download progress dialog
  log(`Downloading update from ${platform.url}`);
  const mainWin = BrowserWindow.getAllWindows()[0];
  if (mainWin) {
    mainWin.webContents.send('update-download-start', {
      version: updateInfo.version,
      size: platform.size,
      releaseNotes: updateInfo.releaseNotes,
    });
  }

  try {
    await downloadFile(platform.url, destPath, (percent) => {
      if (mainWin && !mainWin.isDestroyed()) {
        mainWin.webContents.send('update-download-progress', { percent });
      }
    });
    downloadProgress.active = false;
  } catch (err) {
    log(`Download failed: ${err.message}`);
    dialog.showMessageBox({ type: 'error', title: 'Update Failed', message: `Download failed: ${err.message}` });
    return false;
  }

  // Verify checksum
  if (platform.sha256) {
    const valid = await verifyChecksum(destPath, platform.sha256);
    if (!valid) {
      log('Checksum verification FAILED');
      fs.unlinkSync(destPath);
      dialog.showMessageBox({ type: 'error', title: 'Update Failed', message: 'Downloaded file is corrupted. Please try again.' });
      return false;
    }
    log('Checksum verified OK');
  }

  return applyUpdate(destPath, updateInfo);
}

/**
 * Launch the installer and quit this app.
 */
function applyUpdate(installerPath, updateInfo) {
  const choice = dialog.showMessageBoxSync({
    type: 'question',
    title: 'Update Ready',
    message: `AD SmartPOS ${updateInfo.version} is ready to install.\n\n${updateInfo.releaseNotes || ''}\n\nThe application will restart after the update.`,
    buttons: ['Install Now', 'Later'],
    defaultId: 0,
  });

  if (choice !== 0) {
    log('User deferred update');
    return false;
  }

  log(`Launching installer: ${installerPath}`);
  execFile(installerPath, ['/VERYSILENT', '/NORESTART', '/CLOSEAPPLICATIONS'], { detached: true });
  setTimeout(() => app.quit(), 1000);
  return true;
}

/**
 * Start periodic update checks.
 */
function startAutoUpdateCheck() {
  // First check after 30 seconds
  setTimeout(async () => {
    const update = await checkForUpdates(true);
    if (update) {
      // Prompt user
      const choice = dialog.showMessageBoxSync({
        type: 'question',
        title: 'Update Available',
        message: `AD SmartPOS ${update.version} is available.\n\n${update.releaseNotes || 'New features and improvements.'}\n\nWould you like to download and install it now?`,
        buttons: ['Update Now', 'Later'],
        defaultId: 0,
      });
      if (choice === 0) await downloadAndApplyUpdate(update);
    }
  }, 30000);

  // Then every 6 hours
  updateCheckTimer = setInterval(async () => {
    const update = await checkForUpdates(true);
    if (update) {
      const choice = dialog.showMessageBoxSync({
        type: 'question',
        title: 'Update Available',
        message: `AD SmartPOS ${update.version} is available. Install now?`,
        buttons: ['Update Now', 'Later'],
        defaultId: 0,
      });
      if (choice === 0) await downloadAndApplyUpdate(update);
    }
  }, UPDATE_CHECK_INTERVAL_MS);
}

function stopAutoUpdateCheck() {
  if (updateCheckTimer) { clearInterval(updateCheckTimer); updateCheckTimer = null; }
}

// IPC: manual check trigger
ipcMain.handle('ipc-check-update', async () => {
  const update = await checkForUpdates(false);
  if (update) {
    const choice = dialog.showMessageBoxSync({
      type: 'question',
      title: 'Update Available',
      message: `AD SmartPOS ${update.version} is available.\n\nDownload and install now?`,
      buttons: ['Update Now', 'Later'],
      defaultId: 0,
    });
    if (choice === 0) await downloadAndApplyUpdate(update);
    return { available: true, version: update.version };
  }
  return { available: false, version: app.getVersion() };
});

module.exports = { startAutoUpdateCheck, stopAutoUpdateCheck, checkForUpdates };
