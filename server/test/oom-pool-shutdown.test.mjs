import { test } from 'node:test'
import assert from 'node:assert/strict'
import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import sharp from 'sharp'
import http from 'node:http'
import { createServer, connect as netConnect } from 'node:net'
import { mkdtemp, rm, readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { spawn, execFileSync } from 'node:child_process'
import { once } from 'node:events'
import { randomBytes, randomUUID, createHash } from 'node:crypto'
import { setTimeout as wait } from 'node:timers/promises'

const checksum = (b) => createHash('sha256').update(b).digest('hex')

async function freePort() {
  const s = createServer().listen(0, '127.0.0.1')
  await once(s, 'listening')
  const n = s.address().port
  await new Promise((r) => s.close(r))
  return n
}

async function startBlackholeProxy(targetPort) {
  const conns = new Set()
  const server = createServer((client) => {
    const upstream = netConnect({ host: '127.0.0.1', port: targetPort })
    const entry = { client, upstream, blackholed: false, clientClosed: false }
    conns.add(entry)
    client.on('data', (chunk) => {
      if (!entry.blackholed && !upstream.destroyed) upstream.write(chunk)
    })
    upstream.on('data', (chunk) => {
      if (!entry.blackholed && !client.destroyed) client.write(chunk)
    })
    client.on('end', () => {
      if (!entry.blackholed && !upstream.destroyed) upstream.end()
    })
    upstream.on('end', () => {
      if (!entry.blackholed && !client.destroyed) client.end()
    })
    client.on('close', () => {
      entry.clientClosed = true
      conns.delete(entry)
      if (!upstream.destroyed) upstream.destroy()
    })
    upstream.on('close', () => {
      conns.delete(entry)
      if (!entry.blackholed && !client.destroyed) client.destroy()
    })
    client.on('error', () => {})
    upstream.on('error', () => {})
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  const port = server.address().port
  return {
    port,
    blackholeActive() {
      const frozen = []
      for (const entry of conns) {
        entry.blackholed = true
        entry.upstream.pause()
        frozen.push(entry)
      }
      return frozen
    },
    async close() {
      for (const entry of conns) {
        entry.client.destroy()
        entry.upstream.destroy()
      }
      conns.clear()
      await new Promise((r) => server.close(r))
    },
  }
}

async function startHarness(extraEnv = {}) {
  const root = await mkdtemp(join(tmpdir(), 'lumado-hardening-'))
  const p = await freePort()
  const web = await freePort()
  const password = randomBytes(16).toString('hex')
  const pgDb = new EmbeddedPostgres({
    databaseDir: join(root, 'db'),
    user: 'postgres',
    password,
    port: p,
    persistent: false,
    initdbFlags: ['--no-sync'],
    postgresFlags: ['-h', '127.0.0.1'],
    authMethod: 'scram-sha-256',
    onLog: () => {},
    autoRehydrateSymlinks: true,
  })
  const dbUrl = `postgres://postgres:${password}@127.0.0.1:${p}/postgres`
  const origin = `http://127.0.0.1:${web}`
  const baseEnv = {
    PATH: process.env.PATH,
    LANG: 'en_US.UTF-8',
    HOME: root,
    APP_ORIGIN: origin,
    CONTENT_ORIGIN: `http://localhost:${web}`,
    PORT: String(web),
    APP_SECRET: randomBytes(32).toString('hex'),
    LUMADO_TMP: join(root, 'tmp'),
    LOCAL_STORAGE_PATH: join(root, 'files'),
    DATABASE_URL: dbUrl,
    ...extraEnv,
  }
  const procs = []
  function spawnServer(overrideEnv = {}) {
    const child = spawn(process.execPath, ['dist/index.js'], {
      env: { ...baseEnv, ...overrideEnv },
      stdio: ['ignore', 'pipe', 'pipe'],
    })
    let stderr = ''
    child.stderr.on('data', (d) => {
      stderr += d.toString()
    })
    procs.push(child)
    return { child, getStderr: () => stderr }
  }
  async function waitReady(child) {
    for (let i = 0; i < 100; i++) {
      if (child.exitCode !== null) throw Error(`Server exited early (${child.exitCode})`)
      if (
        await fetch(origin + '/health').then(
          (r) => r.ok,
          () => false,
        )
      )
        return
      await wait(100)
    }
    throw Error('Timeout starting Lumado')
  }
  async function close() {
    for (const c of procs) {
      if (c.exitCode === null && !c.signalCode) {
        const done = once(c, 'exit')
        c.kill('SIGTERM')
        await Promise.race([done, wait(3000)])
        if (c.exitCode === null && !c.signalCode) {
          c.kill('SIGKILL')
          await once(c, 'exit').catch(() => {})
        }
      }
    }
    await pgDb.stop()
    await rm(root, { recursive: true, force: true })
  }
  try {
    await pgDb.initialise()
    await pgDb.start()
    return { root, origin, dbUrl, pgPort: p, pgPassword: password, baseEnv, spawnServer, waitReady, close }
  } catch (e) {
    await close()
    throw e
  }
}

async function setupToken(origin) {
  const api = origin + '/api/v1'
  const setupRes = await fetch(api + '/auth/setup', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ email: 'ops@example.com', display_name: 'Ops', password: randomUUID() }),
  })
  assert.equal(setupRes.status, 201)
  const setupData = await setupRes.json()
  const cookie = setupRes.headers.get('set-cookie').split(';')[0]
  const tokRes = await fetch(api + '/auth/tokens', {
    method: 'POST',
    headers: { 'content-type': 'application/json', cookie, 'X-CSRF-Token': setupData.csrf },
    body: JSON.stringify({ name: 'Test' }),
  })
  assert.equal(tokRes.status, 201)
  const tokData = await tokRes.json()
  return { Authorization: 'Bearer ' + tokData.token }
}

