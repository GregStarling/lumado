// Run after building the static site. Reuse the viewer's Playwright and axe installation.
import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'
import { createServer } from 'node:http'
import { readFileSync, existsSync, statSync } from 'node:fs'
import { resolve, extname } from 'node:path'
import { once } from 'node:events'
import { siteMeta } from './data.mjs'
import { captureURL } from './screenshots/images.mjs'
const require = createRequire(new URL('../server/package.json', import.meta.url))
const { chromium } = require('playwright'),
  axe = require('axe-core')
const root = fileURLToPath(new URL('dist/', import.meta.url))
const { hosting } = JSON.parse(readFileSync(new URL('firebase.json', import.meta.url)))
const prod = process.argv[2]

// A Windows release could become GitHub's latest release independently of the Mac app.
const { repo, version, dmg, release } = siteMeta
assert.equal(dmg, `${repo}/releases/download/v${version}/Lumado-${version}.dmg`)
assert.equal(release, `${repo}/releases/tag/v${version}`)
const macRedirect = hosting.redirects.find((rule) => rule.source === '/download')
assert.equal(macRedirect?.type, 302)
assert.equal(macRedirect.destination, dmg)

function resolveCleanUrl(route) {
  if (route === '/') return resolve(root, 'index.html')
  const rel = route.replace(/^\/+/, '')
  const direct = resolve(root, rel)
  if (direct.startsWith(root) && existsSync(direct) && statSync(direct).isFile()) return direct
  const html = resolve(root, rel + '.html')
  if (html.startsWith(root) && existsSync(html) && statSync(html).isFile()) return html
  return null
}

