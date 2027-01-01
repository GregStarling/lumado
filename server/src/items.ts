import express from 'express'
import { pipeline } from 'node:stream/promises'
import { randomUUID } from 'node:crypto'
import { rateLimit, type ClientRateLimitInfo, type Options, type Store } from 'express-rate-limit'
import { hashPassword, verifyPassword } from './argon.js'
import { anon, check, contentURL, cookies, db, field, owner, password, sign, tx } from './core.js'
import { stream } from './storage.js'
import { summary } from './uploads.js'
export const items = express.Router()
export const files = express.Router()

export class BoundedRateLimitStore implements Store {
  localKeys = true
  private windowMs = 60000
  private entries = new Map<string, { totalHits: number; resetTime: Date }>()
  private timer?: NodeJS.Timeout

  constructor(public readonly maxKeys = 10000) {}

  get size() {
    return this.entries.size
  }

  init(options: Options) {
    this.windowMs = options.windowMs
    if (this.timer) clearInterval(this.timer)
    this.timer = setInterval(() => this.pruneExpired(Date.now()), Math.max(1000, this.windowMs))
    this.timer.unref()
  }

  private pruneExpired(now: number) {
    for (const [k, v] of this.entries) {
      if (v.resetTime.getTime() <= now) this.entries.delete(k)
    }
  }

  get(key: string): ClientRateLimitInfo | undefined {
    const entry = this.entries.get(key)
    if (!entry) return undefined
    if (entry.resetTime.getTime() <= Date.now()) {
      this.entries.delete(key)
      return undefined
    }
    return { totalHits: entry.totalHits, resetTime: entry.resetTime }
  }

  increment(key: string): ClientRateLimitInfo {
    const now = Date.now()
    const existing = this.entries.get(key)
    if (existing && existing.resetTime.getTime() > now) {
      existing.totalHits++
      // Refresh recency so actively rate-limited keys are not evicted by one-shot key spray.
      this.entries.delete(key)
      this.entries.set(key, existing)
      return { totalHits: existing.totalHits, resetTime: existing.resetTime }
    }
    if (existing) this.entries.delete(key)
    if (this.entries.size >= this.maxKeys) {
      const target = Math.max(0, this.maxKeys - Math.max(1, Math.min(64, Math.floor(this.maxKeys / 100))))
      for (const oldest of this.entries.keys()) {
        this.entries.delete(oldest)
        if (this.entries.size <= target) break
      }
    }
    const fresh = { totalHits: 1, resetTime: new Date(now + this.windowMs) }
    this.entries.set(key, fresh)
    return { totalHits: fresh.totalHits, resetTime: fresh.resetTime }
  }

  decrement(key: string) {
    const entry = this.entries.get(key)
    if (entry && entry.resetTime.getTime() > Date.now() && entry.totalHits > 0) entry.totalHits--
  }

  resetKey(key: string) {
    this.entries.delete(key)
  }

  resetAll() {
    this.entries.clear()
  }

  shutdown() {
    if (this.timer) {
      clearInterval(this.timer)
      this.timer = undefined
    }
  }
}

const limiter = (limit: number) =>
  rateLimit({
    windowMs: 60000,
    limit,
    store: new BoundedRateLimitStore(10000),
    message: { error: { code: 'RATE_LIMIT', message: 'Wait one minute and try again.', details: {} } },
  })
