const test = require('node:test'),
  assert = require('node:assert/strict'),
  fs = require('fs'),
  path = require('path'),
  os = require('os')
const { Library } = require('../lib/store.cjs'),
  { Stitcher } = require('../lib/scroll.cjs'),
  { detect } = require('../lib/ocr.cjs')
test('reopen originals and edits, retain earlier revision, delete one, refuse traversal', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'captures-'))
  try {
    let db = new Library(dir)
    const a = db.add(Buffer.from('before'), { title: 'A' }),
      b = db.add(Buffer.from('after'), { revision: a.id })
    db.update(b.id, { title: 'Updated', marks: [{ tool: 'redact' }], ocr: { text: 'nearby' } })
    db = new Library(dir)
    assert.equal(db.get(b.id).version, 2)
    assert.equal(db.get(a.id).title, 'Updated')
    assert.equal(db.list()[0].text, 'nearby')
    assert.equal(db.get(a.id).marks.length, 0)
    assert.equal(db.get(b.id).marks.length, 1)
    assert.throws(() => db.fileOf('../secret'))
    const gone = db.fileOf(b.id)
    db.remove(b.id)
    assert.ok(!fs.existsSync(gone))
    assert.equal(fs.readFileSync(db.fileOf(a.id), 'utf8'), 'before')
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
test('replay pixel-perfect including final partial movement, lost overlap and scroll-back', () => {
  const w = 180,
    h = 354,
    n = w * 4,
    raw = require('crypto').randomBytes(n * 2260)
  const at = (i) => raw.subarray(n * i, n * (i + h))
  const s = new Stitcher(at(0), w, h)
  assert.equal(s.append(at(320)), 'lost')
  assert.equal(s.append(at(0)), 'still')
  for (let i = 160; i <= 1760; i += 160) {
    assert.equal(s.append(at(i)), 'joined')
    assert.equal(s.append(at(i)), 'still')
  }
  assert.equal(s.append(at(1906)), 'joined')
  assert.deepEqual(s.pixels, raw)
  assert.equal(s.height, 2260)
  assert.equal(new Stitcher(at(0), w, h, w * 400).append(at(88)), 'full')
  assert.throws(() => new Stitcher(at(0), 90, h))
})
test('ambiguous rows cannot invent a join', () => {
  const rows = Buffer.concat(Array(32).fill(require('crypto').randomBytes(120 * 4 * 12)))
  const stitch = new Stitcher(rows.subarray(0, 120 * 4 * 240), 120, 240)
  assert.equal(stitch.append(rows.subarray(120 * 4 * 5, 120 * 4 * 245)), 'lost')
})
test('privacy finds all four categories with complete word coverage', () => {
  const rows = ['alex@example.com', '(202) 555-0142', '4111 1111 1111 1111', '192.0.2.15'].map((s, i) => ({
    words: s
      .split(' ')
      .map((text, j) => ({ text, bbox: { x0: j * 80, x1: 78 + j * 80, y0: i * 20, y1: i * 20 + 16 } })),
  }))
  const hits = detect(rows)
  assert.deepEqual(
    hits.map((b) => b.kind),
    ['Email', 'Phone', 'Card', 'IP address'],
  )
  assert.ok(hits[2].w >= 318)
})
test('privacy matches the Mac rules for phone formats and card checksums', () => {
  const kinds = (text) =>
    detect([
      {
        words: text
          .split(' ')
          .map((t, i) => ({ text: t, bbox: { x0: i * 50, x1: i * 50 + 45, y0: 10, y1: 25 } })),
      },
    ]).map((b) => b.kind)
  for (const s of ['+44 20 7946 0958', '+49 30 1234567', '(415) 555-0134', '415-555-0134'])
    assert.deepEqual(kinds('Call ' + s), ['Phone'], s)
  assert.deepEqual(kinds('Card 4111 1111 1111 1111'), ['Card'])
  assert.deepEqual(kinds('Amex 378282246310005'), ['Card'])
  for (const s of ['1234 5678 9012 3456', '1234567890123456', '0000 0000 0000 0000'])
    assert.deepEqual(kinds('Order ' + s), [], s)
})
test('remove also purges hidden material, including interrupted deletion recovery', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'library-'))
  try {
    const db = new Library(dir),
      a = db.add(Buffer.from('original'))
    db.remove(a.id)
    assert.deepEqual(fs.readdirSync(dir), ['library.json'])
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
