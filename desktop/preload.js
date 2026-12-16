'use strict';

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('lilt', {
  secrets: {
    status: () => ipcRenderer.invoke('lilt:secret-status'),
    set: (key) => ipcRenderer.invoke('lilt:secret-set', key),
    get: () => ipcRenderer.invoke('lilt:secret-get'),
    clear: () => ipcRenderer.invoke('lilt:secret-clear'),
  },
  net: {
    request: (payload) => ipcRenderer.invoke('lilt:net-request', payload),
  },
  info: () => ipcRenderer.invoke('lilt:info'),
  openExternal: (url) => ipcRenderer.invoke('lilt:open-external', url),
});
