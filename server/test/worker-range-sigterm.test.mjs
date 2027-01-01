import { test } from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import { createServer } from 'node:net'
import { mkdtemp, rm, readdir, stat, writeFile, readFile, mkdir } from 'node:fs/promises'
import { join, dirname } from 'node:path'
import { tmpdir } from 'node:os'
import { spawn, execFile, execFileSync } from 'node:child_process'
import { promisify } from 'node:util'
import { once } from 'node:events'
import { randomBytes, randomUUID, createHash } from 'node:crypto'
import { setTimeout as wait } from 'node:timers/promises'
import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import sharp from 'sharp'
import { fileTypeFromBuffer, fileTypeFromFile } from 'file-type'

const exec = promisify(execFile)
const sha256 = (b) => createHash('sha256').update(b).digest('hex')

async function freePort() {
  const s = createServer().listen(0, '127.0.0.1')
  await once(s, 'listening')
  const p = s.address().port
  await new Promise((r) => s.close(r))
  return p
}

function createMockS3() {
  const objects = new Map() // key -> { size, header?: Buffer, fillByte?: number, data?: Buffer, ignoreRange?: boolean }
  const statsByKey = new Map()
  const keyStat = (key) => {
    let s = statsByKey.get(key)
    if (!s) {
      s = { getRequests: 0, rangeRequests: 0, rangeHeaders: [], bytesSent: 0, putRequests: 0 }
      statsByKey.set(key, s)
    }
    return s
  }

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, 'http://127.0.0.1')
    const parts = url.pathname.slice(1).split('/')
    const key = decodeURIComponent(parts.slice(1).join('/'))

    if (req.method === 'PUT') {
      const chunks = []
      for await (const c of req) chunks.push(c)
      const data = Buffer.concat(chunks)
      objects.set(key, { size: data.length, data })
      keyStat(key).putRequests++
      res.writeHead(200, { ETag: '"' + sha256(data).slice(0, 32) + '"' })
      res.end()
      return
    }

    if (req.method === 'DELETE') {
      objects.delete(key)
      res.writeHead(204)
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
      const st = keyStat(key)
      st.getRequests++
      const rangeHeader = req.headers.range
      let start = 0
      let end = obj.size - 1
      let status = 200

      if (rangeHeader && !obj.ignoreRange) {
        st.rangeRequests++
        st.rangeHeaders.push(rangeHeader)
        if (obj.size === 0) {
          res.writeHead(416, { 'content-type': 'application/xml' })
          res.end('<Error><Code>InvalidRange</Code></Error>')
          return
        }
        const m = /^bytes=(\d+)-(\d*)$/.exec(rangeHeader)
        if (!m) {
          res.writeHead(416, { 'content-type': 'application/xml' })
          res.end('<Error><Code>InvalidRange</Code></Error>')
          return
        }
        start = Number(m[1])
        end = m[2] ? Math.min(Number(m[2]), obj.size - 1) : obj.size - 1
        if (start >= obj.size || start > end) {
          res.writeHead(416, { 'content-type': 'application/xml' })
          res.end('<Error><Code>InvalidRange</Code></Error>')
          return
        }
        status = 206
      }

      const len = obj.size === 0 ? 0 : end - start + 1
      const headers = { 'content-length': String(len), 'content-type': 'application/octet-stream' }
      if (status === 206) headers['content-range'] = `bytes ${start}-${end}/${obj.size}`
      res.writeHead(status, headers)
      if (len === 0) {
        res.end()
        return
      }

      const chunkSize = 64 * 1024
      const fillBuf = obj.data ? null : Buffer.alloc(chunkSize, obj.fillByte ?? 0x41)
      let pos = start
      try {
        while (pos <= end) {
          if (res.destroyed || req.destroyed) break
          const n = Math.min(chunkSize, end - pos + 1)
          let chunk
          if (obj.data) {
            chunk = obj.data.subarray(pos, pos + n)
          } else {
            const hdr = obj.header
            if (hdr && pos < hdr.length) {
              const hdrPart = hdr.subarray(pos, Math.min(hdr.length, pos + n))
              chunk =
                hdrPart.length === n
                  ? hdrPart
                  : Buffer.concat([hdrPart, fillBuf.subarray(0, n - hdrPart.length)])
            } else {
              chunk = fillBuf.subarray(0, n)
            }
          }
          const ok = res.write(chunk)
          st.bytesSent += chunk.length
          pos += n
          if (!ok) await once(res, 'drain')
        }
        if (!res.destroyed) res.end()
      } catch {
        // client aborted early (e.g. peek capping non-Range server)
      }
      return
    }

    res.writeHead(405)
    res.end()
  })

  return {
    async start() {
      const p = await freePort()
      server.listen(p, '127.0.0.1')
      await once(server, 'listening')
      return 'http://127.0.0.1:' + p
    },
    seedVirtual(key, size, header, { fillByte = 0x41, ignoreRange = false } = {}) {
      objects.set(key, { size, header, fillByte, ignoreRange })
    },
    seedBuffer(key, buf) {
      objects.set(key, { size: buf.length, data: buf })
    },
    has(key) {
      return objects.has(key)
    },
    getStats(key) {
      return {
        ...(statsByKey.get(key) || {
          getRequests: 0,
          rangeRequests: 0,
          rangeHeaders: [],
          bytesSent: 0,
          putRequests: 0,
        }),
      }
    },
    async close() {
      server.closeAllConnections?.()
      await new Promise((r) => server.close(r))
    },
  }
}

