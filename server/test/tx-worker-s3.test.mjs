import { test } from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import net from 'node:net'
import { spawn, execFileSync } from 'node:child_process'
import { createHash, randomBytes, randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { mkdir, mkdtemp, readdir, readFile, rm, stat } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import sharp from 'sharp'
import { S3Client, GetObjectCommand } from '@aws-sdk/client-s3'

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

/** Local in-memory S3 mock supporting multipart, CopyObject, Range GET, fault injection, and RTT delay. */
async function startMockS3(opts = {}) {
  const objects = new Map()
  const uploads = new Map()
  const config = {
    rttMs: opts.rttMs ?? 0,
    failDeleteKeys: new Set(opts.failDeleteKeys || []),
    failCopyDestSubstring: opts.failCopyDestSubstring ?? null,
    failUploadPartCopyPart: opts.failUploadPartCopyPart ?? null,
  }
  const stats = {
    getBytes: 0,
    putBytes: 0,
    copyOps: 0,
    uploadPartCopyOps: 0,
    listPartsOps: 0,
    completeOps: 0,
    abortOps: 0,
    deleteOps: 0,
    createOps: 0,
  }
  function resetStats() {
    for (const k of Object.keys(stats)) stats[k] = 0
  }

  async function readAll(req) {
    const chunks = []
    for await (const c of req) chunks.push(c)
    return Buffer.concat(chunks)
  }

  const server = http.createServer(async (req, res) => {
    try {
      if (config.rttMs > 0) await wait(config.rttMs)
      const url = new URL(req.url, 'http://127.0.0.1')
      const segs = url.pathname.slice(1).split('/')
      const bucket = decodeURIComponent(segs[0] || '')
      const key = segs.slice(1).map(decodeURIComponent).join('/')
      const uploadId = url.searchParams.get('uploadId')
      const partNumber = url.searchParams.get('partNumber')

      if (req.method === 'POST' && url.searchParams.has('uploads')) {
        stats.createOps++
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
          res.end('<Error><Code>NoSuchUpload</Code><Message>No such upload</Message></Error>')
          return
        }
        if (req.headers['x-amz-copy-source']) {
          stats.uploadPartCopyOps++
          const partNum = Number(partNumber)
          if (config.failUploadPartCopyPart === partNum) {
            res.writeHead(500, { 'content-type': 'application/xml' })
            res.end('<Error><Code>InternalError</Code><Message>Injected part copy fault</Message></Error>')
            return
          }
          const rawSource = String(req.headers['x-amz-copy-source']).replace(/^\/+/, '')
          const slash = rawSource.indexOf('/')
          const srcKey = rawSource
            .slice(slash + 1)
            .split('/')
            .map(decodeURIComponent)
            .join('/')
          const src = objects.get(srcKey)
          if (!src) {
            res.writeHead(404, { 'content-type': 'application/xml' })
            res.end('<Error><Code>NoSuchKey</Code><Message>No such key</Message></Error>')
            return
          }
          let slice = src.buf
          const rangeHdr = req.headers['x-amz-copy-source-range']
          if (typeof rangeHdr === 'string') {
            const match = rangeHdr.match(/^bytes=(\d+)-(\d+)$/)
            if (!match) {
              res.writeHead(400, { 'content-type': 'application/xml' })
              res.end('<Error><Code>InvalidArgument</Code><Message>Invalid CopySourceRange</Message></Error>')
              return
            }
            const start = Number(match[1])
            const end = Number(match[2])
            if (start > end || end >= src.buf.length) {
              res.writeHead(416, { 'content-type': 'application/xml' })
              res.end('<Error><Code>InvalidRange</Code><Message>Range out of bounds</Message></Error>')
              return
            }
            slice = src.buf.subarray(start, end + 1)
          }
          const etag = '"' + createHash('md5').update(slice).digest('hex') + '"'
          up.parts.set(partNum, { buf: Buffer.from(slice), etag })
          res.writeHead(200, { 'content-type': 'application/xml' })
          res.end(
            `<?xml version="1.0" encoding="UTF-8"?><CopyPartResult><ETag>${xmlEscape(etag)}</ETag><LastModified>${new Date().toISOString()}</LastModified></CopyPartResult>`,
          )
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
        stats.listPartsOps++
        const up = uploads.get(uploadId)
        if (!up) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchUpload</Code><Message>No such upload</Message></Error>')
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
          `<?xml version="1.0" encoding="UTF-8"?><ListPartsResult><Bucket>${xmlEscape(bucket)}</Bucket><Key>${xmlEscape(key)}</Key><UploadId>${xmlEscape(uploadId)}</UploadId>${xmlParts}</ListPartsResult>`,
        )
        return
      }

      if (req.method === 'POST' && uploadId) {
        stats.completeOps++
        const up = uploads.get(uploadId)
        if (!up) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchUpload</Code><Message>No such upload</Message></Error>')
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
          `<?xml version="1.0" encoding="UTF-8"?><CompleteMultipartUploadResult><Bucket>${xmlEscape(bucket)}</Bucket><Key>${xmlEscape(key)}</Key><ETag>${xmlEscape(etag)}</ETag></CompleteMultipartUploadResult>`,
        )
        return
      }

      if (req.method === 'DELETE' && uploadId) {
        stats.abortOps++
        if (!uploads.has(uploadId)) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchUpload</Code><Message>No such upload</Message></Error>')
          return
        }
        uploads.delete(uploadId)
        res.writeHead(204)
        res.end()
        return
      }

      if (req.method === 'PUT' && req.headers['x-amz-copy-source']) {
        stats.copyOps++
        if (config.failCopyDestSubstring && key.includes(config.failCopyDestSubstring)) {
          res.writeHead(500, { 'content-type': 'application/xml' })
          res.end('<Error><Code>InternalError</Code><Message>Injected copy fault</Message></Error>')
          return
        }
        const rawSource = String(req.headers['x-amz-copy-source']).replace(/^\/+/, '')
        const slash = rawSource.indexOf('/')
        const srcKey = rawSource
          .slice(slash + 1)
          .split('/')
          .map(decodeURIComponent)
          .join('/')
        const src = objects.get(srcKey)
        if (!src) {
          res.writeHead(404, { 'content-type': 'application/xml' })
          res.end('<Error><Code>NoSuchKey</Code><Message>No such key</Message></Error>')
          return
        }
        objects.set(key, { buf: src.buf, etag: src.etag })
        res.writeHead(200, { 'content-type': 'application/xml' })
        res.end(
          `<?xml version="1.0" encoding="UTF-8"?><CopyObjectResult><ETag>${xmlEscape(src.etag)}</ETag><LastModified>${new Date().toISOString()}</LastModified></CopyObjectResult>`,
        )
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
          res.end('<Error><Code>NoSuchKey</Code><Message>No such key</Message></Error>')
          return
        }
        const rangeHdr = req.headers.range
        if (rangeHdr && /^bytes=\d+-\d*$/.test(rangeHdr)) {
          const [, s, e] = rangeHdr.match(/^bytes=(\d+)-(\d*)$/)
          const start = Number(s)
          const end = e ? Math.min(Number(e), obj.buf.length - 1) : obj.buf.length - 1
          const slice = obj.buf.subarray(start, end + 1)
          stats.getBytes += slice.length
          res.writeHead(206, {
            'Content-Length': String(slice.length),
            'Content-Range': `bytes ${start}-${end}/${obj.buf.length}`,
            ETag: obj.etag,
          })
          res.end(slice)
          return
        }
        stats.getBytes += obj.buf.length
        res.writeHead(200, { 'Content-Length': String(obj.buf.length), ETag: obj.etag })
        res.end(obj.buf)
        return
      }

      if (req.method === 'DELETE') {
        stats.deleteOps++
        if (config.failDeleteKeys.has(key)) {
          res.writeHead(500, { 'content-type': 'application/xml' })
          res.end('<Error><Code>InternalError</Code><Message>Injected fault</Message></Error>')
          return
        }
        objects.delete(key)
        res.writeHead(204)
        res.end()
        return
      }

      res.writeHead(405)
      res.end()
    } catch (err) {
      if (!res.headersSent) res.writeHead(500)
      res.end(String(err))
    }
  })

  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const port = server.address().port
  return {
    origin: `http://127.0.0.1:${port}`,
    objects,
    uploads,
    config,
    stats,
    resetStats,
    seedMultipart(key, uploadId) {
      uploads.set(uploadId, { key, parts: new Map() })
    },
    seedObject(key, buf) {
      objects.set(key, { buf, etag: '"' + createHash('md5').update(buf).digest('hex') + '"' })
    },
    async close() {
      await new Promise((r) => server.close(r))
    },
  }
}

