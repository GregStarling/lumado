// Top-down BGRA, in physical pixels. Match native rows even when a small
// font repeats or the user pauses over a blank section.
class Stitcher {
  constructor(data, width, height, limit = 36000000) {
    this.width = width
    this.h = height
    this.height = height
    this.limit = Math.min(24000, Math.floor(limit / width))
    if (width < 96 || height < 120 || height >= this.limit || data.length !== width * height * 4)
      throw Error('Select at least 96 × 120 pixels, below 36 megapixels.')
    this.pixels = data
    this.last = data
    this.count = 1
  }
  append(next) {
    const { width: w, h, last } = this,
      n = w * 4
    if (next.length !== last.length) return 'lost'
    if (last.equals(next)) return 'still'
    const trim = Math.floor(h / 10),
      end = 4 * (w - Math.min(20, Math.floor(w / 30)))
    const eq = (y, d) =>
      last.subarray((y + d) * n, (y + d) * n + end).equals(next.subarray(y * n, y * n + end))
    // As on Mac, confirm the entire overlap, not just sampled stripes.
    // Permit at most two compact differences. A moving sidebar, scattered
    // cell changes or a repeated table must not authorize a guessed offset.
    function seam(d, margin) {
      const bottom = h - d - margin,
        band = bottom - margin
      const side = Math.min(64, Math.floor(end / 40), Math.floor(h / 10))
      let rows = Math.floor(band / 4),
        pixels = Math.floor((band * end) / 200)
      const patches = []
      let detail = 0,
        oldEdges = 0,
        newEdges = 0
      for (let y = margin; y < bottom; y++) {
        const b = y * n,
          a = b + d * n
        if (eq(y, d)) {
          if (d && detail < 4 && !next.subarray(b, b + end).equals(next.subarray(b - n, b - n + end)))
            detail++
          continue
        }
        if (--rows < 0) return null
        for (let x = 0; x < end; x += 4) {
          const left = last.readUInt32LE(a + x),
            right = next.readUInt32LE(b + x)
          if (left === right) continue
          if (--pixels < 0) return null
          if (x && d) {
            if (left !== last.readUInt32LE(a + x - 4) && left === next.readUInt32LE(a + x)) oldEdges++
            if (right !== next.readUInt32LE(b + x - 4) && right === last.readUInt32LE(b + x)) newEdges++
          }
          const col = x / 4
          const p = patches.find(
            (p) =>
              y <= p.bottom + 3 && y - p.top < side && Math.max(p.right, col) - Math.min(p.left, col) < side,
          )
          if (p) {
            p.left = Math.min(p.left, col)
            p.right = Math.max(p.right, col)
            p.bottom = y
          } else {
            if (patches.length >= 2) return null
            patches.push({ top: y, bottom: y, left: col, right: col })
          }
        }
      }
      if (d && detail < 4) return null
      // Pick a single straight cut outside the patches. Never paint over
      // pixels, average frames or manufacture missing content.
      const middle = Math.floor((h - d) / 2)
      if (!patches.length) return middle
      const before = patches[0].top,
        after = Math.max(...patches.map((p) => p.bottom)) + 1
      if (oldEdges !== newEdges) return oldEdges > newEdges ? before : after
      return middle - before < after - middle ? before : after
    }
    if (seam(0, 0) !== null) return 'still'
    let match
    for (let d = 1; d <= Math.floor(h * 0.6); d++) {
      const band = h - d - 2 * trim
      const step = Math.max(1, Math.floor(band / 88))
      let remaining = Math.ceil(Math.ceil(band / step) / 4),
        detailed = false
      for (let y = trim; y < h - d - trim; y += step) {
        if (!eq(y, d)) {
          if (--remaining < 0) break
        } else if (
          !detailed &&
          !next.subarray(y * n, y * n + end).equals(next.subarray((y - 1) * n, (y - 1) * n + end))
        )
          detailed = true
      }
      if (remaining < 0 || !detailed) continue
      const cut = seam(d, trim)
      if (cut === null) continue
      if (match) return 'lost'
      match = { d, cut }
    }
    if (!match) return 'lost'
    const { d, cut } = match
    if (this.height + d > this.limit) return 'full'
    this.pixels = Buffer.concat([
      this.pixels.subarray(0, (this.height - h + d + cut) * n),
      next.subarray(cut * n),
    ])
    this.height += d
    this.count++
    this.last = next
    return 'joined'
  }
}
module.exports = { Stitcher }