items.use('/share/:code', limiter(240))
const unlockLimit = rateLimit({
  windowMs: 60000,
  limit: 10,
  store: new BoundedRateLimitStore(10000),
  keyGenerator: (req) => String(req.params.code),
  message: { error: { code: 'RATE_LIMIT', message: 'Wait a minute before trying again.', details: {} } },
})
const signedCookie = (item: any) => sign('unlock', item.id, item.password_hash)
function rights(req: express.Request, i: any) {
  check(i && !i.deleted_at, 404, 'NOT_FOUND')
  const uid = req.res?.locals.user?.id
  if (uid === i.owner_id) return true
  check(!i.expires_at || i.expires_at > new Date(), 410, 'LINK_EXPIRED')
  check(i.visibility !== 'private', uid ? 403 : 401, uid ? 'PRIVATE' : 'SIGN_IN_REQUIRED')
  if (i.visibility === 'password')
    check(req.cookies['g_' + i.short_code] === signedCookie(i), 401, 'PASSWORD_REQUIRED')
  return false
}
function url(i: any, role: string, own = false, version = i.current_version) {
  const exp = Date.now() + 600000,
    scope = own ? 'owner' : 'viewer'
  const sig = sign('media', i.id, version, role, exp, scope, i.version_lock)
  return (
    contentURL.origin +
    '/media/' +
    i.id +
    '/' +
    version +
    '/' +
    role +
    '?expires=' +
    exp +
    '&scope=' +
    scope +
    '&sig=' +
    sig
  )
}
export function previewURL(i: any, own = false) {
  return i.type === 'file' ? null : url(i, i.type === 'video' ? 'poster' : 'thumb', own)
}
files.get('/media/:id/:version/:role', async (req, res) => {
  const { id, role } = req.params,
    version = Number(req.params.version),
    exp = Number(req.query.expires),
    scope = req.query.scope
  check(['view', 'thumb', 'poster', 'download'].includes(role) && exp > Date.now(), 403, 'INVALID_LINK')
  const i = (await db.query('select * from items where id=$1 and deleted_at is null', [id])).rows[0]
  check(i, 404, 'NOT_FOUND')
  check(sign('media', i.id, version, role, exp, scope, i.version_lock) === req.query.sig, 403, 'STALE_LINK')
  check(
    scope === 'owner' || (version === i.current_version && (!i.expires_at || i.expires_at > new Date())),
    410,
    'LINK_EXPIRED',
  )
  check(role !== 'download' || scope === 'owner' || i.download_enabled, 403, 'DOWNLOAD_DISABLED')
  const v = (
    await db.query(
      "select * from media_versions where item_id=$1 and version_no=$2 and processing_state='ready'",
      [id, version],
    )
  ).rows[0]
  const asset = v?.renditions[role === 'download' ? 'view' : role]
  check(asset, 404, 'NOT_FOUND')
  const attachment = role === 'download' || asset.mime === 'application/octet-stream'
  check(!attachment || i.download_enabled || scope === 'owner', 403, 'DOWNLOAD_DISABLED')
  const extension = asset.key.split('.').at(-1)
  res.set({
    'Content-Type': asset.mime,
    'Content-Disposition':
      (attachment ? 'attachment' : 'inline') + '; filename="lumado-' + i.short_code + '.' + extension + '"',
    'Content-Security-Policy': "default-src 'none'; sandbox",
    'Accept-Ranges': 'bytes',
    'Cache-Control': 'private, no-store',
  })
  const wanted = req.range(asset.bytes)
  let range
  if (wanted !== undefined) {
    if (typeof wanted === 'number' || wanted.type !== 'bytes' || wanted.length !== 1) {
      res
        .set('Content-Range', 'bytes */' + asset.bytes)
        .status(416)
        .end()
      return
    }
    range = wanted[0]
    res.status(206).set('Content-Range', 'bytes ' + range.start + '-' + range.end + '/' + asset.bytes)
  }
  res.set('Content-Length', String(range ? range.end - range.start + 1 : asset.bytes))
  if (req.method === 'HEAD') {
    res.end()
    return
  }
  await pipeline(await stream(asset.key, range), res)
})
async function details(i: any, own: boolean, version = i.current_version) {
  const v = (
    await db.query('select * from media_versions where item_id=$1 and version_no=$2', [i.id, version])
  ).rows[0]
  check(v, 404, 'VERSION_NOT_FOUND')
  const get = (role: string) => url(i, role, own, version)
  const ready = v.processing_state === 'ready',
    r = v.renditions
  const type = ready
    ? r.poster
      ? 'video'
      : r.thumb
        ? r.view.mime === 'image/gif'
          ? 'gif'
          : 'image'
        : 'file'
    : i.type
  const data = {
    id: i.id,
    short_code: i.short_code,
    title: i.title,
    type,
    status: v.processing_state === 'pending' ? 'processing' : v.processing_state,
    created_at: v.created_at,
    download_enabled: i.download_enabled,
    current_version: i.current_version,
    version_no: version,
    owner: own,
    width: v.width,
    height: v.height,
    duration_ms: v.duration_ms,
    media_url: ready && (type !== 'file' || own || i.download_enabled) ? get('view') : null,
    poster_url: r.poster ? get('poster') : null,
    thumb_url: r.thumb ? get('thumb') : null,
    download_url: ready && (i.download_enabled || own) ? get('download') : null,
  }
  if (!own) return data
  return {
    ...summary(i),
    ...data,
    versions: (
      await db.query(
        'select version_no,processing_state from media_versions where item_id=$1 order by version_no desc',
        [i.id],
      )
    ).rows,
    media_version: {
      id: v.id,
      version_no: v.version_no,
      sha256: v.sha256,
      mime_type: v.mime_type,
      size_bytes: v.size_bytes,
      error_message: v.error_message,
      processing_state: v.processing_state,
    },
  }
}
async function getOwner(req: express.Request) {
  const i = (
    await db.query('select * from items where id=$1 and owner_id=$2 and deleted_at is null', [
      req.params.id,
      owner(req),
    ])
  ).rows[0]
  check(i, 404, 'NOT_FOUND')
  return i
}
items.get('/items', async (req, res) => {
  const count = Math.min(100, Math.max(1, Number(req.query.limit) || 30)),
    uid = owner(req)
  const type = typeof req.query.type === 'string' && req.query.type ? req.query.type : null
  const q = String(req.query.q || '').slice(0, 512)
  const cursor = typeof req.query.cursor === 'string' && req.query.cursor ? req.query.cursor : null
  const params: unknown[] = [uid]
  const where = ['owner_id=$1', 'deleted_at is null']
  if (type) {
    params.push(type)
    where.push(`type=$${params.length}`)
  }
  if (q) {
    params.push('%' + q + '%')
    where.push(`title ilike $${params.length}`)
  }
  if (cursor) {
    params.push(cursor)
    where.push(`(created_at,id)<(select created_at,id from items where id=$${params.length} and owner_id=$1)`)
  }
  params.push(count + 1)
  const result = (
    await db.query(
      `select * from items where ${where.join(' and ')} order by created_at desc,id desc limit $${params.length}`,
      params,
    )
  ).rows
  res.json({
    items: result
      .slice(0, count)
      .map((i) => ({ ...summary(i), thumbnail: i.status === 'ready' ? previewURL(i, true) : null })),
    next_cursor: result.length > count ? result[count - 1].id : null,
  })
})
items.get('/items/:id', async (req, res) => {
  const i = await getOwner(req)
  res.json(await details(i, true, Number(req.query.version) || i.current_version))
})
items.patch('/items/:id', async (req, res) => {
  const i = await getOwner(req),
    b = req.body || {}
  const title = field(b.title ?? i.title, 512, 0),
    visibility = b.visibility ?? i.visibility
  const expires = b.expires_at === undefined ? i.expires_at : b.expires_at,
    download = b.download_enabled ?? i.download_enabled
  check(
    typeof download === 'boolean' &&
      ['private', 'public', 'password'].includes(visibility) &&
      (!expires || Number.isFinite(Date.parse(expires))),
  )
  const hash =
    visibility === 'password'
      ? b.password
        ? await hashPassword(password(b.password))
        : i.password_hash
      : null
  check(visibility !== 'password' || hash, 400, 'NEW_PASSWORD_REQUIRED')
  const match = Number(req.get('if-match')?.replaceAll('"', ''))
  check(match === i.version_lock, 409, 'STALE_VERSION')
  const row = (
    await db.query(
      `update items set title=$2,visibility=$3,password_hash=$4,expires_at=$5,download_enabled=$6,version_lock=version_lock+1,updated_at=now()
 where id=$1 and version_lock=$7 and deleted_at is null returning *`,
      [i.id, title, visibility, hash, expires, download, match],
    )
  ).rows[0]
  check(row, 409, 'STALE_VERSION')
  res.json(summary(row))
})
items.delete('/items/:id', async (req, res) => {
  const uid = owner(req)
  await db.query(
    'update items set deleted_at=now(),version_lock=version_lock+1 where id=$1 and owner_id=$2 and deleted_at is null',
    [req.params.id, uid],
  )
  res.status(204).end()
})
const byCode = async (req: express.Request) =>
  (await db.query('select * from items where short_code=$1', [req.params.code])).rows[0]
