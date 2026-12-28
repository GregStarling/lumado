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
} = require('electron')
const fs = require('node:fs'),
  path = require('node:path'),
  { pathToFileURL } = require('node:url')
const { Library, atomic, json } = require('./lib/store.cjs')
const ocr = require('./lib/ocr.cjs')
const { media } = require('./lib/media.cjs')
const { createQueue } = require('./lib/sharing.cjs')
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
app.setAppUserModelId('app.lumado.windows')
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
  ready = false,
  keyErrors = [],
  pending = []
const aux = new Map()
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
    main.setMinimumSize(300, 74)
    main.setSize(482, 224)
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
function windowFor(options) {
  const win = new BrowserWindow({
    show: false,
    icon,
    title: 'Lumado',
    backgroundColor: '#ffffff',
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
  return { ...prefs, keyErrors, share: shares.settings() }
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
  if (capture?.busy && action !== 'stop') {
    show()
    return
  }
  if (['quick', 'library', 'settings', 'record', 'gif'].includes(action)) show()
  send(action, extra)
}
function add(data, options) {
  const item = db.add(data, options)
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
  const ids = []
  for (const file of paths) {
    if (!path.isAbsolute(file) || !fs.statSync(file).isFile()) throw Error('Choose a local file.')
    const type = path.extname(file).toLowerCase().slice(1)
    if (!formats.includes(type)) throw Error('Choose an image or movie.')
    if (revision && ['mp4', 'mov', 'gif'].includes(type)) throw Error('Choose a still image for a revision.')
    const opts = {
      title: path.basename(file, path.extname(file)),
      revision,
      region: revision ? db.get(revision).region : undefined,
    }
    if (['gif', 'mp4'].includes(type)) ids.push(add(file, { ...opts, type }).id)
    else {
      const img = nativeImage.createFromPath(file)
      if (type === 'mov' || img.isEmpty()) ids.push((await movies.importFile(file, type === 'mov', opts)).id)
      else ids.push(add(img.toPNG(), opts).id)
    }
  }
  return ids.at(-1)
}
function ingest(argv) {
  const paths = argv.filter(
    (s) => path.isAbsolute(s) && formats.includes(path.extname(s).slice(1).toLowerCase()),
  )
  if (!ready) {
    pending.push(...paths)
    return
  }
  if (capture?.busy) {
    send('busy')
    return
  }
  if (!paths.length) {
    command('quick')
    return
  }
  files(paths)
    .then((id) => {
      show()
      send('edit', { id })
    })
    .catch(issue)
}
app.on('second-instance', (_e, argv) => ingest(argv))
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
    setTimeout(() => {
      if (pending.length) ingest(pending.splice(0))
    }, 160)
    return settings()
  },
  image: (id) => fs.readFileSync(db.fileOf(id)),
  list: () => db.list(),
  item: (id) => {
    for (const p of aux.values()) if (p.role === 'preview' && p.data.id === id) p.win.close()
    return db.get(id)
  },
  update: ({ id, ...patch }) => db.update(id, { title: patch.title, marks: patch.marks }),
  remove: (id) => db.remove(id),
  scan: ({ id, data, marks }) => {
    const v = db.get(id)
    if (JSON.stringify(v.marks) === JSON.stringify(marks)) indexImage(v, bytes(data))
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
        filters: [
          {
            name: 'Images and recordings',
            extensions: revision ? formats.filter((t) => !['mp4', 'mov', 'gif'].includes(t)) : formats,
          },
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
    if (!['png', 'jpg', 'mp4', 'gif', 'srt'].includes(type)) throw Error('Unsupported format')
    const r = await dialog.showSaveDialog(main, {
      defaultPath: name.replace(/[<>:"/\\|?*]/g, '-').slice(0, 110) + '.' + type,
      filters: [{ name: type.toUpperCase(), extensions: [type] }],
    })
    if (!r.canceled) {
      if (id) fs.copyFileSync(db.fileOf(id), r.filePath)
      else atomic(r.filePath, bytes(data))
      if (reveal) shell.showItemInFolder(r.filePath)
      return true
    }
  },
  prefs: () => settings(),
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
      versions: 'https://github.com/GregStarling/lumado/releases',
    }
    if (!Object.hasOwn(urls, what)) throw Error('Unknown destination')
    return shell.openExternal(urls[what])
  },
  quit: () => app.quit(),
  capture: (d) => capture.run(d),
  record: (d) => capture.record(d),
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
    if (entry.role === 'select' && name === 'choose') return capture.choose(entry, data)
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
        return net.fetch(pathToFileURL(db.fileOf(url.pathname.slice(1))).href, { headers: req.headers })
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
      tray.setToolTip('Lumado • Quick Capture')
      tray.on('click', () => command('quick'))
      tray.setContextMenu(
        Menu.buildFromTemplate([
          ...Object.entries({
            quick: 'Quick Capture',
            screenshot: 'Screenshot',
            annotate: 'Annotate',
            window: 'Window',
            display: 'Full screen',
            scroll: 'Scrolling screenshot',
            record: 'Record',
            gif: 'GIF',
            library: 'Library',
            settings: 'Settings',
          }).map(([name, label]) => ({ label, click: () => command(name) })),
          { type: 'separator' },
          { label: 'Quit Lumado', click: () => app.quit() },
        ]),
      )
    }
    shortcuts()
    main.once('ready-to-show', () => {
      if (!process.argv.includes('--background')) show()
    })
    main.loadFile(html)
    ingest(process.argv.slice(app.isPackaged ? 1 : 2))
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
  ocr.stop()
})
app.on('window-all-closed', () => {
  if (quitting) app.quit()
})
