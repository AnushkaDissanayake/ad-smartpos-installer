'use strict';

const { contextBridge, ipcRenderer } = require('electron');

// ---------------------------------------------------------------------------
// Allowed IPC channels
// ---------------------------------------------------------------------------
const VALID_SEND_CHANNELS = ['setup-complete', 'setup-error'];
const VALID_INVOKE_CHANNELS = [
  'ipc-get-config',
  'ipc-backend-status',
  'ipc-backup-now',
  'ipc-open-logs',
  'ipc-check-update',
  'ipc-get-local-ip',
  'ipc-get-version',
];
const VALID_ON_CHANNELS = [
  'backend-status-update',
  'trigger-backup',
  'navigate-to',
];

// ---------------------------------------------------------------------------
// Safe IPC wrappers
// ---------------------------------------------------------------------------
function safeInvoke(channel, ...args) {
  if (!VALID_INVOKE_CHANNELS.includes(channel)) {
    return Promise.reject(new Error(`IPC channel not allowed: ${channel}`));
  }
  return ipcRenderer.invoke(channel, ...args);
}

function safeSend(channel, ...args) {
  if (!VALID_SEND_CHANNELS.includes(channel)) {
    throw new Error(`IPC send channel not allowed: ${channel}`);
  }
  ipcRenderer.send(channel, ...args);
}

function safeOn(channel, callback) {
  if (!VALID_ON_CHANNELS.includes(channel)) {
    throw new Error(`IPC on channel not allowed: ${channel}`);
  }
  // Wrap to strip the Electron event object from the callback arguments
  const wrapper = (_event, ...args) => callback(...args);
  ipcRenderer.on(channel, wrapper);
  // Return a cleanup function
  return () => ipcRenderer.removeListener(channel, wrapper);
}

// ---------------------------------------------------------------------------
// Exposed API
// ---------------------------------------------------------------------------
contextBridge.exposeInMainWorld('electronAPI', {
  /**
   * Reads the app config from disk (C:\ProgramData\AD-SmartPOS\config\app-config.json).
   * @returns {Promise<object>}
   */
  getConfig: () => safeInvoke('ipc-get-config'),

  /**
   * Triggers a manual backup via the backend.
   * @returns {Promise<{ triggered: boolean }>}
   */
  backupNow: () => safeInvoke('ipc-backup-now'),

  /**
   * Returns the machine's primary non-loopback IPv4 address.
   * @returns {Promise<string>}
   */
  getLocalIP: () => safeInvoke('ipc-get-local-ip'),

  /**
   * Opens the log directory in the system file explorer.
   * @returns {Promise<{ success: boolean, error?: string }>}
   */
  openLogs: () => safeInvoke('ipc-open-logs'),

  /**
   * Opens the update check dialog.
   * @returns {Promise<{ checked: boolean }>}
   */
  checkForUpdates: () => safeInvoke('ipc-check-update'),

  /**
   * Returns the current Electron app version string.
   * @returns {Promise<string>}
   */
  getVersion: () => safeInvoke('ipc-get-version'),

  /**
   * Queries the backend health endpoint and returns status.
   * @returns {Promise<{ healthy: boolean, port: number, error?: string }>}
   */
  getBackendStatus: () => safeInvoke('ipc-backend-status'),

  /**
   * Register a listener for backend status push events from main process.
   * @param {function} callback
   * @returns {function} Cleanup / unsubscribe function
   */
  onBackendStatus: (callback) => safeOn('backend-status-update', callback),

  /**
   * Register a listener for backup trigger events from main process (e.g. tray).
   * @param {function} callback
   * @returns {function} Cleanup function
   */
  onTriggerBackup: (callback) => safeOn('trigger-backup', callback),

  /**
   * Register a listener for in-app navigation requests from main process.
   * @param {function(path: string): void} callback
   * @returns {function} Cleanup function
   */
  onNavigateTo: (callback) => safeOn('navigate-to', callback),

  /**
   * Send setup completion signal from setup-wizard to main process.
   * @param {object} [data] Optional config data to persist
   */
  completeSetup: (data) => safeSend('setup-complete', data),

  /**
   * Send setup error signal from setup-wizard to main process.
   * @param {string} message
   */
  reportSetupError: (message) => safeSend('setup-error', message),

  /** The current process platform string, e.g. 'win32', 'darwin', 'linux' */
  platform: process.platform,
});
