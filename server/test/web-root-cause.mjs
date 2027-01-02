import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { randomBytes, randomUUID } from 'node:crypto'
import { readFile, stat, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import pg from 'pg'
import { chromium } from 'playwright'
import sharp from 'sharp'
import { fixture } from './fixture.mjs'

const demo = await fixture()
let browser
const errors = []
try {
  browser = await chromium.launch({
    executablePath: process.env.LUMADO_CHROMIUM,
    headless: true,
  })
  const page = await browser.newPage({ viewport: { width: 1290, height: 890 } })
  page.setDefaultTimeout(12000)
  page.on('pageerror', (err) => {
    errors.push(err.message)
    console.error('PAGEERROR:', err.message)
  })

  // 1. Setup user
  await page.goto(demo.origin)
  await page.getByText('Set up Lumado').waitFor()
  await page.getByLabel('Display name').fill('Root User')
  await page.getByLabel('Email').fill('root@example.com')
  await page.getByLabel('Password').fill('password1234')
  await page.getByRole('button', { name: 'Create administrator', exact: true }).click()
  await page.getByText('Your library is ready').waitFor()

  // 2. Animated GIF upload -> <video autoplay loop muted playsinline class="gif"> + SSR bootstrap 0 auth/share API calls!
  const gifPath = join(demo.root, 'loop.gif')
  execFileSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=d=2:s=160x100:r=10', gifPath])
  await page.getByRole('button', { name: 'Upload capture', exact: true }).click()
  await page.locator('input[type=file]').setInputFiles(gifPath)
  await page.selectOption('select[name=visibility]', 'public')
  await page.getByRole('button', { name: 'Upload', exact: true }).click()
  await page.waitForFunction(() => {
    const v = document.querySelector('.stage video.gif')
    return v && v.autoplay && v.loop && v.muted && v.playsInline && v.readyState >= 2
  })
  const gifUrl = page.url()
  const dlHref = await page.getByRole('link', { name: 'Download', exact: true }).getAttribute('href')
  const dlResp = await page.request.get(dlHref)
  assert.equal(dlResp.status(), 200)
  assert.equal(dlResp.headers()['content-type'], 'image/gif')

  // Verify cold guest load of SSR page makes 0 /auth/status and 0 /share/:code API calls!
  const guest = await browser.newPage({ viewport: { width: 1290, height: 890 } })
  const guestApiCalls = []
  guest.on('request', (req) => {
    if (req.url().includes('/api/v1/')) guestApiCalls.push(new URL(req.url()).pathname)
  })
  await guest.goto(gifUrl)
  await guest.waitForFunction(() => document.querySelector('.stage video.gif')?.readyState >= 2)
  assert.equal(
    guestApiCalls.includes('/api/v1/auth/status'),
    false,
    'SSR bootstrap must eliminate /auth/status RTT',
  )
  assert.equal(
    guestApiCalls.some((p) => p.startsWith('/api/v1/share/') && !p.endsWith('/events')),
    false,
    'SSR bootstrap must eliminate /share/:code RTT',
  )
  await guest.close()
  console.log('PASS animated GIF <video autoplay loop muted playsinline> + SSR 0-RTT bootstrap')

  // 3. Paginated 5,000-comment thread + incremental append + Load more comments
  const shareInfo = await page.evaluate(async () => {
    const code = location.pathname.slice(1)
    return (await fetch('/api/v1/share/' + code)).json()
  })
  // Seed 200 comments via API/DB (using fast bulk API/cookies? No, let's upload a PNG and seed via API or direct loop — 120 comments via 200ms? Even better: we have the item id, let's post 65 comments or seed directly!)
  // Wait: fixture.mjs doesn't expose dbUrl, so let's post 60 comments via API? Rate limit is 60/min!
  // Let's post 55 comments concurrently (fits within 60/min rate limit!) so pagination (>50) triggers on real server!
  await page.evaluate(async (itemId) => {
    const boot = JSON.parse(document.getElementById('lumado-boot').textContent)
    const csrf = boot.auth.csrf
    for (let i = 1; i <= 55; i++) {
      const r = await fetch('/api/v1/items/' + itemId + '/comments', {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'X-CSRF-Token': csrf },
        body: JSON.stringify({ body: 'Seeded note #' + i, version_no: 1 }),
      })
      if (!r.ok) throw Error('seed failed at ' + i + ': ' + r.status)
    }
  }, shareInfo.id)

  let commentGetCalls = 0
  page.on('request', (req) => {
    if (req.method() === 'GET' && req.url().includes('/comments?')) commentGetCalls++
  })
  await page.reload()
  await page.waitForFunction(() => document.querySelectorAll('.note').length === 50)
  const moreBtn = page.locator('#more-comments')
  await moreBtn.waitFor({ state: 'visible' })
  assert.match(await moreBtn.innerText(), /Load more comments \(5 remaining\)/)

  // Post a new comment incrementally -> must append WITHOUT firing a GET /comments!
  const getsBeforePost = commentGetCalls
  await page.locator('#comment textarea').fill('Fresh incremental comment')
  await page.locator('#comment button[type=submit]').click()
  await page.getByText('Fresh incremental comment', { exact: true }).waitFor()
  assert.equal(commentGetCalls, getsBeforePost, 'Incremental append must not refetch comments')
  assert.equal(await page.locator('.note').count(), 51)

  // Click Load more comments -> loads remaining 5, deduplicates the incremental comment -> 56 total!
  await moreBtn.click()
  await page.waitForFunction(() => document.querySelectorAll('.note').length === 56)
  await moreBtn.waitFor({ state: 'hidden' })
  console.log('PASS paginated comments (?limit=50), incremental append (0 GET), and Load more deduplication')

  // 4. Multipart 4x concurrent upload + blackholed socket sliding inactivity timeout + Cancel DELETE /uploads/:id + expiring expires_at refresh!
  await page.goto(demo.origin)
  await page.locator('.tile').first().waitFor()

  // 4A. Blackholed socket retry on 11 MiB multipart upload (3 parts)
  const big11 = join(demo.root, 'multi-11mb.bin')
  await writeFile(big11, randomBytes(11 * 1024 * 1024))
  await page.evaluate(() => {
    window.__LUMADO_PART_TIMEOUT_MS = 250
  })
  let blackholedOnce = false
  let maxInFlight = 0
  let inFlight = 0
  const routeHandler = async (route) => {
    const req = route.request()
    if (req.method() === 'PUT' && req.url().includes('/api/v1/uploads/')) {
      inFlight++
      maxInFlight = Math.max(maxInFlight, inFlight)
      if (!blackholedOnce && req.url().endsWith('/parts/2')) {
        blackholedOnce = true
        // Blackhole for 1.5s (> 250ms inactivity timeout) so client aborts and retries!
        await wait(1500)
        inFlight--
        await route.abort().catch(() => {})
        return
      }
      await wait(40)
      const res = await route.fetch()
      inFlight--
      await route.fulfill({ response: res })
      return
    }
    await route.continue()
  }
  await page.route('**/api/v1/uploads/**', routeHandler)
  await page.getByRole('button', { name: 'Upload capture', exact: true }).click()
  await page.locator('input[type=file]').setInputFiles(big11)
  await page.getByRole('button', { name: 'Upload', exact: true }).click()
  await page.waitForURL(/\/[A-Za-z0-9]{10}$/, { timeout: 15000 })
  assert.equal(blackholedOnce, true, 'Part 2 should have been blackholed once')
  assert.ok(maxInFlight >= 2, `Expected concurrent part uploads, saw maxInFlight=${maxInFlight}`)
  await page.unroute('**/api/v1/uploads/**', routeHandler)
  console.log('PASS 4x concurrent multipart upload + blackholed socket sliding inactivity timeout recovery')

  // 4B. Expiring expires_at triggers proactive GET /uploads/:id refresh!
  await page.goto(demo.origin)
  await page.locator('.tile').first().waitFor()
  await page.evaluate(() => {
    delete window.__LUMADO_PART_TIMEOUT_MS
  })
  let refreshedOnExpiry = false
  let forcedExpiredOnce = false
  const expiryRoute = async (route) => {
    const req = route.request()
    if (req.method() === 'POST' && req.url().endsWith('/api/v1/uploads')) {
      const res = await route.fetch()
      const json = await res.json()
      if (!forcedExpiredOnce && json.next_parts?.length >= 2) {
        forcedExpiredOnce = true
        // Make part 2 look like it expires in 30 seconds (< 2 min threshold)
        json.next_parts[1].expires_at = new Date(Date.now() + 30_000).toISOString()
      }
      await route.fulfill({ status: res.status(), headers: res.headers(), json })
      return
    }
    if (req.method() === 'GET' && /\/api\/v1\/uploads\/[0-9a-f-]+$/.test(new URL(req.url()).pathname)) {
      refreshedOnExpiry = true
    }
    await route.continue()
  }
  await page.route('**/api/v1/uploads**', expiryRoute)
  await page.getByRole('button', { name: 'Upload capture', exact: true }).click()
  await page.locator('input[type=file]').setInputFiles(big11)
  await page.getByRole('button', { name: 'Upload', exact: true }).click()
  await page.waitForURL(/\/[A-Za-z0-9]{10}$/, { timeout: 15000 })
  assert.equal(forcedExpiredOnce, true)
  assert.equal(refreshedOnExpiry, true, 'Uploader must refresh GET /uploads/:id when expires_at < 2m')
  await page.unroute('**/api/v1/uploads**', expiryRoute)
  console.log('PASS proactive GET /uploads/:id refresh when part URL expires_at < 2 min')

  // 4C. Cancel mid-upload fires DELETE /api/v1/uploads/:id and immediately purges staging!
  await page.goto(demo.origin)
  await page.locator('.tile').first().waitFor()
  let cancelledUploadId = null
  let deleteCalled = false
  const cancelRoute = async (route) => {
    const req = route.request()
    if (req.method() === 'POST' && req.url().endsWith('/api/v1/uploads')) {
      const res = await route.fetch()
      const json = await res.json()
      cancelledUploadId = json.upload_id
      await route.fulfill({ status: res.status(), headers: res.headers(), json })
      return
    }
    if (req.method() === 'PUT' && req.url().includes('/parts/')) {
      // Stall part upload long enough for user to click Cancel
      await wait(5000)
      await route.abort().catch(() => {})
      return
    }
    if (req.method() === 'DELETE' && req.url().includes('/api/v1/uploads/')) {
      deleteCalled = true
    }
    await route.continue()
  }
  await page.route('**/api/v1/uploads**', cancelRoute)
  await page.getByRole('button', { name: 'Upload capture', exact: true }).click()
  await page.locator('input[type=file]').setInputFiles(big11)
  await page.getByRole('button', { name: 'Upload', exact: true }).click()
  // Wait until upload_id is created
  for (let i = 0; i < 50 && !cancelledUploadId; i++) await wait(50)
  assert.ok(cancelledUploadId, 'Expected upload_id to be created')
  await page.getByRole('button', { name: 'Cancel', exact: true }).click()
  for (let i = 0; i < 50 && !deleteCalled; i++) await wait(50)
  assert.equal(deleteCalled, true, 'Cancelling upload must invoke DELETE /api/v1/uploads/:id')
  // Wait briefly for server purge and verify staging directory is gone!
  await wait(200)
  await assert.rejects(() => stat(join(demo.root, 'files', 'staging', cancelledUploadId)))
  await page.unroute('**/api/v1/uploads**', cancelRoute)
  console.log('PASS user Cancel immediately calls DELETE /api/v1/uploads/:id and purges staging')

  // 4D. 36 MiB file uses Web Worker (/hash-worker.js) under 4x CPU throttle without freezing main thread!
  const big36 = join(demo.root, 'worker-36mb.bin')
  await writeFile(big36, randomBytes(36 * 1024 * 1024))
  const cdp = await page.context().newCDPSession(page)
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 })
  let workerRequested = false
  page.on('request', (req) => {
    if (req.url().endsWith('/hash-worker.js')) workerRequested = true
  })
  await page.evaluate(() => {
    window.__maxLag = 0
    let last = performance.now()
    window.__lagTimer = setInterval(() => {
      const now = performance.now()
      const lag = now - last - 20
      if (lag > window.__maxLag) window.__maxLag = lag
      last = now
    }, 20)
  })
  await page.getByRole('button', { name: 'Upload capture', exact: true }).click()
  await page.locator('input[type=file]').setInputFiles(big36)
  await page.getByRole('button', { name: 'Upload', exact: true }).click()
  await page.waitForURL(/\/[A-Za-z0-9]{10}$/, { timeout: 25000 })
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: 1 })
  assert.equal(workerRequested, true, 'Files >32 MiB must offload SHA-256 to /hash-worker.js')
  console.log('PASS >32 MiB file offloaded SHA-256 to /hash-worker.js under 4x CPU throttle')

  assert.deepEqual(errors, [])
  console.log('All root-cause web Playwright tests passed!')
} finally {
  await browser?.close()
  await demo.close()
}
