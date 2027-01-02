import pg from 'pg'
import { createHash, createHmac, randomBytes, randomInt } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import type { Request } from 'express'
import type { ClientRateLimitInfo, Options as RateLimitOptions, Store as RateLimitStore } from 'express-rate-limit'

export function need(key: string) {
  const value = process.env[key]
  if (!value) throw Error(key + ' required')
  return value
}
function origin(name: string) {
  const url = new URL(need(name))
  if (
    url.origin !== need(name) ||
    !(
      url.protocol === 'https:' ||
      (url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname))
    )
  )
    throw Error(
      'Set ' + name + ' to an HTTPS origin without a trailing slash. Plain HTTP is allowed on loopback only.',
    )
  return url
}
export const appURL = origin('APP_ORIGIN'),
  contentURL = origin('CONTENT_ORIGIN')
if (appURL.hostname === contentURL.hostname) throw Error('Use separate hostnames for app and media.')
const secret = need('APP_SECRET')
if (Buffer.byteLength(secret) < 32) throw Error('APP_SECRET requires 32 random bytes or more')

export function parsePoolMax(raw = process.env.PG_POOL_MAX): number {
  if (raw === undefined || raw.trim() === '') return 20
  const n = Number(raw)
  if (!Number.isFinite(n) || !Number.isInteger(n)) return 20
  return Math.min(100, Math.max(5, n))
}
export function envMs(name: string, fallback: number, min = 1000, max = 3_600_000) {
  const raw = process.env[name]?.trim()
  if (!raw) return fallback
  const n = Number(raw)
  return Number.isFinite(n) ? Math.min(max, Math.max(min, Math.trunc(n))) : fallback
}
export const poolMax = parsePoolMax()
export const db = new pg.Pool({
  connectionString: need('DATABASE_URL'),
  connectionTimeoutMillis: 10000,
  max: poolMax,
  keepAlive: true,
  keepAliveInitialDelayMillis: 10000,
  query_timeout: envMs('PG_QUERY_TIMEOUT_MS', 30000),
})
db.on('error', (err: any) => {
  console.error('PG pool idle client error:', err?.code || err?.message || err)
})

export type Client = pg.PoolClient

function isBrokenClientError(err: unknown) {
  if (!err || typeof err !== 'object') return false
  const e = err as { code?: unknown; message?: unknown }
  const code = typeof e.code === 'string' ? e.code : ''
  const msg = typeof e.message === 'string' ? e.message : ''
  if (/^(08|57P0[123])/.test(code)) return true
  if (
    ['ECONNRESET', 'ECONNREFUSED', 'EPIPE', 'ETIMEDOUT', 'ENETUNREACH', 'EHOSTUNREACH', 'ERR_SOCKET_CLOSED'].includes(
      code,
    )
  )
    return true
  return /Query read timeout|Connection terminated|connection error|Client was closed/i.test(msg)
}

export async function tx<T>(op: (c: Client) => Promise<T>) {
  const c = await db.connect()
  let begun = false
  let committing = false
  let destroyClient = false
  const onError = () => {
    destroyClient = true
  }
  c.on('error', onError)
  try {
    await c.query('begin')
    begun = true
    const value = await op(c)
    committing = true
    await c.query('commit')
    return value
  } catch (e) {
    if (!begun || committing || destroyClient || isBrokenClientError(e)) {
      destroyClient = true
    } else {
      try {
        await c.query('rollback')
      } catch {
        destroyClient = true
      }
    }
    throw e
  } finally {
    c.removeListener('error', onError)
    c.release(destroyClient)
  }
}

export const JOBS_CHANNEL = 'lumado_jobs'
const jobWakeListeners = new Set<() => void>()
export function onJobEnqueued(listener: () => void) {
  jobWakeListeners.add(listener)
  return () => {
    jobWakeListeners.delete(listener)
  }
}
export function notifyJobEnqueued() {
  for (const listener of jobWakeListeners) listener()
}