async function launchServer({ s3 = null, extraEnv = {} } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'lumado-txtest-'))
  const pgPort = await freePort()
  const webPort = await freePort()
  const password = randomBytes(16).toString('hex')
  const pgServer = new EmbeddedPostgres({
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
  await pgServer.initialise()
  await pgServer.start()

  const dbUrl = `postgres://postgres:${password}@127.0.0.1:${pgPort}/postgres`
  const origin = `http://127.0.0.1:${webPort}`
  const tmpDir = join(root, 'tmp')
  const filesDir = join(root, 'files')
  const env = {
    PATH: process.env.PATH,
    LANG: 'en_US.UTF-8',
    HOME: root,
    APP_ORIGIN: origin,
    CONTENT_ORIGIN: `http://localhost:${webPort}`,
    PORT: String(webPort),
    APP_SECRET: randomBytes(32).toString('hex'),
    LUMADO_TMP: tmpDir,
    LOCAL_STORAGE_PATH: filesDir,
    DATABASE_URL: dbUrl,
    ...extraEnv,
  }
  if (s3) {
    Object.assign(env, {
      STORAGE_DRIVER: 's3',
      S3_ENDPOINT: s3.origin,
      S3_ACCESS_KEY_ID: 'testkey',
      S3_SECRET_ACCESS_KEY: 'testsecret',
      S3_BUCKET: 'test-bucket',
      S3_REGION: 'us-east-1',
    })
  }

  const proc = spawn(process.execPath, ['dist/index.js'], { env, stdio: ['ignore', 'pipe', 'pipe'] })
  let stderr = ''
  proc.stderr.on('data', (d) => (stderr += d.toString()))

  for (let i = 0; i < 150; i++) {
    if (proc.exitCode !== null) throw Error('Server exited early: ' + stderr)
    if (
      await fetch(origin + '/health').then(
        (r) => r.ok,
        () => false,
      )
    )
      break
    await wait(50)
  }

  const db = new pg.Client({ connectionString: dbUrl })
  await db.connect()

  const setupRes = await fetch(origin + '/api/v1/auth/setup', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      email: 'test@example.com',
      display_name: 'Tester',
      password: 'test-password-1234',
    }),
  })
  const setupData = await setupRes.json()
  const cookie = setupRes.headers.get('set-cookie').split(';')[0]
  const tokRes = await fetch(origin + '/api/v1/auth/tokens', {
    method: 'POST',
    headers: { 'content-type': 'application/json', cookie, 'X-CSRF-Token': setupData.csrf },
    body: JSON.stringify({ name: 'test' }),
  })
  const tokData = await tokRes.json()
  const auth = { Authorization: 'Bearer ' + tokData.token }
  const ownerId = (await db.query('select id from users limit 1')).rows[0].id

  async function api(path, { method = 'GET', body, headers = auth, expectStatus } = {}) {
    const encoded = !!body && !(body instanceof FormData)
    const res = await fetch(origin + '/api/v1' + path, {
      method,
      headers: { ...headers, ...(encoded ? { 'content-type': 'application/json' } : {}) },
      body: encoded ? JSON.stringify(body) : body,
    })
    const text = await res.text()
    const data = text ? JSON.parse(text) : {}
    if (expectStatus !== undefined) assert.equal(res.status, expectStatus, `${method} ${path}: ${text}`)
    else assert.ok(res.ok, `${method} ${path} -> ${res.status}: ${text}`)
    return { status: res.status, data }
  }

  async function shutdown() {
    let exitCode = proc.exitCode
    if (exitCode === null && !proc.signalCode) {
      const done = once(proc, 'exit')
      proc.kill('SIGTERM')
      const res = await Promise.race([done, wait(5000).then(() => ['TIMEOUT'])])
      exitCode = res[0]
      if (exitCode === 'TIMEOUT') proc.kill('SIGKILL')
    }
    return { exitCode, stderr }
  }

  async function close() {
    try {
      await db.end()
    } catch {}
    await shutdown()
    await pgServer.stop()
    await rm(root, { recursive: true, force: true })
  }

  return { origin, root, tmpDir, filesDir, db, env, auth, ownerId, pid: proc.pid, api, shutdown, close }
}

const samplePng = await sharp({
  create: { width: 120, height: 80, channels: 4, background: { r: 20, g: 160, b: 90, alpha: 1 } },
})
  .png()
  .toBuffer()

