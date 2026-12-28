// Windows desktop API is loaded only on Windows, in the main process.
const ffi = require('koffi')
const user = ffi.load('user32.dll'),
  gdi = ffi.load('gdi32.dll')
const getDC = user.func('void* GetDC(void*)'),
  release = user.func('int ReleaseDC(void*, void*)')
const create = gdi.func('void* CreateCompatibleDC(void*)'),
  bitmap = gdi.func('void* CreateCompatibleBitmap(void*,int,int)')
const select = gdi.func('void* SelectObject(void*,void*)'),
  del = gdi.func('int DeleteObject(void*)'),
  delDC = gdi.func('int DeleteDC(void*)')
const bitBlt = gdi.func('int BitBlt(void*,int,int,int,int,void*,int,int,uint32_t)')
const getBits = gdi.func('int GetDIBits(void*,void*,uint32_t,uint32_t,_Out_ uint8_t*,void*,uint32_t)')
const rect = user.func('int GetWindowRect(uintptr_t,_Out_ int32_t*)')
// The window rectangle includes invisible resize borders, which PrintWindow
// leaves black. The compositor reports the frame people actually see.
const frameBounds = ffi
  .load('dwmapi.dll')
  .func('int DwmGetWindowAttribute(uintptr_t,uint32_t,_Out_ int32_t*,uint32_t)')
function visibleFrame(hwnd, [left, top, right, bottom]) {
  const whole = { x: 0, y: 0, width: right - left, height: bottom - top }
  const frame = new Int32Array(4)
  if (frameBounds(hwnd, 9, frame, frame.byteLength) !== 0) return whole
  const x = Math.max(left, frame[0]),
    y = Math.max(top, frame[1])
  const width = Math.min(right, frame[2]) - x,
    height = Math.min(bottom, frame[3]) - y
  return width > 0 && height > 0 ? { x: x - left, y: y - top, width, height } : whole
}
function crop(pixels, stride, { x, y, width, height }) {
  const out = Buffer.alloc(width * height * 4)
  for (let row = 0; row < height; row++) {
    const from = ((y + row) * stride + x) * 4
    pixels.copy(out, row * width * 4, from, from + width * 4)
  }
  return out
}
const print = user.func('int PrintWindow(uintptr_t,void*,uint32_t)')
const info = user.func('int GetCursorInfo(_Inout_ uint8_t*)'),
  icon = user.func('int DrawIconEx(void*,int,int,uintptr_t,int,int,uint32_t,void*,uint32_t)')