export const recordViewEventSQL = `CREATE OR REPLACE FUNCTION record_view_event(
  p_item_id UUID,
  p_viewer_id UUID,
  p_session_id TEXT,
  p_ip_hash TEXT,
  p_device_type TEXT,
  p_started BOOLEAN,
  p_watch_ms INTEGER DEFAULT 0,
  p_completion_pct INTEGER DEFAULT 0
) RETURNS VOID
LANGUAGE plpgsql
VOLATILE
AS $$
DECLARE
  v_prev_id BIGINT;
  v_prev_pct SMALLINT;
  v_delta INTEGER;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('view:' || p_item_id::text || ':' || p_session_id, 0));

  SELECT id, completion_pct INTO v_prev_id, v_prev_pct
  FROM view_events
  WHERE item_id = p_item_id
    AND session_id = p_session_id
    AND updated_at > now() - interval '30 minutes'
  ORDER BY id DESC
  LIMIT 1
  FOR UPDATE;

  IF p_started THEN
    INSERT INTO view_events (item_id, viewer_id, session_id, ip_hash, device_type)
    VALUES (p_item_id, p_viewer_id, p_session_id, p_ip_hash, p_device_type);

    UPDATE items
    SET total_views = total_views + 1,
        unique_views = unique_views + CASE WHEN v_prev_id IS NULL THEN 1 ELSE 0 END,
        completion_pct_count = completion_pct_count + 1
    WHERE id = p_item_id;
  ELSIF v_prev_id IS NOT NULL THEN
    UPDATE view_events
    SET watch_ms = GREATEST(watch_ms, p_watch_ms),
        completion_pct = GREATEST(completion_pct, p_completion_pct::smallint),
        updated_at = now()
    WHERE id = v_prev_id;

    v_delta := p_completion_pct - v_prev_pct;
    IF v_delta > 0 THEN
      UPDATE items
      SET completion_pct_sum = completion_pct_sum + v_delta
      WHERE id = p_item_id;
    END IF;
  END IF;
END;
$$`

export const jobsNotifyTriggerSQL = `CREATE OR REPLACE FUNCTION notify_lumado_jobs() RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM pg_notify('lumado_jobs', NEW.kind);
  RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS trg_jobs_notify ON jobs;
CREATE TRIGGER trg_jobs_notify
  AFTER INSERT ON jobs
  FOR EACH ROW
  WHEN (NEW.state = 'queued')
  EXECUTE FUNCTION notify_lumado_jobs();`

export async function migrate() {
  await tx(async (c) => {
    await c.query('select pg_advisory_xact_lock(173818)')
    await c.query('create table if not exists lumado_schema(version int primary key)')
    if (!(await c.query('select * from lumado_schema where version=1')).rowCount) {
      await c.query(await readFile(new URL('../schema.sql', import.meta.url), 'utf8'))
      await c.query('insert into lumado_schema values(1)')
    }
    if (!(await c.query('select * from lumado_schema where version=2')).rowCount) {
      await c.query(
        'alter table items add column if not exists completion_pct_sum bigint not null default 0, add column if not exists completion_pct_count bigint not null default 0',
      )
      await c.query(`
        update items i
        set completion_pct_sum = agg.s,
            completion_pct_count = agg.c
        from (
          select item_id, coalesce(sum(completion_pct), 0)::bigint as s, count(*)::bigint as c
          from view_events
          group by item_id
        ) agg
        where i.id = agg.item_id
          and i.completion_pct_count = 0
          and agg.c > 0
      `)
      await c.query(
        'create index if not exists idx_items_owner_created_id on items(owner_id, created_at desc, id desc) where deleted_at is null',
      )
      await c.query(
        'create index if not exists idx_items_owner_type_created_id on items(owner_id, type, created_at desc, id desc) where deleted_at is null',
      )
      await c.query('create index if not exists idx_view_events_item_id_desc on view_events(item_id, id desc)')
      await c.query(
        'create index if not exists idx_comments_item_version on comments(item_id, version_no, created_at asc, id asc)',
      )
      await c.query('create index if not exists idx_uploads_uncleaned on uploads(created_at) where cleaned_at is null')
      await c.query('create index if not exists idx_api_tokens_user on api_tokens(user_id, created_at desc)')
      await c.query('create index if not exists idx_sessions_expires on sessions(expires_at)')
      await c.query("create index if not exists idx_jobs_running on jobs(updated_at) where state = 'running'")
      await c.query('savepoint sp_pg_trgm')
      try {
        await c.query('create extension if not exists pg_trgm')
        await c.query(
          'create index if not exists idx_items_title_trgm on items using gin (title gin_trgm_ops) where deleted_at is null',
        )
        await c.query('release savepoint sp_pg_trgm')
      } catch (err: any) {
        await c.query('rollback to savepoint sp_pg_trgm')
        console.warn('pg_trgm unavailable; skipping trigram index:', err?.code || err?.message)
      }
      await c.query('insert into lumado_schema values(2)')
    }
    await c.query("create index if not exists idx_jobs_running on jobs(updated_at) where state = 'running'")
    await c.query(recordViewEventSQL)
    await c.query(jobsNotifyTriggerSQL)
  })
}

