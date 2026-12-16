'use strict';

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('lilt', {
  catalog: {
    request: (payload) => ipcRenderer.invoke('lilt:catalog-request', payload),
  },
  net: {
    request: (payload) => ipcRenderer.invoke('lilt:net-request', payload),
  },
  info: () => ipcRenderer.invoke('lilt:info'),
  openExternal: (url) => ipcRenderer.invoke('lilt:open-external', url),
});