async function createTestHarness({ s3Endpoint = null, extraEnv = {} } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'lumado-10wh-test-'))
  const pgPort = await freePort()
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
  const pool = new pg.Pool({ connectionString: dbUrl })
  const tmpDir = join(root, 'tmp')
  const filesDir = join(root, 'files')
  const procs = []

  async function spawnServer(overrides = {}) {
    const webPort = await freePort()
    const origin = `http://127.0.0.1:${webPort}`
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
      ...overrides,
    }
    if (s3Endpoint) {
      Object.assign(env, {
        STORAGE_DRIVER: 's3',
        S3_ENDPOINT: s3Endpoint,
        S3_ACCESS_KEY_ID: 'testkey',
        S3_SECRET_ACCESS_KEY: 'testsecret',
        S3_BUCKET: 'lumado',
        S3_REGION: 'us-east-1',
      })
    }
    let stderr = ''
    const proc = spawn(process.execPath, ['dist/index.js'], { env, stdio: ['ignore', 'pipe', 'pipe'] })
    proc.stderr.on('data', (d) => {
      stderr += d.toString()
    })
    procs.push(proc)
    for (let i = 0; i < 100; i++) {
      if (proc.exitCode !== null) throw Error('Server exited during startup: ' + stderr)
      if (await fetch(origin + '/health').then((r) => r.ok, () => false)) {
        return { proc, origin, getStderr: () => stderr }
      }
      await wait(100)
    }
    throw Error('Timeout starting server: ' + stderr)
  }

  async function close() {
    for (const p of procs) {
      if (p.exitCode === null && !p.signalCode) {
        p.kill('SIGKILL')
        await once(p, 'exit').catch(() => {})
      }
    }
    await pool.end().catch(() => {})
    await pgServer.stop().catch(() => {})
    await rm(root, { recursive: true, force: true })
  }

  return { root, tmpDir, filesDir, pool, spawnServer, close }
}

async function waitForJob(pool, jobId, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const {
      rows: [row],
    } = await pool.query('select state, attempts, last_error from jobs where id=$1', [jobId])
    if (row.state === 'done' || row.state === 'failed') return row
    await wait(25)
  }
  throw Error(`Job ${jobId} timed out`)
}

