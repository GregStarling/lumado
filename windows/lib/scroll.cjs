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
    // Compare central row content only to shortlist offsets. Confirm each candidate
    // against the original bytes before cutting at the middle of the overlap.
    const edge = Math.min(16, Math.floor(w * 0.08)),
      trim = Math.floor(h * 0.09),
      step = Math.max(1, Math.floor(h / 90))
    const first = 4 * edge,
      end = n - 4 * edge
    const eq = (y, d) =>
      last.subarray((y + d) * n + first, (y + d) * n + end).equals(next.subarray(y * n + first, y * n + end))
    const candidates = []
    for (let d = 0; d <= Math.floor(h * 0.6); d++) {
      let detailed = false,
        errors = 0
      for (let y = trim; y < h - d - trim; y += step) {
        if (!eq(y, d) && ++errors > 1) break
        if (!detailed && y > trim)
          detailed = !next
            .subarray(y * n + first, y * n + end)
            .equals(next.subarray((y - 1) * n + first, (y - 1) * n + end))
      }
      if (errors > 1 || (!detailed && d)) continue
      let valid = true,
        detail = 0
      for (let y = trim; y < h - d - trim; y++) {
        if (!eq(y, d)) {
          valid = false
          break
        }
        if (
          detail < 4 &&
          !next
            .subarray(y * n + first, y * n + end)
            .equals(next.subarray((y - 1) * n + first, (y - 1) * n + end))
        )
          detail++
      }
      if (!valid) continue
      if (!d) return 'still'
      if (detail >= 4) candidates.push(d)
      if (candidates.length > 1) return 'lost'
    }
    if (!candidates.length) return 'lost'
    const d = candidates[0],
      cut = Math.floor((h - d) / 2)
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
