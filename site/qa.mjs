// Run after building the static site. Reuse the viewer's Playwright and axe installation.
import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'
import { createServer } from 'node:http'
import { readFileSync, existsSync, statSync } from 'node:fs'
import { resolve, extname } from 'node:path'
import { once } from 'node:events'
const require = createRequire(new URL('../server/package.json', import.meta.url))
const { chromium } = require('playwright'),
  axe = require('axe-core')
const root = fileURLToPath(new URL('dist/', import.meta.url))
const { hosting } = JSON.parse(readFileSync(new URL('firebase.json', import.meta.url)))
const prod = process.argv[2]
const server = createServer((req, res) => {
  const route = new URL(req.url, 'http://localhost').pathname
  const name = route === '/' ? 'index.html' : route === '/compare' ? 'compare.html' : route.slice(1)
  let file = resolve(root, name)
  if (!file.startsWith(root) || !existsSync(file) || !statSync(file).isFile()) {
    file = root + '404.html'
    res.statusCode = 404
  }
  for (const { key, value } of hosting.headers[0].headers) res.setHeader(key, value)
  res.setHeader(
    'Content-Type',
    {
      '.css': 'text/css',
      '.js': 'text/javascript',
      '.html': 'text/html',
      '.svg': 'image/svg+xml',
      '.png': 'image/png',
      '.jpg': 'image/jpeg',
      '.webp': 'image/webp',
    }[extname(file)] || 'text/plain',
  )
  res.end(readFileSync(file))
})
if (!prod) {
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
}
const base = prod || 'http://127.0.0.1:' + server.address().port
const browser = await chromium.launch({ executablePath: process.env.LUMADO_CHROMIUM })
const errors = []
async function createPage(width, reduce = true) {
  const page = await browser.newPage({
    viewport: { width, height: 864 },
    reducedMotion: reduce ? 'reduce' : 'no-preference',
  })
  page.on('pageerror', (e) => errors.push(e.message))
  page.on('console', (m) => {
    if (m.type() === 'error' && !m.text().includes('404')) errors.push(m.text().slice(0, 180))
  })
  page.setDefaultTimeout(6000)
  await page.addInitScript({ content: axe.source })
  return page
}
async function audit(page, width) {
  const checks = await page.evaluate(async () => {
    const visible = [...document.images].filter((img) => img.offsetWidth)
    await Promise.all(visible.map((el) => el.decode()))
    return {
      width: document.documentElement.scrollWidth,
      primary: document.querySelectorAll('.download').length,
      failures: (await window.axe.run()).violations.map((v) => [
        v.id,
        ...v.nodes.slice(0, 3).map((n) => n.target),
      ]),
    }
  })
  assert.equal(checks.width, width)
  assert.equal(checks.primary, 1)
  assert.deepEqual(checks.failures, [])
  assert.equal(
    await page.locator('.download').getAttribute('href'),
    hosting.redirects[0].destination,
  )
}
try {
  for (const width of [320, 390, 740, 768, 1024, 1050, 1360, 1440]) {
    const page = await createPage(width)
    assert.equal((await page.goto(base + '/')).status(), 200)
    await audit(page, width)
    assert.equal(await page.locator('#toggle').getAttribute('aria-label'), 'Play examples')
    const positions = new Set()
    for (const noun of [
      'coding agents',
      'teammates',
      'clients',
      'friends',
      'designers',
      'coworkers',
    ]) {
      assert.equal(await page.locator('.inner .active').textContent(), noun)
      assert.equal(await page.locator('.stage [aria-hidden="false"].example').count(), 1)
      positions.add(
        await page.locator('.download').evaluate((el) => el.getBoundingClientRect().top + scrollY),
      )
      await page.locator('#next').click()
    }
    assert.equal(positions.size, 1)
    for (const link of await page.locator('.choices a').all()) {
      await link.click()
      const href = await link.getAttribute('href')
      assert.equal(new URL(page.url()).hash, href)
      assert.equal(await page.locator('.feature:visible').count(), 1)
      await page.locator(href + ' img').evaluate((img) => img.decode())
    }
    await page.reload()
    assert.ok(await page.locator('#tool-recorder').isVisible())
    await page.locator('footer a[href="/#privacy"]').click()
    await page.locator('#privacy[open]').waitFor()
    if (width <= 740) {
      await page.locator('.menu summary').click()
      await page.keyboard.press('Escape')
      assert.equal(await page.locator('.menu[open]').count(), 0)
      await page.locator('.menu summary').click()
    }
    await page.getByRole('navigation').getByText('Compare prices').click()
    await page.waitForURL(base + '/compare')
    await page.locator('h1').waitFor()
    await audit(page, width)
    if (width <= 1040) {
      assert.equal(await page.locator('.mobile-prices summary').count(), 6)
      for (const row of await page.locator('.mobile-prices summary').all()) await row.click()
      assert.equal(await page.locator('.mobile-prices details[open]').count(), 6)
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
    } else {
      assert.deepEqual(await page.locator('.cost strong').allTextContents(), [
        '$0',
        '$35',
        '$12',
        '$39',
        '$119.40',
        '$180',
      ])
    }
    await page.getByRole('link', { name: 'compare the fix' }).click()
    await page.locator('#tool-comparison:visible').waitFor()
    await page.close()
    console.log(width, 'passed')
  }
  const p = await createPage(1360, false)
  await p.clock.install()
  await p.goto(base + '/')
  await p.clock.runFor(8100)
  assert.equal(await p.locator('.inner .active').innerText(), 'teammates')
  await p.locator('#toggle').click()
  await p.clock.runFor(8500)
  assert.equal(await p.locator('.inner .active').innerText(), 'teammates')
  await p.locator('#prev').click()
  assert.equal(await p.locator('.inner .active').innerText(), 'coding agents')
  assert.equal((await p.goto(base + '/missing-page-test')).status(), 404)
  assert.equal(await p.locator('h1').innerText(), 'Page not found')
  assert.deepEqual(errors, [])
  console.log('Passed automatic rotation, pause, manual navigation, 404 and console checks')
} finally {
  await browser.close()
  if (!prod) server.close()
}