async function measureTmpPeak(tmpDir, fn) {
  let maxBytes = 0
  let sawJobDir = false
  let active = true
  const poller = (async () => {
    while (active) {
      try {
        const entries = await readdir(tmpDir, { withFileTypes: true })
        let total = 0
        for (const e of entries) {
          if (e.name.startsWith('job-')) sawJobDir = true
          const p = join(tmpDir, e.name)
          if (e.isDirectory()) {
            const sub = await readdir(p).catch(() => [])
            for (const s of sub) {
              const st = await stat(join(p, s)).catch(() => null)
              if (st) total += st.size
            }
          } else {
            const st = await stat(p).catch(() => null)
            if (st) total += st.size
          }
        }
        if (total > maxBytes) maxBytes = total
      } catch {}
      await wait(5)
    }
  })()
  const value = await fn()
  active = false
  await poller
  return { value, maxBytes, sawJobDir }
}

test('100% MIME detection parity between fileTypeFromBuffer(64 KiB) and fileTypeFromFile across all formats', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'lumado-mime-parity-'))
  try {
    const base = sharp({ create: { width: 64, height: 64, channels: 4, background: '#336699' } })
    await base.clone().png().toFile(join(dir, 'sample.png'))
    await base.clone().jpeg().toFile(join(dir, 'sample.jpg'))
    await base.clone().webp().toFile(join(dir, 'sample.webp'))
    await base.clone().gif().toFile(join(dir, 'sample.gif'))
    await exec('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=d=1:s=64x64:r=10', '-c:v', 'libx264', join(dir, 'sample.mp4')])
    await exec('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=d=1:s=64x64:r=10', '-c:v', 'libx264', join(dir, 'sample.mov')])
    await exec('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=d=1:s=64x64:r=10', '-c:v', 'libvpx', join(dir, 'sample.webm')])
    await exec('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=d=1:s=64x64:r=10', '-c:v', 'libx264', join(dir, 'sample.mkv')])
    await writeFile(
      join(dir, 'sample.zip'),
      Buffer.from([0x50, 0x4b, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00, ...Array(64).fill(0)]),
    )
    await writeFile(join(dir, 'sample.svg'), '<svg xmlns="http://www.w3.org/2000/svg"></svg>')
    await writeFile(join(dir, 'empty.bin'), Buffer.alloc(0))
    await writeFile(join(dir, 'tiny.bin'), Buffer.from('0123456789ab'))

    const expected = [
      ['sample.png', 'image/png'],
      ['sample.jpg', 'image/jpeg'],
      ['sample.webp', 'image/webp'],
      ['sample.gif', 'image/gif'],
      ['sample.mp4', 'video/mp4'],
      ['sample.mov', 'video/quicktime'],
      ['sample.webm', 'video/webm'],
      ['sample.mkv', 'video/matroska'],
      ['sample.zip', 'application/zip'],
      ['sample.svg', undefined],
      ['empty.bin', undefined],
      ['tiny.bin', undefined],
    ]
    for (const [name, expectedMime] of expected) {
      const p = join(dir, name)
      const fromFile = (await fileTypeFromFile(p))?.mime
      const head = (await readFile(p)).subarray(0, 65536)
      const fromBuf = (await fileTypeFromBuffer(head))?.mime
      assert.equal(fromBuf, fromFile, `Parity mismatch for ${name}: buf=${fromBuf} file=${fromFile}`)
      assert.equal(fromBuf, expectedMime, `Unexpected mime for ${name}`)
    }
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
})