const server = createServer((req, res) => {
  const route = new URL(req.url, 'http://localhost').pathname
  let file = resolveCleanUrl(route)
  if (!file) {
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
      '.xml': 'application/xml',
      '.txt': 'text/plain; charset=utf-8',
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
  page.setDefaultTimeout(prod ? 20000 : 6000)
  await page.addInitScript({ content: axe.source })
  return page
}

async function audit(page, width, expectedPath) {
  const checks = await page.evaluate(async () => {
    const visible = [...document.images].filter((img) => img.offsetWidth)
    await Promise.all(visible.map((el) => el.decode()))
    const ldNodes = [...document.querySelectorAll('script[type="application/ld+json"]')].map((s) =>
      JSON.parse(s.textContent),
    )
    const graph = ldNodes.flatMap((data) => data['@graph'] || [])
    const faq = graph.find((item) => item['@type'] === 'FAQPage')
    const app = graph.find((item) => item['@type'] === 'SoftwareApplication')
    return {
      faq: faq?.mainEntity.map((item) => [item.name, item.acceptedAnswer.text]),
      displayed: [...document.querySelectorAll('.help details')].map((el) => [
        el.querySelector('summary').textContent,
        el.querySelector('p').textContent,
      ]),
      version: app?.softwareVersion,
      captures: [...document.querySelectorAll('.open-capture')].map((link) => {
        const img = link.querySelector('img')
        return [img.getAttribute('src'), link.getAttribute('href')]
      }),
      width: document.documentElement.scrollWidth,
      primary: document.querySelectorAll('.download').length,
      canonical: document.querySelector('link[rel="canonical"]')?.getAttribute('href') || null,
      ldCount: ldNodes.length,
      h1Count: document.querySelectorAll('h1').length,
      failures: (await window.axe.run()).violations.map((v) => [
        v.id,
        ...v.nodes.slice(0, 3).map((n) => n.target),
      ]),
    }
  })
  assert.equal(checks.width, width, `Horizontal overflow at ${width}px on ${expectedPath}`)
  assert.equal(checks.primary, 1, `Expected 1 primary download CTA on ${expectedPath}`)
  assert.equal(checks.h1Count, 1, `Expected 1 h1 on ${expectedPath}`)
  assert.equal(
    checks.canonical,
    'https://lumado.app' + expectedPath,
    `Unexpected canonical on ${expectedPath}`,
  )
  assert.ok(checks.ldCount >= 1, `Missing JSON-LD on ${expectedPath}`)
  assert.equal(checks.version, version)
  assert.ok(checks.displayed.length > 0)
  assert.deepEqual(
    checks.faq,
    checks.displayed,
    `FAQ schema differs from answers on ${expectedPath}`,
  )
  for (const [src, href] of checks.captures) {
    const name = src.match(/^\/assets\/([a-z]+)\.webp/)?.[1]
    assert.equal(src, captureURL(name))
    assert.equal(href, src)
  }
  assert.deepEqual(checks.failures, [], `axe violations on ${expectedPath} at ${width}px`)
  assert.equal(await page.locator('.download').getAttribute('href'), dmg)
  for (const url of [release, dmg + '.sha256']) {
    assert.equal(await page.locator(`footer a[href="${url}"]`).count(), 1)
  }
  if (expectedPath === '/') {
    for (const url of [dmg, release]) {
      assert.equal(await page.locator(`#updates a[href="${url}"]`).count(), 1)
    }
  }
}

async function checkViewer(page) {
  const link = page.locator('.example.active .open-capture')
  await link.focus()
  await page.keyboard.press('Enter')
  const viewer = page.locator('.viewer[open]')
  await viewer.locator('img').evaluate((image) => image.decode())
  assert.equal(
    await viewer.locator('img').evaluate((img) => img.src),
    await link.evaluate((a) => a.href),
  )
  const zoom = viewer.locator('.viewer-bar > button')
  const before = await zoom.innerText()
  await zoom.click()
  assert.equal(await zoom.innerText(), before === 'Zoom in' ? 'Fit image' : 'Zoom in')
  assert.deepEqual(
    await page.evaluate(async () => (await window.axe.run()).violations.map((v) => v.id)),
    [],
  )
  await page.keyboard.press('Escape')
  await viewer.waitFor({ state: 'hidden' })
  assert.ok(await link.evaluate((el) => document.activeElement === el))

  // Close and immediately reopen. A delayed close event must not clear the new image.
  await page.evaluate(() => {
    const open = () => document.querySelector('.example.active .open-capture').click()
    open()
    document.querySelector('.viewer').close()
    document.getElementById('next').click()
    open()
  })
  await page.evaluate(
    () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))),
  )
  assert.equal(
    await viewer.locator('img').evaluate((img) => img.src),
    new URL(captureURL('chart'), base).href,
  )
  await viewer.getByRole('button', { name: 'Close' }).click()
  await page.locator('#prev').click()
}

async function checkTableLinks(page) {
  const links = page.locator('.matrix-scroll thead a')
  assert.equal(await links.count(), 6)
  await links.first().focus()
  const order = [0, 1, 2, 3, 4, 5, 4, 3, 2, 1, 0]
  for (const [step, index] of order.entries()) {
    if (step > 0) await page.keyboard.press(index > order[step - 1] ? 'Tab' : 'Shift+Tab')
    const link = links.nth(index)
    const visible = await link.evaluate((el) => {
      const box = el.getBoundingClientRect()
      const edge = el.closest('tr').firstElementChild.getBoundingClientRect().right
      const right = el.closest('.matrix-scroll').getBoundingClientRect().right
      return (
        document.activeElement === el &&
        box.height >= 44 &&
        box.left >= edge - 1 &&
        box.right <= right + 1
      )
    })
    assert.ok(visible, `Hidden or undersized table link for ${await link.innerText()}`)
  }
}

const allRoutes = [
  '/best-screen-capture-tool',
  '/compare/cleanshot-x',
  '/compare/shottr',
  '/compare/snagit',
  '/compare/zight',
  '/compare/loom',
]

