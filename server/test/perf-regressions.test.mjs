import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes, randomUUID, createHash } from 'node:crypto'
import { readdir, mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { createServer } from 'node:net'
import { once } from 'node:events'
import { spawn } from 'node:child_process'
import { setTimeout as wait } from 'node:timers/promises'
import { brotliDecompressSync, gunzipSync } from 'node:zlib'
import http from 'node:http'
import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import { fixture } from './fixture.mjs'

const sha256 = (b) => createHash('sha256').update(b).digest('hex')

function rawRequest(urlStr, { method = 'GET', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const u = new URL(urlStr)
    const req = http.request(
      {
        hostname: u.hostname,
        port: u.port,
        path: u.pathname + u.search,
        method,
        headers,
      },
      (res) => {
        const chunks = []
        res.on('data', (c) => chunks.push(c))
        res.on('end', () =>
          resolve({
            status: res.statusCode,
            headers: res.headers,
            body: Buffer.concat(chunks),
          }),
        )
      },
    )
    req.on('error', reject)
    if (body !== undefined) req.end(body)
    else req.end()
  })
}

test('BoundedRateLimitStore caps cardinality and protects active keys', async () => {
  process.env.APP_ORIGIN ||= 'http://127.0.0.1:8080'
  process.env.CONTENT_ORIGIN ||= 'http://localhost:8080'
  process.env.APP_SECRET ||= '0123456789abcdef0123456789abcdef'
  process.env.DATABASE_URL ||= 'postgres://postgres:pw@127.0.0.1:5432/postgres'
  const { BoundedRateLimitStore } = await import('../dist/items.js')
  const store = new BoundedRateLimitStore(500)
  store.init({ windowMs: 60_000 })
  try {
    for (let i = 0; i < 5; i++) store.increment('hot-code')
    assert.equal(store.get('hot-code')?.totalHits, 5)
    for (let i = 0; i < 5000; i++) {
      store.increment('spray-' + i)
      if (i % 200 === 0) store.increment('hot-code')
      assert.ok(store.size <= 500, 'Store size exceeded cap: ' + store.size)
    }
    assert.ok((store.get('hot-code')?.totalHits || 0) >= 30)
    store.decrement('hot-code')
    store.resetKey('hot-code')
    assert.equal(store.get('hot-code'), undefined)
  } finally {
    store.shutdown()
  }

  // Expiry check
  const shortStore = new BoundedRateLimitStore(10)
  shortStore.init({ windowMs: 40 })
  try {
    assert.equal(shortStore.increment('exp').totalHits, 1)
    assert.equal(shortStore.increment('exp').totalHits, 2)
    await wait(60)
    assert.equal(shortStore.get('exp'), undefined)
    assert.equal(shortStore.increment('exp').totalHits, 1)
  } finally {
    shortStore.shutdown()
  }
})