test('S3 64 KiB Range peek skips full downloads for generic, zip, mislabeled, empty, and tiny S3 objects', async (t) => {
  const s3 = createMockS3()
  const endpoint = await s3.start()
  const h = await createTestHarness({ s3Endpoint: endpoint })
  t.after(async () => {
    await h.close()
    await s3.close()
  })

  await h.spawnServer()
  const uid = randomUUID()
  await h.pool.query(
    "insert into users(id,email,display_name,password_hash,is_admin) values($1,'s3@example.com','S3','x',true)",
    [uid],
  )

  async function enqueue({ ext, mime, size, shortCode }) {
    const itemId = randomUUID()
    const mediaId = randomUUID()
    const key = `${uid}/2026/01/${itemId}/v1/original.${ext}`
    await h.pool.query(
      "insert into items(id,owner_id,short_code,type,title,status) values($1,$2,$3,'file',$4,'processing')",
      [itemId, uid, shortCode, ext],
    )
    await h.pool.query(
      "insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state) values($1,$2,1,$3,$4,$5,$6,'pending')",
      [mediaId, itemId, key, mime, size, '0'.repeat(64)],
    )
    return { itemId, mediaId, key }
  }

  async function runJob(mediaId) {
    const {
      rows: [job],
    } = await h.pool.query("insert into jobs(kind,payload,state) values('process_media',$1,'queued') returning id", [
      { mediaId },
    ])
    return waitForJob(h.pool, job.id)
  }

  const zipHeader = Buffer.from([
    0x50, 0x4b, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x61, 0x2e, 0x74, 0x78, 0x74,
  ])

  // 1. Generic .svg -> 0 S3 GET requests, 0 bytes transferred, 0 /tmp writes
  {
    const { mediaId, key } = await enqueue({ ext: 'svg', mime: 'image/svg+xml', size: 16 * 1024 * 1024, shortCode: 'svg0000001' })
    s3.seedVirtual(key, 16 * 1024 * 1024, Buffer.from('<svg></svg>'))
    const { value: job, maxBytes, sawJobDir } = await measureTmpPeak(h.tmpDir, () => runJob(mediaId))
    assert.equal(job.state, 'done')
    assert.equal(s3.getStats(key).getRequests, 0)
    assert.equal(s3.getStats(key).bytesSent, 0)
    assert.equal(maxBytes, 0)
    assert.equal(sawJobDir, false)
  }

  // 2. 16 MiB .zip -> 1 S3 Range GET (64 KiB), 0 /tmp writes
  {
    const { mediaId, key } = await enqueue({ ext: 'zip', mime: 'application/zip', size: 16 * 1024 * 1024, shortCode: 'zip0000001' })
    s3.seedVirtual(key, 16 * 1024 * 1024, zipHeader)
    const { value: job, maxBytes, sawJobDir } = await measureTmpPeak(h.tmpDir, () => runJob(mediaId))
    assert.equal(job.state, 'done')
    const st = s3.getStats(key)
    assert.equal(st.getRequests, 1)
    assert.equal(st.rangeRequests, 1)
    assert.equal(st.rangeHeaders[0], 'bytes=0-65535')
    assert.equal(st.bytesSent, 65536)
    assert.equal(maxBytes, 0)
    assert.equal(sawJobDir, false)
  }

  // 3. 16 MiB mislabeled .png (actually ZIP) -> 1 S3 Range GET (64 KiB), fails FORMAT_MISMATCH in 1 attempt, 0 /tmp writes
  {
    const { mediaId, key } = await enqueue({ ext: 'png', mime: 'image/png', size: 16 * 1024 * 1024, shortCode: 'bad0000001' })
    s3.seedVirtual(key, 16 * 1024 * 1024, zipHeader)
    const { value: job, maxBytes, sawJobDir } = await measureTmpPeak(h.tmpDir, () => runJob(mediaId))
    assert.equal(job.state, 'failed')
    assert.equal(job.attempts, 1)
    assert.equal(job.last_error, 'FORMAT_MISMATCH')
    const st = s3.getStats(key)
    assert.equal(st.getRequests, 1)
    assert.equal(st.bytesSent, 65536)
    assert.equal(maxBytes, 0)
    assert.equal(sawJobDir, false)
  }

  // 4. Bad condition: empty 0-byte S3 object (416 InvalidRange handled cleanly)
  {
    const { mediaId, key } = await enqueue({ ext: 'bin', mime: 'application/octet-stream', size: 0, shortCode: 'emp0000001' })
    s3.seedBuffer(key, Buffer.alloc(0))
    const job = await runJob(mediaId)
    assert.equal(job.state, 'done')
    assert.equal(s3.getStats(key).bytesSent, 0)
  }

  // 5. Bad condition: empty 0-byte S3 object declared as image/png -> fails FORMAT_MISMATCH cleanly
  {
    const { mediaId, key } = await enqueue({ ext: 'png', mime: 'image/png', size: 0, shortCode: 'emp0000002' })
    s3.seedBuffer(key, Buffer.alloc(0))
    const job = await runJob(mediaId)
    assert.equal(job.state, 'failed')
    assert.equal(job.attempts, 1)
    assert.equal(job.last_error, 'FORMAT_MISMATCH')
  }

  // 6. Bad condition: tiny 12-byte S3 object (206 bytes 0-11/12)
  {
    const { mediaId, key } = await enqueue({ ext: 'bin', mime: 'application/octet-stream', size: 12, shortCode: 'tny0000001' })
    s3.seedBuffer(key, Buffer.from('hello world!'))
    const job = await runJob(mediaId)
    assert.equal(job.state, 'done')
    assert.equal(s3.getStats(key).bytesSent, 12)
  }

  // 7. Bad condition: misbehaving S3 server that ignores Range and sends 200 with 16 MiB body -> peek destroys stream early
  {
    const { mediaId, key } = await enqueue({ ext: 'zip', mime: 'application/zip', size: 16 * 1024 * 1024, shortCode: 'ign0000001' })
    s3.seedVirtual(key, 16 * 1024 * 1024, zipHeader, { ignoreRange: true })
    const job = await runJob(mediaId)
    assert.equal(job.state, 'done')
    assert.ok(s3.getStats(key).bytesSent < 4 * 1024 * 1024, `Expected early stream destroy, sent ${s3.getStats(key).bytesSent}`)
  }

  // 8. Real PNG on S3 -> peeks then downloads & produces thumb.webp + view.png
  {
    const pngBuf = await sharp({ create: { width: 80, height: 60, channels: 4, background: '#22aa66' } }).png().toBuffer()
    const { mediaId, key } = await enqueue({ ext: 'png', mime: 'image/png', size: pngBuf.length, shortCode: 'png0000001' })
    s3.seedBuffer(key, pngBuf)
    const job = await runJob(mediaId)
    assert.equal(job.state, 'done')
    assert.equal(s3.getStats(key).getRequests, 2) // 1 Range peek + 1 full load
    assert.ok(s3.has(dirname(key) + '/thumb.webp'))
    assert.ok(s3.has(dirname(key) + '/view.png'))
  }
})

