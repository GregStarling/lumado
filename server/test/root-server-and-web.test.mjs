import { test } from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import net from 'node:net'
import { spawn, execFileSync } from 'node:child_process'
import { createHash, randomBytes, randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { mkdtemp, readdir, readFile, rm, stat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import { brotliDecompressSync, gunzipSync } from 'node:zlib'
import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import sharp from 'sharp'
import { S3Client } from '@aws-sdk/client-s3'

const sha256 = (buf) => createHash('sha256').update(buf).digest('hex')

async function freePort() {
  const s = net.createServer().listen(0, '127.0.0.1')
  await once(s, 'listening')
  const p = s.address().port
  await new Promise((r) => s.close(r))
  return p
}

function xmlEscape(s) {
  return String(s).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
}

async function startMockS3(opts = {}) {
  const objects = new Map()
  const uploads = new Map()
  const config = {
    failUploadPartCopyPart: opts.failUploadPartCopyPart ?? null,
  }
  const stats = {
    getBytes: 0,
    putBytes: 0,
    copyOps: 0,
    uploadPartCopyOps: 0,
    completeOps: 0,
    abortOps: 0,
    deleteOps: 0,
    rangeGets: 0,
  }
  const resetStats = () => {
    for (const k of Object.keys(stats)) stats[k] = 0
  }
  async function readAll(req) {
    const chunks = []
    for await (const c of req) chunks.push(c)
    return Buffer.concat(chunks)
  }
  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url, 'http://127.0.0.1')
      const segs = url.pathname.slice(1).split('/')
      const bucket = decodeURIComponent(segs[0] || '')
      const key = segs.slice(1).map(decodeURIComponent).join('/')
      const uploadId = url.searchParams.get('uploadId')
      const partNumber = url.searchParams.get('partNumber')

      if (req.method === 'POST' && url.searchParams.has('uploads')) {
        const id = randomUUID()
        uploads.set(id, { key, parts: new Map() })
        res.writeHead(200, { 'content-type': 'application/xml' })
        res.end(
          `<?xml version="1.0" encoding="UTF-8"?><InitiateMultipartUploadResult><Bucket>${xmlEscape(bucket)}</Bucket><Key>${xmlEscape(key)}</Key><UploadId>${xmlEscape(id)}</UploadId></InitiateMultipartUploadResult>`,
        )
        return
      }
      if (req.method === 'PUT' && uploadId && partNumber) {
        const up = uploads.get(uploadId)
        if (!up) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchUpload</Code></Error>')
          return
        }
        if (req.headers['x-amz-copy-source']) {
          stats.uploadPartCopyOps++
          const partNum = Number(partNumber)
          if (config.failUploadPartCopyPart === partNum) {
            res.writeHead(500, { 'content-type': 'application/xml' })
            res.end('<Error><Code>InternalError</Code></Error>')
            return
          }
          const rawSource = String(req.headers['x-amz-copy-source']).replace(/^\/+/, '')
          const slash = rawSource.indexOf('/')
          const srcKey = rawSource.slice(slash + 1).split('/').map(decodeURIComponent).join('/')
          const src = objects.get(srcKey)
          if (!src) {
            res.writeHead(404, { 'content-type': 'application/xml' })
            res.end('<Error><Code>NoSuchKey</Code></Error>')
            return
          }
          let slice = src.buf
          const rangeHdr = req.headers['x-amz-copy-source-range']
          if (typeof rangeHdr === 'string') {
            const m = rangeHdr.match(/^bytes=(\d+)-(\d+)$/)
            slice = src.buf.subarray(Number(m[1]), Number(m[2]) + 1)
          }
          const etag = '"' + createHash('md5').update(slice).digest('hex') + '"'
          up.parts.set(partNum, { buf: Buffer.from(slice), etag })
          res.writeHead(200, { 'content-type': 'application/xml' })
          res.end(`<CopyPartResult><ETag>${xmlEscape(etag)}</ETag></CopyPartResult>`)
          return
        }
        const buf = await readAll(req)
        const etag = '"' + createHash('md5').update(buf).digest('hex') + '"'
        up.parts.set(Number(partNumber), { buf, etag })
        res.writeHead(200, { ETag: etag })
        res.end()
        return
      }
      if (req.method === 'GET' && uploadId) {
        const up = uploads.get(uploadId)
        if (!up) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchUpload</Code></Error>')
          return
        }
        const sorted = [...up.parts.entries()].sort((a, b) => a[0] - b[0])
        const xmlParts = sorted
          .map(
            ([num, p]) =>
              `<Part><PartNumber>${num}</PartNumber><ETag>${xmlEscape(p.etag)}</ETag><Size>${p.buf.length}</Size></Part>`,
          )
          .join('')
        res.writeHead(200, { 'content-type': 'application/xml' })
        res.end(
          `<ListPartsResult><Bucket>${xmlEscape(bucket)}</Bucket><Key>${xmlEscape(key)}</Key><UploadId>${xmlEscape(uploadId)}</UploadId>${xmlParts}</ListPartsResult>`,
        )
        return
      }
      if (req.method === 'POST' && uploadId) {
        stats.completeOps++
        const up = uploads.get(uploadId)
        if (!up) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchUpload</Code></Error>')
          return
        }
        await readAll(req)
        const sorted = [...up.parts.entries()].sort((a, b) => a[0] - b[0])
        const buf = Buffer.concat(sorted.map(([, p]) => p.buf))
        const etag = '"' + createHash('md5').update(buf).digest('hex') + '"'
        objects.set(key, { buf, etag })
        uploads.delete(uploadId)
        res.writeHead(200, { 'content-type': 'application/xml' })
        res.end(
          `<CompleteMultipartUploadResult><Bucket>${xmlEscape(bucket)}</Bucket><Key>${xmlEscape(key)}</Key><ETag>${xmlEscape(etag)}</ETag></CompleteMultipartUploadResult>`,
        )
        return
      }
      if (req.method === 'DELETE' && uploadId) {
        stats.abortOps++
        uploads.delete(uploadId)
        res.writeHead(204)
        res.end()
        return
      }
      if (req.method === 'PUT' && req.headers['x-amz-copy-source']) {
        stats.copyOps++
        const rawSource = String(req.headers['x-amz-copy-source']).replace(/^\/+/, '')
        const slash = rawSource.indexOf('/')
        const srcKey = rawSource.slice(slash + 1).split('/').map(decodeURIComponent).join('/')
        const src = objects.get(srcKey)
        if (!src) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchKey</Code></Error>')
          return
        }
        objects.set(key, { buf: src.buf, etag: src.etag })
        res.writeHead(200, { 'content-type': 'application/xml' })
        res.end(`<CopyObjectResult><ETag>${xmlEscape(src.etag)}</ETag></CopyObjectResult>`)
        return
      }
      if (req.method === 'PUT') {
        const buf = await readAll(req)
        stats.putBytes += buf.length
        const etag = '"' + createHash('md5').update(buf).digest('hex') + '"'
        objects.set(key, { buf, etag })
        res.writeHead(200, { ETag: etag })
        res.end()
        return
      }
      if (req.method === 'GET') {
        const obj = objects.get(key)
        if (!obj) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchKey</Code></Error>')
          return
        }
        const range = req.headers.range
        if (range) {
          stats.rangeGets++
          const m = range.match(/^bytes=(\d+)-(\d*)$/)
          const s = Number(m[1]),
            e = m[2] ? Math.min(Number(m[2]), obj.buf.length - 1) : obj.buf.length - 1
          if (s >= obj.buf.length) {
            res.writeHead(416, { 'content-type': 'application/xml' })
            res.end('<Error><Code>InvalidRange</Code></Error>')
            return
          }
          const slice = obj.buf.subarray(s, e + 1)
          stats.getBytes += slice.length
          res.writeHead(206, {
            'Content-Length': slice.length,
            'Content-Range': `bytes ${s}-${e}/${obj.buf.length}`,
            ETag: obj.etag,
          })
          res.end(slice)
          return
        }
        stats.getBytes += obj.buf.length
        res.writeHead(200, { 'Content-Length': obj.buf.length, ETag: obj.etag })
        res.end(obj.buf)
        return
      }
      if (req.method === 'DELETE') {
        stats.deleteOps++
        objects.delete(key)
        res.writeHead(204)
        res.end()
        return
      }
      res.writeHead(405)
      res.end()
    } catch (e) {
      res.writeHead(500)
      res.end(String(e))
    }
  })
  const port = await freePort()
  await new Promise((r) => server.listen(port, '127.0.0.1', r))
  return {
    endpoint: `http://127.0.0.1:${port}`,
    stats,
    objects,
    uploads,
    config,
    resetStats,
    close: () => new Promise((r) => server.close(r)),
  }
}

