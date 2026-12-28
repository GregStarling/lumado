const test = require('node:test'),
  assert = require('node:assert/strict'),
  vm = require('node:vm'),
  fs = require('node:fs'),
  koffi = require('koffi')
test('parse all Windows bindings, exercise synthetic BGRA, cursor exclusion, window sizing and cleanup', () => {
  const src = fs.readFileSync(require.resolve('../lib/win32.cjs'), 'utf8')
  const calls = []
  let fail = false
  const library = {
    func(signature) {
      const fn = koffi.proto(signature)
      const name = signature.split('(')[0].split(' ').pop()
      assert.ok(fn)
      return (...args) => {
        calls.push(name)
        switch (name) {
          case 'MonitorFromRect':
            assert.deepEqual(Array.from(args[0]), [-910, 300, -909, 301])
            return fail ? 0 : 719
          case 'GetMonitorInfoW':
            assert.equal(args[0], 719)
            assert.equal(args[1][0], 40)
            args[1].set([40, -1919, -280, 0, 800])
            return 1
          case 'GetWindowRect':
            args[1].set([-300, 10, -120, 280])
            return 1
          case 'GetDIBits':
            assert.equal(args[4].length, args[3] * 4 * args[5].readInt32LE(4))
            assert.equal(args[5].readInt32LE(8), -args[3])
            args[4][0] = 84
            return fail ? 0 : args[3]
          case 'GetCursorInfo':
            args[0].writeUInt32LE(1, 4)
            args[0].writeInt32LE(101, 16)
            args[0].writeInt32LE(12, 20)
            return 1
          default:
            return 1
        }
      }
    },
  }
  const context = {
    module: { exports: {} },
    require: () => ({ load: () => library }),
    Buffer,
    Uint32Array,
    Int32Array,
    Error,
  }
  vm.runInNewContext(src, context)
  const { grab, monitorBounds } = context.module.exports
  assert.deepEqual(
    { ...monitorBounds({ x: -910, y: 300 }) },
    { x: -1919, y: -280, width: 1919, height: 1080 },
  )
  const region = { width: 200, height: 121, x: 28, y: 0 }
  let frame = grab(region)
  assert.equal(frame.pixels[0], 84)
  assert.equal(frame.pixels[3], 255)
  assert.ok(!calls.includes('GetCursorInfo'))
  assert.ok(!calls.includes('GetAsyncKeyState'))
  frame = grab(region, { cursor: true, effects: true })
  assert.equal(frame.mouse.x, 73)
  assert.ok(calls.includes('DrawIconEx'))
  frame = grab({}, { hwnd: 42n })
  assert.equal(frame.width, 180)
  assert.equal(frame.height, 270)
  assert.ok(calls.includes('PrintWindow'))
  fail = true
  assert.throws(() => monitorBounds({ x: -910, y: 300 }), /display changed/)
  assert.throws(() => grab(region))
  for (const f of ['DeleteObject', 'DeleteDC', 'ReleaseDC'])
    assert.equal(calls.filter((x) => x === f).length, 4)
})
test('window capture keeps the visible frame and drops the invisible border', () => {
  const src = fs.readFileSync(require.resolve('../lib/win32.cjs'), 'utf8')
  let frame
  const library = {
    func: (signature) => {
      const name = signature.split('(')[0].split(' ').pop()
      return (...args) => {
        if (name === 'GetWindowRect') args[1].set([-300, 10, -120, 280])
        if (name === 'DwmGetWindowAttribute') {
          assert.deepEqual([args[0], args[1], args[3]], [42n, 9, 16])
          if (!frame) return -2147467259
          args[2].set(frame)
          return 0
        }
        if (name === 'GetDIBits') {
          // Record each pixel's own position so that any offset is visible.
          for (let y = 0; y < 270; y++)
            for (let x = 0; x < 180; x++) args[4].writeUInt32LE(x + y * 256, (y * 180 + x) * 4)
          return args[3]
        }
        return 1
      }
    },
  }
  const context = { module: { exports: {} }, require: () => ({ load: () => library }) }
  vm.runInNewContext(src, { ...context, Buffer, Uint32Array, Int32Array, Error })
  const capture = (bounds) => {
    frame = bounds
    const { width, height, pixels } = context.module.exports.grab({}, { hwnd: 42n })
    assert.equal(pixels.length, width * height * 4)
    const at = (i) => [pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 3]]
    return [width, height, at(0), at(width * height - 1)]
  }
  assert.deepEqual(capture([-293, 10, -127, 273]), [166, 263, [7, 0, 255], [172, 6, 255]])
  const whole = [180, 270, [0, 0, 255], [179, 13, 255]]
  assert.deepEqual(capture([-300, 10, -120, 280]), whole)
  // A maximized window can report a frame beyond its rectangle. Older systems report none.
  assert.deepEqual(capture([-310, 0, -100, 290]), whole)
  assert.deepEqual(capture([0, 0, 0, 0]), whole)
  assert.deepEqual(capture(null), whole)
})
