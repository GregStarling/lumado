// Render the main screens in both Windows themes and measure the text contrast.
const { _electron } = require('playwright'),
  assert = require('node:assert/strict'),
  fs = require('node:fs'),
  os = require('node:os'),
  path = require('node:path')
;(async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-theme-'))
  const app = await _electron.launch({
    args: [process.cwd()],
    colorScheme: null, // Playwright otherwise forces light mode.
    executablePath: process.env.ELECTRON_EXECUTABLE || require('electron'),
    env: { ...process.env, LUMADO_TEST_HOME: dir, LUMADO_FRAMES: 'synthetic' },
  })
  try {
    const p = await app.firstWindow()
    p.setDefaultTimeout(15000)
    const click = (a) =>
      p
        .locator('[data-act="' + a + '"]')
        .first()
        .click()
    const audit = () =>
      p.evaluate(() => {
        const probe = document.createElement('canvas').getContext('2d', { willReadFrequently: true })
        const rgba = (c) => {
          probe.clearRect(0, 0, 1, 1)
          probe.fillStyle = c
          probe.fillRect(0, 0, 1, 1)
          return [...probe.getImageData(0, 0, 1, 1).data]
        }
        const light = ([r, g, b]) => {
          const [x, y, z] = [r, g, b].map((v) =>
            (v /= 255) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4,
          )
          return 0.2126 * x + 0.7152 * y + 0.0722 * z
        }
        const behind = (el) => {
          for (; el; el = el.parentElement) {
            const c = rgba(getComputedStyle(el).backgroundColor)
            if (c[3] === 255) return c
            if (el.tagName === 'DIALOG') break
          }
          return rgba(getComputedStyle(document.documentElement).backgroundColor)
        }
        const scope = document.querySelector('dialog[open]') || document.querySelector('#root')
        const poor = []
        let count = 0
        for (const el of scope.querySelectorAll('*')) {
          const text = [...el.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim())
          const control = el.matches('input:not([type=checkbox],[type=color],[type=range]),select,textarea')
          if ((!text && !control) || !el.getClientRects().length || el.closest(':disabled')) continue
          if (el.tagName === 'OPTION') continue
          count++
          const a = light(rgba(getComputedStyle(el).color)),
            b = light(behind(el))
          const ratio = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
          if (ratio < 4.5)
            poor.push([el.tagName, el.className, el.textContent.slice(0, 30), ratio.toFixed(2)].join(' '))
        }
        return { count, poor, base: light(behind(scope)) }
      })
    for (const theme of ['light', 'dark']) {
      await app.evaluate(({ nativeTheme }, t) => (nativeTheme.themeSource = t), theme)
      await p.waitForFunction((t) => matchMedia('(prefers-color-scheme: ' + t + ')').matches, theme)
      const check = async (name) => {
        await p.mouse.move(0, 0)
        await p.waitForTimeout(150)
        if (process.env.LUMADO_SCREENSHOTS)
          await p.screenshot({ path: path.join(process.env.LUMADO_SCREENSHOTS, theme + '-' + name + '.png') })
        const { count, poor, base } = await audit()
        assert.ok(count > 3, name)
        assert.ok(theme === 'dark' ? base < 0.05 : base > 0.75, theme + ' ' + name + ' background')
        assert.deepEqual(poor, [], theme + ' ' + name)
      }
      await p.locator('[data-act="screenshot"]').first().waitFor()
      if (theme === 'light') {
        await check('empty')
        await click('sample')
        await p.locator('#surface canvas').waitFor()
        await click('quick')
        await p.locator('.item').first().waitFor()
      }
      await check('quick')
      for (const name of ['settings', 'record', 'menu', 'destinations']) {
        if (name === 'destinations') {
          await click('menu')
          await p.locator('dialog [data-act="destinations"]').click()
          await p.locator('dialog h2', { hasText: 'Sharing destinations' }).waitFor()
        } else await click(name)
        await p.locator('dialog[open]').waitFor()
        await check(name)
        await p.keyboard.press('Escape')
      }
      await click('library')
      await p.locator('#count').waitFor()
      await check('library')
      await p.locator('.item .open').first().click()
      await p.locator('#surface canvas').waitFor()
      await check('editor')
      await click('quick')
    }
    const color = await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].getBackgroundColor(),
    )
    assert.equal(color.toLowerCase().slice(0, 7), '#161c28')
    console.log('Light and dark: every visible label on 7 screens has at least 4.5:1 contrast')
  } finally {
    await app.close()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