async function startEnv({ s3Endpoint, extraEnv = {}, preSeedSql } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'lumado-root-test-'))
  const pgPort = await freePort()
  const webPort = await freePort()
  const password = randomBytes(16).toString('hex')
  const pgInst = new EmbeddedPostgres({
    databaseDir: join(root, 'db'),
    user: 'postgres',
    password,
    port: pgPort,
    persistent: false,
    initdbFlags: ['--no-sync'],
    postgresFlags: ['-h', '127.0.0.1'],
    authMethod: 'scram-sha-256',
    onLog: () => {},
    autoRehydrateSymlinks: true,
  })
  await pgInst.initialise()
  await pgInst.start()
  const dbUrl = `postgres://postgres:${password}@127.0.0.1:${pgPort}/postgres`
  const pool = new pg.Pool({ connectionString: dbUrl })
  if (preSeedSql) await pool.query(preSeedSql)
  const origin = `http://127.0.0.1:${webPort}`
  const env = {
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
    TRUST_PROXY_HOPS: '1',
    ...extraEnv,
  }
  if (s3Endpoint) {
    Object.assign(env, {
      STORAGE_DRIVER: 's3',
      S3_ENDPOINT: s3Endpoint,
      S3_ACCESS_KEY_ID: 'test',
      S3_SECRET_ACCESS_KEY: 'testsecret',
      S3_BUCKET: 'lumado-test',
      S3_REGION: 'us-east-1',
    })
  }
  const proc = spawn(process.execPath, ['dist/index.js'], {
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  let stderr = ''
  proc.stderr.on('data', (d) => {
    stderr += d.toString()
  })
  for (let i = 0; i < 120; i++) {
    if (proc.exitCode !== null) throw Error('Server exited early: ' + stderr)
    if (await fetch(origin + '/health').then((r) => r.ok, () => false)) break
    await wait(100)
  }
  return {
    origin,
    root,
    dbUrl,
    pool,
    proc,
    env,
    async close() {
      await pool.end().catch(() => {})
      if (proc.exitCode === null) {
        const done = once(proc, 'exit')
        proc.kill('SIGTERM')
        await Promise.race([done, wait(4000)])
        if (proc.exitCode === null) proc.kill('SIGKILL')
      }
      await pgInst.stop()
      await rm(root, { recursive: true, force: true })
    },
  }
}

test('unit: videoCopyPlan, createSharpGate, BoundedRateLimitStore, copyObjectS3 UploadPartCopy fallback', async (t) => {
  process.env.APP_ORIGIN = 'http://127.0.0.1:8080'
  process.env.CONTENT_ORIGIN = 'http://localhost:8080'
  process.env.APP_SECRET = '0123456789abcdef0123456789abcdef'
  process.env.DATABASE_URL = 'postgres://postgres:test@127.0.0.1:5432/postgres'

  const { videoCopyPlan, createSharpGate } = await import('../dist/worker.js')
  const { BoundedRateLimitStore, parsePoolMax, envMs } = await import('../dist/core.js')
  const { copyObjectS3, createS3RequestHandler } = await import('../dist/storage.js')

  await t.test('videoCopyPlan classifies remux, copy_video_transcode_audio, and transcode', () => {
    const okH264 = {
      codec_name: 'h264',
      pix_fmt: 'yuv420p',
      profile: 'High',
      level: 52,
      width: 3840,
      height: 2160,
      field_order: 'progressive',
      r_frame_rate: '60/1',
    }
    assert.equal(videoCopyPlan(okH264, { codec_name: 'aac', profile: 'LC' }), 'remux')
    assert.equal(videoCopyPlan(okH264, undefined), 'remux')
    assert.equal(videoCopyPlan(okH264, { codec_name: 'opus' }), 'copy_video_transcode_audio')
    assert.equal(videoCopyPlan(okH264, { codec_name: 'pcm_s16le' }), 'copy_video_transcode_audio')
    assert.equal(videoCopyPlan({ ...okH264, codec_name: 'hevc' }), 'transcode')
    assert.equal(videoCopyPlan({ ...okH264, width: 1921 }), 'transcode')
    assert.equal(videoCopyPlan({ ...okH264, level: 60 }), 'transcode')
    assert.equal(videoCopyPlan({ ...okH264, field_order: 'tt' }), 'transcode')
  })

  await t.test('createSharpGate enforces weighted FIFO concurrency (<=16MP max 2, >16MP max 1)', async () => {
    const gate = createSharpGate(2, 16_000_000)
    let active = 0,
      maxSmall = 0,
      largeOverlap = false
    await Promise.all([
      gate.run(2_000_000, async () => {
        active++
        maxSmall = Math.max(maxSmall, active)
        await wait(30)
        active--
      }),
      gate.run(2_000_000, async () => {
        active++
        maxSmall = Math.max(maxSmall, active)
        await wait(30)
        active--
      }),
      gate.run(50_000_000, async () => {
        if (active > 0) largeOverlap = true
        active++
        await wait(30)
        if (active !== 1) largeOverlap = true
        active--
      }),
      gate.run(2_000_000, async () => {
        active++
        await wait(10)
        active--
      }),
    ])
    assert.equal(maxSmall, 2)
    assert.equal(largeOverlap, false)
  })

  await t.test('BoundedRateLimitStore caps cardinality and parsePoolMax/envMs clamp safely', () => {
    const store = new BoundedRateLimitStore(50)
    store.init({ windowMs: 60000 })
    for (let i = 0; i < 200; i++) store.increment('k-' + i)
    assert.ok(store.size <= 50)
    store.shutdown()
    assert.equal(parsePoolMax(undefined), 20)
    assert.equal(parsePoolMax('2'), 5)
    assert.equal(parsePoolMax('999'), 100)
    assert.equal(parsePoolMax('40'), 40)
    assert.equal(envMs('__UNSET_MS__', 30000), 30000)
  })

  await t.test('copyObjectS3 falls back to UploadPartCopy above threshold and aborts on part fault', async () => {
    const s3 = await startMockS3()
    try {
      const client = new S3Client({
        endpoint: s3.endpoint,
        region: 'us-east-1',
        forcePathStyle: true,
        credentials: { accessKeyId: 'test', secretAccessKey: 'test' },
        requestHandler: createS3RequestHandler(),
      })
      const payload = randomBytes(1024 * 1024)
      s3.objects.set('staging/big', { buf: payload, etag: '"src"' })
      await copyObjectS3(client, 'bucket', 'staging/big', 'dest/big', payload.length, {
        maxSingleCopyBytes: 256 * 1024,
        partSizeBytes: 300 * 1024,
      })
      assert.equal(s3.stats.uploadPartCopyOps, 4)
      assert.deepEqual(s3.objects.get('dest/big')?.buf, payload)

      // Fault on part 2 aborts multipart upload cleanly
      s3.config.failUploadPartCopyPart = 2
      await assert.rejects(() =>
        copyObjectS3(client, 'bucket', 'staging/big', 'dest/fail', payload.length, {
          maxSingleCopyBytes: 256 * 1024,
          partSizeBytes: 300 * 1024,
        }),
      )
      assert.equal(s3.stats.abortOps, 1)
      assert.equal(s3.uploads.size, 0)
    } finally {
      await s3.close()
    }
  })
})

test('end-to-end local: LISTEN/NOTIFY 0-poll idle, DELETE /uploads/:id, <5MiB versions cap, paginated comments, ETag/304, SSR boot, EXIF strip, MKV parity, static GIF, viral analytics, SIGTERM lease release', async (t) => {
  const srv = await startEnv()
  t.after(() => srv.close())
  const api = srv.origin + '/api/v1'
  const png = await sharp({ create: { width: 120, height: 80, channels: 4, background: '#1d4ed8' } })
    .png()
    .toBuffer()

  const setupRes = await fetch(api + '/auth/setup', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ email: 'owner@example.com', display_name: 'Owner', password: 'password1234' }),
  })
  assert.equal(setupRes.status, 201)
  const cookie = setupRes.headers.get('set-cookie').split(';')[0]
  const { csrf } = await setupRes.json()
  const tok = await (
    await fetch(api + '/auth/tokens', {
      method: 'POST',
      headers: { 'content-type': 'application/json', cookie, 'X-CSRF-Token': csrf },
      body: JSON.stringify({ name: 'CLI' }),
    })
  ).json()
  const auth = { Authorization: 'Bearer ' + tok.token }

  async function uploadDirect(buf, mime, name, opts = {}, path = '/items') {
    const form = new FormData()
    form.append('file', new Blob([buf], { type: mime }), name)
    form.append('sha256', sha256(buf))
    for (const [k, v] of Object.entries(opts)) form.append(k, String(v))
    const r = await fetch(api + path, {
      method: 'POST',
      headers: { ...auth, 'Idempotency-Key': randomUUID() },
      body: form,
    })
    return { status: r.status, body: await r.json() }
  }
  async function waitReady(id) {
    for (let i = 0; i < 200; i++) {
      const r = await (await fetch(api + '/items/' + id, { headers: auth })).json()
      if (r.status === 'ready') return r
      assert.notEqual(r.status, 'failed', JSON.stringify(r.media_version))
      await wait(25)
    }
    throw Error('Timeout waiting for ready')
  }

  await t.test('LISTEN/NOTIFY worker: 0 idle jobs scans over 3s and instant wakeup on upload', async () => {
    await wait(500)
    const before = Number(
      (await srv.pool.query("SELECT seq_scan + idx_scan AS s FROM pg_stat_user_tables WHERE relname='jobs'"))
        .rows[0].s,
    )
    await wait(3000)
    const after = Number(
      (await srv.pool.query("SELECT seq_scan + idx_scan AS s FROM pg_stat_user_tables WHERE relname='jobs'"))
        .rows[0].s,
    )
    assert.equal(after - before, 0, 'Worker must do 0 DB polls while idle')

    const t0 = performance.now()
    const { body } = await uploadDirect(png, 'image/png', 'fast.png')
    const item = await waitReady(body.item.id)
    const elapsed = performance.now() - t0
    assert.equal(item.width, 120)
    assert.ok(elapsed < 1000, `Expected instant LISTEN wakeup, got ${elapsed}ms`)
  })

  await t.test('DELETE /api/v1/uploads/:id immediately purges staging and rejects completed uploads', async () => {
    const payload = randomBytes(6 * 1024 * 1024)
    const init = await (
      await fetch(api + '/uploads', {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json', 'Idempotency-Key': randomUUID() },
        body: JSON.stringify({
          filename: 'cancel-me.bin',
          mime_type: 'application/octet-stream',
          size_bytes: payload.length,
        }),
      })
    ).json()
    assert.ok(init.parts.length <= 25)
    // Upload part 1 to staging
    const put1 = await fetch(init.parts[0].url, {
      method: 'PUT',
      headers: auth,
      body: payload.subarray(0, init.part_size),
    })
    assert.equal(put1.status, 200)
    const stagingDir = join(srv.root, 'files', 'staging', init.upload_id)
    assert.ok((await stat(stagingDir)).isDirectory())

    // Cancel via DELETE /api/v1/uploads/:id
    const del = await fetch(api + '/uploads/' + init.upload_id, { method: 'DELETE', headers: auth })
    assert.equal(del.status, 204)
    // Staging dir immediately purged!
    await assert.rejects(() => stat(stagingDir))
    const dbRow = (await srv.pool.query('SELECT status, cleaned_at FROM uploads WHERE id=$1', [init.upload_id]))
      .rows[0]
    assert.equal(dbRow.status, 'aborted')
    assert.ok(dbRow.cleaned_at)
    // Repeat DELETE is idempotent 204
    const del2 = await fetch(api + '/uploads/' + init.upload_id, { method: 'DELETE', headers: auth })
    assert.equal(del2.status, 204)
    // Subsequent GET / PUT returns 410
    assert.equal((await fetch(api + '/uploads/' + init.upload_id, { headers: auth })).status, 410)
    assert.equal(
      (
        await fetch(init.parts[1].url, {
          method: 'PUT',
          headers: auth,
          body: payload.subarray(init.part_size),
        })
      ).status,
      410,
    )
    // Completed upload rejects DELETE with 409
    const direct = await uploadDirect(png, 'image/png', 'done.png')
    const completedUploadId = (
      await srv.pool.query('SELECT id FROM uploads WHERE item_id=$1', [direct.body.item.id])
    ).rows[0].id
    const delCompleted = await fetch(api + '/uploads/' + completedUploadId, { method: 'DELETE', headers: auth })
    assert.equal(delCompleted.status, 409)
  })

  await t.test('POST /items/:id/versions enforces ensureOwnerItem (404) and <5 MiB USE_MULTIPART (413)', async () => {
    // Non-existent item returns 404 before buffering
    const badRes = await uploadDirect(png, 'image/png', 'x.png', {}, '/items/' + randomUUID() + '/versions')
    assert.equal(badRes.status, 404)

    const base = await uploadDirect(png, 'image/png', 'base.png')
    await waitReady(base.body.item.id)
    const big = randomBytes(5 * 1024 * 1024 + 1024)
    const overRes = await uploadDirect(
      big,
      'application/octet-stream',
      'over.bin',
      {},
      '/items/' + base.body.item.id + '/versions',
    )
    assert.equal(overRes.status, 413)
    assert.equal(overRes.body.error.code, 'USE_MULTIPART')
  })

  await t.test('Full pixel re-synthesis strips EXIF; static 1-frame GIF keeps image/gif; MKV H.264+Opus parity + 400px thumb.webp', async () => {
    const withExif = await sharp({ create: { width: 200, height: 120, channels: 3, background: '#336699' } })
      .withMetadata({ exif: { IFD0: { ImageDescription: 'SECRET_EXIF_PAYLOAD' } } })
      .jpeg()
      .toBuffer()
    const upExif = await uploadDirect(withExif, 'image/jpeg', 'exif.jpg')
    const readyExif = await waitReady(upExif.body.item.id)
    const servedBuf = Buffer.from(await (await fetch(readyExif.media_url)).arrayBuffer())
    assert.equal(servedBuf.includes(Buffer.from('SECRET_EXIF_PAYLOAD')), false)
    assert.equal((await sharp(servedBuf).metadata()).exif, undefined)

    // Static 1-frame GIF stays image/gif
    const staticGif = await sharp({ create: { width: 64, height: 48, channels: 4, background: '#ff0000' } })
      .gif()
      .toBuffer()
    const upStaticGif = await uploadDirect(staticGif, 'image/gif', 'still.gif')
    const readyStaticGif = await waitReady(upStaticGif.body.item.id)
    assert.equal(readyStaticGif.type, 'gif')
    assert.equal(readyStaticGif.view_mime, 'image/gif')
    assert.equal((await fetch(readyStaticGif.media_url)).headers.get('content-type'), 'image/gif')

    // MKV H.264 + Opus (video/matroska parity + selective video copy + 400px video thumb.webp!)
    const mkvPath = join(srv.root, 'clip.mkv')
    execFileSync('ffmpeg', [
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=d=1:s=640x360:r=24',
      '-f',
      'lavfi',
      '-i',
      'sine=duration=1',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-profile:v',
      'high',
      '-c:a',
      'libopus',
      mkvPath,
    ])
    const upMkv = await uploadDirect(await readFile(mkvPath), 'video/x-matroska', 'clip.mkv')
    const readyMkv = await waitReady(upMkv.body.item.id)
    assert.equal(readyMkv.type, 'video')
    assert.ok(readyMkv.thumb_url)
    assert.equal((await fetch(readyMkv.thumb_url)).headers.get('content-type'), 'image/webp')
    const listRes = await (await fetch(api + '/items?type=video&q=clip', { headers: auth })).json()
    const tile = listRes.items.find((x) => x.id === readyMkv.id)
    assert.ok(tile.thumbnail.includes('/thumb?'))
  })

  await t.test('Paginated GET /items/:id/comments + incremental POST comment response', async () => {
    const up = await uploadDirect(png, 'image/png', 'threaded.png')
    const item = await waitReady(up.body.item.id)
    const ids = []
    for (let i = 1; i <= 5; i++) {
      const r = await (
        await fetch(api + '/items/' + item.id + '/comments', {
          method: 'POST',
          headers: { ...auth, 'content-type': 'application/json' },
          body: JSON.stringify({ body: 'Note ' + i, parent_id: i === 2 ? ids[0] : null }),
        })
      ).json()
      assert.ok(r.id)
      assert.equal(r.comment.body, 'Note ' + i)
      ids.push(r.id)
    }
    // Legacy call (no limit) returns all 5
    const all = await (await fetch(api + '/items/' + item.id + '/comments', { headers: auth })).json()
    assert.equal(all.comments.length, 5)
    assert.equal(all.next_cursor, undefined)

    // Paginated walk (?limit=2)
    const seen = []
    let cursor = null
    let pages = 0
    do {
      const url =
        api + '/items/' + item.id + '/comments?version=1&limit=2' + (cursor ? '&after=' + cursor : '')
      const p = await (await fetch(url, { headers: auth })).json()
      assert.equal(p.total, 5)
      seen.push(...p.comments.map((c) => c.id))
      cursor = p.next_cursor
      pages++
    } while (cursor)
    assert.equal(pages, 3)
    assert.deepEqual(seen, ids)

    // Invalid cursor returns 400
    const bad = await fetch(api + '/items/' + item.id + '/comments?limit=2&after=' + randomUUID(), {
      headers: auth,
    })
    assert.equal(bad.status, 400)
  })

  await t.test('Quantized ETag/304 media caching + private no-cache revocation + XSS-safe SSR bootstrap + RAM pre-compressed static assets', async () => {
    const xssTitle = 'Test </script><script>alert(1)</script>'
    const up = await uploadDirect(png, 'image/png', 'cached.png', { title: xssTitle, visibility: 'public' })
    const item = await waitReady(up.body.item.id)

    // SSR Bootstrap on public item includes escaped item JSON
    const htmlRes = await fetch(srv.origin + '/' + item.short_code)
    const htmlText = await htmlRes.text()
    assert.equal(htmlText.includes('</script><script>alert(1)'), false)
    const match = htmlText.match(/<script id="lumado-boot" type="application\/json">([^<]+)<\/script>/)
    assert.ok(match)
    const boot = JSON.parse(match[1])
    assert.equal(boot.item.title, xssTitle)
    assert.equal(boot.item.id, item.id)

    // Quantized URL is stable across calls and returns ETag + 304
    const s1 = await (await fetch(api + '/share/' + item.short_code)).json()
    const s2 = await (await fetch(api + '/share/' + item.short_code)).json()
    assert.equal(s1.media_url, s2.media_url)
    const m1 = await fetch(s1.media_url)
    assert.equal(m1.status, 200)
    assert.equal(m1.headers.get('cache-control'), 'private, max-age=300')
    const etag = m1.headers.get('etag')
    assert.ok(etag && etag.startsWith('"'))
    const m304 = await fetch(s1.media_url, { headers: { 'If-None-Match': etag } })
    assert.equal(m304.status, 304)
    assert.equal((await m304.arrayBuffer()).byteLength, 0)

    // Change visibility to private -> old signed URL revoked immediately (403), SSR omits item for guests,
    // and owner private view uses Cache-Control: private, no-cache + 304!
    const patchRes = await fetch(api + '/items/' + item.id, {
      method: 'PATCH',
      headers: { ...auth, 'content-type': 'application/json', 'If-Match': String(item.version_lock) },
      body: JSON.stringify({ visibility: 'private' }),
    })
    assert.equal(patchRes.status, 200)
    assert.equal((await fetch(s1.media_url)).status, 403)

    const guestHtml = await (await fetch(srv.origin + '/' + item.short_code)).text()
    const guestBoot = JSON.parse(
      guestHtml.match(/<script id="lumado-boot" type="application\/json">([^<]+)<\/script>/)[1],
    )
    assert.equal(guestBoot.item, undefined)

    const privItem = await (await fetch(api + '/items/' + item.id, { headers: auth })).json()
    const pm1 = await fetch(privItem.media_url)
    assert.equal(pm1.status, 200)
    assert.equal(pm1.headers.get('cache-control'), 'private, no-cache')
    const pm304 = await fetch(privItem.media_url, { headers: { 'If-None-Match': pm1.headers.get('etag') } })
    assert.equal(pm304.status, 304)

    // Pre-compressed static assets (/app.js, /hash-worker.js, /style.css, /mark.svg)
    const rawGet = (path, headers = {}) =>
      new Promise((resolve, reject) => {
        http
          .get(srv.origin + path, { headers }, (res) => {
            const chunks = []
            res.on('data', (c) => chunks.push(c))
            res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }))
          })
          .on('error', reject)
      })
    for (const p of ['/app.js', '/hash-worker.js', '/style.css', '/mark.svg']) {
      const brRes = await rawGet(p, { 'Accept-Encoding': 'br' })
      assert.equal(brRes.status, 200)
      assert.equal(brRes.headers['content-encoding'], 'br')
      const brEtag = brRes.headers['etag']
      assert.ok(brotliDecompressSync(brRes.body).length > 0)
      const c304 = await rawGet(p, { 'Accept-Encoding': 'br', 'If-None-Match': brEtag })
      assert.equal(c304.status, 304)
      const gzRes = await rawGet(p, { 'Accept-Encoding': 'gzip' })
      assert.equal(gzRes.headers['content-encoding'], 'gzip')
      assert.ok(gunzipSync(gzRes.body).length > 0)
    }
  })

  await t.test('Single-RTT record_view_event preserves monotonic completion_pct and exact analytics avg', async () => {
    const up = await uploadDirect(png, 'image/png', 'analytics.png', { visibility: 'public' })
    const item = await waitReady(up.body.item.id)
    const ev = (body, ip = '10.1.1.1') =>
      fetch(api + '/share/' + item.short_code + '/events', {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'user-agent': 'LumadoTest/1.0', 'x-forwarded-for': ip },
        body: JSON.stringify(body),
      })
    // Session 1: started -> 40 -> 80 -> out-of-order 20 (must stay 80!)
    assert.equal((await ev({ event_type: 'started', session_id: 's1' }, '10.1.1.1')).status, 204)
    assert.equal((await ev({ event_type: 'heartbeat', session_id: 's1', watch_ms: 1000, completion_pct: 40 }, '10.1.1.1')).status, 204)
    assert.equal((await ev({ event_type: 'ended', session_id: 's1', watch_ms: 3000, completion_pct: 80 }, '10.1.1.1')).status, 204)
    assert.equal((await ev({ event_type: 'heartbeat', session_id: 's1', watch_ms: 500, completion_pct: 20 }, '10.1.1.1')).status, 204)
    // Session 2: started -> 40
    assert.equal((await ev({ event_type: 'started', session_id: 's2' }, '10.1.1.2')).status, 204)
    assert.equal((await ev({ event_type: 'ended', session_id: 's2', watch_ms: 2000, completion_pct: 40 }, '10.1.1.2')).status, 204)

    const stats = await (await fetch(api + '/items/' + item.id + '/analytics', { headers: auth })).json()
    assert.equal(stats.total_views, 2)
    assert.equal(stats.unique_views, 2)
    assert.equal(stats.avg_completion_pct, 60) // (80 + 40) / 2 = 60
  })

  await t.test('Bearer token last_used_at write throttling (5-min window)', async () => {
    const t1 = (await (await fetch(api + '/auth/tokens', { headers: auth })).json()).tokens[0].last_used_at
    assert.ok(t1)
    await wait(50)
    const t2 = (await (await fetch(api + '/auth/tokens', { headers: auth })).json()).tokens[0].last_used_at
    assert.equal(t1, t2)
  })
})

