const {
  app,
  BrowserWindow,
  ipcMain,
  nativeImage,
  Tray,
  Menu,
  globalShortcut,
  clipboard: systemClipboard,
  dialog,
  shell,
  session,
  protocol,
  screen,
  net,
  desktopCapturer,
  safeStorage,
  systemPreferences,
  nativeTheme,
} = require('electron')
const fs = require('node:fs'),
  path = require('node:path'),
  { pathToFileURL } = require('node:url')
const { Library, atomic, json, suffix } = require('./lib/store.cjs')
const ocr = require('./lib/ocr.cjs')
const { media } = require('./lib/media.cjs')
const updates = require('./lib/updates.cjs')
let availableRelease
const { fileName, dragFiles } = require('./lib/dragout.cjs')
const { createQueue } = require('./lib/sharing.cjs')
const {
  appID,
  associateShortcut,
  jumpList,
  taskFrom,
  trayActions,
  dropBounds,
  controlBounds,
} = require('./lib/desktop.cjs')
const { createCapture } = require('./lib/capture.cjs')
const test = !app.isPackaged && !!process.env.LUMADO_TEST_HOME
const { ClipboardItem } = require('electron')
let scratch = []
const clipboard = require('./lib/clipboard.cjs').adapter(
  test
    ? {
        write: async (items) => {
          scratch = items
        },
        read: async () => scratch,
        writeText: async (t) => {
          scratch = [new ClipboardItem({ 'text/plain': t })]
        },
      }
    : systemClipboard,
  ClipboardItem,
  nativeImage,
)
if (test) global.testClipboard = clipboard
const dir = test ? path.resolve(process.env.LUMADO_TEST_HOME) : path.join(app.getPath('appData'), 'Lumado')
fs.mkdirSync(dir, { recursive: true })
app.setPath('userData', dir)
app.setAppUserModelId(appID)
app.name = 'Lumado'
if (!app.requestSingleInstanceLock()) {
  app.quit()
  return
}
protocol.registerSchemesAsPrivileged([
  {
    scheme: 'lumado',
    privileges: { secure: true, standard: true, stream: true, supportFetchAPI: true, corsEnabled: true },
  },
])
const icon = path.join(__dirname, 'app/gen/icon.png'),
  html = path.join(__dirname, 'app/index.html')
const defaults = {
  after: 'preview',
  launch: false,
  keys: { screenshot: '1', window: '2', display: '3', record: 'R', library: 'G' },
}
const prefFile = path.join(dir, 'preferences.json')
const formats = ['png', 'jpg', 'jpeg', 'webp', 'gif', 'mp4', 'heic', 'tif', 'tiff', 'bmp', 'mov']
let db,
  prefs,
  main,
  tray,
  quitting = false,
  capture,
  movies,
  shares,
  drags,
  ready = false,
  keyErrors = [],
  pending = []
const aux = new Map()
let phase = 'idle'
function updateTray(state) {
  if (!['idle', 'starting', 'countdown', 'paused', 'recording', 'finishing'].includes(state))
    throw Error('Unknown recorder state')
  if (state !== 'idle' && !capture?.recording) return
  phase = state
  if (!tray) return
  const labels = {
    starting: 'Setting up',
    countdown: 'Countdown',
    recording: 'Recording',
    paused: 'Paused',
    finishing: 'Finishing',
  }
  tray.setToolTip('Lumado · ' + (labels[phase] || 'Quick Capture'))
  tray.setContextMenu(
    Menu.buildFromTemplate([
      ...Object.entries(trayActions(phase)).map(([name, label]) => ({ label, click: () => command(name) })),
      { type: 'separator' },
      { label: 'Quit Lumado', click: () => app.quit() },
    ]),
  )
}
function dropTarget() {
  if (capture.busy) throw Error('Finish your capture first.')
  let icon
  try {
    icon = tray?.getBounds()
  } catch {}
  if (!icon?.width || !icon.height) icon = null
  const work = (
    icon ? screen.getDisplayMatching(icon) : screen.getDisplayNearestPoint(screen.getCursorScreenPoint())
  ).workArea
  const bounds = dropBounds(work, icon)
  const active = [...aux.values()].find((e) => e.role === 'drop')
  if (active) {
    active.win.setBounds(bounds)
    active.win.show()
    return
  }
  const w = panel('drop', {}, { ...bounds, resizable: false })
  w.once('show', () => w.focus())
}

