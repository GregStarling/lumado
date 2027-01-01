import { chromium } from 'playwright'
import assert from 'node:assert/strict'
import { createHash, randomBytes } from 'node:crypto'
import { createServer } from 'node:http'
import { mkdtemp, open, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const executablePath = process.env.LUMADO_CHROMIUM
const TINY_PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  'base64',
)

const indexHtml = await readFile(new URL('../public/index.html', import.meta.url))
const styleCss = await readFile(new URL('../public/style.css', import.meta.url))
const markSvg = await readFile(new URL('../public/mark.svg', import.meta.url))
const appJs = await readFile(new URL('../dist/web/app.js', import.meta.url))
const hashWorkerJs = await readFile(new URL('../dist/web/hash-worker.js', import.meta.url))

const state = {
  origin: '',
  comments: [],
  seq: 0,
  commentsGetCount: 0,
  analyticsGetCount: 0,
  analyticsFailOnce: false,
  postFailOnce: false,
  part2Attempts: 0,
  part2FailMode: 'transient', // 'transient' | 'permanent403' | 'hang'
  uploadReceived: new Map(),
  uploadSha256: null,
  hashWorkerRequests: 0,
  uploadStartedAt: 0,
  uploadCompleteCalls: 0,
  partDelayMs: 0,
}

const server = createServer(async (req, res) => {
  const url = new URL(req.url, 'http://127.0.0.1')
  const p = url.pathname
  res.setHeader('Cache-Control', 'no-store')

  if (p === '/' || p === '/ABCDEF1234') {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' })
    return res.end(indexHtml)
  }
  if (p === '/style.css') {
    res.writeHead(200, { 'Content-Type': 'text/css; charset=utf-8' })
    return res.end(styleCss)
  }
  if (p === '/mark.svg') {
    res.writeHead(200, { 'Content-Type': 'image/svg+xml' })
    return res.end(markSvg)
  }
  if (p === '/app.js') {
    res.writeHead(200, { 'Content-Type': 'application/javascript; charset=utf-8' })
    return res.end(appJs)
  }
  if (p === '/hash-worker.js') {
    state.hashWorkerRequests++
    res.writeHead(200, { 'Content-Type': 'application/javascript; charset=utf-8' })
    return res.end(hashWorkerJs)
  }
  if (p === '/media.png') {
    res.writeHead(200, { 'Content-Type': 'image/png' })
    return res.end(TINY_PNG)
  }
  if (p === '/api/v1/auth/status') {
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ user: { id: 'u1', display_name: 'Alice', email: 'a@example.com' }, csrf: 'tok' }))
  }
  if (p === '/api/v1/items' && req.method === 'GET') {
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ items: [], next_cursor: null }))
  }
  if (p === '/api/v1/share/ABCDEF1234') {
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(
      JSON.stringify({
        id: 'item-1',
        short_code: 'ABCDEF1234',
        title: 'Edge Test Capture',
        type: 'image',
        status: 'ready',
        visibility: 'public',
        created_at: '2026-02-01T12:00:00Z',
        download_enabled: true,
        current_version: 1,
        version_no: 1,
        version_lock: 1,
        owner: true,
        total_views: 9,
        unique_views: 4,
        width: 100,
        height: 100,
        media_url: state.origin + '/media.png',
        download_url: state.origin + '/media.png',
        versions: [{ version_no: 1, processing_state: 'ready' }],
      }),
    )
  }
  if (p === '/api/v1/items/item-1/analytics') {
    state.analyticsGetCount++
    if (state.analyticsFailOnce) {
      state.analyticsFailOnce = false
      res.writeHead(503, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify({ error: { message: 'Analytics temporarily offline' } }))
    }
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(
      JSON.stringify({
        total_views: 11,
        unique_views: 5,
        avg_completion_pct: 0,
        recent_views: [{ created_at: '2026-02-01T13:00:00Z', device_type: 'desktop', watch_ms: 0 }],
      }),
    )
  }
  if (p === '/api/v1/items/item-1/comments') {
    if (req.method === 'GET') {
      state.commentsGetCount++
      res.writeHead(200, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify({ comments: state.comments }))
    }
    if (req.method === 'POST') {
      let raw = ''
      for await (const c of req) raw += c
      if (state.postFailOnce) {
        state.postFailOnce = false
        res.writeHead(503, { 'Content-Type': 'application/json' })
        return res.end(JSON.stringify({ error: { message: 'Network unavailable' } }))
      }
      const b = JSON.parse(raw)
      const id = 'n-' + ++state.seq
      const created = {
        id,
        parent_id: b.parent_id ?? null,
        body: b.body,
        author_name: 'Alice',
        version_no: b.version_no ?? 1,
        timestamp_ms: b.timestamp_ms ?? null,
        resolved: false,
        created_at: '2026-02-01T12:05:00Z',
      }
      state.comments.push(created)
      res.writeHead(201, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify({ id, comment: created }))
    }
  }
  if (p.startsWith('/api/v1/items/item-1/comments/') && req.method === 'PATCH') {
    let raw = ''
    for await (const c of req) raw += c
    const { resolved } = JSON.parse(raw)
    const id = p.split('/').pop()
    const note = state.comments.find((n) => n.id === id)
    if (note) note.resolved = resolved
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ resolved }))
  }
  if (p === '/api/v1/uploads' && req.method === 'POST') {
    let raw = ''
    for await (const c of req) raw += c
    const b = JSON.parse(raw)
    const partSize = 5 * 1024 * 1024
    const totalParts = Math.ceil(b.size_bytes / partSize)
    state.uploadReceived.clear()
    state.part2Attempts = 0
    state.uploadSha256 = null
    state.uploadStartedAt = Date.now()
    const next_parts = Array.from({ length: totalParts }, (_, idx) => ({
      part_number: idx + 1,
      url: state.origin + '/part/' + (idx + 1),
    }))
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ upload_id: 'up-edge', part_size: partSize, total_parts: totalParts, next_parts }))
  }
  if (p.startsWith('/part/') && req.method === 'PUT') {
    const num = Number(p.split('/').pop())
    for await (const _ of req) {
      // drain
    }
    if (state.partDelayMs > 0) {
      await new Promise((r) => setTimeout(r, state.partDelayMs))
    }
    if (num === 2) {
      state.part2Attempts++
      if (state.part2FailMode === 'transient' && state.part2Attempts === 1) {
        req.socket.destroy()
        return
      }
      if (state.part2FailMode === 'transient' && state.part2Attempts === 2) {
        res.writeHead(503)
        return res.end('Temporary overload')
      }
      if (state.part2FailMode === 'permanent403') {
        res.writeHead(403)
        return res.end('Forbidden')
      }
    }
    state.uploadReceived.set(num, '"etag-' + num + '"')
    res.writeHead(200, { ETag: '"etag-' + num + '"' })
    return res.end()
  }
  if (p === '/api/v1/uploads/up-edge' && req.method === 'GET') {
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ upload_id: 'up-edge', part_size: 5 * 1024 * 1024, total_parts: 3, next_parts: [] }))
  }
  if (p === '/api/v1/uploads/up-edge/complete' && req.method === 'POST') {
    let raw = ''
    for await (const c of req) raw += c
    const b = JSON.parse(raw)
    state.uploadCompleteCalls++
    state.uploadSha256 = b.sha256
    res.writeHead(200, { 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ item: { id: 'item-1', short_code: 'ABCDEF1234', share_url: state.origin + '/ABCDEF1234', version_no: 1 } }))
  }
  res.writeHead(404)
  res.end()
})