test('S3 CopyObject zero-disk /complete, batch-100 describe, SHA-256 mismatch, and concurrent /complete idempotency', async (t) => {
  const s3 = await startMockS3()
  t.after(() => s3.close())
  const env = await launchServer({ s3, extraEnv: { ROLE: 'web' } })
  t.after(() => env.close())

  // 1. Verify describe() returns up to 100 parts in a single call (not 10!)
  const bigInit = (
    await env.api('/uploads', {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 'batch-100-check' },
      body: { filename: 'huge.bin', mime_type: 'application/octet-stream', size_bytes: 500 * 1024 * 1024 },
    })
  ).data
  assert.equal(bigInit.total_parts, 100)
  assert.equal(bigInit.parts.length, 100, 'describe() should return 100 parts per batch')
  // Brand-new POST /uploads should skip redundant S3 ListParts!
  assert.equal(s3.stats.listPartsOps, 0)

  // 2. Real multipart upload (12 MB = 3 parts) -> SHA-256 mismatch -> concurrent duplicate /complete race!
  const payload = randomBytes(12 * 1024 * 1024)
  const expectedSha = sha256(payload)
  const init = (
    await env.api('/uploads', {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 's3-copy-test' },
      body: {
        filename: 'archive.bin',
        mime_type: 'application/octet-stream',
        size_bytes: payload.length,
        visibility: 'password',
        password: 'super-secret-password',
      },
    })
  ).data
  assert.equal(init.parts.length, 3)

  const parts = []
  for (const p of init.parts) {
    const off = (p.part_number - 1) * init.part_size
    const r = await fetch(p.url, { method: 'PUT', body: payload.subarray(off, off + init.part_size) })
    assert.equal(r.status, 200)
    parts.push({ part_number: p.part_number, etag: r.headers.get('etag') })
  }

  // GET /uploads/:id works read-only without FOR UPDATE
  const statusRes = (await env.api(`/uploads/${init.upload_id}`)).data
  assert.deepEqual(statusRes.completed_parts, [1, 2, 3])

  // Bad condition: SHA-256 mismatch must NOT copy to final key, NOT create item/job, NOT write local temp files!
  s3.resetStats()
  const tmpBefore = await readdir(env.tmpDir)
  await env.api(`/uploads/${init.upload_id}/complete`, {
    method: 'POST',
    headers: { ...env.auth, 'Idempotency-Key': 's3-copy-complete' },
    body: { parts, sha256: '0'.repeat(64) },
    expectStatus: 422,
  })
  assert.equal(s3.stats.copyOps, 0, 'SHA-256 mismatch must not trigger CopyObject')
  assert.equal(s3.stats.putBytes, 0, 'S3 complete must never PUT bytes back')
  assert.deepEqual(await readdir(env.tmpDir), tmpBefore, 'S3 complete must write 0 local temp files')
  assert.equal((await env.db.query('select count(*)::int as n from items')).rows[0].n, 0)

  // Bad condition: 5 concurrent duplicate /complete requests race -> all succeed idempotently with same item!
  s3.resetStats()
  const results = await Promise.all(
    Array.from({ length: 5 }, () =>
      env.api(`/uploads/${init.upload_id}/complete`, {
        method: 'POST',
        headers: { ...env.auth, 'Idempotency-Key': 's3-copy-complete' },
        body: { parts, sha256: expectedSha },
      }),
    ),
  )
  const statuses = results.map((r) => r.status).sort()
  assert.deepEqual(statuses, [200, 200, 200, 200, 201])
  const itemIds = new Set(results.map((r) => r.data.item.id))
  assert.equal(itemIds.size, 1, 'All concurrent /complete calls must return the same item.id')
  assert.equal(s3.stats.copyOps, 1, 'Server-side CopyObject must execute exactly once')
  assert.equal(s3.stats.putBytes, 0, 'S3 complete must transfer 0 PUT bytes')
  assert.deepEqual(await readdir(env.tmpDir), tmpBefore, 'S3 complete must leave 0 temp files')

  // Verify staging object was purged and final object in S3 has exact bytes!
  const mv = (await env.db.query('select * from media_versions where item_id=$1', [results[0].data.item.id]))
    .rows[0]
  assert.equal(mv.sha256, expectedSha)
  assert.ok(s3.objects.has(mv.storage_key), 'Final S3 object must exist at storage_key')
  assert.equal(sha256(s3.objects.get(mv.storage_key).buf), expectedSha)
  assert.equal(s3.objects.has('staging/' + init.upload_id), false, 'Staging object must be purged')

  // Verify new version upload on existing item in S3 mode also works cleanly
  const v2Payload = randomBytes(6 * 1024 * 1024)
  const v2Init = (
    await env.api('/uploads', {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 's3-v2' },
      body: {
        filename: 'archive-v2.bin',
        mime_type: 'application/octet-stream',
        size_bytes: v2Payload.length,
        item_id: results[0].data.item.id,
      },
    })
  ).data
  const v2Parts = []
  for (const p of v2Init.parts) {
    const off = (p.part_number - 1) * v2Init.part_size
    const r = await fetch(p.url, { method: 'PUT', body: v2Payload.subarray(off, off + v2Init.part_size) })
    assert.equal(r.status, 200)
    v2Parts.push({ part_number: p.part_number, etag: r.headers.get('etag') })
  }
  s3.resetStats()
  const v2Done = (
    await env.api(`/uploads/${v2Init.upload_id}/complete`, {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 's3-v2-c' },
      body: { parts: v2Parts, sha256: sha256(v2Payload) },
    })
  ).data
  assert.equal(v2Done.item.version_no, 2)
  assert.equal(s3.stats.copyOps, 1)
  assert.equal(s3.stats.putBytes, 0)
})

test('Local parallel parts, mid-stream dropped upload, part conflict, and concurrent /complete idempotency', async (t) => {
  const env = await launchServer({ s3: null, extraEnv: { ROLE: 'web' } })
  t.after(() => env.close())

  const partSize = 5 * 1024 * 1024
  const partBufs = [randomBytes(partSize), randomBytes(partSize), randomBytes(1024 * 1024)]
  const fullBuf = Buffer.concat(partBufs)
  const fullSha = sha256(fullBuf)

  const init = (
    await env.api('/uploads', {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 'local-par' },
      body: { filename: 'bundle.bin', mime_type: 'application/octet-stream', size_bytes: fullBuf.length },
    })
  ).data

  // Bad condition: mid-stream dropped socket on part 2!
  const url2 = new URL(init.parts[1].url)
  await new Promise((resolve) => {
    const req = http.request(
      {
        hostname: url2.hostname,
        port: url2.port,
        path: url2.pathname,
        method: 'PUT',
        headers: { ...env.auth, 'content-length': String(partSize) },
      },
      () => resolve(),
    )
    req.on('error', () => resolve())
    req.write(partBufs[1].subarray(0, 64 * 1024))
    setTimeout(() => {
      req.destroy()
      resolve()
    }, 30)
  })
  await wait(80)
  assert.equal(
    (await env.db.query('select count(*)::int as n from upload_parts where upload_id=$1', [init.upload_id]))
      .rows[0].n,
    0,
    'Dropped part upload must not insert into upload_parts',
  )

  // Bad condition: truncated body returns 422 PART_SIZE
  const truncRes = await fetch(init.parts[1].url, {
    method: 'PUT',
    headers: env.auth,
    body: partBufs[1].subarray(0, 1024),
  })
  assert.equal(truncRes.status, 422)

  // Upload all 3 parts in parallel
  const putResults = await Promise.all(
    init.parts.map(async (p, idx) => {
      const r = await fetch(p.url, { method: 'PUT', headers: env.auth, body: partBufs[idx] })
      assert.equal(r.status, 200)
      return { part_number: p.part_number, etag: r.headers.get('etag') }
    }),
  )

  // Bad condition: re-uploading part 2 with DIFFERENT bytes must return 409 PART_CONFLICT and NOT clobber disk!
  const conflictRes = await fetch(init.parts[1].url, {
    method: 'PUT',
    headers: env.auth,
    body: Buffer.alloc(partSize, 0xaa),
  })
  assert.equal(conflictRes.status, 409)

  // Bad condition: 4 concurrent duplicate /complete calls -> all succeed idempotently!
  const completes = await Promise.all(
    Array.from({ length: 4 }, () =>
      env.api(`/uploads/${init.upload_id}/complete`, {
        method: 'POST',
        headers: { ...env.auth, 'Idempotency-Key': 'local-par-c' },
        body: { parts: putResults, sha256: fullSha },
      }),
    ),
  )
  assert.deepEqual(completes.map((r) => r.status).sort(), [200, 200, 200, 201])
  const itemId = completes[0].data.item.id
  assert.ok(completes.every((r) => r.data.item.id === itemId))

  // Verify final file on disk matches exact SHA-256 (proves 409 conflict didn't clobber part 2!)
  const mv = (await env.db.query('select storage_key, sha256 from media_versions where item_id=$1', [itemId]))
    .rows[0]
  assert.equal(mv.sha256, fullSha)
  const storedBytes = await readFile(join(env.filesDir, mv.storage_key))
  assert.equal(sha256(storedBytes), fullSha)
})

