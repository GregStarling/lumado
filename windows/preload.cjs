const { contextBridge, ipcRenderer, webUtils } = require('electron')
contextBridge.exposeInMainWorld('lumado', {
  call: (name, data) => ipcRenderer.invoke('studio', name, data),
  on: (cb) => ipcRenderer.on('action', (_, data) => cb(data)),
  drop: (files, revision) =>
    ipcRenderer.invoke('studio', 'import', {
      paths: Array.from(files, (f) => webUtils.getPathForFile(f)),
      revision,
    }),
})