await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
state.origin = 'http://127.0.0.1:' + server.address().port

const browser = await chromium.launch({ executablePath, headless: true })
const dir = await mkdtemp(join(tmpdir(), 'lumado-web-edge-'))
const pageErrors = []

try {
  const page = await browser.newPage()
  page.setDefaultTimeout(10000)
  page.on('pageerror', (e) => pageErrors.push(e.message))

  // 1. Lazy analytics + error retry + toggle idempotency
  state.analyticsFailOnce = true
  await page.goto(state.origin + '/ABCDEF1234?preview=1')
  await page.getByText('No comments on this version yet.').waitFor()
  assert.equal(state.analyticsGetCount, 0, 'Analytics must not be fetched before expanding Activity')
  assert.equal(await page.locator('summary', { hasText: 'Activity' }).innerText(), 'Activity9 views')
  assert.equal(state.commentsGetCount, 1)

  // First open fails -> shows error & Try again
  await page.locator('summary', { hasText: 'Activity' }).click()
  await page.getByText('Analytics temporarily offline').waitFor()
  assert.equal(state.analyticsGetCount, 1)

  // Click Try again -> succeeds & updates summary view count
  await page.getByRole('button', { name: 'Try again' }).click()
  await page.getByText('5 unique sessions').waitFor()
  assert.equal(state.analyticsGetCount, 2)
  assert.equal(await page.locator('summary', { hasText: 'Activity' }).innerText(), 'Activity11 views')

  // Closing and reopening should NOT re-fetch once loaded
  await page.locator('summary', { hasText: 'Activity' }).click()
  await page.locator('summary', { hasText: 'Activity' }).click()
  await page.waitForTimeout(150)
  assert.equal(state.analyticsGetCount, 2)
  console.log('PASS lazy Activity analytics, error retry, and toggle idempotency')

  // 2. Incremental append from empty state -> nested depth 4 -> delegated Resolve/Reopen -> offline draft preservation
  await page.fill('#comment textarea', 'Root comment')
  await page.click('#comment button[type=submit]')
  await page.locator('#note-n-1').waitFor()
  assert.equal(state.commentsGetCount, 1, 'Posting comment must NOT re-fetch GET /comments')
  assert.equal(await page.getByText('No comments on this version yet.').count(), 0)

  // Build depth 1, 2, 3, 4 replies via delegated Reply clicks
  for (let d = 1; d <= 4; d++) {
    await page.locator('[data-reply="n-' + d + '"]').click()
    await page.fill('#comment textarea', 'Reply depth ' + d)
    await page.click('#comment button[type=submit]')
    await page.locator('#note-n-' + (d + 1)).waitFor()
  }
  assert.equal(state.commentsGetCount, 1, 'Nested replies must all append without re-fetching GET /comments')
  // Depth 0,1,2 containers have class 'replies'; depth 3 container does NOT (matches display())
  assert.equal(await page.locator('[data-replies-for="n-1"]').evaluate((el) => el.classList.contains('replies')), true)
  assert.equal(await page.locator('[data-replies-for="n-3"]').evaluate((el) => el.classList.contains('replies')), true)
  assert.equal(await page.locator('[data-replies-for="n-4"]').evaluate((el) => el.classList.contains('replies')), false)
  // Verify zero individual onclick handlers
  assert.equal(
    await page.evaluate(() => [...document.querySelectorAll('#notes button')].filter((b) => typeof b.onclick === 'function').length),
    0,
  )

  // Delegated Resolve / Reopen on dynamically appended nested comment
  const resolveBtn = page.locator('[data-resolve="n-5"]')
  await resolveBtn.click()
  await page.waitForFunction(() => document.querySelector('[data-resolve="n-5"]')?.textContent === 'Reopen')
  await resolveBtn.click()
  await page.waitForFunction(() => document.querySelector('[data-resolve="n-5"]')?.textContent === 'Resolve')

  // Offline / failed POST preserves textarea AND reply state
  await page.locator('[data-reply="n-2"]').click()
  await page.fill('#comment textarea', 'Draft that must survive outage')
  state.postFailOnce = true
  await page.click('#comment button[type=submit]')
  await page.getByText('Network unavailable').waitFor()
  assert.equal(await page.locator('#comment textarea').inputValue(), 'Draft that must survive outage')
  assert.equal(await page.locator('#reply').isVisible(), true)
  // Retry succeeds and attaches under n-2
  await page.click('#comment button[type=submit]')
  await page.locator('#note-n-6').waitFor()
  assert.equal(
    await page.locator('[data-replies-for="n-2"] #note-n-6').count(),
    1,
    'Retried reply must append under preserved parent n-2',
  )
  console.log('PASS O(N) comment tree, incremental append depth 0-4, delegated actions, and offline draft preservation')

  // 3. Multipart upload with mid-chunk transient failures (socket drop + 503) -> retry succeeds + SHA-256 matches
  const filePath = join(dir, 'retry-12mib.bin')
  const chunk = randomBytes(1024 * 1024)
  const expectedHash = createHash('sha256')
  const fh = await open(filePath, 'w')
  for (let i = 0; i < 12; i++) {
    chunk.writeUInt32BE(i, 0)
    expectedHash.update(chunk)
    await fh.write(chunk)
  }
  await fh.close()
  const expectedSha256 = expectedHash.digest('hex')

  state.part2FailMode = 'transient'
  await page.goto(state.origin + '/')
  await page.getByRole('button', { name: 'Upload capture' }).click()
  await page.locator('input[type=file]').setInputFiles(filePath)
  await page.locator('#upload button[type=submit]').click()
  await page.waitForURL('**/ABCDEF1234', { timeout: 20000 })
  assert.equal(state.part2Attempts, 3, 'Part 2 should fail twice (socket drop + 503) and succeed on 3rd attempt')
  assert.equal(state.uploadSha256, expectedSha256, 'Uploaded SHA-256 must match Node crypto bit-for-bit')
  console.log('PASS multipart upload transient failure retry-with-backoff & SHA-256 integrity')

  // 4. Permanent 403 error fails fast without retrying 3 times
  state.part2FailMode = 'permanent403'
  await page.goto(state.origin + '/')
  await page.getByRole('button', { name: 'Upload capture' }).click()
  await page.locator('input[type=file]').setInputFiles(filePath)
  await page.locator('#upload button[type=submit]').click()
  await page.locator('#upload .error', { hasText: 'Upload interrupted. Try again.' }).waitFor({ timeout: 10000 })
  assert.equal(state.part2Attempts, 1, 'Permanent 403 must not retry')
  console.log('PASS permanent 4xx upload error fails fast without spurious retries')

  // 5. >32 MiB file hashes off-thread in /hash-worker.js in parallel with multipart upload, zero UI freeze, exact SHA-256
  const largePath = join(dir, 'worker-40mib.bin')
  const largeHash = createHash('sha256')
  const lfh = await open(largePath, 'w')
  for (let i = 0; i < 40; i++) {
    chunk.writeUInt32BE(0x1000 + i, 0)
    largeHash.update(chunk)
    await lfh.write(chunk)
  }
  await lfh.close()
  const largeExpectedSha256 = largeHash.digest('hex')

  state.part2FailMode = 'none'
  state.partDelayMs = 0
  state.hashWorkerRequests = 0
  await page.goto(state.origin + '/')
  await page.getByRole('button', { name: 'Upload capture' }).click()
  await page.locator('input[type=file]').setInputFiles(largePath)
  const clickStart = Date.now()
  await page.locator('#upload button[type=submit]').click()
  await page.waitForURL('**/ABCDEF1234', { timeout: 20000 })
  assert.ok(state.hashWorkerRequests >= 1, '>32 MiB upload must use /hash-worker.js Web Worker')
  assert.equal(state.uploadSha256, largeExpectedSha256, '>32 MiB worker SHA-256 must match Node crypto bit-for-bit')
  assert.ok(
    state.uploadStartedAt - clickStart < 200,
    `POST /uploads should start in parallel with worker hashing (started in ${state.uploadStartedAt - clickStart}ms)`,
  )
  console.log('PASS >32 MiB Web Worker SHA-256 + parallel multipart upload + exact checksum')

  // 6. Instant Cancel mid-hash/mid-upload terminates worker cleanly with low main-thread lag & zero page errors
  state.partDelayMs = 200
  state.uploadCompleteCalls = 0
  await page.goto(state.origin + '/')
  await page.getByRole('button', { name: 'Upload capture' }).click()
  await page.locator('input[type=file]').setInputFiles(largePath)
  await page.evaluate(() => {
    window.__lagMax = 0
    window.__lagTicks = 0
    let last = performance.now()
    window.__lagTimer = setInterval(() => {
      const now = performance.now()
      const lag = Math.max(0, now - last - 16)
      if (lag > window.__lagMax) window.__lagMax = lag
      window.__lagTicks++
      last = now
    }, 16)
  })
  await page.locator('#upload button[type=submit]').click()
  await page.waitForTimeout(180)
  const cancelStart = Date.now()
  await page.locator('#upload #cancel').click()
  await page.locator('dialog').waitFor({ state: 'detached', timeout: 2000 })
  const cancelElapsed = Date.now() - cancelStart
  const { lagMax, lagTicks } = await page.evaluate(() => {
    clearInterval(window.__lagTimer)
    return { lagMax: window.__lagMax, lagTicks: window.__lagTicks }
  })
  assert.ok(lagTicks >= 5, `Main thread timer must stay alive during >32 MiB hashing (ticks=${lagTicks})`)
  assert.ok(lagMax < 100, `Main thread event-loop lag must stay low during worker hashing (max=${lagMax.toFixed(1)}ms)`)
  assert.ok(cancelElapsed < 250, `Cancel must respond instantaneously (took ${cancelElapsed}ms)`)
  await page.waitForTimeout(300)
  assert.equal(state.uploadCompleteCalls, 0, 'Cancelled upload must not call /complete')
  console.log(`PASS instantaneous Cancel mid-hash/upload (${cancelElapsed}ms, maxLag=${lagMax.toFixed(1)}ms, zero page errors)`)

  assert.deepEqual(pageErrors, [])
} finally {
  await browser.close()
  server.close()
  await rm(dir, { recursive: true, force: true })
}
