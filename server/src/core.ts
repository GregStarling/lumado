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
export function parsePoolMax(raw = process.env.PG_POOL_MAX): number {
  if (raw === undefined || raw.trim() === '') return 20
  const n = Number(raw)
  if (!Number.isFinite(n) || !Number.isInteger(n)) return 20
  return Math.min(100, Math.max(5, n))
}
export const poolMax = parsePoolMax()
export const db = new pg.Pool({
  connectionString: need('DATABASE_URL'),
  connectionTimeoutMillis: 10000,
  max: poolMax,
})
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
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('view:' || p_item_id::text || ':' || p_session_id, 0));

  SELECT id INTO v_prev_id
  FROM view_events
  WHERE item_id = p_item_id
    AND session_id = p_session_id
    AND updated_at > now() - interval '30 minutes'
  ORDER BY id DESC
  LIMIT 1;

  IF p_started THEN
    INSERT INTO view_events (item_id, viewer_id, session_id, ip_hash, device_type)
    VALUES (p_item_id, p_viewer_id, p_session_id, p_ip_hash, p_device_type);

    UPDATE items
    SET total_views = total_views + 1,
        unique_views = unique_views + CASE WHEN v_prev_id IS NULL THEN 1 ELSE 0 END
    WHERE id = p_item_id;
  ELSIF v_prev_id IS NOT NULL THEN
    UPDATE view_events
    SET watch_ms = GREATEST(watch_ms, p_watch_ms),
        completion_pct = GREATEST(completion_pct, p_completion_pct::smallint),
        updated_at = now()
    WHERE id = v_prev_id;
  END IF;
END;
$$`
export async function migrate() {
  await tx(async (c) => {
    await c.query('select pg_advisory_xact_lock(173818)')
    await c.query('create table if not exists lumado_schema(version int primary key)')
    if (!(await c.query('select * from lumado_schema where version=1')).rowCount) {
      await c.query(await readFile(new URL('../schema.sql', import.meta.url), 'utf8'))
      await c.query('insert into lumado_schema values(1)')
    }
    if (
      !(
        await c.query(
          "select 1 from pg_indexes where schemaname = current_schema() and indexname = 'idx_jobs_running'",
        )
      ).rowCount
    ) {
      await c.query("create index if not exists idx_jobs_running on jobs(updated_at) where state = 'running'")
    }
    await c.query(recordViewEventSQL)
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