async function uploadBuffer(origin, auth, bytes, mime, filename) {
  const key = randomUUID()
  const hash = checksum(bytes)
  if (bytes.length <= 4 * 1024 * 1024) {
    const form = new FormData()
    form.append('file', new Blob([bytes], { type: mime }), filename)
    form.append('sha256', hash)
    const res = await fetch(origin + '/api/v1/items', {
      method: 'POST',
      headers: { ...auth, 'idempotency-key': key },
      body: form,
    })
    const data = await res.json()
    assert.ok(res.ok, JSON.stringify(data))
    return data.item
  }
  const headers = { ...auth, 'content-type': 'application/json', 'idempotency-key': key }
  const initRes = await fetch(origin + '/api/v1/uploads', {
    method: 'POST',
    headers,
    body: JSON.stringify({ filename, title: filename, mime_type: mime, size_bytes: bytes.length }),
  })
  const start = await initRes.json()
  assert.ok(initRes.ok, JSON.stringify(start))
  const parts = []
  let nextParts = start.parts
  while (nextParts.length) {
    for (const part of nextParts) {
      const offset = (part.part_number - 1) * start.part_size
      const pr = await fetch(part.url, {
        method: 'PUT',
        headers: auth,
        body: bytes.subarray(offset, offset + start.part_size),
      })
      assert.equal(pr.status, 200)
      parts.push({ part_number: part.part_number, etag: pr.headers.get('etag') })
    }
    const statusRes = await fetch(origin + '/api/v1/uploads/' + start.upload_id, { headers: auth })
    nextParts = (await statusRes.json()).next_parts || []
  }
  const doneRes = await fetch(origin + '/api/v1/uploads/' + start.upload_id + '/complete', {
    method: 'POST',
    headers,
    body: JSON.stringify({ parts, sha256: hash }),
  })
  const done = await doneRes.json()
  assert.ok(doneRes.ok, JSON.stringify(done))
  return done.item
}

async function waitItem(origin, auth, id, timeoutTicks = 180) {
  for (let i = 0; i < timeoutTicks; i++) {
    const res = await fetch(origin + '/api/v1/items/' + id, { headers: auth })
    const row = await res.json()
    if (row.status === 'ready' || row.status === 'failed') return row
    await wait(100)
  }
  throw Error('Timed out waiting for item ' + id)
}