try {
  for (const width of [320, 390, 740, 768, 1024, 1050, 1360, 1440]) {
    const page = await createPage(width)
    assert.equal((await page.goto(base + '/')).status(), 200)
    await audit(page, width, '/')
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
    assert.equal(await page.locator('.example:not([inert])').count(), 1)
    await page.locator('#next').focus()
    await page.keyboard.press('ArrowLeft')
    assert.equal(await page.locator('.step').textContent(), '6 / 6')
    await page.keyboard.press('ArrowRight')
    assert.match(await page.locator('.controls [role="status"]').textContent(), /coding agents/)
    if (width === 390 || width === 1360) await checkViewer(page)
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
    await page.getByRole('navigation').getByRole('link', { name: 'Compare', exact: true }).click()
    await page.waitForURL(base + '/compare')
    await page.locator('h1').waitFor()
    await audit(page, width, '/compare')
    assert.ok((await page.locator('.matrix tbody tr:not(.group-row)').count()) >= 30)
    assert.equal(await page.locator('.vs-hub .vs-row').count(), 5)
    if (width <= 1040) await checkTableLinks(page)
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
    console.log(width, 'core flow passed')
  }

  // Audit all new head-to-head and pillar pages at mobile, tablet, and desktop widths
  for (const width of [320, 390, 768, 1050, 1360]) {
    const page = await createPage(width)
    for (const route of allRoutes) {
      assert.equal((await page.goto(base + route)).status(), 200)
      await page.locator('h1').waitFor()
      await audit(page, width, route)
    }
    await page.close()
    console.log(width, 'new pages passed')
  }

  // Verify hub -> head-to-head -> pillar navigation and machine-readable SEO/AEO endpoints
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

  await p.locator('#toggle').click()
  assert.equal(await p.locator('#toggle').getAttribute('aria-label'), 'Pause examples')
  await p.emulateMedia({ reducedMotion: 'reduce' })
  // The browser dispatches matchMedia changes at render time, outside the fake clock.
  await p.locator('#toggle[aria-label="Play examples"]').waitFor()
  await p.clock.runFor(8100)
  assert.equal(await p.locator('#toggle').getAttribute('aria-label'), 'Play examples')
  assert.equal(await p.locator('.inner .active').innerText(), 'coding agents')

  await p.goto(base + '/compare')
  await p.locator('.vs-hub a[href="/compare/zight"]').click()
  await p.waitForURL(base + '/compare/zight')
  assert.equal(await p.locator('h1').innerText(), 'Lumado vs. Zight')
  await p.locator('.more-vs a[href="/best-screen-capture-tool"]').click()
  await p.waitForURL(base + '/best-screen-capture-tool')
  assert.match(await p.locator('h1').innerText(), /^Why Lumado\?$/)

  for (const endpoint of ['/sitemap.xml', '/robots.txt', '/llms.txt', '/llms-full.txt']) {
    const res = await p.request.get(base + endpoint)
    assert.equal(res.status(), 200, `${endpoint} should return 200`)
    const body = await res.text()
    assert.ok(body.includes('https://lumado.app'), `${endpoint} missing lumado.app URL`)
  }
  const sitemapText = await (await p.request.get(base + '/sitemap.xml')).text()
  for (const route of ['/', '/compare', ...allRoutes]) {
    assert.ok(sitemapText.includes('https://lumado.app' + route), `sitemap missing ${route}`)
  }

  assert.equal((await p.goto(base + '/missing-page-test')).status(), 404)
  assert.equal(await p.locator('h1').innerText(), 'Page not found')
  assert.deepEqual(
    await p.evaluate(async () => (await window.axe.run()).violations.map((v) => v.id)),
    [],
  )
  assert.equal(await p.locator('meta[name="robots"]').getAttribute('content'), 'noindex')
  assert.equal(await p.locator('.download').getAttribute('href'), dmg)
  await p.locator('main a[href="/#help"]').click()
  await p.waitForURL(base + '/#help')
  assert.deepEqual(errors, [])
  console.log(
    'Passed automatic rotation, pause, manual navigation, SEO/AEO endpoints, 404 and console checks',
  )
} finally {
  await browser.close()
  if (!prod) server.close()
}
