import { chromium } from 'playwright'
import sharp from 'sharp'
import assert from 'node:assert/strict'
const browser = await chromium.launch({ headless: true, executablePath: process.env.LUMADO_CHROMIUM })
const page = await browser.newPage()
page.setDefaultTimeout(4000)
let notes = [],
  posts = 0,
  compareFails = 1,
  getFails = 0,
  postGate,
  getGate,
  postFails = 0,
  urlEpoch = 0,
  newVersion = false
const err = []
page.on('pageerror', (m) => err.push(m.message))
const media = await sharp({ create: { width: 40, height: 20, channels: 3, background: '#dd7700' } })
  .png()
  .toBuffer()
const item = (v) => ({
  id: 'synthetic',
  current_version: newVersion ? 3 : 2,
  version_no: v,
  title: 'Lumado fixture',
  visibility: 'private',
  created_at: '2026-10-25',
  download_enabled: true,
  width: 500 * v,
  height: 300 * v,
  type: 'image',
  status: 'ready',
  owner: true,
  media_url: '/image' + v + '?e=' + urlEpoch,
  download_url: '/download' + v + '?e=' + urlEpoch,
  versions: (newVersion ? [3, 2, 1] : [2, 1]).map((version_no) => ({
    version_no,
    processing_state: 'ready',
  })),
})
await page.route('**/*', async (route) => {
  const req = route.request()
  const url = new URL(req.url())
  if (url.origin !== 'http://127.0.0.1:18248') return route.abort()
  const p = url.pathname
  const ok = (json) => route.fulfill({ json })
  const fail = (msg) => route.fulfill({ status: 503, json: { error: { message: msg } } })
  if (p === '/ABCDEF1234') return route.fulfill({ path: 'public/index.html' })
  if (p === '/style.css' || p === '/mark.svg') return route.fulfill({ path: 'public' + p })
  if (p === '/app.js') return route.fulfill({ path: 'dist/web/app.js' })
  if (p === '/api/v1/auth/status') return ok({ user: { display_name: 'Demo' } })
  if (p === '/api/v1/share/ABCDEF1234') return ok(item(newVersion ? 3 : 2))
  if (p === '/api/v1/items/synthetic') return ok(item(+url.searchParams.get('version')))
  if (p === '/api/v1/items/synthetic/analytics')
    return ok({ total_views: 0, unique_views: 0, recent_views: [] })
  if (p === '/api/v1/items/synthetic/comments') {
    if (req.method() === 'POST') {
      if (postFails > 0) {
        postFails--
        return fail('Failed to post')
      }
      const id = String(++posts)
      notes.push({
        parent_id: null,
        ...req.postDataJSON(),
        id,
        author_name: 'Fixture',
        created_at: '2026-01-01',
      })
      if (postGate) await postGate.promise
      return ok({ id })
    }
    if (getGate) await getGate.promise
    if (getFails > 0) {
      getFails--
      return fail('Discussion temporarily unavailable')
    }
    return ok({ comments: notes })
  }
  if (p === '/image1' && compareFails > 0) {
    compareFails--
    return fail('Image missing')
  }
  if ((p.startsWith('/image') || p.startsWith('/download')) && +url.searchParams.get('e') < urlEpoch)
    return fail('Link expired')
  if (p.startsWith('/image') || p.startsWith('/download'))
    return route.fulfill({ body: media, contentType: 'image/png', headers: { 'Cache-Control': 'no-store' } })
  return route.abort()
})
try {
  await page.addInitScript(() => {
    const original = window.setInterval
    window.setInterval = (fn, ms, ...args) => {
      if (ms === 480000) {
        window.refreshNow = fn
        return 1
      }
      return original(fn, ms, ...args)
    }
  })
  await page.goto('http://127.0.0.1:18248/ABCDEF1234?preview=1')
  const post = page.locator('#comment button[type=submit]'),
    textarea = page.locator('textarea'),
    compare = page.locator('#compare')
  await post.waitFor()
  await compare.click()
  await page.locator('#notice:visible').waitFor()
  assert.equal(await page.locator('.title a.button').getAttribute('href'), '/download2?e=0')
  assert.equal(await compare.getAttribute('aria-pressed'), 'false')
  const toggle = async (on) => {
    await compare.click()
    await page.waitForFunction(
      (expected) => document.querySelector('#compare').getAttribute('aria-pressed') === expected,
      String(on),
    )
  }
  await toggle(true)
  assert.match(await page.locator('.title a.button').getAttribute('href'), /^\/download1/)
  urlEpoch++
  await page.evaluate(() => window.refreshNow())
  assert.match(await page.locator('.title a.button').getAttribute('href'), /download1\?e=1/)
  await toggle(false)
  assert.match(await page.locator('.title a.button').getAttribute('href'), /download2\?e=1/)
  console.log('PASS compare decode failure leaves current, retry, URL refresh while comparing, return')
  const idle = () => page.locator('#comment button[type=submit]:not([aria-disabled])').waitFor()
  const notice = (text) => page.getByText(text, { exact: true }).waitFor()
  const checkFocus = async (el) =>
    assert.equal(await el.evaluate((node) => document.activeElement === node), true)
  // Acknowledged write, failed read. Keep duplicate submits blocked while the write is pending.
  getFails = 1
  postGate = Promise.withResolvers()
  await textarea.fill('Note 1')
  await post.focus()
  await page.keyboard.press('Enter')
  await page.keyboard.press('Enter')
  postGate.resolve()
  await idle()
  await notice('Comment posted. The discussion couldn’t be refreshed.')
  assert.equal(posts, 1)
  assert.equal(await textarea.inputValue(), '')
  await post.click()
  assert.equal(await textarea.evaluate((node) => node.validity.valueMissing), true)
  // Retrying the read must not repeat a successful write or discard a new draft.
  await textarea.fill('Note 2')
  await page.getByRole('button', { name: 'Refresh discussion' }).click()
  await page.locator('#note-1').waitFor()
  await checkFocus(page.locator('#note-1'))
  assert.equal(await textarea.inputValue(), 'Note 2')
  assert.equal(posts, 1)
  // Failed writes, unlike failed reads, must keep the original draft available for retry.
  postFails = 1
  await post.click()
  await idle()
  await notice('Failed to post')
  assert.equal(await textarea.inputValue(), 'Note 2')
  assert.equal(posts, 1)
  // Type while the POST is outstanding. The next draft and current focus must survive.
  postGate = Promise.withResolvers()
  await post.click()
  await textarea.fill('Next separate thought')
  postGate.resolve()
  await idle()
  await page.getByText('Note 2', { exact: true }).waitFor()
  assert.equal(await page.locator('.note').count(), 2)
  assert.equal(await textarea.inputValue(), 'Next separate thought')
  await checkFocus(textarea)
  // Start a different reply while the GET is outstanding.
  await page.locator('[data-reply="1"]').click()
  getGate = Promise.withResolvers()
  const pending = page.waitForRequest((req) => req.method() === 'GET' && req.url().includes('/comments?'))
  await post.click()
  await pending
  await page.locator('[data-reply="2"]').click()
  await textarea.fill('Reply to the second note')
  getGate.resolve()
  await idle()
  await checkFocus(textarea)
  assert.equal(await textarea.inputValue(), 'Reply to the second note')
  assert.equal(await page.locator('#reply').isVisible(), true)
  await post.click()
  await idle()
  assert.deepEqual(
    notes.map((n) => n.parent_id),
    [null, null, '1', '2'],
  )
  assert.equal(await page.locator('#reply').isVisible(), false)
  console.log('Verified failed read after posted comment, failed write, draft, focus and reply continuity')

  await toggle(true)
  urlEpoch++
  newVersion = true
  await page.evaluate(() => window.refreshNow())
  const verifyDownload = async (v) => {
    const href = await page.locator('.title a.button').getAttribute('href')
    assert.equal(href, '/download' + v + '?e=' + urlEpoch)
    assert.equal(await page.evaluate(async (url) => (await fetch(url)).ok, href), true)
    assert.equal(await page.locator('#copy').innerText(), 'Copy current link')
  }
  await verifyDownload(1)
  urlEpoch++
  await toggle(false)
  await verifyDownload(2)
  await page.locator('.stage img').evaluate((img) => img.decode())
  assert.equal(await page.locator('.stage img').getAttribute('src'), '/image2?e=3')
  assert.equal(await page.locator('#version').inputValue(), '2')
  assert.equal(await page.locator('#version option:checked').innerText(), 'Version 2')
  assert.equal(await page.locator('#version option[value="3"]').innerText(), 'Version 3 (current)')
  assert.equal(await page.locator('#thread').isVisible(), true)
  assert.deepEqual(err, [])
  console.log('Verified renewed comparison and return to v2 after v3 became current')
} finally {
  postGate?.resolve()
  getGate?.resolve()
  await browser.close()
}
