const { _electron } = require('playwright'),
  assert = require('node:assert/strict'),
  path = require('path'),
  fs = require('fs'),
  os = require('os')
;(async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-flow-'))
  const app = await _electron.launch({
    args: [process.cwd()],
    executablePath: process.env.ELECTRON_EXECUTABLE || require('electron'),
    env: { ...process.env, LUMADO_TEST_HOME: dir, LUMADO_FRAMES: 'synthetic' },
  })
  const errors = []
  try {
    const p = await app.firstWindow()
    p.setDefaultTimeout(15000)
    p.on('pageerror', (e) => {
      errors.push(e.message)
      console.error(e.message)
    })
    p.on('console', (m) => {
      if (m.type() === 'error') {
        console.error(m.text())
        errors.push(m.text())
      }
    })
    const btn = (a, w = p) => w.locator('[data-act="' + a + '"]').first()
    const closes = async (w, task) => {
      try {
        await task
      } catch (e) {
        if (!w.isClosed() && !/has been closed/.test(e.message)) throw e
      }
      await p.waitForTimeout(120)
      assert.ok(w.isClosed())
    }
    const click = async (a, w = p) => (w === p ? btn(a, w).click() : closes(w, btn(a, w).click()))
    const press = async (a) => {
      const [w] = await Promise.all([app.waitForEvent('window', { timeout: 10000 }), click(a)])
      await w.locator('canvas').waitFor()
      await w.waitForFunction(() => document.querySelector('canvas').width > 300)
      await w.waitForTimeout(100)
      return w
    }
    const area = async (a) => {
      const w = await press(a)
      await w.mouse.move(30, 60)
      await w.mouse.down()
      await w.mouse.move(430, 340)
      await closes(w, w.mouse.up())
    }
    await btn('screenshot').waitFor()
    const cancel = await press('screenshot')
    await closes(cancel, cancel.keyboard.press('Escape'))
    await p.waitForTimeout(200)
    await btn('sample').waitFor()
    await area('annotate')
    await btn('recapture').waitFor()
    assert.equal(await btn('arrow').getAttribute('aria-pressed'), 'true')
    const size = await p.locator('#surface canvas').evaluate((c) => [c.width, c.height])
    assert.deepEqual(size, [600, 420])
    await click('recapture')
    await btn('compare').waitFor()
    await click('quick')
    console.log('150% simulated display: cancel, region, annotate, recapture into v2')
    const [preview] = await Promise.all([app.waitForEvent('window', { timeout: 11000 }), click('display')])
    // Synthetic drag: the main process records the file it would hand to Windows.
    await preview.locator('img').dispatchEvent('dragstart')
    let dragged
    for (let n = 0; n < 50 && !dragged; n++) {
      await p.waitForTimeout(60)
      dragged = await app.evaluate(() => global.testDrag)
    }
    assert.equal(path.basename(dragged.file), 'Display.png')
    const [shown] = await p.evaluate(() => window.lumado.call('list'))
    const original = await p.evaluate(async (id) => [...(await window.lumado.call('image', id))], shown.id)
    assert.ok(fs.readFileSync(dragged.file).equals(Buffer.from(original)))
    assert.ok(dragged.icon.width <= 160 && dragged.icon.height <= 120)
    await p.evaluate((id) => window.lumado.call('update', { id, marks: [{ tool: 'redact' }] }), shown.id)
    await app.evaluate(() => delete global.testDrag)
    await preview.locator('img').dispatchEvent('dragstart')
    await p.waitForTimeout(400)
    assert.equal(await app.evaluate(() => global.testDrag), undefined, 'A marked original must not leave')
    await p.evaluate((id) => window.lumado.call('update', { id, marks: [] }), shown.id)
    console.log('Preview drags out an exact, named PNG and refuses once the capture is marked')
    await click('edit', preview)
    await btn('recapture').waitFor()
    await click('quick')
    await click('window')
    const [w] = await Promise.all([
      app.waitForEvent('window', { timeout: 7000 }),
      p.getByText('Test booking').click(),
    ])
    assert.ok(w)
    await click('edit', w)
    await btn('more').waitFor()
    await click('quick')
    console.log('Display and window chooser with floating previews')
    await area('scroll')
    await btn('finish').waitFor()
    const offset = (n) => fs.writeFileSync(path.join(dir, 'offset'), String(n))
    assert.ok(await p.locator('#notice').isHidden())
    const initialStrip = await p.locator('#strip').getAttribute('src')
    offset(160)
    await p.getByText(/2 joined/).waitFor()
    assert.ok(await p.locator('#strip').evaluate((img) => img.naturalWidth > 0))
    assert.notEqual(await p.locator('#strip').getAttribute('src'), initialStrip)
    if (process.env.LUMADO_SCREENSHOTS)
      await p.screenshot({ path: path.join(process.env.LUMADO_SCREENSHOTS, 'scroll.png') })
    offset(320)
    await click('finish')
    await p.locator('#surface canvas').waitFor()
    const out = await p.locator('#surface canvas').evaluate((c) => [c.width, c.height])
    assert.deepEqual(out, [600, 740])
    console.log('Scroll + immediate Finish captured final frame')
    offset(0)
    await click('quick')
    // Exercise the OS denying a requested input without accessing a host device.
    const initialJobs = await p.evaluate(() => window.lumado.call('media', { action: 'recover' }))
    await p.evaluate(() => {
      Object.defineProperty(navigator.mediaDevices, 'getUserMedia', {
        configurable: true,
        value: async () => {
          throw new DOMException('Camera denied by test', 'NotAllowedError')
        },
      })
    })
    await click('record')
    await p.locator('#countdown').uncheck()
    await p.locator('#camera').check()
    await p.locator('dialog [data-act="display"]').click()
    await p.getByText('Camera denied by test', { exact: true }).waitFor({ timeout: 4000 })
    await p.getByRole('button', { name: 'Back to Quick Capture' }).click()
    await btn('screenshot').waitFor({ timeout: 4000 })
    const jobs = await p.evaluate(() => {
      delete navigator.mediaDevices.getUserMedia
      return window.lumado.call('media', { action: 'recover' })
    })
    assert.deepEqual(jobs, initialJobs, 'A failed device request should not create empty recovery jobs')
    console.log('Denied camera returns to Quick Capture with no empty recovery entry')
    // A stuck device request must not trap the user. Release late grants.
    await p.evaluate(() => {
      Object.defineProperty(navigator.mediaDevices, 'getUserMedia', {
        configurable: true,
        value: () =>
          new Promise((resolve) => {
            window.releaseLate = () =>
              resolve({
                getTracks: () => [
                  {
                    stop() {
                      window.lateStopped = true
                    },
                  },
                ],
              })
          }),
      })
    })
    await click('record')
    await p.locator('#countdown').uncheck()
    await p.locator('#mic').check()
    await p.locator('dialog [data-act="display"]').click()
    await p.waitForFunction(() => !!window.releaseLate)
    await click('cancel')
    await btn('screenshot').waitFor()
    await p.evaluate(() => {
      window.releaseLate()
      delete navigator.mediaDevices.getUserMedia
    })
    await p.waitForFunction(() => window.lateStopped)
    assert.deepEqual(await p.evaluate(() => window.lumado.call('media', { action: 'recover' })), initialJobs)
    console.log('Canceled hung microphone setup. Late stream stopped. No empty recovery job.')
    // The device and first frame may be available even when encoding cannot start.
    await p.evaluate(() => {
      const start = MediaRecorder.prototype.start
      MediaRecorder.prototype.start = function () {
        MediaRecorder.prototype.start = start
        throw new DOMException('Encoder unavailable in test', 'NotSupportedError')
      }
    })
    await click('record')
    await p.locator('#countdown').uncheck()
    await p.locator('dialog [data-act="display"]').click()
    await p.getByText('Encoder unavailable in test', { exact: true }).waitFor({ timeout: 4000 })
    await p.getByRole('button', { name: 'Back to Quick Capture' }).click()
    await btn('screenshot').waitFor({ timeout: 4000 })
    assert.deepEqual(
      await p.evaluate(() => window.lumado.call('media', { action: 'recover' })),
      initialJobs,
      'An encoder that never started should not leave an empty recovery job',
    )
    console.log('Failed encoder start leaves no empty recording')
    await click('record')
    await p.locator('#zoom').check()
    await p.locator('#halo').check()
    await p.locator('dialog [data-act="display"]').click()
    await p.waitForFunction(() => document.querySelector('#clock')?.innerText.includes(':'))
    await p.waitForTimeout(850)
    await click('pause')
    await p.waitForTimeout(470)
    await p.getByText('Resume', { exact: true }).click()
    await p.waitForTimeout(870)
    await click('stop')
    await p.locator('#surface video').waitFor()
    await p.waitForFunction(() => document.querySelector('#surface video')?.duration > 1)
    await click('library')
    await p.locator('#find').fill('Presentation')
    assert.equal(await p.locator('.item').count(), 1)
    await p.locator('#find').fill('Screen recording')
    assert.equal(await p.locator('.item').count(), 1)
    console.log('Silent screen recorder: pause/resume, separate presentation, MP4 playback')
    assert.deepEqual(errors, [])
  } finally {
    await app.close()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