test('SIGTERM during active 1080p FFmpeg transcode aborts cleanly with 0 orphans, 0 leaked /tmp dirs, and re-queued job', async (t) => {
  const h = await createTestHarness()
  t.after(h.close)

  const videoPath = join(h.root, '1080p.mp4')
  await exec('ffmpeg', [
    '-v', 'error',
    '-f', 'lavfi', '-i', 'testsrc2=d=30:s=1920x1080:r=30',
    '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '30',
    videoPath,
  ])
  const videoBytes = await readFile(videoPath)

  const srv1 = await h.spawnServer()
  const uid = randomUUID()
  const itemId = randomUUID()
  const mediaId = randomUUID()
  const key = `${uid}/2026/01/${itemId}/v1/original.mp4`
  await mkdir(dirname(join(h.filesDir, key)), { recursive: true })
  await writeFile(join(h.filesDir, key), videoBytes)

  await h.pool.query(
    "insert into users(id,email,display_name,password_hash,is_admin) values($1,'sig@example.com','Sig','x',true)",
    [uid],
  )
  await h.pool.query(
    "insert into items(id,owner_id,short_code,type,title,status) values($1,$2,'sig0000001','video','1080p','processing')",
    [itemId, uid],
  )
  await h.pool.query(
    "insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state) values($1,$2,1,$3,'video/mp4',$4,$5,'pending')",
    [mediaId, itemId, key, videoBytes.length, sha256(videoBytes)],
  )
  const {
    rows: [job],
  } = await h.pool.query("insert into jobs(kind,payload,state) values('process_media',$1,'queued') returning id", [
    { mediaId },
  ])

  let ffmpegPid = null
  for (let i = 0; i < 100; i++) {
    try {
      const out = execFileSync('pgrep', ['-P', String(srv1.proc.pid), 'ffmpeg'], { encoding: 'utf8' }).trim()
      if (out) {
        ffmpegPid = Number(out.split('\n')[0])
        break
      }
    } catch {}
    await wait(50)
  }
  assert.ok(ffmpegPid, 'Expected active ffmpeg child process')
  await wait(150)

  const t0 = performance.now()
  srv1.proc.kill('SIGTERM')
  const [exitCode, exitSignal] = await Promise.race([
    once(srv1.proc, 'exit'),
    wait(5000).then(() => {
      throw Error('Server hung on SIGTERM during active FFmpeg transcode')
    }),
  ])
  const shutdownMs = Math.round(performance.now() - t0)

  assert.equal(exitCode, 0, `Expected exitCode 0, got code=${exitCode} sig=${exitSignal} stderr=${srv1.getStderr()}`)
  assert.ok(shutdownMs < 3000, `Expected fast shutdown, took ${shutdownMs} ms`)
  assert.doesNotMatch(srv1.getStderr(), /Cannot use a pool after calling end/i)

  // Verify zero orphan ffmpeg
  let orphanAlive = false
  try {
    process.kill(ffmpegPid, 0)
    orphanAlive = true
  } catch {
    orphanAlive = false
  }
  assert.equal(orphanAlive, false, `Orphan ffmpeg pid ${ffmpegPid} survived SIGTERM!`)

  // Verify zero leaked /tmp/job-* directories
  const leftover = (await readdir(h.tmpDir).catch(() => [])).filter((e) => e.startsWith('job-'))
  assert.deepEqual(leftover, [], 'Leaked /tmp/job-* directories after SIGTERM')

  // Verify job stayed cleanly queued (NOT failed, attempts unchanged)
  const {
    rows: [jobRow],
  } = await h.pool.query('select state, attempts, last_error from jobs where id=$1', [job.id])
  const {
    rows: [mvRow],
  } = await h.pool.query('select processing_state from media_versions where id=$1', [mediaId])
  assert.equal(jobRow.state, 'queued')
  assert.equal(jobRow.attempts, 0)
  assert.equal(mvRow.processing_state, 'pending')

  // Also verify a short 3s video (triggers input-seek `-ss 1 -i`) completes cleanly on a restarted worker
  const shortMp4 = join(h.root, 'short3s.mp4')
  await exec('ffmpeg', [
    '-v', 'error',
    '-f', 'lavfi', '-i', 'testsrc2=d=3:s=160x90:r=15',
    '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '15',
    shortMp4,
  ])
  const shortBytes = await readFile(shortMp4)
  await writeFile(join(h.filesDir, key), shortBytes)
  await h.pool.query('update media_versions set size_bytes=$2, sha256=$3 where id=$1', [
    mediaId,
    shortBytes.length,
    sha256(shortBytes),
  ])

  const srv2 = await h.spawnServer()
  const finished = await waitForJob(h.pool, job.id, 15000)
  assert.equal(finished.state, 'done')
  const {
    rows: [doneMv],
  } = await h.pool.query('select processing_state, poster_key, playback_key from media_versions where id=$1', [mediaId])
  assert.equal(doneMv.processing_state, 'ready')
  assert.ok(doneMv.poster_key)
  assert.ok(doneMv.playback_key)
  const posterMeta = await sharp(join(h.filesDir, doneMv.poster_key)).metadata()
  assert.equal(posterMeta.format, 'jpeg')
  assert.equal(posterMeta.width, 160)
  srv2.proc.kill('SIGTERM')
  await once(srv2.proc, 'exit')
})

