import http from 'node:http'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { chromium } from 'playwright'

const indexHtml = await readFile(new URL('../public/index.html', import.meta.url))
const styleCss = await readFile(new URL('../public/style.css', import.meta.url))
const markSvg = await readFile(new URL('../public/mark.svg', import.meta.url))
const appJs = await readFile(new URL('../dist/web/app.js', import.meta.url))
const tinyPng = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  'base64',
)

function createMockServer(config = {}) {
  const state = {
    loggedIn: true,
    partSize: 655360,
    partDelayMs: 0,
    holdAuthStatus: null,
    holdAnalytics: null,
    holdComments: null,
    items: [],
    comments: [],
    uploads: new Map(),
    inFlightParts: 0,
    peakConcurrency: 0,
    abortedParts: 0,
    partAttempts: new Map(),
    requests: [],
    injectFail: null,
    ...config,
  }

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, 'http://127.0.0.1')
    const p = url.pathname
    state.requests.push({ method: req.method, path: p, search: url.search })

    if (p === '/style.css') {
      res.writeHead(200, { 'Content-Type': 'text/css; charset=utf-8' })
      return res.end(styleCss)
    }
    if (p === '/app.js') {
      res.writeHead(200, { 'Content-Type': 'application/javascript; charset=utf-8' })
      return res.end(appJs)
    }
    if (p === '/mark.svg') {
      res.writeHead(200, { 'Content-Type': 'image/svg+xml' })
      return res.end(markSvg)
    }
    if (p === '/thumb.png' || p === '/media.png') {
      res.writeHead(200, { 'Content-Type': 'image/png' })
      return res.end(tinyPng)
    }
    if (
      p === '/' ||
      p === '/login' ||
      p === '/setup' ||
      p === '/register' ||
      p === '/settings' ||
      /^\/[A-Za-z0-9]{10}$/.test(p)
    ) {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' })
      return res.end(indexHtml)
    }

    const json = (status, data) => {
      res.writeHead(status, { 'Content-Type': 'application/json' })
      res.end(JSON.stringify(data))
    }

    if (p === '/api/v1/auth/status') {
      if (state.holdAuthStatus) await state.holdAuthStatus.promise
      return json(200, {
        setup_required: false,
        signup_allowed: false,
        anonymous_comments: false,
        user: state.loggedIn
          ? { id: 'u1', email: 'team@example.com', display_name: 'Tester', is_admin: true }
          : null,
        csrf: state.loggedIn ? 'test-csrf' : undefined,
      })
    }

    if (p === '/api/v1/items' && req.method === 'GET') {
      if (!state.loggedIn) return json(401, { error: { code: 'SIGN_IN_REQUIRED', message: 'Sign in.' } })
      const cursor = url.searchParams.get('cursor')
      if (cursor === 'page2') return json(200, { items: state.itemsPage2 || [], next_cursor: null })
      return json(200, {
        items: state.items,
        next_cursor: state.itemsPage2?.length ? 'page2' : null,
      })
    }

    if (/^\/api\/v1\/share\/[A-Za-z0-9]{10}$/.test(p)) {
      return json(200, {
        id: 'item-1',
        short_code: p.slice(-10),
        title: 'Test Capture',
        type: 'image',
        status: 'ready',
        visibility: 'public',
        created_at: '2026-06-01T12:00:00Z',
        current_version: 1,
        version_no: 1,
        width: 800,
        height: 500,
        owner: state.loggedIn,
        download_enabled: true,
        media_url: '/media.png',
        download_url: '/media.png',
        versions: [{ version_no: 1, processing_state: 'ready' }],
      })
    }

    if (p === '/api/v1/items/item-1/analytics') {
      if (state.holdAnalytics) await state.holdAnalytics.promise
      return json(200, { total_views: 1, unique_views: 1, avg_completion_pct: 100, recent_views: [] })
    }

    if (p === '/api/v1/items/item-1/comments' && req.method === 'GET') {
      if (state.holdComments) await state.holdComments.promise
      return json(200, { comments: state.comments })
    }

    if (/^\/api\/v1\/items\/item-1\/comments\/\d+$/.test(p) && req.method === 'PATCH') {
      const chunks = []
      for await (const c of req) chunks.push(c)
      const body = JSON.parse(Buffer.concat(chunks).toString())
      const note = state.comments.find((c) => c.id === p.split('/').pop())
      if (note) note.resolved = !!body.resolved
      return json(200, { ok: true })
    }

    if (p === '/api/v1/uploads' && req.method === 'POST') {
      const chunks = []
      for await (const c of req) chunks.push(c)
      const body = JSON.parse(Buffer.concat(chunks).toString())
      const id = 'up-' + (state.uploads.size + 1)
      const totalParts = Math.ceil(body.size_bytes / state.partSize)
      const up = { id, part_size: state.partSize, total_parts: totalParts, parts: new Map(), completed: false }
      state.uploads.set(id, up)
      const origin = `http://127.0.0.1:${server.address().port}`
      const next = Array.from({ length: Math.min(5, totalParts) }, (_, i) => ({
        part_number: i + 1,
        url: `${origin}/api/v1/uploads/${id}/parts/${i + 1}`,
      }))
      return json(201, {
        upload_id: id,
        part_size: state.partSize,
        total_parts: totalParts,
        next_parts: next,
        completed_parts: [],
        completed_part_etags: [],
      })
    }

    const getUp = p.match(/^\/api\/v1\/uploads\/([^/]+)$/)
    if (getUp && req.method === 'GET') {
      const up = state.uploads.get(getUp[1])
      const origin = `http://127.0.0.1:${server.address().port}`
      const next = []
      for (let n = 1; n <= up.total_parts && next.length < 5; n++) {
        if (!up.parts.has(n)) next.push({ part_number: n, url: `${origin}/api/v1/uploads/${up.id}/parts/${n}` })
      }
      return json(200, {
        upload_id: up.id,
        part_size: up.part_size,
        total_parts: up.total_parts,
        next_parts: next,
        completed_parts: [...up.parts.keys()],
        completed_part_etags: [...up.parts.entries()].map(([part_number, v]) => ({ part_number, etag: v.etag })),
      })
    }

    const putPart = p.match(/^\/api\/v1\/uploads\/([^/]+)\/parts\/(\d+)$/)
    if (putPart && req.method === 'PUT') {
      const up = state.uploads.get(putPart[1])
      const partNum = Number(putPart[2])
      const attempt = (state.partAttempts.get(partNum) || 0) + 1
      state.partAttempts.set(partNum, attempt)
      state.inFlightParts++
      if (state.inFlightParts > state.peakConcurrency) state.peakConcurrency = state.inFlightParts
      let aborted = false
      res.on('close', () => {
        if (!res.writableEnded) {
          aborted = true
          state.abortedParts++
        }
      })
      const chunks = []
      try {
        for await (const c of req) chunks.push(c)
      } catch {
        state.inFlightParts--
        return
      }
      const delay = typeof state.partDelayMs === 'function' ? state.partDelayMs(partNum, attempt) : state.partDelayMs
      if (delay) await new Promise((r) => setTimeout(r, delay))
      state.inFlightParts--
      if (aborted || res.destroyed) return
      if (state.injectFail) {
        const act = state.injectFail(partNum, attempt)
        if (act === 'blackhole') {
          // Hold socket open forever without replying or closing until client aborts or server closes
          return
        }
        if (act === 'drop') {
          req.socket.destroy()
          return
        }
        if (typeof act === 'number') return json(act, { error: { code: 'ERR', message: `HTTP ${act}` } })
      }
      const buf = Buffer.concat(chunks)
      const etag = '"' + createHash('sha256').update(buf).digest('hex') + '"'
      up.parts.set(partNum, { etag, buf })
      res.writeHead(200, { ETag: etag })
      return res.end()
    }

    const complete = p.match(/^\/api\/v1\/uploads\/([^/]+)\/complete$/)
    if (complete && req.method === 'POST') {
      const up = state.uploads.get(complete[1])
      const chunks = []
      for await (const c of req) chunks.push(c)
      const body = JSON.parse(Buffer.concat(chunks).toString())
      const h = createHash('sha256')
      for (let n = 1; n <= up.total_parts; n++) {
        const part = up.parts.get(n)
        if (!part) return json(422, { error: { code: 'MISSING_PARTS', message: 'Missing part' } })
        h.update(part.buf)
      }
      const digest = h.digest('hex')
      if (digest !== body.sha256) return json(422, { error: { code: 'CHECKSUM_MISMATCH', message: 'Mismatch' } })
      assert.deepEqual(
        body.parts.map((x) => x.part_number),
        Array.from({ length: up.total_parts }, (_, i) => i + 1),
        'Complete payload parts sorted ascending',
      )
      up.completed = true
      up.verifiedSha256 = digest
      return json(201, { item: { id: 'new-1', short_code: 'UPLOADED99', share_url: '/UPLOADED99', version_no: 1 } })
    }

    if (p.endsWith('/events')) {
      res.writeHead(204)
      return res.end()
    }
    json(404, { error: { code: 'NOT_FOUND', message: 'Not found' } })
  })

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      resolve({
        origin: `http://127.0.0.1:${server.address().port}`,
        state,
        close: () =>
          new Promise((r) => {
            server.closeAllConnections?.()
            server.close(r)
          }),
      })
    })
  })
}

