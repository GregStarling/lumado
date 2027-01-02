import express from 'express'
import cookieParser from 'cookie-parser'
import { createHash } from 'node:crypto'
import { fileURLToPath } from 'node:url'
import { mkdir, readFile } from 'node:fs/promises'
import {
  brotliCompressSync,
  constants as zlibConstants,
  createBrotliCompress,
  createGzip,
  gzipSync,
} from 'node:zlib'
import {
  anon,
  appURL,
  contentURL,
  db,
  envMs,
  etagMatches,
  migrate,
  Issue,
  driver,
  need,
  signup,
} from './core.js'
import { auth, identify, needsSetup } from './auth.js'
import { details, items, files, previewURL, tryRights } from './items.js'
import { uploads } from './uploads.js'
import { startWorker } from './worker.js'
import { stage } from './storage.js'

const bucketOrigin = driver === 's3' ? new URL(need('S3_ENDPOINT')).origin : ''
const app = express()
if (process.env.TRUST_PROXY_HOPS) app.set('trust proxy', Number(process.env.TRUST_PROXY_HOPS))
app.disable('x-powered-by')
const html = await readFile(new URL('../public/index.html', import.meta.url), 'utf8')
const assets = new URL('../public/', import.meta.url)
const staticCache = 'public, max-age=300, must-revalidate'

type PrecompressedVariant = { body: Buffer; etag: string; encoding?: 'br' | 'gzip' }
type PrecompressedAsset = {
  contentType: string
  raw: PrecompressedVariant
  br: PrecompressedVariant
  gzip: PrecompressedVariant
}
async function preloadAsset(url: URL, contentType: string): Promise<PrecompressedAsset> {
  const raw = await readFile(url)
  const br = brotliCompressSync(raw, {
    params: {
      [zlibConstants.BROTLI_PARAM_QUALITY]: 11,
      [zlibConstants.BROTLI_PARAM_MODE]: zlibConstants.BROTLI_MODE_TEXT,
    },
  })
  const gzip = gzipSync(raw, { level: 9 })
  const tag = (buf: Buffer) => '"' + createHash('sha256').update(buf).digest('base64url').slice(0, 16) + '"'
  return {
    contentType,
    raw: { body: raw, etag: tag(raw) },
    br: { body: br, etag: tag(br), encoding: 'br' },
    gzip: { body: gzip, etag: tag(gzip), encoding: 'gzip' },
  }
}

const precompressedAssets = new Map<string, PrecompressedAsset>([
  ['/app.js', await preloadAsset(new URL('./web/app.js', import.meta.url), 'text/javascript; charset=utf-8')],
  [
    '/hash-worker.js',
    await preloadAsset(new URL('./web/hash-worker.js', import.meta.url), 'text/javascript; charset=utf-8'),
  ],
  ['/style.css', await preloadAsset(new URL('../public/style.css', import.meta.url), 'text/css; charset=utf-8')],
  ['/mark.svg', await preloadAsset(new URL('../public/mark.svg', import.meta.url), 'image/svg+xml')],
])

const escape = (x: string) =>
  x.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')

function safeJsonScript(data: unknown) {
  const encoded = JSON.stringify(data)
    .replaceAll('<', '\\u003c')
    .replaceAll('\u2028', '\\u2028')
    .replaceAll('\u2029', '\\u2029')
  return '<script id="lumado-boot" type="application/json">' + encoded + '</script>'
}

app.use((req, res, next) => {
  res.set({
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'no-referrer',
    'Cache-Control': 'no-store',
  })
  if (req.get('host') === contentURL.host)
    return files(req, res, (err?: any) => (err ? next(err) : res.status(404).end()))
  if (req.get('host') !== appURL.host) {
    res.status(421).end()
    return
  }
  res.set(
    'Content-Security-Policy',
    `default-src 'self'; img-src 'self' ${contentURL.origin}; media-src ${contentURL.origin}; connect-src 'self' ${bucketOrigin}; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'`,
  )
  next()
})

const compressibleType = /^(?:text\/|application\/(?:json|javascript|xml)|image\/svg\+xml)/i
const minCompressBytes = 1024

