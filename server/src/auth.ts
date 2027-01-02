import express from 'express'
import { randomUUID } from 'node:crypto'
import { rateLimit } from 'express-rate-limit'
import { hashPassword, verifyPassword } from './argon.js'
import {
  appURL,
  BoundedRateLimitStore,
  check,
  cookies,
  db,
  field,
  owner,
  password,
  sha,
  sign,
  signup,
  token,
  tx,
  anon,
} from './core.js'

export const auth = express.Router()
const throttle = rateLimit({
  windowMs: 60000,
  limit: 20,
  store: new BoundedRateLimitStore(10000),
  message: { error: { code: 'RATE_LIMIT', message: 'Wait a minute and try again.', details: {} } },
})
export const identify: express.RequestHandler = async (req, res, next) => {
  const bearer = req.get('authorization')
  const safe = ['GET', 'HEAD', 'OPTIONS'].includes(req.method)
  if (!safe && req.get('origin')) check(req.get('origin') === appURL.origin, 403, 'WRONG_ORIGIN')
  if (bearer) {
    check(bearer.startsWith('Bearer glt_'), 401, 'INVALID_TOKEN')
    const row = (
      await db.query(
        'select u.id,u.email,u.display_name,u.is_admin,t.id as token_id,t.last_used_at from api_tokens t join users u on u.id=t.user_id where t.token_hash=$1 and t.revoked_at is null',
        [sha(bearer.slice(7))],
      )
    ).rows[0]
    check(row, 401, 'INVALID_TOKEN')
    res.locals.user = {
      id: row.id,
      email: row.email,
      display_name: row.display_name,
      is_admin: row.is_admin,
    }
    if (!row.last_used_at || Date.now() - new Date(row.last_used_at).getTime() >= 300000) {
      await db.query(
        "update api_tokens set last_used_at=now() where id=$1 and (last_used_at is null or last_used_at < now() - interval '5 minutes')",
        [row.token_id],
      )
    }
  } else if (req.cookies.session) {
    const s = sha(req.cookies.session)
    res.locals.user = (
      await db.query(
        'select u.id,u.email,u.display_name,u.is_admin from users u join sessions s on s.user_id=u.id where s.token_hash=$1 and s.expires_at>now()',
        [s],
      )
    ).rows[0]
    if (res.locals.user) {
      res.locals.csrf = sign('csrf', s)
      if (!safe)
        check((req.get('X-CSRF-Token') || req.body?.csrf) === res.locals.csrf, 403, 'REFRESH_REQUIRED')
    }
  }
  next()
}
export async function needsSetup() {
  return !(await db.query('select 1 from users limit 1')).rowCount
}
auth.get('/status', async (req, res) => {
  res.json({
    setup_required: await needsSetup(),
    signup_allowed: signup,
    anonymous_comments: anon,
    user: res.locals.user || null,
    csrf: res.locals.csrf,
  })
})
auth.post(['/setup', '/register', '/login'], throttle, async (req, res) => {
  const setup = req.path === '/setup',
    login = req.path === '/login'
  const email = field(req.body?.email).toLowerCase()
  check(/^\S+@\S+\.\S+$/.test(email), 400, 'INVALID_EMAIL')
  const pass = password(req.body.password)
  let id
  if (login) {
    const u = (await db.query('select * from users where email=$1', [email])).rows[0]
    check(u && (await verifyPassword(u.password_hash, pass)), 401, 'CHECK_EMAIL_AND_PASSWORD')
    id = u.id
  } else {
    const name = field(req.body.display_name, 100),
      hash = await hashPassword(pass)
    id = await tx(async (c) => {
      await c.query('select pg_advisory_xact_lock(39792)')
      const empty = !(await c.query('select 1 from users limit 1')).rowCount
      check(empty === setup, 403, setup ? 'SETUP_CLOSED' : 'SETUP_REQUIRED')
      const uid = randomUUID()
      await c.query(
        'insert into users(id,email,display_name,password_hash,is_admin) values($1,$2,$3,$4,$5)',
        [uid, email, name, hash, setup],
      )
      if (!setup && (!signup || req.body.invite_token)) {
        const invite = await c.query(
          'update invites set used_at=now(),used_by=$1 where token_hash=$2 and used_at is null and expires_at>now() returning id',
          [uid, sha(String(req.body.invite_token || ''))],
        )
        check(invite.rowCount, 403, 'INVITE_REQUIRED')
      }
      return uid
    })
  }
  const session = token()
  await db.query('insert into sessions(token_hash,user_id) values($1,$2)', [sha(session), id])
  res.cookie('session', session, { ...cookies, maxAge: 30 * 86400000 })
  res
    .status(login ? 200 : 201)
    .json({
      user: (await db.query('select id,email,display_name,is_admin from users where id=$1', [id])).rows[0],
      csrf: sign('csrf', sha(session)),
    })
})
auth.post('/logout', async (req, res) => {
  if (req.cookies.session)
    await db.query('delete from sessions where token_hash=$1', [sha(req.cookies.session)])
  res.clearCookie('session', cookies).status(204).end()
})
auth.post('/invites', async (req, res) => {
  const uid = owner(req)
  check(res.locals.user.is_admin, 403, 'ADMIN_ONLY')
  const raw = 'inv_' + token(),
    hours = Number(req.body?.expires_in_hours ?? 168)
  check(Number.isInteger(hours) && hours > 0 && hours <= 8760)
  const row = (
    await db.query(
      "insert into invites(id,created_by,token_hash,email_hint,expires_at) values($1,$2,$3,$4,now()+$5*interval '1 hour') returning id,expires_at",
      [randomUUID(), uid, sha(raw), req.body?.email_hint, hours],
    )
  ).rows[0]
  res
    .status(201)
    .json({
      invite_id: row.id,
      invite_url: appURL.origin + '/register?invite=' + raw,
      expires_at: row.expires_at,
    })
})
auth.post('/tokens', async (req, res) => {
  const raw = 'glt_' + token(),
    id = randomUUID(),
    prefix = raw.slice(0, 8)
  await db.query('insert into api_tokens(id,user_id,name,token_prefix,token_hash) values($1,$2,$3,$4,$5)', [
    id,
    owner(req),
    field(req.body?.name),
    prefix,
    sha(raw),
  ])
  res.status(201).json({ id, prefix, token: raw })
})
auth.get('/tokens', async (req, res) => {
  res.json({
    tokens: (
      await db.query(
        'select id,name,token_prefix,last_used_at,created_at from api_tokens where user_id=$1 and revoked_at is null order by created_at desc',
        [owner(req)],
      )
    ).rows,
  })
})
auth.delete('/tokens/:id', async (req, res) => {
  await db.query('update api_tokens set revoked_at=now() where user_id=$1 and id=$2', [
    owner(req),
    req.params.id,
  ])
  res.status(204).end()
})
