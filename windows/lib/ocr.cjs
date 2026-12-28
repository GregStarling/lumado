const path = require('node:path')
let worker
async function recognize(file) {
  if (!worker) {
    const { createWorker } = require('tesseract.js')
    worker = createWorker('eng', 1, {
      langPath: path.join(path.dirname(require.resolve('@tesseract.js-data/eng')), '4.0.0_best_int'),
      cacheMethod: 'none',
      errorHandler: () => {},
    }).catch((e) => {
      worker = null
      throw e
    })
  }
  const { data } = await (await worker).recognize(file, {}, { blocks: true, text: true })
  return {
    text: data.text,
    boxes: detect((data.blocks || []).flatMap((b) => b.paragraphs.flatMap((p) => p.lines))),
  }
}
// Same rules as the Mac app: a card needs a valid checksum, so order numbers
// and tracking codes are not flagged.
function isCard(text) {
  const digits = [...text].filter((c) => c >= '0' && c <= '9').map(Number)
  const sum = digits.reverse().reduce((total, d, i) => {
    const n = i % 2 ? d * 2 : d
    return total + (n > 9 ? n - 9 : n)
  }, 0)
  return sum % 10 === 0 && new Set(digits).size > 1
}
function detect(lines) {
  const result = []
  for (const line of lines) {
    let text = ''
    const words = line.words.map((w) => {
      const start = text.length
      text += w.text + ' '
      return { ...w, start, end: text.length - 1 }
    })
    for (const [kind, re] of [
      ['Email', /[\w.+-]+\s*@\s*[\w-]+(?:\s*\.\s*[\w-]+)+/gi],
      ['Card', /(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)/g],
      ['IP address', /\b(?:\d{1,3}\s*\.\s*){3}\d{1,3}\b/g],
      [
        'Phone',
        /(?<!\d[ -])(?<!\d)(?:\+?\d{1,3}[\s.-]?)?(?:\(\d{2,4}\)|\d{2,4})[\s.-]?\d{3,4}[\s.-]?\d{4}(?![ -]?\d)/g,
      ],
    ]) {
      for (const m of text.matchAll(re)) {
        if (kind === 'Card' && !isCard(m[0])) continue
        const boxes = words
          .filter((w) => w.end > m.index && w.start < m.index + m[0].length)
          .map((w) => w.bbox)
        const left = Math.max(0, Math.min(...boxes.map((b) => b.x0)) - 5),
          top = Math.max(0, Math.min(...boxes.map((b) => b.y0)) - 5)
        if (!result.some((b) => b.x === left && b.y === top))
          result.push({
            kind,
            x: left,
            y: top,
            w: Math.max(...boxes.map((b) => b.x1)) + 5 - left,
            h: Math.max(...boxes.map((b) => b.y1)) + 5 - top,
          })
      }
    }
  }
  return result
}
module.exports = {
  recognize,
  detect,
  stop: async () => {
    await (await worker)?.terminate()
    worker = null
  },
}