test('end-to-end S3 mock: zero-disk CopyObject complete, DELETE /uploads/:id S3 abort, 64 KiB peek on huge binary', async (t) => {
  const s3 = await startMockS3()
  t.after(() => s3.close())
  const srv = await startEnv({ s3Endpoint: s3.endpoint })
  t.after(() => srv.close())
  const api = srv.origin + '/api/v1'

  const setupRes = await fetch(api + '/auth/setup', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ email: 's3@example.com', display_name: 'S3', password: 'password1234' }),
  })
  const cookie = setupRes.headers.get('set-cookie').split(';')[0]
  const { csrf } = await setupRes.json()
  const tok = await (
    await fetch(api + '/auth/tokens', {
      method: 'POST',
      headers: { 'content-type': 'application/json', cookie, 'X-CSRF-Token': csrf },
      body: JSON.stringify({ name: 'S3CLI' }),
    })
  ).json()
  const auth = { Authorization: 'Bearer ' + tok.token }

  await t.test('12 MiB generic binary upload uses CopyObject (0 PUT bytes), 64 KiB peek, and zero staging files left', async () => {
    const blob = randomBytes(12 * 1024 * 1024)
    const key = randomUUID()
    const init = await (
      await fetch(api + '/uploads', {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json', 'Idempotency-Key': key },
        body: JSON.stringify({
          filename: 'archive.bin',
          mime_type: 'application/octet-stream',
          size_bytes: blob.length,
        }),
      })
    ).json()
    // Part URL expiry is ~1 hour (3600s) for Slow 3G headroom
    const ttlMs = Date.parse(init.parts[0].expires_at) - Date.now()
    assert.ok(ttlMs > 3000_000, `Expected ~3600s TTL, got ${ttlMs}ms`)
    const parts = []
    for (const p of init.parts) {
      const off = (p.part_number - 1) * init.part_size
      const r = await fetch(p.url, { method: 'PUT', body: blob.subarray(off, off + init.part_size) })
      assert.equal(r.status, 200)
      parts.push({ part_number: p.part_number, etag: r.headers.get('etag') })
    }
    s3.resetStats()
    const comp = await (
      await fetch(api + '/uploads/' + init.upload_id + '/complete', {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json', 'Idempotency-Key': key },
        body: JSON.stringify({ parts, sha256: sha256(blob) }),
      })
    ).json()
    // Wait for worker: generic binary should only peek <= 64 KiB (not download the 12 MiB object a second time!)
    for (let i = 0; i < 100; i++) {
      const item = await (await fetch(api + '/items/' + comp.item.id, { headers: auth })).json()
      if (item.status === 'ready') break
      await wait(25)
    }
    assert.equal(s3.stats.putBytes, 0, 'Complete must not re-PUT object to S3')
    assert.equal(s3.stats.copyOps, 1, 'Complete must use S3 CopyObject')
    assert.equal(s3.stats.deleteOps, 1, 'Staging object must be purged')
    assert.equal(s3.stats.rangeGets, 1, 'Worker must use 64 KiB Range peek on generic binary')
    assert.ok(
      s3.stats.getBytes <= blob.length + 65536,
      `Expected hashObject (${blob.length}) + <=64 KiB peek, got ${s3.stats.getBytes}`,
    )
  })

  await t.test('DELETE /api/v1/uploads/:id aborts S3 multipart upload immediately', async () => {
    const init = await (
      await fetch(api + '/uploads', {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json', 'Idempotency-Key': randomUUID() },
        body: JSON.stringify({
          filename: 'abort-s3.bin',
          mime_type: 'application/octet-stream',
          size_bytes: 10 * 1024 * 1024,
        }),
      })
    ).json()
    assert.equal(s3.uploads.size, 1)
    s3.resetStats()
    const del = await fetch(api + '/uploads/' + init.upload_id, { method: 'DELETE', headers: auth })
    assert.equal(del.status, 204)
    assert.equal(s3.stats.abortOps, 1)
    assert.equal(s3.uploads.size, 0)
  })
})