const iconInfo = user.func('int GetIconInfo(uintptr_t,_Out_ uint8_t*)')
const pressed = user.func('int16_t GetAsyncKeyState(int)')
// Electron reports logical bounds. Use an interior point to identify
// the physical monitor even when adjacent displays have different scales.
const monitorFromRect = user.func('uintptr_t MonitorFromRect(const int32_t*, uint32_t)')
const getMonitorInfo = user.func('int GetMonitorInfoW(uintptr_t, _Inout_ int32_t*)')
function monitorBounds({ x, y }) {
  const handle = monitorFromRect(new Int32Array([x, y, x + 1, y + 1]), 0)
  const info = new Int32Array(10)
  info[0] = info.byteLength
  if (
    !handle ||
    !getMonitorInfo(handle, info) ||
    info[3] <= info[1] ||
    info[4] <= info[2] ||
    x < info[1] ||
    x >= info[3] ||
    y < info[2] ||
    y >= info[4]
  )
    throw Error('The display changed. Select the area again.')
  return { x: info[1], y: info[2], width: info[3] - info[1], height: info[4] - info[2] }
}
function grab(region, options = {}) {
  let { x, y, width, height } = region
  const hwnd = options.hwnd
  let visible
  if (hwnd) {
    const bounds = new Int32Array(4)
    if (!rect(hwnd, bounds)) throw Error('This window is no longer available.')
    width = bounds[2] - bounds[0]
    height = bounds[3] - bounds[1]
    visible = visibleFrame(hwnd, bounds)
  }
  if (width < 1 || height < 1 || width * height > 60000000) throw Error('This capture size is unsupported.')
  const dc = getDC(null),
    mem = create(dc),
    bm = bitmap(dc, width, height)
  let prev
  try {
    if (!dc || !bm || !mem) throw Error('Unable to allocate the capture surface.')
    prev = select(mem, bm)
    if (!(hwnd ? print(hwnd, mem, 2) : bitBlt(mem, 0, 0, width, height, dc, x, y, 0x40cc0020)))
      throw Error('Capture unavailable. Try another window or display.')
    let mouse = null
    if (options.cursor || options.effects) {
      const ci = Buffer.alloc(24)
      ci.writeUInt32LE(24)
      if (info(ci)) {
        const mx = ci.readInt32LE(16) - x,
          my = ci.readInt32LE(20) - y
        if (mx >= 0 && my >= 0 && mx < width && my < height) {
          mouse = { x: mx, y: my, down: options.effects && !!(pressed(1) & 0x8000) }
          if (options.cursor && ci.readUInt32LE(4) & 1) {
            const cursor = ci.readBigUInt64LE(8),
              hot = Buffer.alloc(32)
            if (iconInfo(cursor, hot)) {
              for (const offset of [16, 24]) {
                const object = hot.readBigUInt64LE(offset)
                if (object) del(ffi.decode(hot.subarray(offset), 'void*'))
              }
            }
            icon(mem, mx - hot.readUInt32LE(4), my - hot.readUInt32LE(8), cursor, 0, 0, 0, null, 3)
          }
        }
      }
    }
    select(mem, prev)
    prev = null
    const hdr = Buffer.alloc(40)
    hdr.writeUInt32LE(40)
    hdr.writeInt32LE(width, 4)
    hdr.writeInt32LE(-height, 8)
    hdr.writeUInt16LE(1, 12)
    hdr.writeUInt16LE(32, 14)
    let pixels = Buffer.alloc(width * height * 4)
    if (getBits(dc, bm, 0, height, pixels, hdr, 0) !== height)
      throw Error('Could not read the captured pixels.')
    if (visible && (visible.width !== width || visible.height !== height)) {
      pixels = crop(pixels, width, visible)
      width = visible.width
      height = visible.height
    }
    const words = new Uint32Array(pixels.buffer, pixels.byteOffset, pixels.length / 4)
    for (let i = 0; i < words.length; i++) words[i] |= 0xff000000
    return { pixels, width, height, mouse }
  } finally {
    if (prev) select(mem, prev)
    if (bm) del(bm)
    if (mem) delDC(mem)
    if (dc) release(null, dc)
  }
}
module.exports = { grab, monitorBounds }
// Explorer uses CF_HDROP for file transfers. Windows takes ownership only on success.
const kernel = ffi.load('kernel32.dll'),
  shell32 = ffi.load('shell32.dll')
const open = user.func('int OpenClipboard(uintptr_t)'),
  close = user.func('int CloseClipboard()')
const setData = user.func('void* SetClipboardData(uint32_t,void*)'),
  getData = user.func('void* GetClipboardData(uint32_t)')
const empty = user.func('int EmptyClipboard()'),
  alloc = kernel.func('void* GlobalAlloc(uint32_t,size_t)')
const lock = kernel.func('void* GlobalLock(void*)'),
  unlock = kernel.func('int GlobalUnlock(void*)'),
  free = kernel.func('void* GlobalFree(void*)')
const query = shell32.func('uint32_t DragQueryFileW(void*, uint32_t, _Out_ uint16_t*, uint32_t)')
const moveMemory = ffi.load('msvcrt.dll').func('void* memcpy(void*,const void*,size_t)')
const sequence = user.func('uint32_t GetClipboardSequenceNumber()')
function fileClipboard(handle, path) {
  if (!open(handle.readBigUInt64LE())) throw Error('The clipboard is busy. Try again.')
  try {
    if (!path) {
      const src = getData(15),
        files = []
      if (!src) return files
      const count = query(src, 0xffffffff, null, 0)
      for (let i = 0; i < count; i++) {
        const n = query(src, i, null, 0),
          buf = Buffer.alloc(2 * (n + 1))
        if (query(src, i, buf, n + 1) === n) files.push(buf.toString('utf16le', 0, 2 * n))
      }
      return files
    }
    const data = Buffer.concat([Buffer.alloc(20), Buffer.from(path + '\0\0', 'utf16le')])
    data.writeUInt32LE(20)
    data.writeUInt32LE(1, 16)
    let memory = alloc(2, data.length)
    try {
      const p = memory && lock(memory)
      if (!p) throw Error('Could not allocate the clipboard.')
      try {
        moveMemory(p, data, data.length)
      } finally {
        unlock(memory)
      }
      if (!empty() || !setData(15, memory)) throw Error('Could not copy the file.')
      memory = null
    } finally {
      if (memory) free(memory)
    }
  } finally {
    close()
  }
}
Object.assign(module.exports, { fileClipboard, sequence })
