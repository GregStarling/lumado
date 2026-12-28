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
  // Simulate quitting after saving a privacy mask but before the rescan.
  const protectedItem = db.add(input, { title: 'Masked contact' })
  db.update(protectedItem.id, {
    marks: [{ tool: 'redact', x: 20, y: 20, w: 550, h: 120, width: 4, color: '#000000' }],
  })
  const pending = await require('../lib/media.cjs')
    .media({ dir, db, add: () => {} })
    .run({ action: 'start', options: {} })
  const app = await _electron.launch({
    args: [process.cwd()],
    executablePath: process.env.ELECTRON_EXECUTABLE || require('electron'),
    env: { ...process.env, LUMADO_TEST_HOME: dir, LUMADO_FRAMES: 'mixed' },
  })
  try {
    const p = await app.firstWindow()
    await p.getByRole('button', { name: 'Recover recordings (1)' }).click()
    await p.locator('dialog [data-act="finish:' + pending + '"]').waitFor()
    await p.keyboard.press('Escape')
    await p.locator('[data-act="record"]').click()
    await p.locator('dialog [data-act="recover"]').click()
    await p.locator('dialog [data-act="finish:' + pending + '"]').waitFor()
    await p.keyboard.press('Escape')
    console.log('Restart and recording setup both surfaced one unfinished recording and its recovery action.')
    await p.locator('#find').fill('example.com')
    await p.waitForFunction(() => document.querySelectorAll('.item').length === 3, null, { timeout: 30000 })
    const items = new Library(folder).items
    assert.ok(items.filter((i) => i.id !== protectedItem.id).every((i) => i.ocr.boxes[0].kind === 'Email'))
    for (let i = 0; i < 100 && !new Library(folder).get(protectedItem.id).ocr; i++)
      await p.waitForTimeout(100)
    const updated = new Library(folder).get(protectedItem.id)
    assert.ok(updated.ocr, 'Edited scan did not resume')
    assert.equal(updated.ocr.error, undefined)
    assert.equal(updated.ocr.boxes.length, 0)
    assert.ok(!updated.ocr.text.includes('example.com'))
    assert.equal(await p.locator('.item').count(), 3)
    await p.locator('#find').fill('Masked contact')
    await p.locator('.item img[src^="data:"]').waitFor({ timeout: 3500 })
    const pixel = await p.locator('.item img').evaluate((img) => {
      const c = document.createElement('canvas')
      const ctx = c.getContext('2d')
      ctx.drawImage(img, 0, 0, 100, 50)
      return [...ctx.getImageData(50, 25, 1, 1).data]
    })
    assert.deepEqual(pixel, [0, 0, 0, 255])
    console.log(
      'All three pending images indexed. The edited scan and thumbnail preserved the redaction after restart.',
    )
  } finally {
    await app.close()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