test('Parallel cleanup_uploads outside tx handles 50 expired S3 uploads + partial S3 failure cleanly', async (t) => {
  const s3 = await startMockS3({ rttMs: 30 })
  t.after(() => s3.close())
  const env = await launchServer({ s3, extraEnv: { ROLE: 'all' } })
  t.after(() => env.close())

  // Pause cleanup_uploads while seeding
  await env.db.query("update jobs set run_after = now() + interval '1 hour' where kind = 'cleanup_uploads'")
  await wait(450)

  const failId = randomUUID()
  const failKey = 'staging/' + failId
  s3.config.failDeleteKeys.add(failKey)
  s3.seedMultipart(failKey, randomUUID())
  s3.seedObject(failKey, Buffer.from('stuck'))
  await env.db.query(
    `insert into uploads(id,owner_id,idempotency_key,storage_driver,options,s3_upload_id,storage_key,filename,declared_mime,size_bytes,part_size,status,expires_at)
     values($1,$2,'fail-one','s3','{}'::jsonb,$3,$4,'stuck.bin','application/octet-stream',5,5242880,'initiated',now()-interval '2 hours')`,
    [failId, env.ownerId, randomUUID(), failKey],
  )

  for (let i = 0; i < 50; i++) {
    const id = randomUUID()
    const key = 'staging/' + id
    const sid = randomUUID()
    s3.seedMultipart(key, sid)
    s3.seedObject(key, Buffer.from('expired'))
    await env.db.query(
      `insert into uploads(id,owner_id,idempotency_key,storage_driver,options,s3_upload_id,storage_key,filename,declared_mime,size_bytes,part_size,status,expires_at)
       values($1,$2,$3,'s3','{}'::jsonb,$4,$5,'old.bin','application/octet-stream',7,5242880,'initiated',now()-interval '1 hour')`,
      [id, env.ownerId, 'exp-' + i, sid, key],
    )
  }

  // Also seed an expired session
  await env.db.query(
    "insert into sessions(token_hash, user_id, expires_at) values('expired-sess', $1, now() - interval '1 hour')",
    [env.ownerId],
  )

  const t0 = performance.now()
  await env.db.query("update jobs set run_after = now() - interval '1 second' where kind = 'cleanup_uploads'")

  // Wait for the 50 valid expired uploads to be cleaned
  for (let i = 0; i < 100; i++) {
    const n = (await env.db.query('select count(*)::int as n from uploads where cleaned_at is not null'))
      .rows[0].n
    if (n >= 50) break
    await wait(30)
  }
  const elapsedMs = performance.now() - t0

  // 50 sequential uploads at 2 RTT * 30ms would take >= 3000ms; parallel concurrency-16 should be well under 1500ms!
  assert.ok(elapsedMs < 1500, `Expected parallel cleanup < 1500ms, took ${Math.round(elapsedMs)}ms`)

  const cleanedCount = (
    await env.db.query(
      "select count(*)::int as n from uploads where cleaned_at is not null and status='expired'",
    )
  ).rows[0].n
  assert.equal(cleanedCount, 50)

  // The failing upload must NOT have been marked cleaned (partial failure isolation!)
  const failRow = (await env.db.query('select cleaned_at, status from uploads where id=$1', [failId])).rows[0]
  assert.equal(failRow.cleaned_at, null)
  assert.equal(failRow.status, 'initiated')

  // Expired session must be deleted
  assert.equal(
    (await env.db.query("select count(*)::int as n from sessions where token_hash='expired-sess'")).rows[0].n,
    0,
  )
})

test('Lease-based worker: stale running lease recovery, zero idle-in-tx during FFmpeg, multi-lane non-blocking, and graceful shutdown', async (t) => {
  const env = await launchServer({
    s3: null,
    extraEnv: {
      ROLE: 'all',
      WORKER_LEASE_MS: '60000', // 60s lease for test
      WORKER_HEARTBEAT_MS: '500',
    },
  })
  t.after(() => env.close())

  // 1. Stale crashed 'running' lease recovery (attempts=1, updated_at 2 minutes ago)
  async function uploadDirect(buf, mime, name, key) {
    const form = new FormData()
    form.append('file', new Blob([buf], { type: mime }), name)
    form.append('sha256', sha256(buf))
    return (
      await env.api('/items', {
        method: 'POST',
        headers: { ...env.auth, 'Idempotency-Key': key },
        body: form,
      })
    ).data.item
  }

  // Create an item, pause its job as a simulated crashed 'running' lease, verify worker reclaims & finishes it!
  const itemA = await uploadDirect(samplePng, 'image/png', 'recover.png', 'stale-recover')
  // Wait for initial processing, then create a second version and manually simulate a crashed 'running' lease on its job
  for (let i = 0; i < 60; i++) {
    const r = (await env.api(`/items/${itemA.id}`)).data
    if (r.status === 'ready') break
    await wait(50)
  }

  // Seed a fresh media_version + stale running job (simulating crashed worker!)
  const staleItemId = randomUUID()
  const staleMediaId = randomUUID()
  const staleKey = `${env.ownerId}/2027/01/${staleItemId}/v1/original.png`
  const staleFullPath = join(env.filesDir, staleKey)
  await (
    await import('node:fs/promises')
  ).mkdir(join(env.filesDir, `${env.ownerId}/2027/01/${staleItemId}/v1`), {
    recursive: true,
  })
  await (await import('node:fs/promises')).writeFile(staleFullPath, samplePng)
  await env.db.query(
    `insert into items(id,owner_id,short_code,type,title,status,visibility)
     values($1,$2,'STALE12345','image','Recovered','processing','public')`,
    [staleItemId, env.ownerId],
  )
  await env.db.query(
    `insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state)
     values($1,$2,1,$3,'image/png',$4,$5,'processing')`,
    [staleMediaId, staleItemId, staleKey, samplePng.length, sha256(samplePng)],
  )
  await env.db.query(
    `insert into jobs(kind,payload,state,attempts,max_attempts,updated_at)
     values('process_media',$1,'running',1,5,now() - interval '5 minutes')`,
    [{ mediaId: staleMediaId }],
  )

  // Also seed an exhausted stale running job (attempts = 5 = max_attempts) -> must fail cleanly without re-running!
  const deadItemId = randomUUID()
  const deadMediaId = randomUUID()
  await env.db.query(
    `insert into items(id,owner_id,short_code,type,title,status,visibility)
     values($1,$2,'DEAD123456','image','Exhausted','processing','public')`,
    [deadItemId, env.ownerId],
  )
  await env.db.query(
    `insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state)
     values($1,$2,1,'missing/original.png','image/png',10,'0','processing')`,
    [deadMediaId, deadItemId],
  )
  await env.db.query(
    `insert into jobs(kind,payload,state,attempts,max_attempts,updated_at)
     values('process_media',$1,'running',5,5,now() - interval '5 minutes')`,
    [{ mediaId: deadMediaId }],
  )

  for (let i = 0; i < 80; i++) {
    const [a, b] = await Promise.all([
      env.db.query('select status from items where id=$1', [staleItemId]),
      env.db.query('select status from items where id=$1', [deadItemId]),
    ])
    if (a.rows[0].status === 'ready' && b.rows[0].status === 'failed') break
    await wait(50)
  }

  assert.equal(
    (await env.db.query('select status from items where id=$1', [staleItemId])).rows[0].status,
    'ready',
  )
  const staleJob = (
    await env.db.query("select state, attempts from jobs where payload->>'mediaId'=$1", [staleMediaId])
  ).rows[0]
  assert.equal(staleJob.state, 'done')
  assert.equal(staleJob.attempts, 2)

  assert.equal(
    (await env.db.query('select status from items where id=$1', [deadItemId])).rows[0].status,
    'failed',
  )
  const deadJob = (
    await env.db.query("select state, last_error from jobs where payload->>'mediaId'=$1", [deadMediaId])
  ).rows[0]
  assert.equal(deadJob.state, 'failed')
  assert.equal(deadJob.last_error, 'WORKER_TIMEOUT')

  // 2. Multi-lane non-blocking + 0 'idle in transaction' during FFmpeg!
  const webmPath = join(env.root, 'hol.webm')
  execFileSync('ffmpeg', [
    '-v',
    'error',
    '-f',
    'lavfi',
    '-i',
    'testsrc2=d=8:s=1280x720:r=24',
    '-c:v',
    'libvpx',
    '-b:v',
    '1M',
    '-deadline',
    'realtime',
    '-cpu-used',
    '8',
    webmPath,
  ])
  const webmBuf = await readFile(webmPath)
  const vidItem = await uploadDirect(webmBuf, 'video/webm', 'hol.webm', 'hol-vid')
  await wait(120)
  const pngItems = await Promise.all(
    Array.from({ length: 6 }, (_, i) => uploadDirect(samplePng, 'image/png', `p-${i}.png`, `hol-p-${i}`)),
  )

  let longIdleInTxSeen = 0
  let ffmpegOnlyIdleInTxSeen = 0
  let ffmpegOnlySamples = 0
  let pngsDoneBeforeVideo = false
  for (let i = 0; i < 200; i++) {
    const act = await env.db.query(
      `select
         count(*) filter (where state = 'idle in transaction')::int as any_idle,
         count(*) filter (where state = 'idle in transaction' and now() - xact_start > interval '50 milliseconds')::int as long_idle
       from pg_stat_activity
       where datname = current_database() and pid <> pg_backend_pid()`,
    )
    longIdleInTxSeen += act.rows[0].long_idle
    const rows = (
      await env.db.query('select id, status from items where id = any($1::uuid[])', [
        [vidItem.id, ...pngItems.map((x) => x.id)],
      ])
    ).rows
    const vidStatus = rows.find((r) => r.id === vidItem.id).status
    const readyPngs = rows.filter((r) => r.id !== vidItem.id && r.status === 'ready').length
    if (readyPngs === 6 && vidStatus !== 'ready') {
      pngsDoneBeforeVideo = true
      ffmpegOnlySamples++
      ffmpegOnlyIdleInTxSeen += act.rows[0].any_idle
    }
    if (readyPngs === 6 && vidStatus === 'ready') break
    await wait(30)
  }
  assert.equal(longIdleInTxSeen, 0, 'Worker must hold 0 idle-in-transaction PG sessions >50ms')
  assert.ok(ffmpegOnlySamples > 0, 'Expected at least 1 sample while FFmpeg ran after PNGs finished')
  assert.equal(ffmpegOnlyIdleInTxSeen, 0, 'Worker must hold 0 idle-in-transaction PG sessions during FFmpeg')
  assert.equal(
    pngsDoneBeforeVideo,
    true,
    'Fast image lanes must finish all 6 PNGs while video is still transcoding',
  )

  // 3. Graceful worker shutdown on SIGTERM (exit code 0, zero Pool-ended errors!)
  const { exitCode, stderr } = await env.shutdown()
  assert.equal(exitCode, 0, 'Server must exit cleanly with code 0 on SIGTERM; stderr: ' + stderr)
  assert.doesNotMatch(stderr, /Cannot use a pool after calling end|UnhandledPromiseRejection/i)
})