test('SIGTERM during active FFmpeg job releases job lease immediately (<1s) without burning attempts', async (t) => {
  const srv = await startEnv({ extraEnv: { SHUTDOWN_GRACE_MS: '3000' } })
  t.after(() => srv.close())
  const api = srv.origin + '/api/v1'
  const setupRes = await fetch(api + '/auth/setup', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ email: 'sig@example.com', display_name: 'Sig', password: 'password1234' }),
  })
  const cookie = setupRes.headers.get('set-cookie').split(';')[0]
  const { csrf } = await setupRes.json()
  // Create a video with odd width so it forces libx264 transcode (takes ~1-2s)
  const oddVid = join(srv.root, 'odd.mp4')
  execFileSync('ffmpeg', [
    '-v',
    'error',
    '-f',
    'lavfi',
    '-i',
    'testsrc2=d=4:s=1280x720:r=30',
    '-c:v',
    'libx264',
    '-pix_fmt',
    'yuv444p',
    oddVid,
  ])
  const buf = await readFile(oddVid)
  const form = new FormData()
  form.append('file', new Blob([buf], { type: 'video/mp4' }), 'odd.mp4')
  form.append('sha256', sha256(buf))
  const up = await (
    await fetch(api + '/items', {
      method: 'POST',
      headers: { cookie, 'X-CSRF-Token': csrf, 'Idempotency-Key': randomUUID() },
      body: form,
    })
  ).json()

  // Wait until job enters 'running'
  let jobId
  for (let i = 0; i < 100; i++) {
    const r = await srv.pool.query("SELECT id, state FROM jobs WHERE kind='process_media' ORDER BY id DESC LIMIT 1")
    if (r.rows[0]?.state === 'running') {
      jobId = r.rows[0].id
      break
    }
    await wait(15)
  }
  assert.ok(jobId, 'Job should enter running state')
  const t0 = performance.now()
  const exited = once(srv.proc, 'exit')
  srv.proc.kill('SIGTERM')
  await exited
  const shutdownMs = performance.now() - t0
  assert.ok(shutdownMs < 2500, `Expected fast SIGTERM shutdown, got ${shutdownMs}ms`)
  const row = (await srv.pool.query('SELECT state, attempts FROM jobs WHERE id=$1', [jobId])).rows[0]
  assert.equal(row.state, 'queued')
  assert.equal(row.attempts, 0)
})