function chooseEncoding(header: string | undefined): 'br' | 'gzip' | null {
  if (!header) return null
  let brQ = 0,
    gzipQ = 0,
    starQ = -1
  for (const raw of header.split(',')) {
    const [namePart, ...params] = raw.trim().toLowerCase().split(';')
    const name = namePart.trim()
    if (!name) continue
    let q = 1
    for (const p of params) {
      const [k, v] = p.split('=').map((s) => s.trim())
      if (k === 'q') {
        const parsed = Number(v)
        q = Number.isFinite(parsed) ? parsed : 0
      }
    }
    if (name === 'br') brQ = q
    else if (name === 'gzip') gzipQ = q
    else if (name === '*') starQ = q
  }
  if (brQ === 0 && starQ > 0 && !/\bbr\b/i.test(header)) brQ = starQ
  if (gzipQ === 0 && starQ > 0 && !/\bgzip\b/i.test(header)) gzipQ = starQ
  if (brQ > 0 && brQ >= gzipQ) return 'br'
  if (gzipQ > 0) return 'gzip'
  return null
}

const compress: express.RequestHandler = (req, res, next) => {
  if (req.method === 'HEAD') return next()
  const encoding = chooseEncoding(req.headers['accept-encoding'])
  const origWrite = res.write.bind(res)
  const origEnd = res.end.bind(res)
  let decided = false
  let encoder: ReturnType<typeof createBrotliCompress> | ReturnType<typeof createGzip> | null = null
  let pending: Buffer[] = []
  let pendingBytes = 0
  const toBuf = (chunk: any, enc?: BufferEncoding) =>
    Buffer.isBuffer(chunk) ? chunk : typeof chunk === 'string' ? Buffer.from(chunk, enc) : Buffer.from(chunk)
  const isCompressible = () => {
    if (res.statusCode < 200 || res.statusCode === 204 || res.statusCode === 304) return false
    if (res.getHeader('content-encoding') || res.getHeader('content-range')) return false
    const ct = String(res.getHeader('content-type') || '')
    return compressibleType.test(ct)
  }
  const startCompression = () => {
    decided = true
    res.removeHeader('content-length')
    res.setHeader('content-encoding', encoding!)
    res.vary('Accept-Encoding')
    const etag = res.getHeader('etag')
    if (typeof etag === 'string' && etag.startsWith('"')) res.setHeader('etag', 'W/' + etag)
    encoder =
      encoding === 'br'
        ? createBrotliCompress({ params: { [zlibConstants.BROTLI_PARAM_QUALITY]: 4 } })
        : createGzip({ level: 6 })
    let resDraining = false
    encoder.on('data', (chunk) => {
      if (!origWrite(chunk) && encoder) {
        encoder.pause()
        resDraining = true
        res.once('drain', () => {
          resDraining = false
          encoder?.resume()
        })
      }
    })
    encoder.on('drain', () => {
      if (!resDraining) res.emit('drain')
    })
    encoder.on('end', () => origEnd())
    encoder.on('error', () => res.destroy())
    res.once('close', () => encoder?.destroy())
    for (const buf of pending) encoder.write(buf)
    pending = []
    pendingBytes = 0
  }
  const passThrough = () => {
    decided = true
    for (const buf of pending) origWrite(buf)
    pending = []
    pendingBytes = 0
  }
  res.write = ((chunk: any, encOrCb?: any, cb?: any) => {
    const enc = typeof encOrCb === 'string' ? (encOrCb as BufferEncoding) : undefined
    const done = typeof encOrCb === 'function' ? encOrCb : cb
    if (!decided) {
      if (res.headersSent || !encoding || !isCompressible()) {
        passThrough()
        return origWrite(chunk, encOrCb, cb)
      }
      const cl = Number(res.getHeader('content-length'))
      if (Number.isFinite(cl) && cl < minCompressBytes) {
        res.vary('Accept-Encoding')
        passThrough()
        return origWrite(chunk, encOrCb, cb)
      }
      const buf = toBuf(chunk, enc)
      if (Number.isFinite(cl) && cl >= minCompressBytes) {
        startCompression()
        return encoder!.write(buf, done)
      }
      pending.push(buf)
      pendingBytes += buf.length
      if (pendingBytes >= minCompressBytes) {
        startCompression()
        if (done) done()
        return true
      }
      if (done) done()
      return true
    }
    if (encoder) return encoder.write(toBuf(chunk, enc), done)
    return origWrite(chunk, encOrCb, cb)
  }) as typeof res.write
  res.end = ((chunk?: any, encOrCb?: any, cb?: any) => {
    const hasChunk = chunk !== undefined && chunk !== null && typeof chunk !== 'function'
    const enc = typeof encOrCb === 'string' ? (encOrCb as BufferEncoding) : undefined
    const done = typeof chunk === 'function' ? chunk : typeof encOrCb === 'function' ? encOrCb : cb
    const buf = hasChunk ? toBuf(chunk, enc) : undefined
    if (!decided) {
      const total = pendingBytes + (buf ? buf.length : 0)
      if (!res.headersSent && isCompressible()) res.vary('Accept-Encoding')
      if (!res.headersSent && encoding && total >= minCompressBytes && isCompressible()) {
        if (buf) pending.push(buf)
        startCompression()
        encoder!.end(done)
        return res
      }
      passThrough()
      return buf ? origEnd(buf, done) : origEnd(done)
    }
    if (encoder) {
      if (buf) encoder.write(buf)
      encoder.end(done)
      return res
    }
    return origEnd(chunk, encOrCb, cb)
  }) as typeof res.end
  next()
}