export class BoundedRateLimitStore implements RateLimitStore {
  localKeys = true
  private windowMs = 60000
  private entries = new Map<string, { totalHits: number; resetTime: Date }>()
  private timer?: NodeJS.Timeout

  constructor(public readonly maxKeys = 10000) {}

  get size() {
    return this.entries.size
  }

  init(options: RateLimitOptions) {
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

export function etagMatches(header: string | undefined, etag: string): boolean {
  if (!header) return false
  const trimmed = header.trim()
  if (trimmed === '*') return true
  for (const part of trimmed.split(',')) {
    const candidate = part.trim()
    if (candidate === etag || candidate === 'W/' + etag) return true
  }
  return false
}

export const limit = Number(process.env.MAX_UPLOAD_BYTES || 524288000),
  partSize = 5242880
export const driver = process.env.STORAGE_DRIVER || 'local'
if (!Number.isSafeInteger(limit) || limit < 1 || !['s3', 'local'].includes(driver))
  throw Error('Invalid storage driver or size limit')
export const sha = (text: string | Buffer) => createHash('sha256').update(text).digest('hex')
export const sign = (...args: unknown[]) =>
  createHmac('sha256', secret).update(JSON.stringify(args)).digest('base64url')
export const token = () => randomBytes(32).toString('base64url')
export const code = () =>
  Array.from(
    { length: 10 },
    () => 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'[randomInt(62)],
  ).join('')
export class Issue extends Error {
  constructor(
    public status: number,
    public code: string,
    msg?: string,
  ) {
    super(msg || code.toLowerCase().replaceAll('_', ' '))
  }
}
export function check(cond: unknown, status = 400, code = 'INVALID_INPUT', msg?: string): asserts cond {
  if (!cond) throw new Issue(status, code, msg)
}
export function field(value: unknown, max = 256, min = 1) {
  check(
    typeof value === 'string' && value.trim().length >= min && value.length <= max && !value.includes('\0'),
  )
  return value.trim()
}
export function password(value: unknown) {
  check(
    typeof value === 'string' && value.length >= 8 && value.length <= 256,
    400,
    'PASSWORD_LENGTH',
    'Use 8 to 256 characters for your password.',
  )
  return value
}
export function owner(req: Request): string {
  check(req.res?.locals.user, 401, 'SIGN_IN_REQUIRED')
  return req.res.locals.user.id
}
export const cookies = {
  httpOnly: true,
  secure: appURL.protocol === 'https:',
  sameSite: 'lax' as const,
  path: '/',
}
export const signup = process.env.ALLOW_SIGNUP === 'true',
  anon = process.env.ALLOW_ANONYMOUS_COMMENTS === 'true'