function send(action, extra = {}) {
  if (ready && main && !main.isDestroyed()) main.webContents.send('action', { action, ...extra })
}
function issue(e) {
  show()
  send('error', { message: e.message || String(e) })
}
function show() {
  if (main.isMinimized()) main.restore()
  main.show()
  main.focus()
}
function layout(mode) {
  if (mode === 'control') {
    if (main.isMaximized()) main.unmaximize()
    main.setMinimumSize(300, 74)
    const pos = controlBounds(screen.getAllDisplays(), capture.region)
    if (pos) main.setBounds(pos)
    else main.setSize(482, 224)
    main.setAlwaysOnTop(true)
    return
  }
  main.setAlwaysOnTop(false)
  const small = mode === 'quick',
    s = screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workArea
  const width = Math.min(small ? 462 : 1240, s.width),
    height = Math.min(small ? 708 : 820, s.height)
  if (main.isMaximized() && small) main.unmaximize()
  main.setMinimumSize(small ? 402 : 760, small ? 480 : 520)
  if (!main.isMaximized())
    main.setBounds({
      x: Math.round(s.x + (s.width - width) / 2),
      y: Math.round(s.y + (s.height - height) / 2),
      width,
      height,
    })
}
const backdrop = () => (nativeTheme.shouldUseDarkColors ? '#161c28' : '#ffffff')
function windowFor(options) {
  const win = new BrowserWindow({
    show: false,
    icon,
    title: 'Lumado',
    backgroundColor: backdrop(),
    autoHideMenuBar: true,
    ...options,
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      sandbox: true,
      contextIsolation: true,
      nodeIntegration: false,
      backgroundThrottling: false,
    },
  })
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  win.webContents.on('will-navigate', (event) => event.preventDefault())
  if (process.platform === 'win32') win.setContentProtection(true)
  return win
}
function panel(role, data, options = {}) {
  const win = windowFor({
    frame: false,
    alwaysOnTop: true,
    skipTaskbar: true,
    width: 398,
    height: 274,
    ...options,
  })
  const key = win.webContents.id
  aux.set(key, { role, data, win })
  win.on('closed', () => aux.delete(key))
  win.loadFile(html, { query: { role } })
  return win
}
function settings() {
  const access = {}
  if (!test && process.platform === 'win32') {
    for (const type of ['camera', 'microphone']) {
      try {
        access[type] = systemPreferences.getMediaAccessStatus(type)
      } catch {
        access[type] = 'unknown'
      }
    }
  }
  return { ...prefs, build: updates.build, keyErrors, access, share: shares.settings() }
}
function shortcuts() {
  globalShortcut.unregisterAll()
  keyErrors = []
  if (test) return
  for (const [name, k] of Object.entries(prefs.keys)) {
    if (!k) continue
    try {
      if (!globalShortcut.register('Ctrl+Alt+Shift+' + k, () => command(name))) keyErrors.push(name)
    } catch {
      keyErrors.push(name)
    }
  }
}
function command(action, extra = {}) {
  if (capture?.busy) {
    if (Object.hasOwn(trayActions(phase), action) && ['pause', 'stop', 'cancelCountdown'].includes(action))
      send('recorder-command', { command: action })
    else if (phase !== 'idle' || capture.controlling) show()
    return
  }
  if (action === 'dropTarget') return dropTarget()
  if (['quick', 'library', 'settings', 'record', 'gif', 'import', 'paste', 'uploads'].includes(action)) show()
  send(action, extra)
}
function add(data, options) {
  const item = db.add(data, options)
  send('libraryChanged')
  if (item.type === 'png') indexImage(item)
  return item
}
let indexing = Promise.resolve()
function indexImage(item, rendered) {
  const current = () => db.items.find((v) => v.id === item.id)?.marks === item.marks
  indexing = indexing.then(async () => {
    if (quitting || !current()) return
    try {
      const data = await ocr.recognize(rendered || db.fileOf(item.id))
      if (!current()) return
      db.update(item.id, { ocr: data })
      send('indexed', { id: item.id })
    } catch {
      if (current()) {
        db.update(item.id, { ocr: { text: '', boxes: [], error: true } })
        send('indexed', { id: item.id })
      }
    }
  })
  return indexing
}
function bytes(v) {
  const b = Buffer.from(v)
  if (!b.length) throw Error('The export is empty. Reduce the image dimensions.')
  return b
}
function picture(v) {
  const img = nativeImage.createFromBuffer(bytes(v))
  if (img.isEmpty()) throw Error('Cannot read image.')
  return img
}
function deliver(item, mode = prefs.after) {
  if (mode === 'editor' || mode === 'annotate') {
    show()
    send('edit', { id: item.id, tool: mode === 'annotate' ? 'arrow' : undefined })
    return
  }
  if (mode === 'copy') {
    clipboard.writeImage(nativeImage.createFromPath(db.fileOf(item.id))).catch(issue)
    return
  }
  const { x, y, width, height } = screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workArea
  panel('preview', { id: item.id }, { x: x + width - 414, y: y + height - 290, resizable: false })
}
// The preview only offers unmarked captures. A marked one opens in the editor,
// so the original can never leave in place of its redacted version.
function dragOut(id, sender) {
  const item = db.get(id)
  if (item.marks.length) throw Error('Open this capture and copy or save the edited image.')
  const file = drags.prepare(id, item.title, db.fileOf(id))
  const img = nativeImage.createFromPath(file)
  const { width, height } = img.getSize(),
    ratio = Math.min(160 / width, 120 / height, 1)
  const icon = img.resize({
    width: Math.max(1, Math.round(width * ratio)),
    height: Math.max(1, Math.round(height * ratio)),
  })
  if (test) global.testDrag = { file, icon: icon.getSize() }
  else sender.startDrag({ file, icon })
}
function pin(data) {
  const size = picture(data).getSize(),
    ratio = Math.min(640 / size.width, 500 / size.height, 1)
  panel(
    'pin',
    { data },
    {
      width: Math.max(100, Math.round(size.width * ratio)),
      height: Math.max(80, Math.round(size.height * ratio)),
    },
  )
}
async function files(paths, revision) {
  if (!paths.length) return
  if (revision && paths.length !== 1) throw Error('Choose one still image for a revision.')
  for (const file of paths) {
    if (!path.isAbsolute(file) || !fs.statSync(file, { throwIfNoEntry: false })?.isFile())
      throw Error('Choose existing local files. Nothing was imported.')
  }
  // Copy privately, then commit the whole selection once. Decoding can fail
  // mid-batch. OCR, thumbnails and open events must not see partial imports.
  const staged = []
  function stage(data, opts) {
    const item = db.stage(data, opts)
    staged.push(item)
    return item
  }
  try {
    for (const file of paths) {
      const type = path.extname(file).toLowerCase().slice(1)
      if (revision && (!formats.includes(type) || ['mp4', 'mov', 'gif'].includes(type)))
        throw Error('Choose a still image for a revision.')
      const opts = {
        title: path.basename(file, path.extname(file)),
        revision,
        region: revision ? db.get(revision).region : undefined,
      }
      if (!formats.includes(type)) stage(file, { ...opts, type: 'file', extension: type })
      else if (['gif', 'mp4'].includes(type)) stage(file, { ...opts, type })
      else {
        const img = nativeImage.createFromPath(file)
        if (type === 'mov' || img.isEmpty()) await movies.importFile(file, type === 'mov', { ...opts, stage })
        else stage(img.toPNG(), opts)
      }
    }
    db.publish(staged)
  } catch (err) {
    db.unstage(staged)
    throw err
  }
  send('libraryChanged')
  for (const item of staged) if (item.type === 'png') indexImage(item)
  return staged.at(-1).id
}
function ingest(argv) {
  // Development launches can include Chromium flags before the project path.
  const paths = argv.filter(
    (s) => path.isAbsolute(s) && s !== process.execPath && (app.isPackaged || s !== app.getAppPath()),
  )
  if (!ready) {
    pending.push(...argv)
    return
  }
  if (capture?.busy) {
    send('busy')
    return
  }
  if (!paths.length) {
    command(taskFrom(argv))
    return
  }
  files(paths)
    .then((id) => {
      show()
      send('edit', { id })
    })
    .catch(issue)
}
app.on('second-instance', (_e, argv) => ingest(argv.slice(app.isPackaged ? 1 : 2)))
app.on('open-file', (e, p) => {
  e.preventDefault()
  ingest([p])
})
let copyRequest
function sequence() {
  return !test && process.platform === 'win32' ? require('./lib/win32.cjs').sequence() : null
}
async function sharing(d) {
  if (d.action !== 'enqueue') return shares.run(d)
  const stamp = sequence(),
    created = Date.now()
  const id = await shares.run(d)
  copyRequest = { id, stamp, created }
  return id
}
function linkCompleted(job) {
  const eligible =
    copyRequest?.id === job.id &&
    copyRequest.stamp !== null &&
    !job.failures &&
    Date.now() - copyRequest.created < 15000 &&
    sequence() === copyRequest.stamp
  if (!eligible) return
  copyRequest = null
  clipboard
    .writeText(job.url)
    .then(() => send('copiedLink'))
    .catch(issue)
}
const actions = {
  ready: () => {
    ready = true
    if (pending.length) setImmediate(() => ingest(pending.splice(0)))
    return settings()
  },
  image: (id) => fs.readFileSync(db.fileOf(id)),
  list: () => db.list(),
  pendingEdits: () => db.items.filter((v) => v.type === 'png' && v.marks.length && !v.ocr).map((v) => v.id),
  marks: (id) => db.get(id).marks,
  item: (id) => {
    for (const p of aux.values()) if (p.role === 'preview' && p.data.id === id) p.win.close()
    return db.get(id)
  },
  update: ({ id, ...patch }) => db.update(id, { title: patch.title, marks: patch.marks }),
  remove: (id) => {
    db.remove(id)
    drags.forget(id)
  },
  scan: ({ id, data, marks }) => {
    const v = db.get(id)
    if (JSON.stringify(v.marks) === JSON.stringify(marks)) return indexImage(v, bytes(data))
  },
  layout,
  show,
  sample: ({ before, after }) => {
    const a = add(bytes(before), { title: 'Dolomites weekend' })
    return add(bytes(after), { revision: a.id }).id
  },
  import: async ({ paths, revision } = {}) => {
    if (!paths) {
      const result = await dialog.showOpenDialog(main, {
        properties: revision ? ['openFile'] : ['openFile', 'multiSelections'],
        filters: revision
          ? [{ name: 'Still images', extensions: formats.filter((t) => !['mp4', 'mov', 'gif'].includes(t)) }]
          : [
              { name: 'All files', extensions: ['*'] },
              { name: 'Images and recordings', extensions: formats },
            ],
      })
      if (result.canceled) return
      paths = result.filePaths
    }
    return files(paths, revision)
  },
  paste: async () => {
    const img = await clipboard.readImage().catch(() => nativeImage.createEmpty())
    if (!img.isEmpty()) return add(img.toPNG(), { title: 'Pasted image' }).id
    const paths = test ? [] : capture.clipboardFiles()
    if (paths.length) return files(paths)
    throw Error('Copy an image or file first.')
  },
  copy: (data) => clipboard.writeImage(picture(data)),
  text: (t) => clipboard.writeText(t),
  pin,
  fileCopy: (id) => capture.copyFile(db.fileOf(id)),
  save: async ({ id, data, type = 'png', name = 'Lumado', reveal = false }) => {
    if (id) type = suffix(db.get(id))
    else if (!['png', 'jpg', 'mp4', 'gif', 'srt'].includes(type)) throw Error('Unsupported format')
    const r = await dialog.showSaveDialog(main, {
      defaultPath: fileName(name) + '.' + type,
      filters: [{ name: type.toUpperCase(), extensions: [type] }],
    })
    if (!r.canceled) {
      if (id) fs.copyFileSync(db.fileOf(id), r.filePath)
      else atomic(r.filePath, bytes(data))
      if (reveal) shell.showItemInFolder(r.filePath)
      return true
    }
  },
  recorderStatus: updateTray,
  findTray: () => {
    let rect
    try {
      rect = tray?.getBounds()
    } catch {}
    if (!rect?.width || !rect.height) return false
    const { workArea: work } = screen.getDisplayMatching(rect)
    const bounds = dropBounds(work, rect)
    const win = panel(
      'locate',
      {
        above: rect.y < bounds.y,
        offset: Math.max(16, Math.min(bounds.width - 16, rect.x + rect.width / 2 - bounds.x)),
      },
      { ...bounds, height: 108, resizable: false },
    )
    if (bounds.y > work.y + work.height / 2) win.setPosition(bounds.x, bounds.y + 30)
    setTimeout(() => {
      if (!win.isDestroyed()) win.close()
    }, 6500)
    return true
  },
  dropTarget,
  prefs: () => settings(),
  updates: async () => {
    availableRelease = null
    const result = await updates.check()
    if (result.newer) availableRelease = result.latest
    return result
  },
  release: () => {
    if (!availableRelease) throw Error('Check for Windows updates first.')
    return shell.openExternal(updates.releasePage + 'windows-v' + availableRelease)
  },
  settings: (s) => {
    if (!test && process.platform === 'win32')
      app.setLoginItemSettings({ openAtLogin: s.launch, name: 'Lumado', args: ['--background'] })
    prefs = { ...prefs, after: s.after, keys: s.keys, launch: s.launch }
    atomic(prefFile, JSON.stringify(prefs))
    shortcuts()
    return settings()
  },
  open: (what) => {
    if (what === 'library') return shell.openPath(db.dir)
    if (what === 'guide') return shell.openPath(path.join(__dirname, 'guide.html'))
    const urls = {
      mic: 'ms-settings:privacy-microphone',
      camera: 'ms-settings:privacy-webcam',
      startup: 'ms-settings:startupapps',
      tray: 'ms-settings:taskbar',
    }
    if (!Object.hasOwn(urls, what)) throw Error('Unknown destination')
    return shell.openExternal(urls[what])
  },
  quit: () => app.quit(),
  capture: (d) => capture.run(d),
  record: async (d) => {
    const result = await capture.record(d)
    if (d.action === 'end') updateTray('idle')
    return result
  },
  scroll: (d) => capture.scroll(d),
  media: (d) => movies.run(d),
  sharing,
}
ipcMain.handle('studio', async (e, name, data) => {
  if (!e.senderFrame || e.senderFrame !== e.sender.mainFrame) throw Error('Unexpected frame')
  const entry = aux.get(e.sender.id)
  if (entry) {
    if (name === 'init') {
      entry.win.showInactive()
      if (entry.role === 'select' && entry.data.active) entry.win.focus()
      return entry.data
    }
    if (name === 'close') {
      entry.win.close()
      return
    }
    if (entry.role === 'drop' && name === 'import') {
      if (capture.busy) throw Error('Finish your capture first.')
      if (!Array.isArray(data?.paths) || !data.paths.length) throw Error('Drop files here.')
      const id = await files(data.paths)
      show()
      send('edit', { id })
      if (!entry.win.isDestroyed()) entry.win.close()
      return
    }
    if (entry.role === 'select' && name === 'choose') return capture.choose(entry, data)
    if (entry.role === 'preview' && name === 'drag') return dragOut(entry.data.id, e.sender)
    if (entry.role === 'preview' && name === 'preview') {
      const id = entry.data.id
      entry.win.close()
      if (db.get(id).marks.length) {
        show()
        send('edit', { id })
        return
      }
      if (data === 'copy') return actions.copy(fs.readFileSync(db.fileOf(id)))
      if (data === 'pin') return pin(fs.readFileSync(db.fileOf(id)))
      if (data === 'save') return actions.save({ id })
      show()
      send('edit', { id, share: data === 'share' })
      return
    }
    throw Error('Unsupported panel command')
  }
  if (e.sender !== main.webContents || !Object.hasOwn(actions, name)) throw Error('Unknown command')
  return actions[name](data)
})
app
  .whenReady()
  .then(() => {
    db = new Library(path.join(dir, 'Library'))
    prefs = json(prefFile, defaults)
    drags = dragFiles(dir)
    nativeTheme.on('updated', () => {
      for (const win of BrowserWindow.getAllWindows()) win.setBackgroundColor(backdrop())
    })
    movies = media({ dir, db, add })
    shares = createQueue({ dir, db, safeStorage, completed: linkCompleted, changed: () => send('queue') })
    Menu.setApplicationMenu(null)
    main = windowFor({ width: 462, height: 708, minWidth: 402, minHeight: 480 })
    main.on('close', (e) => {
      if (quitting) return
      e.preventDefault()
      if (capture.busy) {
        send('busy')
        return
      }
      main.hide()
    })
    main.webContents.on('render-process-gone', () => {
      capture.abort()
      updateTray('idle')
      ready = false
      main.reload()
      show()
    })
    const fixture =
      test && process.env.LUMADO_FRAMES ? require('./test/frames.cjs').fixture(nativeImage, dir) : undefined
    capture = createCapture({ main, db, panel, deliver, send, show, add, issue, fixture })
    protocol.handle('lumado', (req) => {
      const url = new URL(req.url)
      if (url.hostname !== 'original' || !/^\/[a-f0-9-]{36}$/.test(url.pathname))
        return new Response('', { status: 404 })
      try {
        const id = url.pathname.slice(1)
        // Generic attachments are copy/save only. Never render active file contents.
        if (db.get(id).type === 'file') return new Response('', { status: 404 })
        return net.fetch(pathToFileURL(db.fileOf(id)).href, { headers: req.headers })
      } catch {
        return new Response('', { status: 404 })
      }
    })
    session.defaultSession.setPermissionRequestHandler((wc, p, cb) =>
      cb(wc === main.webContents && ['media', 'display-capture', 'clipboard-sanitized-write'].includes(p)),
    )
    session.defaultSession.setDisplayMediaRequestHandler((req, cb) => capture.audio(req, cb))
    if (!test) {
      tray = new Tray(nativeImage.createFromPath(icon).resize({ width: 24, height: 24 }))
      tray.on('click', () => command('quick'))
      updateTray('idle')
      if (process.platform === 'win32' && app.isPackaged) {
        try {
          const shortcut = path.join(
            app.getPath('appData'),
            'Microsoft',
            'Windows',
            'Start Menu',
            'Programs',
            'Lumado.lnk',
          )
          if (fs.existsSync(shortcut) && !associateShortcut(shell, shortcut, process.execPath))
            console.warn('Start menu shortcut is unassociated.')
        } catch {
          console.warn('Start menu shortcut is unavailable.')
        }
        try {
          if (!app.setUserTasks(jumpList(process.execPath))) console.warn('Taskbar actions are unavailable.')
        } catch {
          console.warn('Taskbar actions are unavailable.')
        }
      }
    } else {
      global.testTray = {
        actions: () => trayActions(phase),
        choose: (action) => {
          if (!Object.hasOwn(trayActions(phase), action)) throw Error('Action unavailable')
          command(action)
        },
      }
    }
    shortcuts()
    main.once('ready-to-show', () => {
      if (!process.argv.includes('--background')) show()
    })
    main.loadFile(html)
    const args = process.argv.slice(app.isPackaged ? 1 : 2)
    if (args.some((a) => a.startsWith('--lumado-task=') || path.isAbsolute(a))) ingest(args)
    db.items.filter((v) => v.type === 'png' && !v.ocr && !v.marks.length).forEach((item) => indexImage(item))
  })
  .catch((e) => {
    if (!test) dialog.showErrorBox('Lumado', e.message)
    console.error(e)
    app.exit(1)
  })
app.on('before-quit', (e) => {
  if (
    !quitting &&
    !test &&
    capture?.busy &&
    dialog.showMessageBoxSync({
      type: 'warning',
      buttons: ['Keep capturing', 'Quit Lumado'],
      defaultId: 0,
      cancelId: 0,
      message: 'A capture is still in progress. Finish it before quitting to avoid losing the latest frames.',
    }) === 0
  ) {
    e.preventDefault()
    return
  }
  quitting = true
  capture?.abort()
  globalShortcut.unregisterAll()
  shares?.stop()
  drags?.clear()
  ocr.stop()
})
app.on('window-all-closed', () => {
  if (quitting) app.quit()
})