test('S3 copyObjectS3 > threshold uses UploadPartCopy with exact SHA-256 and aborts cleanly on error', async (t) => {
  const s3 = await startMockS3()
  t.after(() => s3.close())

  // Populate harmless local defaults if unset so importing compiled storage.js does not connect to any DB.
  process.env.APP_ORIGIN ||= 'http://127.0.0.1:49999'
  process.env.CONTENT_ORIGIN ||= 'http://localhost:49999'
  process.env.APP_SECRET ||= '0'.repeat(64)
  process.env.DATABASE_URL ||= 'postgres://postgres:unused@127.0.0.1:1/postgres'
  const { copyObjectS3, DEFAULT_MAX_SINGLE_COPY_BYTES } = await import('../dist/storage.js')

  assert.equal(DEFAULT_MAX_SINGLE_COPY_BYTES, 5 * 1024 * 1024 * 1024 - 1)

  const client = new S3Client({
    endpoint: s3.origin,
    region: 'us-east-1',
    forcePathStyle: true,
    maxAttempts: 1,
    credentials: { accessKeyId: 'testkey', secretAccessKey: 'testsecret' },
    requestChecksumCalculation: 'WHEN_REQUIRED',
  })

  // 1. Payload <= threshold uses single CopyObjectCommand
  const smallBuf = randomBytes(48 * 1024)
  s3.seedObject('staging/small.bin', smallBuf)
  s3.resetStats()
  await copyObjectS3(client, 'test-bucket', 'staging/small.bin', 'final/small.bin', smallBuf.length, {
    maxSingleCopyBytes: 64 * 1024,
    partSizeBytes: 32 * 1024,
  })
  assert.equal(s3.stats.copyOps, 1)
  assert.equal(s3.stats.uploadPartCopyOps, 0)
  assert.equal(sha256(s3.objects.get('final/small.bin').buf), sha256(smallBuf))

  // 2. Payload > threshold (180 KB > 64 KB) uses UploadPartCopy in 6 parts (5x32KB + 20KB)
  const bigBuf = randomBytes(180 * 1024)
  s3.seedObject('staging/big file.bin', bigBuf)
  s3.resetStats()
  await copyObjectS3(client, 'test-bucket', 'staging/big file.bin', 'final/big.bin', bigBuf.length, {
    maxSingleCopyBytes: 64 * 1024,
    partSizeBytes: 32 * 1024,
  })
  assert.equal(s3.stats.copyOps, 0, 'Must bypass single CopyObject above threshold')
  assert.equal(s3.stats.createOps, 1, 'Must initiate multipart upload on destination key')
  assert.equal(s3.stats.uploadPartCopyOps, 6, '180 KB / 32 KB = 6 UploadPartCopy calls')
  assert.equal(s3.stats.completeOps, 1, 'Must complete multipart upload')
  assert.equal(s3.stats.abortOps, 0)
  assert.equal(s3.stats.putBytes, 0, 'Must transfer 0 PUT bytes through client')
  assert.equal(s3.uploads.size, 0, 'No dangling multipart uploads')
  assert.equal(sha256(s3.objects.get('final/big.bin').buf), sha256(bigBuf))

  // 3. Injected error on part 3 aborts multipart upload cleanly with zero dangling uploads/objects
  s3.resetStats()
  s3.config.failUploadPartCopyPart = 3
  await assert.rejects(() =>
    copyObjectS3(client, 'test-bucket', 'staging/big file.bin', 'final/aborted.bin', bigBuf.length, {
      maxSingleCopyBytes: 64 * 1024,
      partSizeBytes: 32 * 1024,
    }),
  )
  assert.equal(s3.stats.uploadPartCopyOps, 3, 'Should stop at failing part 3')
  assert.equal(s3.stats.completeOps, 0, 'Must not complete after part failure')
  assert.equal(s3.stats.abortOps, 1, 'Must invoke AbortMultipartUpload on error')
  assert.equal(s3.uploads.size, 0, 'Aborted upload must be cleaned up')
  assert.equal(s3.objects.has('final/aborted.bin'), false, 'Destination object must not exist')
  s3.config.failUploadPartCopyPart = null

  // 4. End-to-end server POST /uploads/:id/complete exercises UploadPartCopy when above S3_MAX_SINGLE_COPY_BYTES
  const env = await launchServer({
    s3,
    extraEnv: {
      ROLE: 'web',
      S3_MAX_SINGLE_COPY_BYTES: String(64 * 1024),
      S3_MULTIPART_COPY_PART_BYTES: String(2 * 1024 * 1024),
    },
  })
  t.after(() => env.close())

  const payload = randomBytes(5 * 1024 * 1024 + 512 * 1024) // 5.5 MiB -> 3 x 2 MiB copy parts
  const expectedSha = sha256(payload)
  const init = (
    await env.api('/uploads', {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 'e2e-mp-copy' },
      body: { filename: 'huge-video.bin', mime_type: 'application/octet-stream', size_bytes: payload.length },
    })
  ).data
  const parts = []
  for (const p of init.parts) {
    const off = (p.part_number - 1) * init.part_size
    const r = await fetch(p.url, { method: 'PUT', body: payload.subarray(off, off + init.part_size) })
    assert.equal(r.status, 200)
    parts.push({ part_number: p.part_number, etag: r.headers.get('etag') })
  }
  s3.resetStats()
  const done = (
    await env.api(`/uploads/${init.upload_id}/complete`, {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 'e2e-mp-copy-c' },
      body: { parts, sha256: expectedSha },
    })
  ).data
  assert.equal(s3.stats.copyOps, 0)
  assert.equal(s3.stats.uploadPartCopyOps, 3)
  assert.equal(s3.stats.putBytes, 0)
  const mv = (await env.db.query('select storage_key, sha256 from media_versions where item_id=$1', [done.item.id]))
    .rows[0]
  assert.equal(mv.sha256, expectedSha)
  assert.equal(sha256(s3.objects.get(mv.storage_key).buf), expectedSha)
})