app.get(['/app.js', '/hash-worker.js', '/style.css', '/mark.svg'], (req, res) => {
  const asset = precompressedAssets.get(req.path)!
  const enc = chooseEncoding(req.headers['accept-encoding'])
  const variant = enc === 'br' ? asset.br : enc === 'gzip' ? asset.gzip : asset.raw
  res.setHeader('Content-Type', asset.contentType)
  res.setHeader('Cache-Control', staticCache)
  res.setHeader('Vary', 'Accept-Encoding')
  res.setHeader('ETag', variant.etag)
  if (variant.encoding) res.setHeader('Content-Encoding', variant.encoding)
  if (etagMatches(req.headers['if-none-match'], variant.etag)) {
    res.status(304).end()
    return
  }
  res.setHeader('Content-Length', String(variant.body.length))
  if (req.method === 'HEAD') {
    res.status(200).end()
    return
  }
  res.status(200).end(variant.body)
})

app.use(compress)

app.get('/health', async (req, res) => {
  await db.query('select 1')
  res.json({ ready: true })
})

app.use(
  express.static(fileURLToPath(assets), {
    index: false,
    redirect: false,
    etag: true,
    setHeaders: (res, filePath) => {
      if (/\.(?:js|css|svg)$/i.test(filePath)) res.set('Cache-Control', staticCache)
    },
  }),
)

app.use(
  '/api/v1',
  cookieParser(),
  express.json({
    limit: '64kb',
    type: (req) => req.method !== 'PUT' && !!req.headers['content-type']?.startsWith('application/json'),
  }),
  identify,
)
app.use('/api/v1/auth', auth)
app.use('/api/v1', items, uploads)

app.get(['/', '/setup', '/login', '/register', '/settings'], cookieParser(), identify, async (req, res) => {
  const setup = await needsSetup()
  if (setup && req.path !== '/setup') {
    res.redirect('/setup')
    return
  }
  if (!setup && req.path === '/setup') {
    res.status(403).send('Setup is complete. <a href="/">Sign in</a>')
    return
  }
  const boot = {
    auth: {
      setup_required: setup,
      signup_allowed: signup,
      anonymous_comments: anon,
      user: res.locals.user || null,
      csrf: res.locals.csrf,
    },
  }
  res.type('html').send(html.replace('<!--meta-->', () => safeJsonScript(boot)))
})

