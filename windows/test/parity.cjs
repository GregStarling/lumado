// Drive the real screens and menu callbacks in an isolated Electron profile.
// No real devices, OS clipboard, startup settings or Windows shell are touched.
const { _electron } = require('playwright'),
  assert = require('node:assert/strict')
const fs = require('node:fs'),
  path = require('node:path'),
  os = require('node:os')
;(async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-parity-'))
  const app = await _electron.launch({
    args: [process.cwd(), '--lumado-task=library'],
    executablePath: process.env.ELECTRON_EXECUTABLE || require('electron'),
    env: { ...process.env, LUMADO_TEST_HOME: dir, LUMADO_FRAMES: 'mixed' },
  })
  const errors = []
  try {
    const p = await app.firstWindow()
    p.setDefaultTimeout(9500)
    p.on('pageerror', (e) => {
      errors.push(e.message)
      console.error(e.message)
    })
    const btn = (name, w = p) => w.locator('[data-act="' + name + '"]').first()
    const click = (name, w = p) => btn(name, w).click()
    const tray = (a) => app.evaluate((_, name) => global.testTray.choose(name), a)
    const waitTray = async (key) => {
      for (let t = 0; t < 150; t++) {
        if (await app.evaluate((_, k) => Object.hasOwn(global.testTray.actions(), k), key)) return
        await p.waitForTimeout(80)
      }
      throw Error('Missing tray item ' + key)
    }
    const snap = async (name, w = p) => {
      if (process.env.LUMADO_SCREENSHOTS)
        await w.screenshot({ path: path.join(process.env.LUMADO_SCREENSHOTS, name + '.png') })
    }
    const items = () => p.evaluate(() => window.lumado.call('list'))
    // The debugger can interrupt a library write halfway, which real events never
    // do. Queue the events so they arrive the way the system delivers them.
    const openFiles = (names) =>
      app.evaluate(({ app }, names) => {
        setImmediate(() => {
          for (const name of names) app.emit('open-file', { preventDefault() {} }, name)
        })
      }, names)
    const canvas = p.locator('#surface canvas')
    await p.getByRole('heading', { name: /Library/ }).waitFor()
    assert.equal((await items()).length, 0)
    await tray('quick')
    await btn('annotate').waitFor()
    await app.evaluate(() => {
      global.savedFetch = global.fetch
      global.fetch = async () => ({
        ok: true,
        json: async () => [
          { tag_name: 'v1.0.1', draft: false, prerelease: false, assets: [{ name: 'Lumado.dmg' }] },
        ],
      })
    })
    await click('settings')
    await click('updates')
    await p.getByText('No public Windows release found.', { exact: true }).waitFor()
    assert.equal(await p.locator('[data-act="release"]').count(), 0)
    await p.keyboard.press('Escape')
    await app.evaluate(() => {
      global.fetch = global.savedFetch
      delete global.savedFetch
    })
    console.log('Settings rejects a Mac-only release without offering an installer')
    // Cancel through the same callbacks used by the real tray.
    await click('gif')
    assert.equal(await p.locator('#size').inputValue(), '800')
    assert.ok(await p.locator('#countdown').isChecked())
    assert.ok(await p.locator('#rings').isChecked())
    await p.locator('#fps').selectOption('20')
    await p.locator('#format').selectOption('video')
    assert.ok(await p.locator('#captions').isDisabled())
    await p.locator('#mic').check()
    assert.ok(await p.locator('#captions').isEnabled())
    await p.locator('#format').selectOption('gif')
    await p.locator('#fps').waitFor()
    assert.equal(await p.locator('#fps').inputValue(), '20')
    assert.equal(await p.locator('#mic').count(), 0)
    await p.locator('dialog [data-act="display"]').click()
    await waitTray('cancelCountdown')
    await p.getByText(/Starting in/).waitFor()
    await snap('countdown')
    await tray('cancelCountdown')
    await btn('annotate').waitFor()
    assert.deepEqual(await p.evaluate(() => window.lumado.call('media', { action: 'recover' })), [])
    assert.equal((await items()).length, 0)
    console.log('Cold launch to Library, GIF defaults, cancel during countdown with no take')
    await click('record')
    await p.locator('#display').selectOption('101')
    await snap('record')
    await p.locator('dialog [data-act="display"]').click()
    await waitTray('cancelCountdown')
    await waitTray('pause')
    await p.waitForTimeout(900)
    await tray('pause')
    await p.getByRole('button', { name: 'Resume', exact: true }).waitFor()
    await tray('pause')
    await p.getByRole('button', { name: 'Pause', exact: true }).waitFor()
    await p.waitForTimeout(920)
    // Both menu commands can arrive in one tick while controls are disabled.
    await app.evaluate(() => {
      global.testTray.choose('pause')
      global.testTray.choose('stop')
    })
    await p.waitForFunction(() => document.querySelector('#surface video')?.duration > 1, null, {
      timeout: 25000,
    })
    const [w, h] = await p.locator('#surface video').evaluate((v) => [v.videoWidth, v.videoHeight])
    assert.deepEqual([w, h], [852, 600])
    await waitTray('record')
    console.log('Secondary monitor recording, tray pause/resume/stop, playable MP4', w, h)
    await click('quick')
    await tray('annotate')
    async function selectors() {
      for (let n = 0; n < 70; n++) {
        const all = app.windows().filter((a) => a !== p && a.url().includes('role=select'))
        if (all.length === 2) {
          for (const w of all) await w.waitForFunction(() => document.querySelector('canvas')?.width > 300)
          return all
        }
        await p.waitForTimeout(80)
      }
      throw Error('Missing selector')
    }
    const close = async (w, op) => {
      const done = w.waitForEvent('close', { timeout: 5000 })
      await op().catch((e) => {
        if (!w.isClosed()) throw e
      })
      await done
    }
    const panels = await selectors()
    const left = (await panels[0].evaluate(() => innerWidth)) === 682 ? panels[0] : panels[1]
    console.log('Selector widths', await Promise.all(panels.map((s) => s.evaluate(() => innerWidth))))
    await left.mouse.move(24, 48)
    await left.mouse.down()
    await left.mouse.move(424, 288)
    await close(left, () => left.mouse.up())
    await canvas.waitFor()
    const capture = (await items())[0]
    assert.equal(capture.region.id, '101')
    assert.equal(capture.region.x, -823)
    assert.equal(capture.region.y, -140)
    assert.deepEqual([capture.region.width, capture.region.height], [500, 300])
    await click('quick')
    await click('recent:' + capture.id)
    await snap('recent')
    await click('again')
    await btn('compare').waitFor()
    const newest = (await items())[0]
    assert.equal(newest.version, 2)
    await p.locator('#revisionPicker').selectOption(capture.id)
    await btn('compare').waitFor({ state: 'detached' })
    assert.equal(await p.locator('#revisionPicker').inputValue(), capture.id)
    await p.locator('#revisionPicker').selectOption(newest.id)
    await btn('compare').waitFor()
    await click('compare')
    await btn('stack').waitFor()
    await click('quick')
    fs.writeFileSync(path.join(dir, 'unplugged'), '')
    await click('recent:' + capture.id)
    await click('again')
    await p.getByText(/display changed/i).waitFor()
    assert.equal((await items()).length, 3)
    console.log(
      'Mixed 125% and 150% selectors, negative coordinates, v2, refused disconnected-display recapture',
    )
    const [drop] = await Promise.all([app.waitForEvent('window'), tray('dropTarget')])
    await drop.locator('.target').waitFor()
    await snap('drop', drop)
    const file = path.join(dir, 'drag test.png')
    fs.copyFileSync('app/gen/icon.png', file)
    await drop.evaluate(() => {
      const input = document.createElement('input')
      input.type = 'file'
      input.hidden = true
      document.body.append(input)
    })
    await drop.locator('input').setInputFiles(file)
    await close(drop, () =>
      drop.evaluate(() => {
        const dataTransfer = new DataTransfer()
        dataTransfer.items.add(document.querySelector('input').files[0])
        window.dispatchEvent(new DragEvent('drop', { dataTransfer, cancelable: true }))
      }),
    )
    await canvas.waitFor()
    assert.equal((await items())[0].title, 'drag test')
    assert.equal((await items()).length, 4)
    console.log('Drop target imported a real PNG via a synthetic DOM drop event and opened it once')
    await click('quick')
    await p.evaluate(() => {
      const input = document.createElement('input')
      input.type = 'file'
      input.hidden = true
      document.body.append(input)
    })
    await p.locator('input[type=file]').setInputFiles(file)
    await p.evaluate(() => {
      const dataTransfer = new DataTransfer()
      dataTransfer.items.add(document.querySelector('input[type=file]').files[0])
      window.dispatchEvent(new DragEvent('drop', { dataTransfer, cancelable: true }))
    })
    await canvas.waitFor()
    assert.equal((await items()).length, 5)
    console.log('Quick Capture also receives the dropped file exactly once')
    const name = path.join(dir, 'Example.html')
    const original = '<html><body>PRIVATE FIXTURE</body></html>'
    fs.writeFileSync(name, original)
    await openFiles([name])
    await p.locator('.attachment').waitFor()
    const attachment = (await items())[0]
    assert.equal(attachment.type, 'file')
    assert.ok(!(await p.locator('body').innerText()).includes('PRIVATE FIXTURE'))
    assert.equal(
      await app.evaluate(
        async ({ net }, id) => (await net.fetch('lumado://original/' + id)).status,
        attachment.id,
      ),
      404,
    )
    const save = path.join(dir, 'Copy.html')
    await app.evaluate(({ dialog }, filePath) => {
      dialog.showSaveDialog = async () => ({ canceled: false, filePath })
    }, save)
    await click('share')
    await p.locator('dialog .attachment').waitFor()
    assert.equal(await p.locator('dialog iframe,dialog img,dialog video').count(), 0)
    await p.locator('dialog [data-act="save"]').click()
    await p.getByText('Saved', { exact: true }).waitFor()
    assert.equal(fs.readFileSync(save, 'utf8'), original)
    await click('library')
    await p.getByText('6 saved locally', { exact: true }).waitFor()
    // New display capture while Library is hidden, with the preview dismissed.
    const [preview] = await Promise.all([app.waitForEvent('window'), tray('display')])
    await close(preview, () => click('close', preview))
    await p.getByText('7 saved locally', { exact: true }).waitFor({ state: 'attached' })
    assert.equal(await p.locator('.item').count(), 7)
    console.log(
      'Version navigation and comparison, inert HTML file import, private copy, Save As bytes and live library count',
    )
    // A failure on file two, before or during decoding, must never commit file one.
    const bad = path.join(dir, 'bad.mov')
    const library = () => fs.readdirSync(path.join(dir, 'Library')).sort()
    const entries = library()
    for (let n = 0; n < 3; n++) {
      if (n === 2) fs.writeFileSync(bad, 'not a movie')
      await assert.rejects(p.evaluate((paths) => window.lumado.call('import', { paths }), [name, bad]))
      assert.equal((await items()).length, 7)
      assert.deepEqual(library(), entries)
    }
    await click('edit:' + capture.id)
    await p.locator('#revisionPicker').waitFor()
    fs.unlinkSync(path.join(dir, 'Library', newest.id + '.png'))
    await p.locator('#revisionPicker').selectOption(newest.id)
    await p.waitForFunction(() => !document.querySelector('#revisionPicker')?.disabled)
    assert.equal(await p.locator('#revisionPicker').inputValue(), capture.id)
    await click('library')
    await click('recent:' + newest.id)
    await click('remove')
    await p.locator('dialog [data-act="dismiss"]').first().click()
    assert.equal((await items()).length, 7)
    await click('recent:' + newest.id)
    await click('remove')
    await click('ok')
    await p.getByText('6 saved locally', { exact: true }).waitFor()
    assert.ok((await items()).some((i) => i.id === capture.id))
    assert.ok(!(await items()).some((i) => i.id === newest.id))
    console.log(
      'Missing file twice and invalid movie leave zero partial imports. Missing v2 resets to v1. Cancel and confirmed deletion target only v2.',
    )
    const extras = Array.from({ length: 8 }, (_, i) =>
      path.join(dir, 'incoming' + i + (i % 2 ? '.html' : '.png')),
    )
    for (const f of extras) fs.copyFileSync(f.endsWith('.png') ? file : name, f)
    await openFiles(extras)
    await p.waitForFunction(() => document.querySelector('#title')?.value === 'incoming7')
    await p.locator('.attachment').waitFor()
    assert.equal((await items()).length, 14)
    assert.equal(await p.locator('#title').inputValue(), 'incoming7')
    console.log('Eight rapid open-file events preserve all items and leave the last selected.')
    assert.deepEqual(errors, [])
  } finally {
    await app.close()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
