const { _electron } = require('playwright')
const assert = require('node:assert/strict'),
  path = require('path'),
  fs = require('fs'),
  os = require('os')
const { Library } = require('../lib/store.cjs')
;(async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-ocr-'))
  const folder = path.join(dir, 'Library'),
    db = new Library(folder)
  const input = await require('sharp')(
    Buffer.from(
      '<svg width="640" height="160"><rect width="640" height="160" fill="white"/><text x="50" y="100" font-family="Arial" font-size="40" fill="black">alex@example.com</text></svg>',
    ),
  )
    .png()
    .toBuffer()
  for (let i = 0; i < 3; i++) db.add(input, { title: 'Pending ' + i })
  const app = await _electron.launch({
    args: [process.cwd()],
    executablePath: process.env.ELECTRON_EXECUTABLE || require('electron'),
    env: { ...process.env, LUMADO_TEST_HOME: dir },
  })
  try {
    const p = await app.firstWindow()
    await p.locator('#find').fill('example.com')
    await p.waitForFunction(() => document.querySelectorAll('.item').length === 3, null, { timeout: 30000 })
    const items = new Library(folder).items
    assert.ok(items.every((i) => i.ocr.boxes[0].kind === 'Email'))
    console.log('All three pending images indexed after reopening')
  } finally {
    await app.close()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