async function attachSyntheticMultipartFile(page, name = 'clip.mp4') {
  await page.evaluate((fileName) => {
    // 5.2 MiB (> 5 MiB multipart threshold) split into 9 parts @ 640 KiB
    const size = 5452595
    const bytes = new Uint8Array(size)
    for (let i = 0; i < size; i += 4096) bytes[i] = (i >> 12) & 0xff
    const file = new File([bytes], fileName, { type: 'video/mp4' })
    const input = document.querySelector('dialog input[type=file]')
    const dt = new DataTransfer()
    dt.items.add(file)
    input.files = dt.files
  }, name)
}

const browser = await chromium.launch({ headless: true, executablePath: process.env.LUMADO_CHROMIUM })
try {
  // 1. Parallel boot() for Library & Viewer + Logged-out 401 handling
  {
    const holdAuthStatus = Promise.withResolvers()
    const holdAnalytics = Promise.withResolvers()
    const srv = await createMockServer({
      loggedIn: true,
      holdAuthStatus,
      items: Array.from({ length: 60 }, (_, i) => ({
        id: `it-${i}`,
        short_code: String(i).padStart(10, 'B'),
        title: `Tile ${i + 1}`,
        type: 'image',
        status: 'ready',
        visibility: 'public',
        created_at: '2026-06-01T12:00:00Z',
        current_version: 1,
        thumbnail: '/thumb.png',
      })),
      itemsPage2: [
        {
          id: 'it-page2',
          short_code: 'PAGE200001',
          title: 'Second page tile',
          type: 'image',
          status: 'ready',
          visibility: 'public',
          created_at: '2026-06-01T12:00:00Z',
          current_version: 1,
          thumbnail: '/thumb.png',
        },
      ],
    })
    try {
      const page = await browser.newPage({ viewport: { width: 1290, height: 890 } })
      const pageErrors = []
      page.on('pageerror', (e) => pageErrors.push(e.message))
      await page.addInitScript(() => {
        window.__cls = 0
        new PerformanceObserver((list) => {
          for (const e of list.getEntries()) if (!e.hadRecentInput) window.__cls += e.value
        }).observe({ type: 'layout-shift', buffered: true })
      })
      const nav = page.goto(`${srv.origin}/`)
      // Wait until BOTH /auth/status AND /items arrive while /auth/status is still held!
      const deadline = Date.now() + 5000
      while (
        Date.now() < deadline &&
        !srv.state.requests.some((r) => r.path === '/api/v1/items')
      ) {
        await new Promise((r) => setTimeout(r, 15))
      }
      assert.ok(
        srv.state.requests.some((r) => r.path === '/api/v1/items'),
        'Library boot must start /items in parallel before /auth/status settles',
      )
      holdAuthStatus.resolve()
      await nav
      await page.waitForFunction(() => document.querySelectorAll('.tile').length === 60)
      assert.equal(
        await page.evaluate(() => getComputedStyle(document.querySelector('.tile')).contentVisibility),
        'auto',
      )
      // Verify Load more batched append + keyboard focus move
      await page.locator('#more').focus()
      await page.keyboard.press('Enter')
      await page.waitForFunction(() => document.querySelectorAll('.tile').length === 61)
      assert.equal(
        await page.evaluate(() => document.activeElement?.getAttribute('href')),
        '/PAGE200001',
        'Load more moves focus to first newly appended tile',
      )
      assert.equal(await page.evaluate(() => window.__cls), 0, 'Zero CLS on Library grid')

      // Parallel Viewer boot: /share/:code starts while /auth/status is held, and /comments starts while /analytics is held
      srv.state.requests = []
      srv.state.holdAuthStatus = Promise.withResolvers()
      srv.state.holdAnalytics = holdAnalytics
      srv.state.comments = Array.from({ length: 600 }, (_, i) => ({
        id: String(i + 1),
        parent_id: i % 5 === 0 ? null : String(i - (i % 5) + 1),
        author_name: `User ${i + 1}`,
        created_at: '2026-06-01T12:00:00Z',
        body: `Comment body #${i + 1}`,
        resolved: false,
        timestamp_ms: null,
      }))
      const vNav = page.goto(`${srv.origin}/ABCDEF1234?preview=1`)
      const vDeadline = Date.now() + 5000
      while (
        Date.now() < vDeadline &&
        !srv.state.requests.some((r) => r.path === '/api/v1/share/ABCDEF1234')
      ) {
        await new Promise((r) => setTimeout(r, 15))
      }
      assert.ok(
        srv.state.requests.some((r) => r.path === '/api/v1/share/ABCDEF1234'),
        'Viewer boot must start /share/:code in parallel before /auth/status settles',
      )
      srv.state.holdAuthStatus.resolve()
      const cDeadline = Date.now() + 5000
      while (
        Date.now() < cDeadline &&
        !srv.state.requests.some((r) => r.path === '/api/v1/items/item-1/comments')
      ) {
        await new Promise((r) => setTimeout(r, 15))
      }
      assert.ok(
        srv.state.requests.some((r) => r.path === '/api/v1/items/item-1/comments'),
        'Viewer must start /comments in parallel before /analytics settles',
      )
      holdAnalytics.resolve()
      await vNav
      await page.waitForFunction(() => document.querySelectorAll('.note').length === 600)
      assert.equal(
        await page.evaluate(() => getComputedStyle(document.querySelector('.note')).contentVisibility),
        'auto',
      )
      // Scroll to offscreen comment #599 and interact with Reply + Resolve
      const note599 = page.locator('#note-599')
      await note599.scrollIntoViewIfNeeded()
      const box = await note599.boundingBox()
      assert.ok(box && box.width > 40 && box.height > 10)
      await page.locator('button[data-reply="599"]').click()
      assert.equal(await page.locator('#reply').isVisible(), true)
      await page.locator('#reply button').click()
      assert.equal(await page.evaluate(() => document.activeElement?.dataset?.reply), '599')
      await page.locator('button[data-resolve="599"]').click()
      await page.waitForFunction(() => document.querySelector('button[data-resolve="599"]')?.textContent === 'Reopen')

      // Logged-out Library visit: 401 handled with zero pageerrors & zero error flash
      srv.state.loggedIn = false
      srv.state.holdAuthStatus = null
      srv.state.requests = []
      await page.goto(`${srv.origin}/`)
      await page.getByRole('heading', { name: 'Welcome back' }).waitFor()
      assert.equal(await page.locator('.error').textContent(), '')
      srv.state.requests = []
      await page.goto(`${srv.origin}/login`)
      await page.getByRole('heading', { name: 'Welcome back' }).waitFor()
      assert.equal(
        srv.state.requests.filter((r) => r.path.startsWith('/api/v1/items')).length,
        0,
        '/login must not prefetch /items',
      )
      assert.deepEqual(pageErrors, [])
      await page.close()
    } finally {
      await srv.close()
    }
    console.log('PASS parallel boot, content-visibility offscreen interaction, batched grid, and logged-out 401')
  }

  // 2. 4x Concurrent Multipart Upload with transient 503 + dropped socket retry + SHA-256 verification
  {
    const srv = await createMockServer({
      partDelayMs: 40,
      injectFail: (partNum, attempt) => {
        if (partNum === 2 && attempt === 1) return 503
        if (partNum === 2 && attempt === 2) return 'drop'
        if (partNum === 6 && attempt === 1) return 'drop'
        return null
      },
    })
    try {
      const page = await browser.newPage()
      const pageErrors = []
      page.on('pageerror', (e) => pageErrors.push(e.message))
      await page.goto(`${srv.origin}/`)
      await page.getByRole('button', { name: 'Upload capture' }).click()
      await page.getByRole('dialog').waitFor()
      await attachSyntheticMultipartFile(page)
      await Promise.all([
        page.waitForURL('**/UPLOADED99', { timeout: 20000 }),
        page.locator('dialog button[type=submit]').click(),
      ])
      const up = [...srv.state.uploads.values()][0]
      assert.equal(up.completed, true)
      assert.ok(up.verifiedSha256)
      assert.equal(srv.state.peakConcurrency, 4, 'Peak upload concurrency must reach 4')
      assert.equal(srv.state.partAttempts.get(2), 3)
      assert.equal(srv.state.partAttempts.get(6), 2)
      // Redundant trailing GET /uploads/:id after final batch must be skipped
      const pollGets = srv.state.requests.filter((r) => r.method === 'GET' && r.path === '/api/v1/uploads/' + up.id)
      assert.equal(pollGets.length, 1, 'Only 1 batch fetch needed for 9 parts (5 + 4)')
      assert.deepEqual(pageErrors, [])
      await page.close()
    } finally {
      await srv.close()
    }
    console.log('PASS 4x concurrent multipart upload with transient 503/drop retries & SHA-256 match')
  }

  // 3. Permanent 403 fail-fast (0 retries) & sibling abort
  {
    const srv = await createMockServer({
      partDelayMs: (partNum) => (partNum === 2 ? 30 : 350),
      injectFail: (partNum) => (partNum === 2 ? 403 : null),
    })
    try {
      const page = await browser.newPage()
      await page.goto(`${srv.origin}/`)
      await page.getByRole('button', { name: 'Upload capture' }).click()
      await page.getByRole('dialog').waitFor()
      await attachSyntheticMultipartFile(page, 'forbidden.mp4')
      await page.locator('dialog button[type=submit]').click()
      await page.locator('dialog .error').filter({ hasText: /Upload interrupted/i }).waitFor({ timeout: 5000 })
      await page.waitForTimeout(400)
      assert.equal(srv.state.partAttempts.get(2), 1, 'Permanent 403 must not retry')
      assert.ok(srv.state.abortedParts >= 2, 'In-flight sibling parts must abort on fatal 403')
      assert.equal(srv.state.requests.filter((r) => r.path.endsWith('/complete')).length, 0)
      await page.close()
    } finally {
      await srv.close()
    }
    console.log('PASS permanent 403 fail-fast and sibling abort')
  }

  // 4. User Cancel mid-concurrent upload aborts all in-flight parts cleanly
  {
    const srv = await createMockServer({ partDelayMs: 500 })
    try {
      const page = await browser.newPage()
      const pageErrors = []
      page.on('pageerror', (e) => pageErrors.push(e.message))
      await page.goto(`${srv.origin}/`)
      await page.getByRole('button', { name: 'Upload capture' }).click()
      await page.getByRole('dialog').waitFor()
      await attachSyntheticMultipartFile(page, 'cancel.mp4')
      await page.locator('dialog button[type=submit]').click()
      const deadline = Date.now() + 5000
      while (srv.state.inFlightParts < 4 && Date.now() < deadline) {
        await new Promise((r) => setTimeout(r, 15))
      }
      assert.equal(srv.state.inFlightParts, 4)
      await page.locator('dialog #cancel').click()
      await page.getByRole('dialog').waitFor({ state: 'detached' })
      await page.waitForTimeout(600)
      assert.equal(srv.state.abortedParts, 4, 'All 4 in-flight parts must abort on user cancel')
      assert.equal(srv.state.requests.filter((r) => r.path.endsWith('/complete')).length, 0)
      assert.deepEqual(pageErrors, [])
      await page.close()
    } finally {
      await srv.close()
    }
    console.log('PASS user cancel aborts all 4 in-flight upload parts cleanly')
  }

  // 5. Blackholed TCP socket on part 2 triggers sliding inactivity timeout -> retries on healthy socket -> exact SHA-256
  {
    const srv = await createMockServer({
      partDelayMs: 20,
      injectFail: (partNum, attempt) => (partNum === 2 && attempt === 1 ? 'blackhole' : null),
    })
    try {
      const page = await browser.newPage()
      const pageErrors = []
      page.on('pageerror', (e) => pageErrors.push(e.message))
      await page.addInitScript(() => {
        window.__LUMADO_PART_TIMEOUT_MS = 1500
      })
      await page.goto(`${srv.origin}/`)
      await page.getByRole('button', { name: 'Upload capture' }).click()
      await page.getByRole('dialog').waitFor()
      await attachSyntheticMultipartFile(page, 'blackhole.mp4')
      const startedAt = Date.now()
      await Promise.all([
        page.waitForURL('**/UPLOADED99', { timeout: 15000 }),
        page.locator('dialog button[type=submit]').click(),
      ])
      const elapsedMs = Date.now() - startedAt
      const up = [...srv.state.uploads.values()][0]
      assert.equal(up.completed, true)
      assert.ok(up.verifiedSha256)
      assert.equal(srv.state.partAttempts.get(2), 2, 'Blackholed part 2 must abort on inactivity timeout and succeed on retry #2')
      assert.ok(srv.state.abortedParts >= 1, 'Blackholed socket must be aborted by sliding inactivity timer')
      assert.ok(elapsedMs >= 1400 && elapsedMs < 10000, `Blackhole recovery should finish promptly after 1.5s timeout (took ${elapsedMs}ms)`)
      assert.deepEqual(pageErrors, [])
      await page.close()
      console.log(`PASS blackholed TCP socket recovered via sliding inactivity timeout & retry (${elapsedMs}ms, exact SHA-256)`)
    } finally {
      await srv.close()
    }
  }

  // 6. Slow-but-making-progress chunk exceeding timeoutMs wall time must NOT falsely abort
  {
    const srv = await createMockServer({
      partSize: 1536 * 1024, // 1.5 MiB -> 4 parts uploaded concurrently
      partDelayMs: 0,
    })
    try {
      const context = await browser.newContext()
      const page = await context.newPage()
      const pageErrors = []
      page.on('pageerror', (e) => pageErrors.push(e.message))
      await page.addInitScript(() => {
        window.__LUMADO_PART_TIMEOUT_MS = 1000
      })
      await page.goto(`${srv.origin}/`)
      await page.getByRole('button', { name: 'Upload capture' }).click()
      await page.getByRole('dialog').waitFor()
      await attachSyntheticMultipartFile(page, 'slow-progress.mp4')
      // Throttle upload throughput to 1.6 MiB/s across 4 concurrent 1.5 MiB parts (~3.2s wall time > 1.0s timeoutMs)
      const cdp = await context.newCDPSession(page)
      await cdp.send('Network.emulateNetworkConditions', {
        offline: false,
        latency: 20,
        downloadThroughput: -1,
        uploadThroughput: 1600 * 1024,
      })
      const startedAt = Date.now()
      await Promise.all([
        page.waitForURL('**/UPLOADED99', { timeout: 20000 }),
        page.locator('dialog button[type=submit]').click(),
      ])
      const elapsedMs = Date.now() - startedAt
      const up = [...srv.state.uploads.values()][0]
      assert.equal(up.completed, true)
      assert.ok(up.verifiedSha256)
      assert.ok(elapsedMs > 1800, `Slow upload must exceed 1000ms timeoutMs wall time (took ${elapsedMs}ms)`)
      for (let n = 1; n <= up.total_parts; n++) {
        assert.equal(srv.state.partAttempts.get(n), 1, `Part ${n} should complete on attempt 1 without false timeout`)
      }
      assert.equal(srv.state.abortedParts, 0, 'Active slow upload must have zero false aborts')
      assert.deepEqual(pageErrors, [])
      await context.close()
      console.log(`PASS slow-but-progressing upload (${elapsedMs}ms > 1000ms timeoutMs) completed on attempt 1 with 0 false aborts`)
    } finally {
      await srv.close()
    }
  }
} finally {
  await browser.close()
}