test('Existing-item version placement failure rolls back pending media_versions and preserves current_version', async (t) => {
  const s3 = await startMockS3()
  t.after(() => s3.close())
  const env = await launchServer({ s3, extraEnv: { ROLE: 'all' } })
  t.after(() => env.close())

  // 1. Create v1 item and wait until ready (current_version = 1)
  const form = new FormData()
  form.append('file', new Blob([samplePng], { type: 'image/png' }), 'v1.png')
  form.append('sha256', sha256(samplePng))
  const v1 = (
    await env.api('/items', {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 'v1-base' },
      body: form,
    })
  ).data.item

  for (let i = 0; i < 80; i++) {
    const cur = (await env.api(`/items/${v1.id}`)).data
    if (cur.status === 'ready' && cur.current_version === 1) break
    await wait(50)
  }
  const beforeItem = (await env.db.query('select status, current_version from items where id=$1', [v1.id])).rows[0]
  assert.equal(beforeItem.status, 'ready')
  assert.equal(beforeItem.current_version, 1)

  // 2. Upload v2 parts via multipart for existing item
  const v2Payload = randomBytes(5 * 1024 * 1024 + 128 * 1024)
  const v2Sha = sha256(v2Payload)
  const v2Init = (
    await env.api('/uploads', {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 'v2-fail-rollback' },
      body: {
        filename: 'v2.bin',
        mime_type: 'application/octet-stream',
        size_bytes: v2Payload.length,
        item_id: v1.id,
      },
    })
  ).data
  const v2Parts = []
  for (const p of v2Init.parts) {
    const off = (p.part_number - 1) * v2Init.part_size
    const r = await fetch(p.url, { method: 'PUT', body: v2Payload.subarray(off, off + v2Init.part_size) })
    assert.equal(r.status, 200)
    v2Parts.push({ part_number: p.part_number, etag: r.headers.get('etag') })
  }

  // 3. Inject S3 placement failure on /v2/ destination key during /complete
  s3.config.failCopyDestSubstring = '/v2/'
  await env.api(`/uploads/${v2Init.upload_id}/complete`, {
    method: 'POST',
    headers: { ...env.auth, 'Idempotency-Key': 'v2-fail-rollback-c' },
    body: { parts: v2Parts, sha256: v2Sha },
    expectStatus: 500,
  })

  // Verify reserved pending media_versions row was cleaned up and current_version is untouched!
  const versionsAfterFail = (
    await env.db.query(
      'select version_no, processing_state from media_versions where item_id=$1 order by version_no',
      [v1.id],
    )
  ).rows
  assert.deepEqual(versionsAfterFail, [{ version_no: 1, processing_state: 'ready' }])

  const itemAfterFail = (await env.db.query('select status, current_version from items where id=$1', [v1.id]))
    .rows[0]
  assert.equal(itemAfterFail.status, 'ready')
  assert.equal(itemAfterFail.current_version, 1)

  const queuedJobs = (
    await env.db.query("select count(*)::int as n from jobs where kind='process_media' and state='queued'")
  ).rows[0].n
  assert.equal(queuedJobs, 0, 'Failed placement must not enqueue a process_media job')
  assert.equal(
    [...s3.objects.keys()].some((k) => k.includes('/v2/')),
    false,
    'Failed placement must not leave destination object in S3',
  )

  // 4. Clear injected fault and verify retry of /complete succeeds cleanly as version 2!
  s3.config.failCopyDestSubstring = null
  const v2Retry = (
    await env.api(`/uploads/${v2Init.upload_id}/complete`, {
      method: 'POST',
      headers: { ...env.auth, 'Idempotency-Key': 'v2-fail-rollback-c' },
      body: { parts: v2Parts, sha256: v2Sha },
    })
  ).data
  assert.equal(v2Retry.item.version_no, 2)
  const v2Row = (
    await env.db.query('select storage_key, sha256 from media_versions where item_id=$1 and version_no=2', [v1.id])
  ).rows[0]
  assert.equal(v2Row.sha256, v2Sha)
  assert.equal(sha256(s3.objects.get(v2Row.storage_key).buf), v2Sha)
})

