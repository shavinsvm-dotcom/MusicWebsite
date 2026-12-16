'use strict';

const { app, BrowserWindow, ipcMain, protocol, safeStorage, net, shell } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const { pathToFileURL } = require('node:url');

const SRC_DIR = path.join(__dirname, 'src');
const KEY_FILE_NAME = 'lilt-key.bin';

// A custom app:// origin lets ES modules, fetch() and the SVG glass filters load
// from disk without the file:// CORS restrictions.
protocol.registerSchemesAsPrivileged([
  {
    scheme: 'app',
    privileges: {
      standard: true,
      secure: true,
      supportFetchAPI: true,
      corsEnabled: true,
      stream: true,
    },
  },
]);

let mainWindow = null;

function keyFilePath() {
  return path.join(app.getPath('userData'), KEY_FILE_NAME);
}

function safeStatus() {
  const available = safeStorage.isEncryptionAvailable();
  let backend = '';
  if (available && typeof safeStorage.getSelectedStorageBackend === 'function') {
    try {
      backend = safeStorage.getSelectedStorageBackend();
    } catch {
      backend = '';
    }
  }
  return {
    available,
    configured: fs.existsSync(keyFilePath()),
    backend,
    platform: process.platform,
  };
}

function registerIpc() {
  ipcMain.handle('lilt:secret-status', () => safeStatus());

  ipcMain.handle('lilt:secret-set', (_event, rawKey) => {
    const key = typeof rawKey === 'string' ? rawKey.trim() : '';
    if (!key) throw new Error('Enter your Lilt app key.');
    if (!safeStorage.isEncryptionAvailable()) {
      throw new Error('Encrypted storage is not available on this PC. Lilt will not save the key without it.');
    }
    const encrypted = safeStorage.encryptString(key);
    fs.writeFileSync(keyFilePath(), encrypted, { mode: 0o600 });
    return { ok: true };
  });

  ipcMain.handle('lilt:secret-get', () => {
    if (!fs.existsSync(keyFilePath())) return null;
    if (!safeStorage.isEncryptionAvailable()) return null;
    try {
      const encrypted = fs.readFileSync(keyFilePath());
      const key = safeStorage.decryptString(encrypted);
      return key || null;
    } catch {
      return null;
    }
  });

  ipcMain.handle('lilt:secret-clear', () => {
    try {
      fs.rmSync(keyFilePath(), { force: true });
    } catch {
      // Nothing to remove.
    }
    return { ok: true };
  });

  ipcMain.handle('lilt:net-request', async (_event, payload) => {
    const request = payload || {};
    let target;
    try {
      target = new URL(String(request.url || ''));
    } catch {
      return { status: 0, error: 'Invalid request URL.', bodyText: '' };
    }
    if (target.protocol !== 'https:' && target.protocol !== 'http:') {
      return { status: 0, error: 'Only http and https requests are allowed.', bodyText: '' };
    }

    const method = String(request.method || 'GET').toUpperCase();
    const headers = {};
    if (request.headers && typeof request.headers === 'object') {
      for (const [name, value] of Object.entries(request.headers)) {
        if (typeof value === 'string') headers[name] = value;
      }
    }
    const timeoutMs = Math.max(1000, Math.min(Number(request.timeoutMs) || 20000, 60000));
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);

    try {
      const response = await net.fetch(target.toString(), {
        method,
        headers,
        body: method === 'GET' || method === 'HEAD' ? undefined : request.body,
        signal: controller.signal,
        redirect: 'follow',
      });
      const bodyText = await response.text();
      const outHeaders = {};
      for (const name of ['content-type', 'x-request-id', 'retry-after', 'etag']) {
        const value = response.headers.get(name);
        if (value) outHeaders[name] = value;
      }
      return { status: response.status, bodyText, headers: outHeaders };
    } catch (error) {
      const timedOut = error && (error.name === 'AbortError' || error.name === 'TimeoutError');
      return {
        status: 0,
        error: timedOut ? 'The request timed out.' : 'The request could not be sent.',
        bodyText: '',
      };
    } finally {
      clearTimeout(timer);
    }
  });

  ipcMain.handle('lilt:info', () => ({
    electron: process.versions.electron,
    chrome: process.versions.chrome,
    node: process.versions.node,
    platform: process.platform,
    isElectron: true,
  }));

  ipcMain.handle('lilt:open-external', (_event, url) => {
    try {
      const target = new URL(String(url || ''));
      if (target.protocol === 'https:' || target.protocol === 'http:') {
        shell.openExternal(target.toString());
      }
      return { ok: true };
    } catch {
      return { ok: false };
    }
  });
}

function registerAppProtocol() {
  protocol.handle('app', (request) => {
    const url = new URL(request.url);
    const relative = decodeURIComponent(url.pathname).replace(/^\/+/, '');
    const resolved = path.normalize(path.join(SRC_DIR, relative || 'index.html'));
    if (!resolved.startsWith(SRC_DIR)) {
      return new Response('Not found', { status: 404 });
    }
    if (!fs.existsSync(resolved) || fs.statSync(resolved).isDirectory()) {
      return new Response('Not found', { status: 404 });
    }
    return net.fetch(pathToFileURL(resolved).toString());
  });
}

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1320,
    height: 860,
    minWidth: 980,
    minHeight: 680,
    show: false,
    title: 'Lilt',
    backgroundColor: '#0b0b0e',
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      spellcheck: false,
    },
  });

  mainWindow.once('ready-to-show', () => {
    mainWindow.show();
  });

  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:\/\//i.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });

  mainWindow.webContents.on('will-navigate', (event, url) => {
    if (!url.startsWith('app://lilt/')) event.preventDefault();
  });

  mainWindow.on('closed', () => {
    mainWindow = null;
  });

  mainWindow.loadURL('app://lilt/index.html');
}

const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (mainWindow) {
      if (mainWindow.isMinimized()) mainWindow.restore();
      mainWindow.focus();
    }
  });

  app.whenReady().then(() => {
    if (process.platform === 'win32') {
      app.setAppUserModelId('com.lilt.desktop');
    }
    registerIpc();
    registerAppProtocol();
    createWindow();

    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) createWindow();
    });
  });

  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin') app.quit();
  });
}
