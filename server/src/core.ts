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
export function envMs(name: string, fallback: number, min = 1000, max = 3_600_000) {
  const raw = process.env[name]?.trim()
  if (!raw) return fallback
  const n = Number(raw)
  return Number.isFinite(n) ? Math.min(max, Math.max(min, Math.trunc(n))) : fallback
}
export const db = new pg.Pool({
  connectionString: need('DATABASE_URL'),
  connectionTimeoutMillis: 10000,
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
export async function migrate() {
  await tx(async (c) => {
    await c.query('select pg_advisory_xact_lock(173818)')
    await c.query('create table if not exists lumado_schema(version int primary key)')
    if (!(await c.query('select * from lumado_schema where version=1')).rowCount) {
      await c.query(await readFile(new URL('../schema.sql', import.meta.url), 'utf8'))
      await c.query('insert into lumado_schema values(1)')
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
