import express from 'express'
import cookieParser from 'cookie-parser'
import { fileURLToPath } from 'node:url'
import { mkdir, readFile } from 'node:fs/promises'
import { appURL, contentURL, db, envMs, migrate, Issue, driver, need } from './core.js'
import { auth, identify, needsSetup } from './auth.js'
import { items, files, previewURL } from './items.js'
import { uploads } from './uploads.js'
import { startWorker } from './worker.js'
import { stage } from './storage.js'

const bucketOrigin = driver === 's3' ? new URL(need('S3_ENDPOINT')).origin : ''
const app = express()
if (process.env.TRUST_PROXY_HOPS) app.set('trust proxy', Number(process.env.TRUST_PROXY_HOPS))
app.disable('x-powered-by')
const html = await readFile(new URL('../public/index.html', import.meta.url), 'utf8')
const assets = new URL('../public/', import.meta.url)
const escape = (x: string) =>
  x.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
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
app.get('/health', async (req, res) => {
  await db.query('select 1')
  res.json({ ready: true })
})
app.get('/app.js', (req, res) => res.sendFile(fileURLToPath(new URL('./web/app.js', import.meta.url))))
app.use(express.static(fileURLToPath(assets), { index: false, redirect: false }))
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
app.get(['/', '/setup', '/login', '/register', '/settings'], async (req, res) => {
  const setup = await needsSetup()
  if (setup && req.path !== '/setup') {
    res.redirect('/setup')
    return
  }
  if (!setup && req.path === '/setup') {
    res.status(403).send('Setup is complete. <a href="/">Sign in</a>')
    return
  }
  res.type('html').send(html)
})
app.get(/^\/([A-Za-z0-9]{10})$/, cookieParser(), identify, async (req, res) => {
  const i = (
    await db.query('select * from items where short_code=$1 and deleted_at is null', [req.params[0]])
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
  res.type('html').send(html.replace('<!--meta-->', () => meta))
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
const shutdownGraceMs = envMs('SHUTDOWN_GRACE_MS', 5000, 50, 60000)
let closing = false
async function close() {
  if (closing) return
  closing = true
  stop?.()
  if (server) {
    await new Promise<void>((resolve) => {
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
    })
  }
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
