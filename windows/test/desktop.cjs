const { _electron } = require('playwright'),
  assert = require('node:assert/strict'),
  path = require('path'),
  fs = require('fs'),
  os = require('os')
;(async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-test-'))
  const app = await _electron.launch({
    args: [process.cwd()],
    executablePath: process.env.ELECTRON_EXECUTABLE || require('electron'),
    env: { ...process.env, LUMADO_TEST_HOME: dir },
  })
  const faults = []
  try {
    const p = await app.firstWindow()
    p.setDefaultTimeout(11000)
    p.on('pageerror', (e) => {
      faults.push(e.message)
      console.error(e.message)
    })
    p.on('console', (m) => {
      if (m.type() === 'error') {
        console.error(m.text())
        faults.push(m.text())
      }
    })
    const btn = (a) => p.locator('[data-act="' + a + '"]')
    const click = (a) => btn(a).first().click()
    const snap = async (name) => {
      if (process.env.LUMADO_SCREENSHOTS)
        await p.screenshot({ path: path.join(process.env.LUMADO_SCREENSHOTS, name + '.png') })
    }
    const c = p.locator('#surface canvas')
    await btn('sample').waitFor()
    await snap('quick')
    await click('sample')
    await c.waitFor()
    await snap('editor')
    await click('spotlight')
    const box = await c.boundingBox()
    await p.mouse.move(box.x + 80, box.y + 90)
    await p.mouse.down()
    await p.mouse.move(box.x + 310, box.y + 220, { steps: 5 })
    await p.mouse.up()
    await click('undo')
    await click('redo')
    await click('compare')
    await click('stack')
    await click('side')
    await click('copy')
    await p.waitForFunction(() => document.querySelector('#notice').textContent === 'Copied')
    const size = await app.evaluate(async () => (await global.testClipboard.readImage()).getSize())
    assert.deepEqual(size, { width: 2060, height: 610 })
    await snap('compare')
    console.log('Quick Capture, sample, mark, undo, redo, stack, compare, copy OK')
    await click('compare')
    await p.waitForFunction(
      () => document.querySelector('[data-act="privacy"]').textContent.includes('Review'),
      null,
      { timeout: 35000 },
    )
    await click('privacy')
    await p.locator('#suggest1').waitFor()
    await click('apply')
    await snap('privacy')
    await click('copy')
    await p.waitForTimeout(130)
    const black = await app.evaluate(async () => {
      const img = await global.testClipboard.readImage()
      return [...img.crop({ x: 152, y: 276, width: 1, height: 1 }).toBitmap()]
    })
    assert.deepEqual(black, [0, 0, 0, 255])
    console.log('Offline OCR suggestions and opaque exported pixel OK')
    await p.waitForFunction(
      () => document.querySelector('[data-act="privacy"]').textContent.includes('Review'),
      null,
      { timeout: 30000 },
    )
    await click('textCopy')
    const post = await p.locator('textarea').inputValue()
    assert.ok(post.includes('Dolomites'))
    assert.ok(!post.includes('example.com'))
    assert.ok(!post.includes('0142'))
    await click('dismiss')
    await click('library')
    await p.locator('#find').fill('example.com')
    assert.equal(await p.locator('.item').count(), 1)
    await p.locator('.item .open').click()
    await c.waitFor()
    assert.equal(await btn('compare').count(), 0)
    await click('quick')
    await click('paste')
    await c.waitFor()
    await click('library')
    await p.locator('#find').fill('Pasted image')
    assert.equal(await p.locator('.item').count(), 1)
    await click('quick')
    await click('uploads')
    await click('dismiss')
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].webContents.send('action', { action: 'queue' }),
    )
    await p.waitForTimeout(100)
    assert.equal(await p.locator('dialog').isVisible(), false)
    console.log('Reindexed redacted version, preserved older original, search, paste, queue dismissal OK')
    assert.deepEqual(faults, [])
  } finally {
    await app.close()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