test('Sharp .timeout({ seconds }) aborts pathological multi-frame GIF in 1 attempt with 0 leaked temp dirs', async (t) => {
  const h = await createTestHarness({ extraEnv: { SHARP_TIMEOUT_SECONDS: '2' } })
  t.after(h.close)

  const gifPath = join(h.root, 'bomb.gif')
  await exec('ffmpeg', [
    '-v', 'error',
    '-f', 'lavfi',
    '-i', 'color=blue:d=33.3:s=500x500:r=30',
    '-vf', 'drawbox=x=40:y=40:w=20:h=20:c=red:t=fill:enable=mod(n\\,2)',
    gifPath,
  ])
  const gifBytes = await readFile(gifPath)

  await h.spawnServer()
  const uid = randomUUID()
  const itemId = randomUUID()
  const mediaId = randomUUID()
  const key = `${uid}/2026/01/${itemId}/v1/original.gif`
  await mkdir(dirname(join(h.filesDir, key)), { recursive: true })
  await writeFile(join(h.filesDir, key), gifBytes)

  await h.pool.query(
    "insert into users(id,email,display_name,password_hash,is_admin) values($1,'gif@example.com','Gif','x',true)",
    [uid],
  )
  await h.pool.query(
    "insert into items(id,owner_id,short_code,type,title,status) values($1,$2,'gif0000001','gif','bomb','processing')",
    [itemId, uid],
  )
  await h.pool.query(
    "insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state) values($1,$2,1,$3,'image/gif',$4,$5,'pending')",
    [mediaId, itemId, key, gifBytes.length, sha256(gifBytes)],
  )

  const t0 = performance.now()
  const {
    rows: [job],
  } = await h.pool.query("insert into jobs(kind,payload,state) values('process_media',$1,'queued') returning id", [
    { mediaId },
  ])
  const done = await waitForJob(h.pool, job.id, 10000)
  const elapsedMs = Math.round(performance.now() - t0)

  assert.equal(done.state, 'failed')
  assert.equal(done.attempts, 1, 'Pathological GIF timeout must fail in 1 attempt, not 5 retries')
  assert.ok(elapsedMs < 6000, `Expected abort near 2s timeout, took ${elapsedMs} ms`)

  const {
    rows: [mv],
  } = await h.pool.query('select processing_state from media_versions where id=$1', [mediaId])
  assert.equal(mv.processing_state, 'failed')

  const leftover = (await readdir(h.tmpDir).catch(() => [])).filter((e) => e.startsWith('job-'))
  assert.deepEqual(leftover, [])
})

