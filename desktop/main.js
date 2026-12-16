'use strict';

const { app, BrowserWindow, ipcMain, protocol, net, shell } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const { pathToFileURL } = require('node:url');

const { createYouTubeProvider } = require('./lib/youtubeProvider.cjs');
const { createYouTubeCatalog } = require('./lib/youtubeCatalog.cjs');
const { createSoundCloudProvider } = require('./lib/soundcloudProvider.cjs');
const { createCatalog } = require('./lib/catalog.cjs');
const { createResolver } = require('./lib/resolver.cjs');
const { createHlsProxy } = require('./lib/hlsProxy.cjs');

const SRC_DIR = path.join(__dirname, 'src');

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
let hlsProxy = null;
let catalogServices = null;

function services() {
  if (catalogServices) return catalogServices;
  const soundcloud = createSoundCloudProvider();
  const youtubeCatalog = createYouTubeCatalog();
  const youtube = createYouTubeProvider();
  const catalog = createCatalog({ youtubeCatalog, soundcloud });
  const resolver = createResolver({ catalog, youtube, soundcloud, hlsProxy });
  catalogServices = { catalog, resolver };
  return catalogServices;
}

async function handleCatalog(action, params) {
  const { catalog, resolver } = services();
  const options = params && typeof params === 'object' ? params : {};
  switch (String(action || '')) {
    case 'search':
      return catalog.search(options.query ?? options.q ?? '');
    case 'featured':
      return catalog.featured(Number(options.limit) || 12);
    case 'collection':
      return catalog.collection(options.kind || 'album', options.browseId);
    case 'radio':
      return catalog.radio(options.trackId, Number(options.limit) || 25);
    case 'track':
      return catalog.track(options.trackId);
    case 'resolve':
      return resolver.resolveStream(options.track || {});
    default:
      throw new Error('Unknown catalog action.');
  }
}

function cleanIpcMessage(error) {
  const raw = String(error?.message || error || 'The request failed.');
  return raw.replace(/^Error invoking remote method '[^']+':\s*(Error:\s*)?/, '').trim() || 'The request failed.';
}

function registerIpc() {
  ipcMain.handle('lilt:catalog-request', async (_event, payload) => {
    const request = payload && typeof payload === 'object' ? payload : {};
    try {
      return await handleCatalog(request.action, request.params);
    } catch (error) {
      throw new Error(cleanIpcMessage(error));
    }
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

  app.whenReady().then(async () => {
    if (process.platform === 'win32') {
      app.setAppUserModelId('com.lilt.desktop');
    }
    hlsProxy = createHlsProxy();
    try {
      await hlsProxy.start();
    } catch (error) {
      console.error('Lilt stream proxy did not start', error);
      hlsProxy = null;
    }
    registerIpc();
    registerAppProtocol();
    createWindow();

    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) createWindow();
    });
  });

  app.on('before-quit', () => {
    hlsProxy?.close();
  });

  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin') app.quit();
  });
}