test('performance & correctness regressions (analytics, compression, caching, streaming parts, auth)', async (t) => {
  const { origin, root, close } = await fixture()
  t.after(close)
  const api = origin + '/api/v1'
  const password = 'TestPassword123!'
  const setupRes = await fetch(api + '/auth/setup', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ email: 'perf@example.com', display_name: 'Perf', password }),
  })
  assert.equal(setupRes.status, 201)
  const setup = await setupRes.json()
  const cookie = setupRes.headers.get('set-cookie').split(';')[0]
  const tokRes = await fetch(api + '/auth/tokens', {
    method: 'POST',
    headers: { 'content-type': 'application/json', cookie, 'X-CSRF-Token': setup.csrf },
    body: JSON.stringify({ name: 'PerfToken' }),
  })
  const tok = await tokRes.json()
  const auth = { Authorization: 'Bearer ' + tok.token }

  async function uploadSmall(bytes, name = 'test.bin', mime = 'application/octet-stream', title = name) {
    const form = new FormData()
    form.append('file', new Blob([bytes], { type: mime }), name)
    form.append('sha256', sha256(bytes))
    form.append('title', title)
    const r = await fetch(api + '/items', {
      method: 'POST',
      headers: { ...auth, 'Idempotency-Key': randomUUID() },
      body: form,
    })
    const text = await r.text()
    assert.equal(r.status, 201, text)
    return JSON.parse(text).item
  }

  async function waitReady(id) {
    for (let i = 0; i < 80; i++) {
      const r = await (await fetch(`${api}/items/${id}`, { headers: auth })).json()
      if (r.status === 'ready') return r
      await wait(100)
    }
    throw Error('Item did not become ready')
  }

  await t.test('analytics pre-aggregation matches exact rounding and ignores bots/regressions', async () => {
    const item = await uploadSmall(Buffer.from('hello analytics'), 'a.bin', 'application/octet-stream', 'Analytics Item')
    // Internal columns must not leak in item summary
    assert.equal('completion_pct_sum' in item, false)
    assert.equal('completion_pct_count' in item, false)

    // Zero views
    const zero = await (await fetch(`${api}/items/${item.id}/analytics`, { headers: auth })).json()
    assert.equal(zero.total_views, 0)
    assert.equal(zero.unique_views, 0)
    assert.equal(zero.avg_completion_pct, 0)
    assert.deepEqual(zero.recent_views, [])

    const postEvent = (body, headers = {}) =>
      fetch(`${api}/share/${item.short_code}/events`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', ...headers },
        body: JSON.stringify(body),
      })

    // Bot & preview events must not affect totals or average
    await postEvent({ session_id: 'bot', event_type: 'started' }, { 'user-agent': 'Slackbot-LinkExpanding' })
    await fetch(`${api}/share/${item.short_code}/events?preview=1`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ session_id: 'prev', event_type: 'started' }),
    })

    // Session 1: started (0) -> heartbeat (30) -> out-of-order heartbeat (10, ignored) -> ended (75)
    assert.equal((await postEvent({ session_id: 's1', event_type: 'started' })).status, 204)
    assert.equal(
      (await postEvent({ session_id: 's1', event_type: 'heartbeat', watch_ms: 1000, completion_pct: 30 })).status,
      204,
    )
    assert.equal(
      (await postEvent({ session_id: 's1', event_type: 'heartbeat', watch_ms: 500, completion_pct: 10 })).status,
      204,
    )
    assert.equal(
      (await postEvent({ session_id: 's1', event_type: 'ended', watch_ms: 3000, completion_pct: 75 })).status,
      204,
    )

    // Session 2: started (0) -> ended (100)
    assert.equal((await postEvent({ session_id: 's2', event_type: 'started' })).status, 204)
    assert.equal(
      (await postEvent({ session_id: 's2', event_type: 'ended', watch_ms: 4000, completion_pct: 100 })).status,
      204,
    )

    // Session 3: started only (0)
    assert.equal((await postEvent({ session_id: 's3', event_type: 'started' })).status, 204)

    // Sum = 75 + 100 + 0 = 175, count = 3, round(175/3) = 58
    const m = await (await fetch(`${api}/items/${item.id}/analytics`, { headers: auth })).json()
    assert.equal(m.total_views, 3)
    assert.equal(m.unique_views, 3)
    assert.equal(m.avg_completion_pct, 58)
    assert.equal(m.recent_views.length, 3)

    // Half-up tie check: new item with 0 and 1 -> round(0.5) = 1
    const tie = await uploadSmall(Buffer.from('tie'), 't.bin')
    await fetch(`${api}/share/${tie.short_code}/events`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ session_id: 't1', event_type: 'started' }),
    })
    await fetch(`${api}/share/${tie.short_code}/events`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ session_id: 't2', event_type: 'started' }),
    })
    await fetch(`${api}/share/${tie.short_code}/events`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ session_id: 't2', event_type: 'ended', watch_ms: 10, completion_pct: 1 }),
    })
    const tieMetrics = await (await fetch(`${api}/items/${tie.id}/analytics`, { headers: auth })).json()
    assert.equal(tieMetrics.avg_completion_pct, 1)
  })

  await t.test('compression (br/gzip/identity), static caching, no-store on HTML/API, uncompressed media', async () => {
    const item = await uploadSmall(randomBytes(4096), 'media.bin', 'application/octet-stream', 'Compression Test')
    const ready = await waitReady(item.id)
    for (let i = 0; i < 30; i++) {
      await fetch(`${api}/items/${item.id}/comments`, {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json' },
        body: JSON.stringify({ body: `Comment #${i} testing HTTP gzip and brotli response compression cleanly.` }),
      })
    }

    const cBr = await rawRequest(`${api}/items/${item.id}/comments`, {
      headers: { ...auth, 'Accept-Encoding': 'br, gzip' },
    })
    assert.equal(cBr.status, 200)
    assert.equal(cBr.headers['content-encoding'], 'br')
    assert.match(String(cBr.headers['vary']), /accept-encoding/i)
    assert.equal(cBr.headers['cache-control'], 'no-store')
    const parsedBr = JSON.parse(brotliDecompressSync(cBr.body).toString('utf8'))
    assert.equal(parsedBr.comments.length, 30)

    const cGz = await rawRequest(`${api}/items/${item.id}/comments`, {
      headers: { ...auth, 'Accept-Encoding': 'gzip' },
    })
    assert.equal(cGz.headers['content-encoding'], 'gzip')
    const parsedGz = JSON.parse(gunzipSync(cGz.body).toString('utf8'))
    assert.equal(parsedGz.comments.length, 30)

    const cId = await rawRequest(`${api}/items/${item.id}/comments`, {
      headers: { ...auth, 'Accept-Encoding': 'br;q=0, gzip;q=0' },
    })
    assert.equal(cId.headers['content-encoding'], undefined)
    assert.ok(cBr.body.length < cId.body.length / 2)

    // Small response (< 1024 B) is not compressed
    const health = await rawRequest(`${origin}/health`, { headers: { 'Accept-Encoding': 'br, gzip' } })
    assert.equal(health.headers['content-encoding'], undefined)
    assert.equal(health.headers['cache-control'], 'no-store')

    // Pre-compressed in-memory static assets: br / gzip / identity, strong ETag + 304, Vary, HEAD
    for (const path of ['/app.js', '/style.css', '/mark.svg']) {
      const rId = await rawRequest(`${origin}${path}`, { headers: { 'Accept-Encoding': 'br;q=0, gzip;q=0' } })
      assert.equal(rId.status, 200)
      assert.equal(rId.headers['content-encoding'], undefined)
      assert.equal(rId.headers['cache-control'], 'public, max-age=300, must-revalidate')
      assert.match(String(rId.headers['vary']), /accept-encoding/i)
      assert.match(String(rId.headers['etag']), /^"[A-Za-z0-9_-]+"$/)
      assert.equal(Number(rId.headers['content-length']), rId.body.length)

      const rBr = await rawRequest(`${origin}${path}`, { headers: { 'Accept-Encoding': 'br, gzip' } })
      assert.equal(rBr.status, 200)
      assert.equal(rBr.headers['content-encoding'], 'br')
      assert.equal(rBr.headers['cache-control'], 'public, max-age=300, must-revalidate')
      assert.match(String(rBr.headers['vary']), /accept-encoding/i)
      assert.match(String(rBr.headers['etag']), /^"[A-Za-z0-9_-]+"$/)
      assert.notEqual(rBr.headers['etag'], rId.headers['etag'])
      assert.equal(Number(rBr.headers['content-length']), rBr.body.length)
      assert.ok(rBr.body.length < rId.body.length)
      assert.deepEqual(brotliDecompressSync(rBr.body), rId.body)

      const rGz = await rawRequest(`${origin}${path}`, { headers: { 'Accept-Encoding': 'gzip' } })
      assert.equal(rGz.status, 200)
      assert.equal(rGz.headers['content-encoding'], 'gzip')
      assert.equal(rGz.headers['cache-control'], 'public, max-age=300, must-revalidate')
      assert.match(String(rGz.headers['vary']), /accept-encoding/i)
      assert.match(String(rGz.headers['etag']), /^"[A-Za-z0-9_-]+"$/)
      assert.notEqual(rGz.headers['etag'], rBr.headers['etag'])
      assert.equal(Number(rGz.headers['content-length']), rGz.body.length)
      assert.ok(rGz.body.length < rId.body.length)
      assert.deepEqual(gunzipSync(rGz.body), rId.body)

      // 304 Not Modified for strong ETag match and weak-prefixed proxy match; 200 on mismatch
      const r304 = await rawRequest(`${origin}${path}`, {
        headers: { 'Accept-Encoding': 'br, gzip', 'If-None-Match': rBr.headers['etag'] },
      })
      assert.equal(r304.status, 304)
      assert.equal(r304.body.length, 0)
      assert.equal(r304.headers['etag'], rBr.headers['etag'])
      assert.match(String(r304.headers['vary']), /accept-encoding/i)

      const r304Weak = await rawRequest(`${origin}${path}`, {
        headers: { 'Accept-Encoding': 'gzip', 'If-None-Match': 'W/' + rGz.headers['etag'] },
      })
      assert.equal(r304Weak.status, 304)

      const rMismatch = await rawRequest(`${origin}${path}`, {
        headers: { 'Accept-Encoding': 'br, gzip', 'If-None-Match': '"stale-etag"' },
      })
      assert.equal(rMismatch.status, 200)

      // HEAD returns headers + Content-Length without body, and honors If-None-Match -> 304
      const rHead = await rawRequest(`${origin}${path}`, {
        method: 'HEAD',
        headers: { 'Accept-Encoding': 'br, gzip' },
      })
      assert.equal(rHead.status, 200)
      assert.equal(rHead.body.length, 0)
      assert.equal(rHead.headers['content-encoding'], 'br')
      assert.equal(rHead.headers['etag'], rBr.headers['etag'])
      assert.equal(Number(rHead.headers['content-length']), rBr.body.length)

      const rHead304 = await rawRequest(`${origin}${path}`, {
        method: 'HEAD',
        headers: { 'Accept-Encoding': 'br, gzip', 'If-None-Match': rBr.headers['etag'] },
      })
      assert.equal(rHead304.status, 304)
      assert.equal(rHead304.body.length, 0)
    }

    // HTML strictly retains no-store
    const home = await rawRequest(`${origin}/`, { headers: { 'Accept-Encoding': 'br, gzip' } })
    assert.equal(home.headers['cache-control'], 'no-store')

    // Binary media is NEVER compressed and supports range requests
    const media = await rawRequest(ready.media_url, { headers: { 'Accept-Encoding': 'br, gzip' } })
    assert.equal(media.status, 200)
    assert.equal(media.headers['content-encoding'], undefined)
    assert.equal(media.body.length, 4096)
    const range = await rawRequest(ready.media_url, {
      headers: { 'Accept-Encoding': 'br, gzip', Range: 'bytes=0-15' },
    })
    assert.equal(range.status, 206)
    assert.equal(range.headers['content-encoding'], undefined)
    assert.equal(range.body.length, 16)
  })

  await t.test('streaming multipart parts: parallel upload, conflict, abort cleanup, oversize & POST /items 5MB limit', async () => {
    const partSize = 5 * 1024 * 1024
    const p1 = randomBytes(partSize)
    const p2 = randomBytes(partSize)
    const p3 = randomBytes(12345)
    const full = Buffer.concat([p1, p2, p3])
    const key = randomUUID()
    const init = await (
      await fetch(api + '/uploads', {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json', 'Idempotency-Key': key },
        body: JSON.stringify({
          filename: 'parallel.bin',
          mime_type: 'application/octet-stream',
          size_bytes: full.length,
        }),
      })
    ).json()

    // Upload all 3 parts in parallel
    const resList = await Promise.all([
      fetch(`${api}/uploads/${init.upload_id}/parts/1`, { method: 'PUT', headers: auth, body: p1 }),
      fetch(`${api}/uploads/${init.upload_id}/parts/2`, { method: 'PUT', headers: auth, body: p2 }),
      fetch(`${api}/uploads/${init.upload_id}/parts/3`, { method: 'PUT', headers: auth, body: p3 }),
    ])
    for (const r of resList) assert.equal(r.status, 200)

    // Idempotent retry of part 3 succeeds; conflicting bytes fail with 409
    const retryOk = await fetch(`${api}/uploads/${init.upload_id}/parts/3`, {
      method: 'PUT',
      headers: auth,
      body: p3,
    })
    assert.equal(retryOk.status, 200)
    const conflict = await fetch(`${api}/uploads/${init.upload_id}/parts/3`, {
      method: 'PUT',
      headers: auth,
      body: randomBytes(12345),
    })
    assert.equal(conflict.status, 409)

    // Complete upload and verify item created
    const complete = await fetch(`${api}/uploads/${init.upload_id}/complete`, {
      method: 'POST',
      headers: { ...auth, 'content-type': 'application/json', 'Idempotency-Key': key },
      body: JSON.stringify({
        sha256: sha256(full),
        parts: resList.map((r, i) => ({ part_number: i + 1, etag: r.headers.get('etag') })),
      }),
    })
    assert.equal(complete.status, 201, await complete.text())

    // Second upload for abort / oversize / undersize checks
    const badInit = await (
      await fetch(api + '/uploads', {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json', 'Idempotency-Key': randomUUID() },
        body: JSON.stringify({
          filename: 'bad.bin',
          mime_type: 'application/octet-stream',
          size_bytes: partSize + 1024,
        }),
      })
    ).json()

    // Mid-stream abort leaves 0 temp files
    await new Promise((resolve) => {
      const u = new URL(`${api}/uploads/${badInit.upload_id}/parts/1`)
      const req = http.request({
        hostname: u.hostname,
        port: u.port,
        path: u.pathname,
        method: 'PUT',
        headers: { ...auth, 'Content-Length': String(partSize) },
      })
      req.on('error', () => resolve())
      req.write(Buffer.alloc(256 * 1024, 0x41))
      setTimeout(() => {
        req.destroy()
        resolve()
      }, 30)
    })
    await wait(120)
    const stagingDir = join(root, 'files', 'staging', badInit.upload_id)
    assert.deepEqual(await readdir(stagingDir), [])

    // Oversize part (5MB + 1B, chunked without Content-Length) -> 413 TOO_LARGE + 0 temp files
    const overPart = await rawRequest(`${api}/uploads/${badInit.upload_id}/parts/1`, {
      method: 'PUT',
      headers: auth,
      body: Buffer.alloc(partSize + 1, 0x42),
    })
    assert.equal(overPart.status, 413)
    assert.equal(JSON.parse(overPart.body.toString('utf8')).error.code, 'TOO_LARGE')
    assert.deepEqual(await readdir(stagingDir), [])

    // Wrong size part (undersize) -> 422 PART_SIZE + 0 temp files
    const underPart = await rawRequest(`${api}/uploads/${badInit.upload_id}/parts/1`, {
      method: 'PUT',
      headers: auth,
      body: Buffer.alloc(1024, 0x43),
    })
    assert.equal(underPart.status, 422)
    assert.equal(JSON.parse(underPart.body.toString('utf8')).error.code, 'PART_SIZE')
    assert.deepEqual(await readdir(stagingDir), [])

    // POST /items with >= 5 MB file -> 413 USE_MULTIPART and 0 leftover temp files
    const bigForm = new FormData()
    const bigBuf = Buffer.alloc(partSize + 1024, 0x44)
    bigForm.append('file', new Blob([bigBuf], { type: 'application/octet-stream' }), 'too-big.bin')
    bigForm.append('sha256', sha256(bigBuf))
    const overItem = await fetch(api + '/items', {
      method: 'POST',
      headers: { ...auth, 'Idempotency-Key': randomUUID() },
      body: bigForm,
    })
    assert.equal(overItem.status, 413)
    const overJson = await overItem.json()
    assert.equal(overJson.error.code, 'USE_MULTIPART')
    await wait(80)
    assert.deepEqual(await readdir(join(root, 'tmp')), [])
  })

  await t.test('Argon2 isolation & Bearer token last_used_at write throttling', async () => {
    // 8 concurrent logins all succeed cleanly
    const logins = await Promise.all(
      Array.from({ length: 8 }, () =>
        fetch(api + '/auth/login', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ email: 'perf@example.com', password }),
        }).then((r) => r.status),
      ),
    )
    assert.ok(logins.every((s) => s === 200))

    // Bearer token last_used_at is populated and does not churn on subsequent requests within 5 minutes
    await fetch(api + '/auth/status', { headers: auth })
    const t1 = (await (await fetch(api + '/auth/tokens', { headers: auth })).json()).tokens[0].last_used_at
    assert.ok(t1)
    await wait(30)
    for (let i = 0; i < 10; i++) {
      assert.equal((await fetch(api + '/auth/status', { headers: auth })).status, 200)
    }
    const t2 = (await (await fetch(api + '/auth/tokens', { headers: auth })).json()).tokens[0].last_used_at
    assert.equal(t2, t1)
  })
})