test('Pre-multer ownership check rejects unauthorized/nonexistent/deleted POST /items/:id/versions with 0 B written to LUMADO_TMP', async (t) => {
  const h = await createTestHarness()
  t.after(h.close)
  const { origin } = await h.spawnServer()
  const api = origin + '/api/v1'

  async function reqJson(path, { headers = {}, body, method = body ? 'POST' : 'GET' } = {}) {
    const res = await fetch(api + path, {
      method,
      headers: { ...headers, ...(body ? { 'content-type': 'application/json' } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    })
    const data = res.status === 204 ? {} : await res.json()
    return { status: res.status, data, cookie: res.headers.get('set-cookie')?.split(';')[0] }
  }

  // Create admin + second user
  const pass = randomUUID()
  const adminSetup = await reqJson('/auth/setup', {
    body: { email: 'owner@example.com', display_name: 'Owner', password: pass },
  })
  assert.equal(adminSetup.status, 201)
  const adminAuth = { cookie: adminSetup.cookie, 'X-CSRF-Token': adminSetup.data.csrf }
  const adminTok = (await reqJson('/auth/tokens', { headers: adminAuth, body: { name: 'OwnerMac' } })).data.token

  const invite = await reqJson('/auth/invites', { headers: adminAuth, body: {} })
  const inviteToken = new URL(invite.data.invite_url).searchParams.get('invite')
  const user2Reg = await reqJson('/auth/register', {
    body: { email: 'other@example.com', display_name: 'Other', password: pass, invite_token: inviteToken },
  })
  assert.equal(user2Reg.status, 201)
  const user2Auth = { cookie: user2Reg.cookie, 'X-CSRF-Token': user2Reg.data.csrf }
  const user2Tok = (await reqJson('/auth/tokens', { headers: user2Auth, body: { name: 'OtherMac' } })).data.token

  // Owner uploads a legitimate item
  const png = await sharp({ create: { width: 40, height: 40, channels: 4, background: '#ff0000' } }).png().toBuffer()
  const form = new FormData()
  form.append('file', new Blob([png], { type: 'image/png' }), 'a.png')
  form.append('sha256', sha256(png))
  const createdRes = await fetch(api + '/items', {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + adminTok, 'Idempotency-Key': randomUUID() },
    body: form,
  })
  assert.equal(createdRes.status, 201)
  const ownerItem = (await createdRes.json()).item

  // Helper to stream a 20 MiB multipart payload and verify HTTP 404 + 0 B written to LUMADO_TMP
  async function postBigVersion(itemId, bearerToken, sizeMB = 20) {
    const payloadSize = sizeMB * 1024 * 1024
    const boundary = '----LumadoTestBoundary' + randomBytes(8).toString('hex')
    const head = Buffer.from(
      `--${boundary}\r\nContent-Disposition: form-data; name="sha256"\r\n\r\n${'0'.repeat(64)}\r\n` +
        `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="big.bin"\r\nContent-Type: application/octet-stream\r\n\r\n`,
    )
    const tail = Buffer.from(`\r\n--${boundary}--\r\n`)
    const totalLen = head.length + payloadSize + tail.length
    const url = new URL(`${api}/items/${itemId}/versions`)

    return measureTmpPeak(h.tmpDir, () => {
      return new Promise((resolve, reject) => {
        const req = http.request(
          {
            hostname: url.hostname,
            port: url.port,
            path: url.pathname,
            method: 'POST',
            headers: {
              Authorization: 'Bearer ' + bearerToken,
              'Content-Type': `multipart/form-data; boundary=${boundary}`,
              'Content-Length': String(totalLen),
            },
          },
          (res) => {
            const chunks = []
            res.on('data', (c) => chunks.push(c))
            res.on('end', () => {
              resolve({
                status: res.statusCode,
                body: JSON.parse(Buffer.concat(chunks).toString('utf8')),
              })
            })
          },
        )
        let gotResponse = false
        req.on('response', () => {
          gotResponse = true
        })
        req.on('error', (err) => {
          if (!gotResponse) reject(err)
        })
        const chunk = Buffer.alloc(256 * 1024, 0x42)
        let remaining = payloadSize
        req.write(head)
        function pump() {
          while (remaining > 0 && !gotResponse && !req.destroyed) {
            const n = Math.min(chunk.length, remaining)
            remaining -= n
            if (!req.write(n === chunk.length ? chunk : chunk.subarray(0, n))) {
              req.once('drain', pump)
              return
            }
          }
          if (remaining === 0 && !gotResponse && !req.destroyed) req.end(tail)
        }
        pump()
      })
    })
  }

  // 1. Nonexistent item UUID -> 404 NOT_FOUND with 0 B written to LUMADO_TMP
  {
    const { value, maxBytes } = await postBigVersion(randomUUID(), adminTok, 20)
    assert.equal(value.status, 404)
    assert.equal(value.body.error.code, 'NOT_FOUND')
    assert.equal(maxBytes, 0)
  }

  // 2. Unauthorized user posting to owner's item -> 404 NOT_FOUND with 0 B written to LUMADO_TMP
  {
    const { value, maxBytes } = await postBigVersion(ownerItem.id, user2Tok, 20)
    assert.equal(value.status, 404)
    assert.equal(value.body.error.code, 'NOT_FOUND')
    assert.equal(maxBytes, 0)
  }

  // 3. Legitimate owner replacement still works -> 201, version_no = 2
  {
    const repForm = new FormData()
    repForm.append('file', new Blob([png], { type: 'image/png' }), 'b.png')
    repForm.append('sha256', sha256(png))
    const repRes = await fetch(`${api}/items/${ownerItem.id}/versions`, {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + adminTok },
      body: repForm,
    })
    assert.equal(repRes.status, 201)
    assert.equal((await repRes.json()).item.version_no, 2)
  }

  // 4. Soft-deleted item -> 404 NOT_FOUND with 0 B written to LUMADO_TMP
  {
    const del = await reqJson(`/items/${ownerItem.id}`, {
      headers: { Authorization: 'Bearer ' + adminTok },
      method: 'DELETE',
    })
    assert.equal(del.status, 204)
    const { value, maxBytes } = await postBigVersion(ownerItem.id, adminTok, 20)
    assert.equal(value.status, 404)
    assert.equal(value.body.error.code, 'NOT_FOUND')
    assert.equal(maxBytes, 0)
  }
})