app.get(/^\/([A-Za-z0-9]{10})$/, cookieParser(), identify, async (req, res) => {
  const i = (
    await db.query(
      `select i.*, mv.thumb_key
       from items i
       left join media_versions mv on mv.item_id=i.id and mv.version_no=i.current_version
       where i.short_code=$1 and i.deleted_at is null`,
      [req.params[0]],
    )
  ).rows[0]
  if (!i) {
    res.status(404).send('This link is unavailable.')
    return
  }
  if (i.expires_at && i.expires_at <= new Date() && res.locals.user?.id !== i.owner_id) res.status(410)
  let meta = ''
  if (i.visibility === 'public' && i.status === 'ready' && (!i.expires_at || i.expires_at > new Date())) {
    meta = '<meta property="og:title" content="' + escape(i.title) + '">'
    const image = previewURL(i)
    if (image) meta += '<meta property="og:image" content="' + escape(image) + '">'
  }
  const boot: Record<string, unknown> = {
    auth: {
      setup_required: false,
      signup_allowed: signup,
      anonymous_comments: anon,
      user: res.locals.user || null,
      csrf: res.locals.csrf,
    },
  }
  const access = tryRights(req, i)
  if (access.ok) {
    const requestedVersion = Number(req.query.version)
    const version = access.own && Number.isInteger(requestedVersion) && requestedVersion > 0
      ? requestedVersion
      : i.current_version
    try {
      boot.item = await details(i, access.own, version)
    } catch {
      // Fall back to client-side API fetch if requested version is invalid/missing.
    }
  }
  res.type('html').send(html.replace('<!--meta-->', () => meta + safeJsonScript(boot)))
})

app.use((req, res) => {
  res.status(404).json({ error: { code: 'NOT_FOUND', message: 'Not found.', details: {} } })
})

const errors: express.ErrorRequestHandler = (e, req, res, next) => {
  if (res.headersSent) {
    res.destroy()
    return
  }
  const issue =
    e instanceof Issue
      ? e
      : e.code === '23505'
        ? new Issue(409, 'ALREADY_EXISTS')
        : e.code === 'LIMIT_FILE_SIZE' || e.status === 413
          ? new Issue(413, 'TOO_LARGE')
          : e.name === 'MulterError' || String(e.code).startsWith('22') || e.status === 400
            ? new Issue(400, 'INVALID_REQUEST')
            : new Issue(500, 'SERVER_ERROR', 'Could not complete this request. Try again.')
  if (issue.status === 500) console.error('Request failed', e.name, e.code, e.stack?.split('\n')[1])
  res.status(issue.status).json({ error: { code: issue.code, message: issue.message, details: {} } })
}
app.use(errors)

await mkdir(stage, { recursive: true, mode: 0o700 })
await migrate()
const role = process.env.ROLE || 'all'
const stop = role === 'web' ? undefined : startWorker()
const server =
  role === 'worker'
    ? undefined
    : app.listen(Number(process.env.PORT || 8080), process.env.BIND || '127.0.0.1', () =>
        console.log('Lumado listening at ' + appURL.origin),
      )
if (server) {
  // Disable Node's 300s default requestTimeout so Slow 3G large uploads never get killed mid-part.
  server.requestTimeout = 0
  server.headersTimeout = 60_000
}

const shutdownGraceMs = envMs('SHUTDOWN_GRACE_MS', 5000, 50, 60000)
let closing = false
async function close() {
  if (closing) return
  closing = true
  const tasks: Promise<unknown>[] = []
  if (stop) {
    tasks.push(
      Promise.race([
        stop().catch((err: any) => console.error('Worker stop error:', err?.code || err?.message || err)),
        new Promise<void>((resolve) => {
          const t = setTimeout(resolve, shutdownGraceMs)
          t.unref()
        }),
      ]),
    )
  }
  if (server) {
    tasks.push(
      new Promise<void>((resolve) => {
        let done = false
        const finish = () => {
          if (done) return
          done = true
          clearTimeout(timer)
          resolve()
        }
        const timer = setTimeout(() => {
          server.closeAllConnections?.()
          finish()
        }, shutdownGraceMs)
        timer.unref()
        server.close(finish)
        server.closeIdleConnections?.()
      }),
    )
  }
  await Promise.all(tasks)
  const dbCloseTimeoutMs = Math.min(shutdownGraceMs, 3000)
  let dbCloseTimer: NodeJS.Timeout | undefined
  const dbClosed = await Promise.race([
    db
      .end()
      .then(() => true)
      .catch((err: any) => {
        console.error('PG pool close error:', err?.code || err?.message || err)
        return true
      }),
    new Promise<boolean>((resolve) => {
      dbCloseTimer = setTimeout(() => resolve(false), dbCloseTimeoutMs)
      dbCloseTimer.unref()
    }),
  ])
  if (dbCloseTimer) clearTimeout(dbCloseTimer)
  if (!dbClosed) {
    console.error(`PG pool close timed out after ${dbCloseTimeoutMs}ms; forcing exit`)
    process.exit(0)
  }
}
process.once('SIGINT', close)
process.once('SIGTERM', close)