test('v1 -> v2 schema migration backfills analytics counters and creates indexes seamlessly', async (t) => {
  const s = createServer().listen(0, '127.0.0.1')
  await once(s, 'listening')
  const pgPort = s.address().port
  await new Promise((r) => s.close(r))
  const s2 = createServer().listen(0, '127.0.0.1')
  await once(s2, 'listening')
  const webPort = s2.address().port
  await new Promise((r) => s2.close(r))

  const root = await mkdtemp(join(tmpdir(), 'lumado-mig-'))
  const pgPassword = randomBytes(16).toString('hex')
  const dbUrl = `postgres://postgres:${pgPassword}@127.0.0.1:${pgPort}/postgres`
  const ep = new EmbeddedPostgres({
    databaseDir: join(root, 'db'),
    user: 'postgres',
    password: pgPassword,
    port: pgPort,
    persistent: false,
    initdbFlags: ['--no-sync'],
    postgresFlags: ['-h', '127.0.0.1'],
    authMethod: 'scram-sha-256',
    onLog: () => {},
    autoRehydrateSymlinks: true,
  })
  let proc
  let pool
  t.after(async () => {
    if (pool) await pool.end().catch(() => {})
    if (proc && proc.exitCode === null && !proc.signalCode) {
      const done = once(proc, 'exit')
      proc.kill()
      await done
    }
    await ep.stop().catch(() => {})
    await rm(root, { recursive: true, force: true }).catch(() => {})
  })

  await ep.initialise()
  await ep.start()
  pool = new pg.Pool({ connectionString: dbUrl })

  // Create a v1 schema (without completion_pct_sum / completion_pct_count and without v2 indexes)
  await pool.query(`
    CREATE TABLE lumado_schema(version int primary key);
    INSERT INTO lumado_schema VALUES (1);
    CREATE TABLE users (id UUID PRIMARY KEY, email TEXT NOT NULL UNIQUE, display_name TEXT NOT NULL, password_hash TEXT NOT NULL, is_admin BOOLEAN NOT NULL DEFAULT FALSE, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW());
    CREATE TABLE invites (id UUID PRIMARY KEY, created_by UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE, token_hash TEXT NOT NULL UNIQUE, email_hint TEXT, used_by UUID REFERENCES users(id) ON DELETE SET NULL, used_at TIMESTAMPTZ, expires_at TIMESTAMPTZ NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW());
    CREATE TABLE api_tokens (id UUID PRIMARY KEY, user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE, name TEXT NOT NULL, token_prefix TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE, last_used_at TIMESTAMPTZ, revoked_at TIMESTAMPTZ, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW());
    CREATE TABLE items (id UUID PRIMARY KEY, owner_id UUID NOT NULL REFERENCES users(id), short_code TEXT NOT NULL UNIQUE, type TEXT NOT NULL, title TEXT NOT NULL DEFAULT '', description TEXT NOT NULL DEFAULT '', status TEXT NOT NULL, visibility TEXT NOT NULL DEFAULT 'public', password_hash TEXT, expires_at TIMESTAMPTZ, download_enabled BOOLEAN NOT NULL DEFAULT TRUE, current_version INTEGER NOT NULL DEFAULT 1, version_lock INTEGER NOT NULL DEFAULT 1, total_views BIGINT NOT NULL DEFAULT 0, unique_views BIGINT NOT NULL DEFAULT 0, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), deleted_at TIMESTAMPTZ);
    CREATE TABLE media_versions (id UUID PRIMARY KEY, item_id UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE, version_no INTEGER NOT NULL, storage_key TEXT NOT NULL, thumb_key TEXT, poster_key TEXT, playback_key TEXT, renditions JSONB NOT NULL DEFAULT '{}', mime_type TEXT NOT NULL, size_bytes BIGINT NOT NULL, sha256 TEXT NOT NULL, width INTEGER, height INTEGER, duration_ms INTEGER, processing_state TEXT NOT NULL, error_message TEXT, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), UNIQUE (item_id, version_no));
    CREATE TABLE uploads (id UUID PRIMARY KEY, owner_id UUID NOT NULL REFERENCES users(id), idempotency_key TEXT NOT NULL, item_id UUID REFERENCES items(id), storage_driver TEXT NOT NULL, options JSONB NOT NULL, checksum TEXT, cleaned_at TIMESTAMPTZ, s3_upload_id TEXT, storage_key TEXT NOT NULL, filename TEXT NOT NULL, declared_mime TEXT NOT NULL, size_bytes BIGINT NOT NULL, part_size INTEGER NOT NULL, status TEXT NOT NULL, expires_at TIMESTAMPTZ NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), UNIQUE (owner_id, idempotency_key));
    CREATE TABLE upload_parts (upload_id UUID NOT NULL REFERENCES uploads(id) ON DELETE CASCADE, part_number INTEGER NOT NULL, etag TEXT NOT NULL, size_bytes INTEGER NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), PRIMARY KEY (upload_id, part_number));
    CREATE TABLE comments (id UUID PRIMARY KEY, item_id UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE, version_no INTEGER NOT NULL, author_id UUID REFERENCES users(id) ON DELETE SET NULL, author_name TEXT NOT NULL, parent_id UUID REFERENCES comments(id) ON DELETE CASCADE, body TEXT NOT NULL, timestamp_ms INTEGER, resolved BOOLEAN NOT NULL DEFAULT FALSE, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW());
    CREATE TABLE view_events (id BIGSERIAL PRIMARY KEY, item_id UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE, viewer_id UUID REFERENCES users(id) ON DELETE SET NULL, session_id TEXT NOT NULL, ip_hash TEXT NOT NULL, updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), device_type TEXT NOT NULL DEFAULT 'unknown', referrer TEXT, watch_ms INTEGER NOT NULL DEFAULT 0, completion_pct SMALLINT NOT NULL DEFAULT 0, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW());
    CREATE TABLE jobs (id BIGSERIAL PRIMARY KEY, kind TEXT NOT NULL, payload JSONB NOT NULL, state TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL DEFAULT 5, run_after TIMESTAMPTZ NOT NULL DEFAULT NOW(), last_error TEXT, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW());
    CREATE TABLE sessions (token_hash text PRIMARY KEY, user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE, expires_at timestamptz NOT NULL DEFAULT now() + interval '30 days');
  `)
  const uid = randomUUID()
  const itemId = randomUUID()
  const rawToken = 'glt_' + randomBytes(24).toString('base64url')
  await pool.query(`INSERT INTO users(id, email, display_name, password_hash, is_admin) VALUES ($1,'m@ex.com','Mig','x',true)`, [uid])
  await pool.query(`INSERT INTO api_tokens(id, user_id, name, token_prefix, token_hash) VALUES ($1,$2,'t','glt_xxxx',$3)`, [randomUUID(), uid, sha256(rawToken)])
  await pool.query(`INSERT INTO items(id, owner_id, short_code, type, title, status, total_views, unique_views) VALUES ($1,$2,'migCode123','video','Legacy','ready',3,3)`, [itemId, uid])
  await pool.query(
    `INSERT INTO view_events(item_id, session_id, ip_hash, completion_pct) VALUES ($1,'a','1',25),($1,'b','2',50),($1,'c','3',100)`,
    [itemId],
  )

  const origin = `http://127.0.0.1:${webPort}`
  proc = spawn(process.execPath, ['dist/index.js'], {
    env: {
      PATH: process.env.PATH,
      LANG: 'en_US.UTF-8',
      HOME: root,
      APP_ORIGIN: origin,
      CONTENT_ORIGIN: `http://localhost:${webPort}`,
      PORT: String(webPort),
      APP_SECRET: randomBytes(32).toString('hex'),
      LUMADO_TMP: join(root, 'tmp'),
      LOCAL_STORAGE_PATH: join(root, 'files'),
      DATABASE_URL: dbUrl,
    },
    stdio: ['ignore', 'inherit', 'inherit'],
  })
  for (let i = 0; i < 100; i++) {
    if (proc.exitCode !== null) throw Error('Migrated server failed to start')
    if (await fetch(origin + '/health').then((r) => r.ok, () => false)) break
    await wait(100)
  }

  // Verify backfilled analytics average = round((25+50+100)/3) = 58
  const analytics = await (
    await fetch(`${origin}/api/v1/items/${itemId}/analytics`, {
      headers: { Authorization: 'Bearer ' + rawToken },
    })
  ).json()
  assert.equal(analytics.avg_completion_pct, 58)
  assert.equal(analytics.total_views, 3)

  // Verify v2 indexes were created
  const indexes = (
    await pool.query(
      `SELECT indexname FROM pg_indexes WHERE indexname IN (
        'idx_items_title_trgm','idx_items_owner_created_id','idx_items_owner_type_created_id',
        'idx_view_events_item_id_desc','idx_comments_item_version','idx_uploads_uncleaned',
        'idx_api_tokens_user','idx_sessions_expires'
      )`,
    )
  ).rows.map((r) => r.indexname)
  assert.equal(indexes.length, 8, 'Missing expected v2 indexes: ' + JSON.stringify(indexes))
})
