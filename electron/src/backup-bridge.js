'use strict';

const { dialog } = require('electron');
const { execFile } = require('child_process');
const path = require('path');
const fs = require('fs');

const BACKUP_SCRIPT = 'C:\\Program Files\\AD-SmartPOS\\scripts\\backup.ps1';
const LOG_FILE = 'C:\\ProgramData\\AD-SmartPOS\\Logs\\electron.log';

function log(msg) {
  const line = `[${new Date().toISOString()}] [BACKUP] ${msg}\n`;
  try { fs.appendFileSync(LOG_FILE, line); } catch (_) {}
}

/**
 * Run backup PowerShell script, return promise resolving to { success, file, error }.
 */
function runBackup() {
  return new Promise((resolve) => {
    log('Starting backup via PowerShell script');
    execFile(
      'powershell.exe',
      ['-ExecutionPolicy', 'Bypass', '-NonInteractive', '-File', BACKUP_SCRIPT, '-Action', 'Backup'],
      { timeout: 5 * 60 * 1000 },
      (err, stdout, stderr) => {
        if (err) {
          log(`Backup error: ${err.message}`);
          resolve({ success: false, error: err.message });
        } else {
          log(`Backup completed. stdout: ${stdout.trim()}`);
          // Extract backup file path from output
          const match = stdout.match(/Backup file:\s*(.+\.dump)/i);
          resolve({ success: true, file: match ? match[1].trim() : null });
        }
      }
    );
  });
}

/**
 * Show backup progress dialog and run backup.
 */
async function performBackupWithDialog() {
  log('Backup triggered by user');
  const result = await runBackup();
  if (result.success) {
    await dialog.showMessageBox({
      type: 'info',
      title: 'Backup Successful',
      message: `Database backup completed successfully.\n\nFile: ${result.file || 'C:\\ProgramData\\AD-SmartPOS\\Backups\\'}`,
    });
  } else {
    await dialog.showMessageBox({
      type: 'error',
      title: 'Backup Failed',
      message: `Backup failed: ${result.error}\n\nCheck logs at C:\\ProgramData\\AD-SmartPOS\\Logs\\`,
    });
  }
  return result;
}

/**
 * List available backups.
 */
function listBackups() {
  return new Promise((resolve) => {
    execFile(
      'powershell.exe',
      ['-ExecutionPolicy', 'Bypass', '-NonInteractive', '-File', BACKUP_SCRIPT, '-Action', 'List'],
      { timeout: 30000 },
      (err, stdout) => {
        if (err) { resolve([]); return; }
        try {
          const backups = JSON.parse(stdout.trim());
          resolve(Array.isArray(backups) ? backups : []);
        } catch (_) { resolve([]); }
      }
    );
  });
}

module.exports = { runBackup, performBackupWithDialog, listBackups };