items.get('/share/:code', async (req, res) => {
  const i = await byCode(req)
  res.json(await details(i, rights(req, i)))
})
items.post('/share/:code/unlock', limiter(20), unlockLimit, async (req, res) => {
  const i = await byCode(req)
  check(i && !i.deleted_at && i.visibility === 'password', 404, 'NOT_FOUND')
  check(!i.expires_at || i.expires_at > new Date(), 410, 'LINK_EXPIRED')
  check(
    typeof req.body?.password === 'string' && (await verifyPassword(i.password_hash, req.body.password)),
    403,
    'INCORRECT_PASSWORD',
  )
  res.cookie('g_' + i.short_code, signedCookie(i), { ...cookies, maxAge: 86400000 }).json({ unlocked: true })
})
async function commentItem(req: express.Request) {
  const i = (await db.query('select * from items where id=$1', [req.params.id])).rows[0]
  const own = rights(req, i)
  const version = Number(req.query.version || req.body?.version_no || i.current_version)
  check(own || version === i.current_version, 409, 'REFRESH_VERSION')
  return { i, own, version }
}
items.get('/items/:id/comments', async (req, res) => {
  const { i, version } = await commentItem(req)
  const result = await db.query(
    'select id,parent_id,body,author_name,version_no,timestamp_ms,resolved,created_at from comments where item_id=$1 and version_no=$2 order by created_at asc',
    [i.id, version],
  )
  res.json({ comments: result.rows })
})
items.post('/items/:id/comments', limiter(60), async (req, res) => {
  const { i, version } = await commentItem(req),
    user = res.locals.user
  check(user || anon, 401, 'SIGN_IN_REQUIRED')
  const b = req.body || {},
    text = field(b.body, 4096),
    stamp = b.timestamp_ms ?? null
  const v = (
    await db.query('select duration_ms from media_versions where item_id=$1 and version_no=$2', [
      i.id,
      version,
    ])
  ).rows[0]
  check(
    v &&
      (stamp === null || (v.duration_ms && Number.isInteger(stamp) && stamp >= 0 && stamp <= v.duration_ms)),
    400,
    'INVALID_TIMESTAMP',
  )
  if (b.parent_id)
    check(
      (
        await db.query('select 1 from comments where id=$1 and item_id=$2 and version_no=$3', [
          b.parent_id,
          i.id,
          version,
        ])
      ).rowCount,
      400,
      'INVALID_PARENT',
    )
  const id = randomUUID()
  await db.query(
    'insert into comments(id,item_id,version_no,author_id,author_name,parent_id,body,timestamp_ms) values($1,$2,$3,$4,$5,$6,$7,$8)',
    [id, i.id, version, user?.id, user?.display_name || 'Guest', b.parent_id, text, stamp],
  )
  res.status(201).json({ id })
})
items.patch('/items/:id/comments/:comment', async (req, res) => {
  const i = await getOwner(req),
    resolved = req.body?.resolved
  check(typeof resolved === 'boolean')
  check(
    (
      await db.query('update comments set resolved=$1 where item_id=$2 and id=$3', [
        resolved,
        i.id,
        req.params.comment,
      ])
    ).rowCount,
    404,
    'NOT_FOUND',
  )
  res.json({ resolved })
})
items.post('/share/:code/events', async (req, res) => {
  const i = await byCode(req)
  rights(req, i)
  if (
    req.query.preview === '1' ||
    /bot|crawler|spider|headless|unfurl|slack|twitter|discord|facebookexternalhit|linkedin/i.test(
      req.get('user-agent') || '',
    )
  ) {
    res.status(204).end()
    return
  }
  const b = req.body || {},
    started = b.event_type === 'started',
    session = field(b.session_id, 128)
  check(started || ['heartbeat', 'ended'].includes(b.event_type))
  const watch = Math.round(Number(b.watch_ms) || 0),
    pct = Math.round(Number(b.completion_pct) || 0)
  check(watch >= 0 && watch <= 2147483647 && pct >= 0 && pct <= 100)
  const hash = sign('ip', new Date().toISOString().slice(0, 10), req.ip)
  await tx(async (c) => {
    await c.query('select pg_advisory_xact_lock(hashtextextended($1,0))', [i.id + session])
    const prev = (
      await c.query(
        "select id,completion_pct from view_events where item_id=$1 and session_id=$2 and updated_at>now()-interval '30 minutes' order by id desc limit 1 for update",
        [i.id, session],
      )
    ).rows[0]
    if (started) {
      await c.query(
        'insert into view_events(item_id,viewer_id,session_id,ip_hash,device_type) values($1,$2,$3,$4,$5)',
        [
          i.id,
          res.locals.user?.id,
          session,
          hash,
          /Mobile/i.test(req.get('user-agent') || '') ? 'mobile' : 'desktop',
        ],
      )
      await c.query(
        'update items set total_views=total_views+1,unique_views=unique_views+$2,completion_pct_count=completion_pct_count+1 where id=$1',
        [i.id, prev ? 0 : 1],
      )
    } else if (prev) {
      await c.query(
        'update view_events set watch_ms=greatest(watch_ms,$2),completion_pct=greatest(completion_pct,$3),updated_at=now() where id=$1',
        [prev.id, watch, pct],
      )
      const delta = pct - Number(prev.completion_pct)
      if (delta > 0) {
        await c.query('update items set completion_pct_sum=completion_pct_sum+$2 where id=$1', [i.id, delta])
      }
    }
  })
  res.status(204).end()
})
items.get('/items/:id/analytics', async (req, res) => {
  const i = await getOwner(req)
  const rows = (
    await db.query(
      'select created_at,watch_ms,completion_pct,device_type from view_events where item_id=$1 order by id desc limit 30',
      [i.id],
    )
  ).rows
  const sum = BigInt(i.completion_pct_sum || 0)
  const count = BigInt(i.completion_pct_count || 0)
  res.json({
    total_views: Number(i.total_views),
    unique_views: Number(i.unique_views),
    avg_completion_pct: count > 0n ? Number((sum * 2n + count) / (count * 2n)) : 0,
    recent_views: rows,
  })
})
