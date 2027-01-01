import express from 'express'
import { createHash, randomUUID } from 'node:crypto'
import { createWriteStream } from 'node:fs'
import { rename, rm } from 'node:fs/promises'
import { join, extname } from 'node:path'
import multer from 'multer'
import { hashPassword } from './argon.js'
import {
  check,
  code,
  db,
  driver,
  field,
  Issue,
  limit,
  partSize,
  owner,
  tx,
  appURL,
  password,
  type Client,
} from './core.js'
import * as store from './storage.js'
export const uploads = express.Router()
const multipart = multer({
  dest: store.stage,
  limits: { fileSize: limit + 1, files: 1, fields: 10, fieldSize: 2048 },
}).single('file')
const directMultipart = multer({
  dest: store.stage,
  limits: { fileSize: limit < partSize ? limit + 1 : Math.max(1, partSize - 1), files: 1, fields: 10, fieldSize: 2048 },
}).single('file')
const directUpload: express.RequestHandler = (req, res, next) => {
  const declaredLen =
    req.headers['content-length'] !== undefined ? Number(req.headers['content-length']) : NaN
  if (limit >= partSize && Number.isFinite(declaredLen) && declaredLen > partSize + 65536) {
    res.set('Connection', 'close')
    return next(new Issue(413, 'USE_MULTIPART'))
  }
  directMultipart(req, res, (err: any) => {
    if (err?.code === 'LIMIT_FILE_SIZE' && limit >= partSize) {
      res.set('Connection', 'close')
      return next(new Issue(413, 'USE_MULTIPART'))
    }
    next(err)
  })
}
const keyOf = (req: express.Request) =>
  field(req.get('Idempotency-Key') || req.body?.['Idempotency-Key'], 200)
const partsOf = (u: any) => Math.ceil(Number(u.size_bytes) / u.part_size)
const kind = (mime: string) =>
  mime === 'image/gif'
    ? 'gif'
    : mime === 'image/svg+xml'
      ? 'file'
      : mime.startsWith('image/')
        ? 'image'
        : mime.startsWith('video/')
          ? 'video'
          : 'file'
