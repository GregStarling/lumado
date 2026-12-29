// Run after npm ci and Playwright browser setup in server/.
const { createRequire } = require('node:module')
const load = createRequire(require('node:path').resolve(__dirname, '../../server/package.json'))
const { chromium } = load('playwright')
const { source } = load('axe-core')
const assert = require('node:assert/strict')
const { pathToFileURL } = require('node:url')

async function main() {
  const plist = require('node:fs').readFileSync(require('node:path').resolve(__dirname, '../../Resources/Info.plist'), 'utf8')
  const build = plist.match(/<key>CFBundleVersion<\/key>\s*<string>(\d+)<\/string>/)[1]
  const browser = await chromium.launch({ executablePath: process.env.LUMADO_CHROMIUM })
  try {
    for (const width of [320, 960, 1140]) {
      const page = await browser.newPage({ viewport: { width, height: 810 } })
      const unexpected = []
      page.on('request', r => { if (!r.url().startsWith('file:')) unexpected.push(r.url()) })
      await page.addInitScript(() => {
        window.copies = []
        Object.defineProperty(navigator, 'clipboard', { value: {
          async writeText(s) {
            if (window.denyCopy) throw new Error('Simulated browser restriction')
            window.copies.push(s)
          },
        }})
      })
      await page.goto(pathToFileURL(process.argv[2] || 'docs/beta.html').href)
      await page.locator('header img').evaluate((img) => img.decode())
      await page.evaluate(source)
      const check = async () => {
        assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
        const issues = await page.evaluate(async () => (await window.axe.run()).violations.map(
          v => [v.id, v.nodes.map(n => n.target.join(' '))]))
        assert.deepEqual(issues, [])
      }
      await check()
      await page.getByText('Upgrading from 1.0.1 or Glint?').click()
      await check()
      await page.getByText('Upgrading from 1.0.1 or Glint?').click()
      await page.click('#begin')
      const position = await page.locator('#card').boundingBox()
      await page.click('#tasks summary')
      await page.locator('#tasks li').last().scrollIntoViewIfNeeded()
      await check()
      await page.click('#swap')
      assert.deepEqual(await page.locator('#card').boundingBox(), position)
      assert.match(await page.innerText('#time'), /10:00/)
      await page.click('#swap')
      assert.match(await page.innerText('#time'), /9:00/)
      await page.click('#finish')
      await page.click('#copy')
      assert.deepEqual(await page.evaluate(() => window.copies), [])
      assert.ok((await page.innerText('header')).includes('Build ' + build))
      await page.fill('#usual', 'My Mac')
      await page.selectOption('#setup', 'Needed help')
      await page.fill('#friction', 'Synthetic feedback')
      await page.click('#copy')
      assert.equal(await page.inputValue('#preview'), await page.evaluate(() => window.copies[0]))
      assert.match(await page.inputValue('#preview'), /Needed help/)
      assert.ok((await page.inputValue('#preview')).includes('build ' + build + ' feedback'))
      await page.evaluate(() => { window.denyCopy = true })
      await page.fill('#friction', 'My revised note')
      await page.click('#copy')
      assert.match(await page.innerText('#status'), /⌘C/)
      assert.match(await page.inputValue('#preview'), /My revised note/)
      assert.equal(await page.evaluate(() => window.copies.length), 1)
      await page.evaluate(() => document.querySelectorAll('details').forEach(d => {d.open = true}))
      await check()
      assert.deepEqual(unexpected, [])
      console.log('PASS', width, 'offline guide, feedback, copy fallback, reflow and axe checks')
      await page.close()
    }
  } finally { await browser.close() }
}
main().catch(e => { console.error(e); process.exitCode = 1 })