test('Worker claim queries use idx_jobs_poll + idx_jobs_running (no Seq Scan) with 20k done jobs and migrate() creates index on existing DBs', async (t) => {
  const srv = await launchServer({ s3: null, extraEnv: { ROLE: 'web' } })
  t.after(() => srv.close())

  // 1. Verify idx_jobs_running exists on a fresh DB initialized from schema.sql
  const hasIdx = async () =>
    (
      await srv.db.query(
        "select indexdef from pg_indexes where schemaname = 'public' and tablename = 'jobs' and indexname = 'idx_jobs_running'",
      )
    ).rows[0]?.indexdef ?? null

  assert.ok(await hasIdx(), 'Fresh DB must have idx_jobs_running')

  // 2. Simulate upgrading an existing v1 DB (lumado_schema version=1 already present, idx_jobs_running missing)
  await srv.db.query('drop index idx_jobs_running')
  assert.equal(await hasIdx(), null)
  assert.equal((await srv.db.query('select version from lumado_schema where version = 1')).rowCount, 1)

  // Re-run migrate() via dist/core.js against the existing v1 DB and assert idx_jobs_running is created idempotently
  execFileSync(
    process.execPath,
    ['--input-type=module', '-e', "import { migrate, db } from './dist/core.js'; await migrate(); await migrate(); await db.end()"],
    { env: srv.env },
  )
  const recreated = await hasIdx()
  assert.ok(recreated, 'migrate() must create idx_jobs_running on existing v1 databases')
  assert.match(recreated, /updated_at/i)
  assert.match(recreated, /state = 'running'/i)

  // 3. Seed 20,000 historical 'done' jobs (plus realistic idle queued cleanup job & 1 active running job)
  await srv.db.query(
    `insert into jobs(kind, payload, state, attempts, run_after, created_at, updated_at)
     select
       'process_media',
       jsonb_build_object('mediaId', md5(g::text)),
       'done',
       1,
       now() - (g || ' seconds')::interval,
       now() - (g || ' seconds')::interval,
       now() - (g || ' seconds')::interval
     from generate_series(1, 20000) as g`,
  )
  await srv.db.query(
    "update jobs set run_after = now() + interval '15 minutes' where kind = 'cleanup_uploads'",
  )
  await srv.db.query(
    `insert into jobs(kind, payload, state, attempts, updated_at)
     values('process_media', '{"mediaId":"00000000-0000-0000-0000-000000000001"}'::jsonb, 'running', 1, now())`,
  )
  await srv.db.query('analyze jobs')

  // Import exact production SQL queries from compiled worker.js
  process.env.APP_ORIGIN ||= 'http://127.0.0.1:49999'
  process.env.CONTENT_ORIGIN ||= 'http://localhost:49999'
  process.env.APP_SECRET ||= '0'.repeat(64)
  process.env.DATABASE_URL ||= 'postgres://postgres:unused@127.0.0.1:1/postgres'
  const { CLAIM_FAST_SQL, CLAIM_HEAVY_SQL } = await import('../dist/worker.js')

  function walkPlan(node, out = { seqScansOnJobs: [], indexNames: [] }) {
    if (!node || typeof node !== 'object') return out
    if (node['Node Type'] === 'Seq Scan' && node['Relation Name'] === 'jobs') {
      out.seqScansOnJobs.push(node)
    }
    if (typeof node['Index Name'] === 'string') {
      out.indexNames.push(node['Index Name'])
    }
    if (Array.isArray(node.Plans)) {
      for (const child of node.Plans) walkPlan(child, out)
    }
    return out
  }

  for (const [name, sql] of [
    ['CLAIM_FAST_SQL', CLAIM_FAST_SQL],
    ['CLAIM_HEAVY_SQL', CLAIM_HEAVY_SQL],
  ]) {
    const res = await srv.db.query(`EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ${sql}`, [900_000])
    const rootPlan = res.rows[0]['QUERY PLAN'][0].Plan
    const stats = walkPlan(rootPlan)
    assert.equal(
      stats.seqScansOnJobs.length,
      0,
      `${name} must NOT Seq Scan jobs with 20k done rows; plan: ${JSON.stringify(rootPlan)}`,
    )
    assert.ok(
      stats.indexNames.includes('idx_jobs_poll'),
      `${name} should use idx_jobs_poll; saw indexes: ${stats.indexNames.join(', ')}`,
    )
    assert.ok(
      stats.indexNames.includes('idx_jobs_running'),
      `${name} should use idx_jobs_running; saw indexes: ${stats.indexNames.join(', ')}`,
    )
  }
})

test('S3Client requestHandler enforces S3_SOCKET_TIMEOUT_MS on stalled sockets and prevents worker lane deadlock', async (t) => {
  // 1. Direct unit test: stalled HTTP server accepts TCP + request but never replies
  const openSockets = new Set()
  const stallServer = http.createServer((_req, _res) => {
    // Intentionally never write headers or end response to simulate a stalled S3 socket.
  })
  stallServer.on('connection', (sock) => {
    openSockets.add(sock)
    sock.on('close', () => openSockets.delete(sock))
  })
  await new Promise((r) => stallServer.listen(0, '127.0.0.1', r))
  const stallPort = stallServer.address().port
  t.after(async () => {
    for (const sock of openSockets) sock.destroy()
    await new Promise((r) => stallServer.close(r))
  })

  process.env.APP_ORIGIN ||= 'http://127.0.0.1:49999'
  process.env.CONTENT_ORIGIN ||= 'http://localhost:49999'
  process.env.APP_SECRET ||= '0'.repeat(64)
  process.env.DATABASE_URL ||= 'postgres://postgres:unused@127.0.0.1:1/postgres'
  process.env.S3_SOCKET_TIMEOUT_MS = '500'
  process.env.S3_CONNECT_TIMEOUT_MS = '500'
  const { createS3RequestHandler, envMs } = await import('../dist/storage.js')
  assert.equal(envMs('S3_SOCKET_TIMEOUT_MS', 30_000), 500)

  const client = new S3Client({
    endpoint: `http://127.0.0.1:${stallPort}`,
    region: 'us-east-1',
    forcePathStyle: true,
    maxAttempts: 1,
    credentials: { accessKeyId: 'testkey', secretAccessKey: 'testsecret' },
    requestChecksumCalculation: 'WHEN_REQUIRED',
    requestHandler: createS3RequestHandler(),
  })

  const t0 = performance.now()
  await assert.rejects(
    () => client.send(new GetObjectCommand({ Bucket: 'test-bucket', Key: 'stalled.bin' })),
    (err) => {
      assert.ok(err instanceof Error)
      return true
    },
  )
  const elapsedMs = performance.now() - t0
  assert.ok(elapsedMs >= 400 && elapsedMs < 2500, `Expected socket timeout near 500ms, got ${Math.round(elapsedMs)}ms`)
  client.destroy()

  // 2. End-to-end worker test: stalled S3 GET must time out and release the worker lane (not deadlock under heartbeat!)
  const env = await launchServer({
    s3: { origin: `http://127.0.0.1:${stallPort}` },
    extraEnv: {
      ROLE: 'all',
      S3_CONNECT_TIMEOUT_MS: '400',
      S3_SOCKET_TIMEOUT_MS: '400',
      WORKER_HEARTBEAT_MS: '150',
      AWS_MAX_ATTEMPTS: '1',
    },
  })
  t.after(() => env.close())

  // Pause cleanup_uploads so only our stalled process_media job runs
  await env.db.query("update jobs set run_after = now() + interval '1 hour' where kind = 'cleanup_uploads'")
  const itemId = randomUUID()
  const mediaId = randomUUID()
  await env.db.query(
    `insert into items(id,owner_id,short_code,type,title,status,visibility)
     values($1,$2,'STALL12345','image','Stalled S3','processing','public')`,
    [itemId, env.ownerId],
  )
  await env.db.query(
    `insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state)
     values($1,$2,1,'stalled/original.png','image/png',100,'0','pending')`,
    [mediaId, itemId],
  )
  const tJob0 = performance.now()
  await env.db.query(
    `insert into jobs(kind,payload,state,attempts,max_attempts)
     values('process_media',$1,'queued',0,1)`,
    [{ mediaId }],
  )

  let jobState = 'queued'
  for (let i = 0; i < 120; i++) {
    const row = (await env.db.query("select state, last_error from jobs where payload->>'mediaId'=$1", [mediaId]))
      .rows[0]
    jobState = row.state
    if (jobState === 'failed') break
    await wait(50)
  }
  const jobElapsedMs = performance.now() - tJob0
  assert.equal(jobState, 'failed', 'Stalled S3 job must time out and fail cleanly instead of hanging in running')
  assert.ok(jobElapsedMs < 5000, `Worker lane took too long (${Math.round(jobElapsedMs)}ms) to fail stalled S3 job`)
})