test('hardening: large JPEG (>16 MP), idle pg.Pool disconnect, bounded SIGTERM shutdown, poster fallback', async (t) => {
  const h = await startHarness({ SHUTDOWN_GRACE_MS: '500' })
  t.after(h.close)

  const srv1 = h.spawnServer({ SHUTDOWN_GRACE_MS: '500' })
  await h.waitReady(srv1.child)
  const auth = await setupToken(h.origin)

  await t.test('large JPEG (>16 MP) with EXIF orientation renders cleanly and strips EXIF', async () => {
    // 5000x4000 = 20 MP (> 16 MP threshold) with EXIF orientation 6 (rotates to 4000x5000)
    const largeJpeg = await sharp({
      create: { width: 5000, height: 4000, channels: 3, background: { r: 30, g: 120, b: 190 } },
    })
      .withMetadata({ orientation: 6 })
      .jpeg({ quality: 80 })
      .toBuffer()
    const item = await uploadBuffer(h.origin, auth, largeJpeg, 'image/jpeg', 'large-20mp.jpg')
    const ready = await waitItem(h.origin, auth, item.id)
    assert.equal(ready.status, 'ready', JSON.stringify(ready.media_version))
    assert.equal(ready.width, 4000)
    assert.equal(ready.height, 5000)

    const viewRes = await fetch(ready.media_url)
    assert.equal(viewRes.status, 200)
    const viewMeta = await sharp(Buffer.from(await viewRes.arrayBuffer())).metadata()
    assert.equal(viewMeta.format, 'jpeg')
    assert.equal(viewMeta.width, 4000)
    assert.equal(viewMeta.height, 5000)
    assert.equal(viewMeta.exif, undefined)

    const thumbRes = await fetch(ready.thumb_url)
    assert.equal(thumbRes.status, 200)
    assert.equal(thumbRes.headers.get('content-type'), 'image/webp')
  })

  await t.test('short-video (0.5s) + long-audio (3.0s) MP4 falls back to -ss 0 for poster', async () => {
    const clipPath = join(h.root, 'short-video-long-audio.mp4')
    execFileSync('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=d=0.5:s=320x180:r=24',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=3.0',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      clipPath,
    ])
    const item = await uploadBuffer(h.origin, auth, await readFile(clipPath), 'video/mp4', 'short-vid.mp4')
    const ready = await waitItem(h.origin, auth, item.id)
    assert.equal(ready.status, 'ready', JSON.stringify(ready.media_version))
    assert.equal(ready.width, 320)
    assert.equal(ready.height, 180)
    assert.ok(ready.duration_ms > 2000, `expected duration > 2000ms, got ${ready.duration_ms}`)

    const posterRes = await fetch(ready.poster_url)
    assert.equal(posterRes.status, 200)
    assert.equal(posterRes.headers.get('content-type'), 'image/jpeg')
    const posterBuf = Buffer.from(await posterRes.arrayBuffer())
    assert.ok(posterBuf.length > 0)
    const posterMeta = await sharp(posterBuf).metadata()
    assert.equal(posterMeta.format, 'jpeg')
    assert.equal(posterMeta.width, 320)
    assert.equal(posterMeta.height, 180)
  })

  await t.test('audio-only MP4 fails closed without writing an empty poster', async () => {
    const audioOnlyPath = join(h.root, 'audio-only.mp4')
    execFileSync('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=3.0',
      '-c:a',
      'aac',
      audioOnlyPath,
    ])
    const item = await uploadBuffer(h.origin, auth, await readFile(audioOnlyPath), 'video/mp4', 'audio.mp4')
    const failed = await waitItem(h.origin, auth, item.id)
    assert.equal(failed.status, 'failed')
    assert.equal(failed.media_url, null)
    assert.equal(failed.poster_url, null)
  })

  await t.test('idle pg.Pool disconnects do not crash the server and subsequent queries recover', async () => {
    const admin = new pg.Client({ connectionString: h.dbUrl })
    await admin.connect()
    try {
      for (let round = 0; round < 3; round++) {
        assert.equal((await fetch(h.origin + '/health')).status, 200)
        await wait(80)
        const terminated = await admin.query(
          `SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND datname = current_database()`,
        )
        assert.ok(terminated.rowCount >= 1, 'expected at least one pooled PG backend to terminate')
        await wait(200)
        assert.equal(srv1.child.exitCode, null, 'server must survive idle pg.Pool disconnect')
        assert.equal((await fetch(h.origin + '/health')).status, 200)
      }
    } finally {
      await admin.end()
    }
  })

  await t.test('SIGTERM exits cleanly within SHUTDOWN_GRACE_MS even with a live paused /media stream', async () => {
    // Generate a high-entropy video (~4-6 MB after worker transcode) so TCP backpressure holds the stream open
    const streamPath = join(h.root, 'stream.mp4')
    execFileSync('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=d=3:s=1280x720:r=25,noise=alls=45:allf=t',
      '-c:v',
      'libx264',
      '-preset',
      'ultrafast',
      '-crf',
      '18',
      '-pix_fmt',
      'yuv420p',
      streamPath,
    ])
    const item = await uploadBuffer(h.origin, auth, await readFile(streamPath), 'video/mp4', 'stream.mp4')
    const ready = await waitItem(h.origin, auth, item.id, 300)
    assert.equal(ready.status, 'ready', JSON.stringify(ready.media_version))

    const mediaUrl = new URL(ready.media_url)
    const req = http.get({
      hostname: '127.0.0.1',
      port: mediaUrl.port,
      path: mediaUrl.pathname + mediaUrl.search,
      headers: { Host: mediaUrl.host },
    })
    req.on('error', () => {})
    const res = await new Promise((resolve, reject) => {
      req.once('response', resolve)
      req.once('error', reject)
    })
    assert.equal(res.statusCode, 200)
    await new Promise((resolve) => {
      res.once('data', () => {
        res.pause()
        res.socket.pause()
        resolve()
      })
    })
    await wait(100)

    const started = performance.now()
    srv1.child.kill('SIGTERM')
    const result = await Promise.race([
      once(srv1.child, 'exit').then(([code, sig]) => ({
        timedOut: false,
        code,
        sig,
        ms: Math.round(performance.now() - started),
      })),
      wait(4000).then(() => ({ timedOut: true, code: null, sig: null, ms: 4000 })),
    ])
    req.destroy()
    assert.equal(result.timedOut, false, 'server hung on SIGTERM with paused /media stream')
    assert.equal(result.code, 0, `expected clean exit code 0, got ${result.code} (sig=${result.sig})`)
    assert.ok(result.ms >= 400 && result.ms < 3000, `expected bounded shutdown near 500ms, got ${result.ms}ms`)
  })

  await t.test('SIGTERM with only idle keep-alive sockets exits immediately without waiting full grace', async () => {
    const srv2 = h.spawnServer({ SHUTDOWN_GRACE_MS: '5000' })
    await h.waitReady(srv2.child)
    const agent = new http.Agent({ keepAlive: true })
    await new Promise((resolve, reject) => {
      http
        .get(h.origin + '/health', { agent }, (res) => {
          res.resume()
          res.once('end', resolve)
        })
        .on('error', reject)
    })
    const started = performance.now()
    srv2.child.kill('SIGTERM')
    const [code] = await once(srv2.child, 'exit')
    const elapsed = Math.round(performance.now() - started)
    agent.destroy()
    assert.equal(code, 0)
    assert.ok(elapsed < 2000, `expected immediate idle shutdown, got ${elapsed}ms`)
  })

  await t.test(
    'TCP blackhole proxy: tx() evicts timed-out socket without poisoning pool; clean Issue rollback reuses client',
    async () => {
      const proxy = await startBlackholeProxy(h.pgPort)
      try {
        const proxyDbUrl = `postgres://postgres:${h.pgPassword}@127.0.0.1:${proxy.port}/postgres`
        const probeScript = `
          import assert from 'node:assert/strict'
          import { once } from 'node:events'
          import { db, tx, Issue } from './dist/core.js'

          assert.equal(db.options.keepAlive, true)
          assert.equal(db.options.keepAliveInitialDelayMillis, 10000)
          assert.equal(db.options.query_timeout, 1000)

          const pid1 = await tx(async (c) => (await c.query('select pg_backend_pid() as pid')).rows[0].pid)

          await assert.rejects(
            () =>
              tx(async (c) => {
                const pid = (await c.query('select pg_backend_pid() as pid')).rows[0].pid
                assert.equal(pid, pid1)
                await c.query('create temp table tx_rollback_check(v int) on commit drop')
                await c.query('insert into tx_rollback_check values (1)')
                throw new Issue(400, 'CLEAN_ROLLBACK')
              }),
            (err) => err instanceof Issue && err.code === 'CLEAN_ROLLBACK',
          )

          const pid2 = await tx(async (c) => (await c.query('select pg_backend_pid() as pid')).rows[0].pid)
          assert.equal(pid2, pid1, 'clean Issue rollback must reuse healthy pooled client')
          assert.equal(db.totalCount, 1)
          assert.equal(db.idleCount, 1)

          let blackholeStart = 0
          await assert.rejects(
            () =>
              tx(async (c) => {
                await c.query('select 1')
                process.send({ cmd: 'blackhole' })
                await once(process, 'message')
                blackholeStart = performance.now()
                await c.query('select 2')
              }),
            /Query read timeout/i,
          )
          const timeoutMs = Math.round(performance.now() - blackholeStart)
          assert.ok(timeoutMs >= 850 && timeoutMs < 1900, 'expected single ~1000ms timeout, got ' + timeoutMs + 'ms')
          assert.equal(db.idleCount, 0, 'timed-out client must be evicted, not returned to idle pool')

          const nextStart = performance.now()
          const pid3 = (await db.query('select pg_backend_pid() as pid')).rows[0].pid
          const txVal = await tx(async (c) => (await c.query('select 42 as v')).rows[0].v)
          const nextMs = Math.round(performance.now() - nextStart)
          assert.notEqual(pid3, pid1, 'next query must use a fresh healthy backend')
          assert.equal(txVal, 42)
          assert.ok(nextMs < 1000, 'next query on healthy socket should succeed immediately, took ' + nextMs + 'ms')

          await db.end()
          process.send({ cmd: 'done', pid1, pid2, pid3, timeoutMs, nextMs })
        `
        const child = spawn(process.execPath, ['--input-type=module', '-e', probeScript], {
          env: { ...h.baseEnv, DATABASE_URL: proxyDbUrl, PG_QUERY_TIMEOUT_MS: '1000' },
          stdio: ['ignore', 'pipe', 'pipe', 'ipc'],
        })
        let stderr = ''
        child.stderr.on('data', (d) => {
          stderr += d.toString()
        })
        let frozen = []
        let report = null
        child.on('message', (msg) => {
          if (msg?.cmd === 'blackhole') {
            frozen = proxy.blackholeActive()
            child.send({ ok: true })
          } else if (msg?.cmd === 'done') {
            report = msg
          }
        })
        const [code, sig] = await once(child, 'exit')
        assert.equal(code, 0, `blackhole probe failed (code=${code}, sig=${sig}):\n${stderr}`)
        assert.ok(frozen.length >= 1, 'expected at least one active proxied PG socket to blackhole')
        assert.ok(report?.cmd === 'done', 'expected probe completion report')
        await wait(50)
        assert.ok(
          frozen.every((e) => e.clientClosed),
          'expected c.release(true) to close blackholed client socket',
        )
      } finally {
        await proxy.close()
      }
    },
  )

  await t.test(
    'TCP blackhole proxy: SIGTERM exits within bounded db.end() timeout despite hung checked-out PG client',
    async () => {
      const proxy = await startBlackholeProxy(h.pgPort)
      try {
        const proxyDbUrl = `postgres://postgres:${h.pgPassword}@127.0.0.1:${proxy.port}/postgres`
        const srv3 = h.spawnServer({
          DATABASE_URL: proxyDbUrl,
          SHUTDOWN_GRACE_MS: '400',
          PG_QUERY_TIMEOUT_MS: '30000',
        })
        await h.waitReady(srv3.child)

        const frozen = proxy.blackholeActive()
        assert.ok(frozen.length >= 1, 'expected at least one active proxied PG socket')

        const hungHealth = fetch(h.origin + '/health').catch(() => null)
        await wait(100)

        const started = performance.now()
        srv3.child.kill('SIGTERM')
        const result = await Promise.race([
          once(srv3.child, 'exit').then(([code, sig]) => ({
            timedOut: false,
            code,
            sig,
            ms: Math.round(performance.now() - started),
          })),
          wait(4000).then(() => ({ timedOut: true, code: null, sig: null, ms: 4000 })),
        ])
        await hungHealth
        assert.equal(result.timedOut, false, 'server hung on SIGTERM with blackholed checked-out PG query')
        assert.equal(result.code, 0, `expected clean exit code 0, got ${result.code} (sig=${result.sig})`)
        assert.ok(result.ms < 2500, `expected bounded shutdown well below 30s PG_QUERY_TIMEOUT_MS, got ${result.ms}ms`)
      } finally {
        await proxy.close()
      }
    },
  )
})
