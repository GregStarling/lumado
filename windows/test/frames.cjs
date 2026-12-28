// A synthetic 150% display. Only an unpackaged QA session can install this source.
const fs = require('fs'),
  path = require('path')
exports.fixture = (nativeImage, dir) => {
  const d = {
    id: '99',
    name: 'Synthetic',
    x: 0,
    y: 0,
    bounds: { x: 28, y: 62, width: 680, height: 440 },
    width: 1020,
    height: 660,
    scale: 1.5,
  }
  const file = path.join(dir, 'offset')
  const bgra = Buffer.alloc(1020 * 2000 * 4)
  for (let y = 0; y < 2000; y++)
    for (let x = 0; x < 1020; x++) {
      const idx = (y * 1020 + x) * 4
      bgra[idx] = (y * 37) % 251
      bgra[idx + 1] = (y + x) % 239
      bgra[idx + 2] = Math.floor(y / 8) % 223
      bgra[idx + 3] = 255
    }
  function frame({ x = 0, y = 0, width = 1020, height = 660 }) {
    const off = fs.existsSync(file) ? Number(fs.readFileSync(file, 'utf8')) : 0
    const pixels = Buffer.alloc(width * height * 4)
    for (let i = 0; i < height; i++) {
      const pos = 4 * ((off + i + y) * 1020 + x)
      bgra.copy(pixels, i * width * 4, pos, pos + width * 4)
    }
    return { width, height, pixels, mouse: { x: width / 2, y: height / 2, down: Date.now() % 700 < 210 } }
  }
  return {
    frame,
    displays: [d],
    windows: [
      {
        id: 'window:100:0',
        name: 'Test booking',
        thumbnail: nativeImage.createFromBitmap(frame(d).pixels, { width: 1020, height: 660 }),
      },
    ],
  }
}