export const summary = (item: any) => {
  const { password_hash, owner_id, completion_pct_sum, completion_pct_count, ...safe } = item
  return { ...safe, share_url: appURL.origin + '/' + item.short_code }
}
async function options(body: any) {
  const title = field(body.title || body.filename || 'Untitled', 512, 0)
  const visibility = body.visibility || 'public'
  check(['public', 'private', 'password'].includes(visibility))
  const password_hash = visibility === 'password' ? await hashPassword(password(body.password)) : null
  const expires_at = body.expires_at || null
  check(!expires_at || Number.isFinite(Date.parse(expires_at)))
  return {
    title,
    visibility,
    password_hash,
    expires_at,
    download_enabled: !['false', false].includes(body.download_enabled),
    item_id: body.item_id || null,
  }
}
async function lockKey(c: Client, uid: string, key: string) {
  await c.query('select pg_advisory_xact_lock(hashtextextended($1,0))', [uid + ':' + key])
  return (
    await c.query('select * from uploads where owner_id=$1 and idempotency_key=$2 for update', [uid, key])
  ).rows[0]
}
async function create(
  c: Client,
  uid: string,
  key: string,
  name: string,
  mime: string,
  bytes: number,
  opts: any,
  split: boolean,
) {
  check(Number.isSafeInteger(bytes) && bytes > 0 && bytes <= limit, 413, 'INVALID_SIZE')
  if (opts.item_id)
    check(
      (
        await c.query('select 1 from items where id=$1 and owner_id=$2 and deleted_at is null', [
          opts.item_id,
          uid,
        ])
      ).rowCount,
      404,
      'NOT_FOUND',
    )
  const id = randomUUID(),
    path = 'staging/' + id
  const sid = split ? await store.start(path) : null
  return (
    await c.query(
      `insert into uploads(id,owner_id,idempotency_key,storage_driver,options,s3_upload_id,storage_key,filename,declared_mime,size_bytes,part_size,status,expires_at)
 values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,'initiated',now()+interval '48 hours') returning *`,
      [id, uid, key, driver, opts, sid, path, name, mime, bytes, Math.max(partSize, Math.ceil(bytes / 1000))],
    )
  ).rows[0]
}
async function prior(c: Client, u: any, hash?: string) {
  check(u.status === 'completed', 409, 'IDEMPOTENCY_CONFLICT')
  check(!hash || u.checksum === hash, 409, 'IDEMPOTENCY_CONFLICT')
  const row = (
    await c.query('select * from items where id=$1 and owner_id=$2 and deleted_at is null', [
      u.item_id,
      u.owner_id,
    ])
  ).rows[0]
  check(row, 404, 'NOT_FOUND')
  const version = u.options.version_no ?? row.current_version
  const media = (
    await c.query('select processing_state from media_versions where item_id=$1 and version_no=$2', [
      row.id,
      version,
    ])
  ).rows[0]
  const status = media.processing_state === 'pending' ? 'processing' : media.processing_state
  return { ...summary(row), version_no: version, status }
}
async function finish(c: Client, u: any, path: string, digest: string) {
  const hash = await store.checksum(path)
  check(
    digest === hash,
    422,
    'CHECKSUM_MISMATCH',
    'Uploaded file SHA-256 did not match the declared checksum.',
  )
  const o = u.options,
    type = kind(u.declared_mime)
  let item,
    version = 1
  if (o.item_id) {
    item = (
      await c.query('select * from items where id=$1 and owner_id=$2 and deleted_at is null for update', [
        o.item_id,
        u.owner_id,
      ])
    ).rows[0]
    check(item, 404, 'NOT_FOUND')
    // The item row serializes allocation. Failed submissions still own their number.
    version = (
      await c.query('select max(version_no)+1 as next from media_versions where item_id=$1', [item.id])
    ).rows[0].next
  } else
    item = (
      await c.query(
        `insert into items(id,owner_id,short_code,type,title,status,visibility,password_hash,expires_at,download_enabled)
 values($1,$2,$3,$4,$5,'processing',$6,$7,$8,$9) returning *`,
        [
          randomUUID(),
          u.owner_id,
          code(),
          type,
          o.title,
          o.visibility,
          o.password_hash,
          o.expires_at,
          o.download_enabled,
        ],
      )
    ).rows[0]
  const ext = extname(u.filename).slice(1).toLowerCase(),
    safe = /^[a-z0-9]{1,12}$/.test(ext) ? ext : 'bin'
  const mediaId = randomUUID(),
    storage = [
      u.owner_id,
      new Date().toISOString().slice(0, 7).replace('-', '/'),
      item.id,
      'v' + version,
      'original.' + safe,
    ].join('/')
  await store.put(storage, path)
  await c.query(
    "insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state) values($1,$2,$3,$4,$5,$6,$7,'pending')",
    [mediaId, item.id, version, storage, u.declared_mime, u.size_bytes, hash],
  )
  await c.query("insert into jobs(kind,payload,state) values('process_media',$1,'queued')", [{ mediaId }])
  await c.query(
    "update uploads set item_id=$2,status='completed',checksum=$3,options=options||jsonb_build_object('version_no',$4::int) where id=$1",
    [u.id, item.id, hash, version],
  )
  return { ...summary(item), version_no: version, status: 'processing', type }
}
async function getParts(c: Client, u: any) {
  if (driver === 's3') return store.list(u)
  return (
    await c.query(
      'select part_number,etag,size_bytes from upload_parts where upload_id=$1 order by part_number',
      [u.id],
    )
  ).rows
}
async function describe(c: Client, u: any) {
  const done = u.status === 'completed',
    count = partsOf(u)
  const complete = done ? [] : await getParts(c, u)
  const filled = new Set(complete?.map((p) => p.part_number))
  const sequence = Array.from({ length: count }, (_, i) => i + 1)
  const pending = done || complete === null ? [] : sequence.filter((n) => !filled.has(n)).slice(0, 10)
  const urls = await Promise.all(
    pending.map(async (n) => ({
      part_number: n,
      url: await store.partUrl(u, n),
      expires_at: new Date(Math.min(+u.expires_at, Date.now() + 1800000)),
    })),
  )
  return {
    upload_id: u.id,
    part_size: u.part_size,
    total_parts: count,
    parts: urls,
    next_parts: urls,
    completed_parts: done || complete === null ? sequence : [...filled],
    completed_part_etags: complete || [],
    item: done ? await prior(c, u) : undefined,
  }
}
async function fetchUpload(c: Client, req: express.Request) {
  const u = (
    await c.query('select * from uploads where id=$1 and owner_id=$2 for update', [req.params.id, owner(req)])
  ).rows[0]
  check(u, 404, 'NOT_FOUND')
  check(
    u.status === 'completed' || (u.status === 'initiated' && u.expires_at > new Date()),
    410,
    'EXPIRED_UPLOAD',
  )
  return u
}
uploads.use((req, res, next) => {
  owner(req)
  next()
})
const handleDirectUpload: express.RequestHandler = async (req, res) => {
  const file = req.file
  check(file, 400, 'FILE_REQUIRED')
  try {
    check(file.size <= limit, 413, 'FILE_TOO_LARGE')
    check(req.params.id || file.size < partSize, 413, 'USE_MULTIPART')
    const uid = owner(req),
      key = req.params.id && !req.get('Idempotency-Key') ? randomUUID() : keyOf(req)
    const hash = field(req.body.sha256, 64, 64)
    const reply = await tx(async (c) => {
      const existing = await lockKey(c, uid, key)
      if (existing) return { status: 200, item: await prior(c, existing, hash) }
      const opts = await options({ ...req.body, filename: file.originalname, item_id: req.params.id })
      const u = await create(c, uid, key, file.originalname, file.mimetype, file.size, opts, false)
      const item = await finish(c, u, file.path, hash)
      await c.query('update uploads set cleaned_at=now() where id=$1', [u.id])
      return { status: 201, item }
    })
    res.status(reply.status).json({ item: reply.item })
  } finally {
    await rm(file.path, { force: true })
  }
}
uploads.post('/items', directUpload, handleDirectUpload)
uploads.post('/items/:id/versions', multipart, handleDirectUpload)
uploads.post('/uploads', async (req, res) => {
  const uid = owner(req),
    key = keyOf(req),
    body = req.body
  const result = await tx(async (c) => {
    const old = await lockKey(c, uid, key)
    if (old) {
      check(
        old.filename === body.filename &&
          Number(old.size_bytes) === body.size_bytes &&
          old.options.item_id === (body.item_id || null),
        409,
        'IDEMPOTENCY_CONFLICT',
      )
      check(
        old.status === 'completed' || (old.status === 'initiated' && old.expires_at > new Date()),
        410,
        'EXPIRED_UPLOAD',
      )
      return describe(c, old)
    }
    const u = await create(
      c,
      uid,
      key,
      field(body.filename, 512),
      field(body.mime_type),
      body.size_bytes,
      await options(body),
      true,
    )
    return describe(c, u)
  })
  res.status(201).json(result)
})
uploads.get('/uploads/:id', async (req, res) => {
  res.json(await tx(async (c) => describe(c, await fetchUpload(c, req))))
})
const maxPartBytes = Math.max(partSize, Math.ceil(limit / 1000))
function streamPartToTemp(req: express.Request, tmp: string, maxBytes: number, expectedBytes: number) {
  return new Promise<{ received: number; etag: string }>((resolve, reject) => {
    const hash = createHash('sha256')
    const out = createWriteStream(tmp, { flags: 'wx' })
    let received = 0
    let ended = false
    let settled = false
    const cleanup = () => {
      req.off('data', onData)
      req.off('end', onEnd)
      req.off('aborted', onAbort)
      req.off('close', onClose)
      req.off('error', onError)
      out.off('drain', onDrain)
      out.off('finish', onFinish)
      out.off('error', onOutError)
    }
    const fail = (err: Error) => {
      if (settled) return
      settled = true
      cleanup()
      req.pause()
      if (!out.closed) {
        out.once('close', () => reject(err))
        out.destroy()
      } else {
        reject(err)
      }
    }
    const onDrain = () => {
      if (!settled) req.resume()
    }
    const onData = (chunk: Buffer) => {
      if (settled) return
      received += chunk.length
      if (received > maxBytes) {
        fail(new Issue(413, 'TOO_LARGE'))
        return
      }
      if (received > expectedBytes) {
        fail(new Issue(422, 'PART_SIZE'))
        return
      }
      hash.update(chunk)
      if (!out.write(chunk)) req.pause()
    }
    const onEnd = () => {
      ended = true
      if (!settled) out.end()
    }
    const onAbort = () => fail(new Issue(400, 'UPLOAD_ABORTED'))
    const onClose = () => {
      if (!ended) fail(new Issue(400, 'UPLOAD_ABORTED'))
    }
    const onError = (err: Error) => fail(err)
    const onOutError = (err: Error) => fail(err)
    const onFinish = () => {
      if (settled) return
      settled = true
      cleanup()
      if (!req.complete || !ended) {
        reject(new Issue(400, 'UPLOAD_ABORTED'))
        return
      }
      resolve({ received, etag: '"' + hash.digest('hex') + '"' })
    }
    req.on('data', onData)
    req.on('end', onEnd)
    req.on('aborted', onAbort)
    req.on('close', onClose)
    req.on('error', onError)
    out.on('drain', onDrain)
    out.on('finish', onFinish)
    out.on('error', onOutError)
    if (req.readableAborted || req.destroyed) {
      fail(new Issue(400, 'UPLOAD_ABORTED'))
      return
    }
    if (req.readableEnded) onEnd()
  })
}
uploads.put('/uploads/:id/parts/:num', async (req, res) => {
  const n = Number(req.params.num)
  check(driver === 'local' && Number.isInteger(n) && n > 0)
  const uid = owner(req)
  const u = (
    await db.query('select * from uploads where id=$1 and owner_id=$2', [req.params.id, uid])
  ).rows[0]
  check(u, 404, 'NOT_FOUND')
  check(
    u.status === 'completed' || (u.status === 'initiated' && u.expires_at > new Date()),
    410,
    'EXPIRED_UPLOAD',
  )
  check(u.status === 'initiated' && n <= partsOf(u), 422, 'PART_SIZE')
  const expected = store.sizeOfPart(u, n)
  const declaredLen =
    req.headers['content-length'] !== undefined ? Number(req.headers['content-length']) : NaN
  if (Number.isFinite(declaredLen)) {
    if (declaredLen > maxPartBytes) {
      res.set('Connection', 'close')
      throw new Issue(413, 'TOO_LARGE')
    }
    if (declaredLen !== expected) {
      res.set('Connection', 'close')
      throw new Issue(422, 'PART_SIZE')
    }
  }
  const dest = store.pathFor(u.storage_key + '/' + n)
  const tmp = dest + '.tmp-' + randomUUID()
  try {
    const { received, etag } = await streamPartToTemp(req, tmp, maxPartBytes, expected)
    check(received === expected, 422, 'PART_SIZE')
    await tx(async (c) => {
      await c.query('select pg_advisory_xact_lock(hashtextextended($1,0))', [u.id + ':' + n])
      const current = (
        await c.query('select status,expires_at from uploads where id=$1 and owner_id=$2', [u.id, uid])
      ).rows[0]
      check(current, 404, 'NOT_FOUND')
      check(
        current.status === 'completed' || (current.status === 'initiated' && current.expires_at > new Date()),
        410,
        'EXPIRED_UPLOAD',
      )
      check(current.status === 'initiated', 422, 'PART_SIZE')
      const existing = (
        await c.query('select etag from upload_parts where upload_id=$1 and part_number=$2', [u.id, n])
      ).rows[0]
      if (existing) {
        check(existing.etag === etag, 409, 'PART_CONFLICT')
        return
      }
      await rename(tmp, dest)
      await c.query('insert into upload_parts values($1,$2,$3,$4)', [u.id, n, etag, received])
    })
    res.set('ETag', etag).status(200).end()
  } catch (err) {
    if (err instanceof Issue && (err.status === 413 || err.status === 422)) {
      res.set('Connection', 'close')
    }
    throw err
  } finally {
    await rm(tmp, { force: true })
  }
})
uploads.post('/uploads/:id/complete', async (req, res) => {
  keyOf(req)
  const hash = field(req.body?.sha256, 64, 64),
    path = join(store.stage, randomUUID())
  try {
    const result = await tx(async (c) => {
      const u = await fetchUpload(c, req)
      if (u.status === 'completed') return { status: 200, item: await prior(c, u, hash) }
      const parts = await getParts(c, u)
      if (parts) {
        check(
          parts.length === partsOf(u) &&
            parts.every(
              (p, i) => p.part_number === i + 1 && Number(p.size_bytes) === store.sizeOfPart(u, i + 1),
            ),
          422,
          'MISSING_PARTS',
        )
        if (req.body.parts)
          check(
            Array.isArray(req.body.parts) &&
              req.body.parts.every((p: any) => parts[p.part_number - 1]?.etag === p.etag),
            422,
            'PART_MISMATCH',
          )
      }
      await store.assemble(u, parts ?? null, path)
      return { status: 201, item: await finish(c, u, path, hash), u }
    })
    if (result.u) {
      try {
        await store.purge(result.u)
        await db.query('update uploads set cleaned_at=now() where id=$1', [result.u.id])
      } catch {
        console.warn('Staging cleanup deferred')
      }
    }
    res.status(result.status).json({ item: result.item })
  } finally {
    await rm(path, { force: true })
  }
})
