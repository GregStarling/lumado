import pg from 'pg'
import { createHash, createHmac, randomBytes, randomInt } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import type { Request } from 'express'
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
export const db = new pg.Pool({ connectionString: need('DATABASE_URL'), connectionTimeoutMillis: 10000 })
export type Client = pg.PoolClient
export async function tx<T>(op: (c: Client) => Promise<T>) {
  const c = await db.connect()
  try {
    await c.query('begin')
    const value = await op(c)
    await c.query('commit')
    return value
  } catch (e) {
    await c.query('rollback')
    throw e
  } finally {
    c.release()
  }
}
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
        'create index if not exists idx_comments_item_version on comments(item_id, version_no, created_at asc)',
      )
      await c.query('create index if not exists idx_uploads_uncleaned on uploads(created_at) where cleaned_at is null')
      await c.query('create index if not exists idx_api_tokens_user on api_tokens(user_id, created_at desc)')
      await c.query('create index if not exists idx_sessions_expires on sessions(expires_at)')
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
  })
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