test('Sharp concurrency gate allows 2 concurrent <=16MP ops, serializes >16MP ops, preserves FIFO fairness, and recovers on errors', async () => {
  process.env.APP_ORIGIN ||= 'http://127.0.0.1:49999'
  process.env.CONTENT_ORIGIN ||= 'http://localhost:49999'
  process.env.APP_SECRET ||= '0'.repeat(64)
  process.env.DATABASE_URL ||= 'postgres://postgres:unused@127.0.0.1:1/postgres'
  const { createSharpGate, SHARP_LARGE_PIXELS } = await import('../dist/worker.js')

  assert.equal(SHARP_LARGE_PIXELS, 16_000_000)
  const gate = createSharpGate(2, SHARP_LARGE_PIXELS)

  // 1. <= 16 MP ops run up to 2 concurrently (never 3)
  let active = 0
  let maxActive = 0
  await Promise.all(
    Array.from({ length: 4 }, () =>
      gate.run(12_000_000, async () => {
        active++
        maxActive = Math.max(maxActive, active)
        await wait(35)
        active--
      }),
    ),
  )
  assert.equal(maxActive, 2, 'Should allow 2 concurrent <=16MP Sharp ops')

  // 2. > 16 MP ops strictly serialize (maxActive === 1)
  active = 0
  maxActive = 0
  await Promise.all(
    Array.from({ length: 3 }, () =>
      gate.run(51_000_000, async () => {
        active++
        maxActive = Math.max(maxActive, active)
        await wait(30)
        active--
      }),
    ),
  )
  assert.equal(maxActive, 1, 'Should serialize >16MP Sharp ops to max 1 concurrent')

  // 3. Mixed workload: >16MP op acquires exclusive access (never overlaps with <=16MP ops) and FIFO prevents starvation
  const events = []
  active = 0
  let largeOverlapped = false
  const small1 = gate.run(4_000_000, async () => {
    active++
    events.push('s1:start')
    await wait(40)
    events.push('s1:end')
    active--
  })
  const large1 = gate.run(51_000_000, async () => {
    active++
    if (active > 1) largeOverlapped = true
    events.push('L1:start')
    await wait(40)
    if (active > 1) largeOverlapped = true
    events.push('L1:end')
    active--
  })
  const small2 = gate.run(4_000_000, async () => {
    active++
    events.push('s2:start')
    await wait(20)
    events.push('s2:end')
    active--
  })
  await Promise.all([small1, large1, small2])
  assert.equal(largeOverlapped, false, '>16MP op must never overlap with another Sharp op')
  assert.ok(events.indexOf('L1:start') > events.indexOf('s1:end'), 'L1 must wait for s1 to finish')
  assert.ok(events.indexOf('L1:start') < events.indexOf('s2:start'), 'FIFO queue must prevent s2 from starving L1')
  assert.ok(events.indexOf('s2:start') > events.indexOf('L1:end'), 's2 must wait for L1 to finish')

  // 4. Errors inside gate.run release permits cleanly
  await assert.rejects(() =>
    gate.run(51_000_000, async () => {
      throw new Error('boom')
    }),
  )
  let recovered = false
  await gate.run(51_000_000, async () => {
    recovered = true
  })
  assert.equal(recovered, true)
})

test('SIGTERM during active FFmpeg transcode aborts in <1s, releases lease with attempts=0, 0 orphan ffmpeg, and 0 leaked temp dirs', async (t) => {
  const env = await launchServer({
    extraEnv: {
      ROLE: 'all',
      WORKER_LEASE_MS: '900000',
      WORKER_HEARTBEAT_MS: '5000',
    },
  })
  t.after(() => env.close())

  // Pause cleanup_uploads so only our video transcode job runs
  await env.db.query("update jobs set run_after = now() + interval '1 hour' where kind = 'cleanup_uploads'")

  // Generate a 1080p 8-second test video quickly (ultrafast) so the worker's libx264 transcode takes several seconds
  const videoDir = join(env.filesDir, 'sigterm-video')
  await mkdir(videoDir, { recursive: true })
  const videoPath = join(videoDir, 'original.mp4')
  execFileSync(
    'ffmpeg',
    [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=1280x720:rate=30:duration=8',
      '-c:v',
      'libx264',
      '-preset',
      'ultrafast',
      '-pix_fmt',
      'yuv420p',
      videoPath,
    ],
    { timeout: 20000 },
  )
  const videoSize = (await stat(videoPath)).size

  const itemId = randomUUID()
  const mediaId = randomUUID()
  await env.db.query(
    `insert into items(id,owner_id,short_code,type,title,status,visibility)
     values($1,$2,'SIGTM12345','video','SIGTERM Video','processing','public')`,
    [itemId, env.ownerId],
  )
  await env.db.query(
    `insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state)
     values($1,$2,1,'sigterm-video/original.mp4','video/mp4',$3,'0','pending')`,
    [mediaId, itemId, videoSize],
  )
  await env.db.query(
    `insert into jobs(kind,payload,state,attempts,max_attempts)
     values('process_media',$1,'queued',0,5)`,
    [{ mediaId }],
  )

  function findChildFfmpegPids(parentPid) {
    try {
      const out = execFileSync('ps', ['-eo', 'pid=,ppid=,comm=,args='], { encoding: 'utf8' })
      return out
        .split('\n')
        .map((line) => line.trim())
        .filter(Boolean)
        .filter((line) => {
          const parts = line.split(/\s+/)
          const ppid = Number(parts[1])
          const comm = parts[2] || ''
          return (ppid === parentPid || line.includes(env.tmpDir)) && /ffmpeg/i.test(comm + ' ' + line)
        })
    } catch {
      return []
    }
  }

  // Wait until job is claimed (running, attempts=1) AND ffmpeg child is actively transcoding
  let sawActiveFfmpeg = false
  for (let i = 0; i < 200; i++) {
    const row = (await env.db.query("select state, attempts from jobs where payload->>'mediaId'=$1", [mediaId]))
      .rows[0]
    if (row?.state === 'running' && row.attempts === 1 && findChildFfmpegPids(env.pid).length > 0) {
      sawActiveFfmpeg = true
      break
    }
    if (row?.state === 'done' || row?.state === 'failed') {
      throw new Error(`Job finished before SIGTERM could interrupt it (state=${row.state})`)
    }
    await wait(25)
  }
  assert.equal(sawActiveFfmpeg, true, 'Expected active ffmpeg child process before sending SIGTERM')

  // Send SIGTERM mid-transcode and measure exact shutdown latency
  const t0 = performance.now()
  const { exitCode } = await env.shutdown()
  const shutdownMs = performance.now() - t0

  assert.equal(exitCode, 0, `Expected clean exitCode 0 on SIGTERM, got ${exitCode}`)
  assert.ok(shutdownMs < 1000, `Expected SIGTERM shutdown <1000ms during active ffmpeg, took ${Math.round(shutdownMs)}ms`)

  // Lease must be released immediately: state='queued', attempts=0, processing_state='pending'
  const jobAfter = (
    await env.db.query("select state, attempts, run_after <= now() as eligible from jobs where payload->>'mediaId'=$1", [
      mediaId,
    ])
  ).rows[0]
  assert.equal(jobAfter.state, 'queued', 'Job must be returned to queued immediately on SIGTERM')
  assert.equal(jobAfter.attempts, 0, 'SIGTERM abort must not burn a retry attempt')
  assert.equal(jobAfter.eligible, true, 'Released job must be immediately claimable without backoff/lease stall')

  const mvAfter = (await env.db.query('select processing_state from media_versions where id=$1', [mediaId])).rows[0]
  assert.equal(mvAfter.processing_state, 'pending', 'media_versions must revert to pending on SIGTERM lease release')

  // Zero orphan ffmpeg processes referencing this server/tmpDir
  const orphans = findChildFfmpegPids(env.pid)
  assert.equal(orphans.length, 0, `Found orphan ffmpeg processes after SIGTERM: ${orphans.join('; ')}`)

  // Zero leaked job-* temp directories in LUMADO_TMP
  const tmpEntries = await readdir(env.tmpDir).catch(() => [])
  const leakedJobDirs = tmpEntries.filter((e) => e.startsWith('job-'))
  assert.equal(leakedJobDirs.length, 0, `Found leaked job-* temp dirs: ${leakedJobDirs.join(', ')}`)
})
