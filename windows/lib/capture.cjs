const { desktopCapturer, screen, nativeImage, clipboard } = require('electron')
const { Stitcher } = require('./scroll.cjs')
const wait = (n) => new Promise((r) => setTimeout(r, n))
function createCapture({ main, db, panel, deliver, send, show, add, issue, fixture }) {
  let session = null,
    choices = [],
    windowIds = new Set()
  const displays = () =>
    fixture
      ? fixture.displays
      : screen.getAllDisplays().map((d, i) => {
          const origin = screen.dipToScreenPoint({ x: d.bounds.x, y: d.bounds.y })
          const { width, height } = d.size
          return {
            id: String(d.id),
            name: d.label || 'Display ' + (i + 1),
            bounds: d.bounds,
            scale: d.scaleFactor,
            ...origin,
            width: Math.round(width * d.scaleFactor),
            height: Math.round(height * d.scaleFactor),
          }
        })
  function validate(region) {
    const d = displays().find((d) => d.id === region.id)
    if (
      !d ||
      region.x < d.x ||
      region.y < d.y ||
      region.x + region.width > d.x + d.width ||
      region.y + region.height > d.y + d.height ||
      region.scale !== d.scale ||
      d.x !== region.originX ||
      d.y !== region.originY
    )
      throw Error('The display changed. Select the area again.')
  }
  function grab(region, o) {
    if (fixture) return fixture.frame(region, o)
    if (process.platform !== 'win32') throw Error('Run the Windows build to capture a screen.')
    return require('./win32.cjs').grab(region, o)
  }
  const image = (frame) =>
    nativeImage.createFromBitmap(frame.pixels, { width: frame.width, height: frame.height })
  const pixelRect = (d, r = { x: 0, y: 0, width: 1, height: 1 }) => {
    const x = Math.round(r.x * d.width),
      y = Math.round(r.y * d.height)
    return {
      id: d.id,
      scale: d.scale,
      originX: d.x,
      originY: d.y,
      x: d.x + x,
      y: d.y + y,
      width: Math.round((r.x + r.width) * d.width) - x,
      height: Math.round((r.y + r.height) * d.height) - y,
    }
  }
  function abort() {
    session = null
    for (const c of choices.splice(0)) if (!c.win.isDestroyed()) c.win.destroy()
  }
  async function run({ mode, id, window: win, options }) {
    if (session) throw Error('Finish the previous capture first.')
    try {
      if (mode === 'window' && !win) {
        const sources = fixture
          ? fixture.windows
          : await desktopCapturer.getSources({
              types: ['window'],
              thumbnailSize: { width: 180, height: 120 },
            })
        const windows = sources
          .filter((s) => !s.name.startsWith('Lumado') && /^window:\d+:/.test(s.id))
          .map((s) => ({ id: s.id, title: s.name, preview: s.thumbnail.toDataURL() }))
        windowIds = new Set(windows.map((w) => w.id))
        show()
        send('windows', { windows })
        return
      }
      session = { mode, options }
      const pointer = fixture
        ? fixture.displays[0]
        : screen.getDisplayNearestPoint(screen.getCursorScreenPoint())
      main.hide()
      await wait(180)
      if (!session) return
      if (mode === 'window') {
        if (!windowIds.delete(win)) throw Error('Choose the window again.')
        const frame = grab({}, { hwnd: BigInt(win.split(':')[1]) })
        abort()
        return deliver(add(image(frame).toPNG(), { title: 'Window' }))
      }
      if (mode === 'recapture' || mode === 'display') {
        const region =
          mode === 'recapture'
            ? db.get(id).region
            : pixelRect(displays().find((d) => d.id === String(pointer.id)))
        validate(region)
        const data = image(grab(region)).toPNG()
        abort()
        return deliver(
          add(data, { region, revision: mode === 'recapture' ? id : null, title: 'Display' }),
          mode === 'recapture' ? 'editor' : undefined,
        )
      }
      const ds = displays().filter((d) => !options?.display || d.id === options.display)
      if (!ds.length) throw Error('Display unavailable')
      if (mode === 'recordDisplay') {
        return startRecording(pixelRect(ds[0]))
      }
      const frames = ds.map((d) => ({ d, img: image(grab(d)) }))
      for (const { d, img } of frames) {
        const data = {
          active: d.id === String(pointer.id) || ds.length === 1,
          photo: img.toPNG(),
          scale: d.scale,
        }
        const win = panel('select', data, {
          ...d.bounds,
          resizable: false,
          movable: false,
          hasShadow: false,
          enableLargerThanScreen: true,
        })
        win.setAlwaysOnTop(true, 'screen-saver')
        win.setBounds(d.bounds)
        choices.push({ win, img, d })
      }
    } catch (e) {
      abort()
      show()
      throw e
    }
  }
  function startRecording(region) {
    if (Math.min(region.width, region.height) < 48) throw Error('Choose a larger recording area.')
    session.region = region
    send('start-recording', { options: session.options, region, gif: session.options.gif })
  }
  function choose({ win }, selection) {
    const choice = choices.find((c) => c.win === win)
    if (!choice) return
    for (const c of choices.splice(0)) c.win.destroy()
    if (!selection) {
      abort()
      show()
      return
    }
    try {
      const { d, img } = choice,
        region = pixelRect(d, selection)
      validate(region)
      const crop = img.crop({
        x: region.x - d.x,
        y: region.y - d.y,
        width: region.width,
        height: region.height,
      })
      const { mode } = session
      if (mode === 'recordArea') return startRecording(region)
      if (mode === 'scroll') {
        session.region = region
        session.stitch = new Stitcher(crop.toBitmap(), region.width, region.height)
        send('control', { height: region.height })
        return
      }
      abort()
      deliver(
        add(crop.toPNG(), { region, title: 'Screenshot' }),
        mode === 'annotate' ? 'annotate' : undefined,
      )
    } catch (e) {
      abort()
      issue(e)
    }
  }
  async function scroll(action) {
    const take = session
    if (!take?.stitch) throw Error('No active scroll')
    const { stitch, region } = take
    if (action === 'cancel') {
      abort()
      return
    }
    if (action !== 'keep') {
      validate(region)
      const next = grab(region).pixels
      if (action === 'finish') {
        await wait(300)
        if (session !== take) return
        const final = grab(region).pixels
        if (!final.equals(next)) return { state: 'moving', height: stitch.height, count: stitch.count }
      }
      const state = stitch.append(next)
      if (action !== 'finish' || ['full', 'lost'].includes(state))
        return { state, height: stitch.height, count: stitch.count }
    }
    const id = add(image(stitch).toPNG(), { title: 'Scrolling screenshot' }).id
    abort()
    return { id }
  }
  async function record({ action, options }) {
    if (action === 'displays') return displays()
    if (action === 'area' || action === 'display')
      return run({ mode: action === 'area' ? 'recordArea' : 'recordDisplay', options })
    if (action === 'end') {
      abort()
      return
    }
    if (!session?.region || !session.mode.startsWith('record')) throw Error('Choose a display first.')
    validate(session.region)
    const { cursor, halo, rings, zoom } = session.options
    const frame = grab(session.region, { cursor, effects: halo || rings || zoom })
    return { bytes: image(frame).toJPEG(93), mouse: frame.mouse }
  }
  async function audio(req, cb) {
    try {
      if (req.frame !== main.webContents.mainFrame || !session?.options?.system || !req.audioRequested)
        return cb({})
      const sources = await desktopCapturer.getSources({
        types: ['screen'],
        thumbnailSize: { width: 0, height: 0 },
      })
      const video = sources.find((d) => d.display_id === session.region.id)
      cb(video ? { video, audio: 'loopback' } : {})
    } catch {
      cb({})
    }
  }
  function transfer(file) {
    if (process.platform !== 'win32') throw Error('File clipboard requires Windows.')
    return require('./win32.cjs').fileClipboard(main.getNativeWindowHandle(), file)
  }
  return {
    get busy() {
      return !!session
    },
    choose,
    run,
    scroll,
    record,
    audio,
    abort,
    clipboardFiles: () => transfer(),
    copyFile: transfer,
  }
}
module.exports = { createCapture }
