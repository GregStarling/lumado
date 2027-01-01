import { test } from 'node:test'
import assert from 'node:assert/strict'
import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import sharp from 'sharp'
import http from 'node:http'
import { createServer } from 'node:net'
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
    return { root, origin, dbUrl, baseEnv, spawnServer, waitReady, close }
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
})
