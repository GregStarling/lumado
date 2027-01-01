import express from 'express'
import { randomUUID } from 'node:crypto'
import argon from 'argon2'
import { link, rename, rm, writeFile } from 'node:fs/promises'
import { join, extname } from 'node:path'
import multer from 'multer'
import {
  check,
  code,
  db,
  driver,
  field,
  limit,
  partSize,
  owner,
  tx,
  sha,
  appURL,
  password,
  type Client,
} from './core.js'
import * as store from './storage.js'

type Queryable = Pick<Client, 'query'>

export const uploads = express.Router()
const multipart = multer({
  dest: store.stage,
  limits: { fileSize: limit + 1, files: 1, fields: 10, fieldSize: 2048 },
}).single('file')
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
  const { password_hash, owner_id, ...safe } = item
  return { ...safe, share_url: appURL.origin + '/' + item.short_code }
}

const locks = new Map<string, Promise<void>>()
async function serialize<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const prev = locks.get(key) ?? Promise.resolve()
  let release!: () => void
  const next = new Promise<void>((r) => {
    release = r
  })
  const tail = prev.then(() => next)
  locks.set(key, tail)
  await prev
  try {
    return await fn()
  } finally {
    release()
    if (locks.get(key) === tail) locks.delete(key)
  }
}

function storageKeyFor(ownerId: string, itemId: string, version: number, filename: string) {
  const ext = extname(filename).slice(1).toLowerCase(),
    safe = /^[a-z0-9]{1,12}$/.test(ext) ? ext : 'bin'
  return [
    ownerId,
    new Date().toISOString().slice(0, 7).replace('-', '/'),
    itemId,
    'v' + version,
    'original.' + safe,
  ].join('/')
}

async function options(body: any) {
  const title = field(body.title || body.filename || 'Untitled', 512, 0)
  const visibility = body.visibility || 'public'
  check(['public', 'private', 'password'].includes(visibility))
  const password_hash = visibility === 'password' ? await argon.hash(password(body.password)) : null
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

async function prior(q: Queryable, u: any, hash?: string) {
  check(u.status === 'completed', 409, 'IDEMPOTENCY_CONFLICT')
  check(!hash || u.checksum === hash, 409, 'IDEMPOTENCY_CONFLICT')
  const row = (
    await q.query('select * from items where id=$1 and owner_id=$2 and deleted_at is null', [
      u.item_id,
      u.owner_id,
    ])
  ).rows[0]
  check(row, 404, 'NOT_FOUND')
  const version = u.options.version_no ?? row.current_version
  const media = (
    await q.query('select processing_state from media_versions where item_id=$1 and version_no=$2', [
      row.id,
      version,
    ])
  ).rows[0]
  const status = media.processing_state === 'pending' ? 'processing' : media.processing_state
  return { ...summary(row), version_no: version, status }
}

async function getParts(q: Queryable, u: any) {
  if (driver === 's3') return store.list(u)
  return (
    await q.query(
      'select part_number,etag,size_bytes from upload_parts where upload_id=$1 order by part_number',
      [u.id],
    )
  ).rows
}

async function describe(u: any, preloaded?: any[] | null) {
  const done = u.status === 'completed',
    count = partsOf(u)
  const complete = done ? [] : preloaded !== undefined ? preloaded : await getParts(db, u)
  const filled = new Set(complete?.map((p) => p.part_number))
  const sequence = Array.from({ length: count }, (_, i) => i + 1)
  const pending = done || complete === null ? [] : sequence.filter((n) => !filled.has(n)).slice(0, 100)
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
    item: done ? await prior(db, u) : undefined,
  }
}

function checkUploadAccessible(u: any) {
  check(u, 404, 'NOT_FOUND')
  check(
    u.status === 'completed' || (u.status === 'initiated' && u.expires_at > new Date()),
    410,
    'EXPIRED_UPLOAD',
  )
  return u
}

async function readUpload(req: express.Request) {
  const u = (await db.query('select * from uploads where id=$1 and owner_id=$2', [req.params.id, owner(req)]))
    .rows[0]
  return checkUploadAccessible(u)
}

async function fetchUploadForUpdate(c: Client, req: express.Request) {
  const u = (
    await c.query('select * from uploads where id=$1 and owner_id=$2 for update', [req.params.id, owner(req)])
  ).rows[0]
  return checkUploadAccessible(u)
}

function checkExistingInit(old: any, body: any) {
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
}

/**
 * Commit a verified upload (either new item or existing item version) with ZERO I/O inside tx().
 * `placeObject(storageKey)` runs outside any DB transaction to put/copy/rename the verified object.
 */
async function commitUpload(params: {
  u: any
  uid: string
  key: string
  hash: string
  isDirect: boolean
  req?: express.Request
  placeObject: (storageKey: string) => Promise<void>
}) {
  const { u, uid, key, hash, isDirect, req, placeObject } = params
  const o = u.options,
    type = kind(u.declared_mime)

  if (!o.item_id) {
    // New item: itemId and version=1 are known ahead of time — place object outside tx, commit in one <1 ms tx!
    const itemId = randomUUID(),
      mediaId = randomUUID(),
      version = 1
    const storage = storageKeyFor(uid, itemId, version, u.filename)
    await placeObject(storage)
    let committed = false
    try {
      const result = await tx(async (c) => {
        if (isDirect) {
          const existing = await lockKey(c, uid, key)
          if (existing) return { status: 200, item: await prior(c, existing, hash) }
        } else {
          const locked = await fetchUploadForUpdate(c, req!)
          if (locked.status === 'completed') return { status: 200, item: await prior(c, locked, hash) }
        }
        const item = (
          await c.query(
            `insert into items(id,owner_id,short_code,type,title,status,visibility,password_hash,expires_at,download_enabled)
 values($1,$2,$3,$4,$5,'processing',$6,$7,$8,$9) returning *`,
            [
              itemId,
              uid,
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
        if (isDirect) {
          await c.query(
            `insert into uploads(id,owner_id,idempotency_key,item_id,storage_driver,options,checksum,cleaned_at,s3_upload_id,storage_key,filename,declared_mime,size_bytes,part_size,status,expires_at)
 values($1,$2,$3,$4,$5,$6,$7,now(),null,$8,$9,$10,$11,$12,'completed',now()+interval '48 hours')`,
            [
              u.id,
              uid,
              key,
              item.id,
              driver,
              { ...o, version_no: version },
              hash,
              u.storage_key,
              u.filename,
              u.declared_mime,
              u.size_bytes,
              u.part_size,
            ],
          )
        } else {
          await c.query(
            "update uploads set item_id=$2,status='completed',checksum=$3,options=options||jsonb_build_object('version_no',$4::int) where id=$1",
            [u.id, item.id, hash, version],
          )
        }
        await c.query(
          "insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state) values($1,$2,$3,$4,$5,$6,$7,'pending')",
          [mediaId, item.id, version, storage, u.declared_mime, u.size_bytes, hash],
        )
        await c.query("insert into jobs(kind,payload,state) values('process_media',$1,'queued')", [
          { mediaId },
        ])
        return {
          status: 201,
          item: { ...summary(item), version_no: version, status: 'processing', type },
          u: isDirect ? undefined : u,
        }
      })
      committed = result.status === 201
      return result
    } finally {
      if (!committed) await store.remove(storage).catch(() => {})
    }
  }

  // Existing item new version: reserve version_no in <1 ms tx1, place object outside tx, enqueue job in <1 ms tx2!
  const reserved = await tx(async (c) => {
    if (isDirect) {
      const existing = await lockKey(c, uid, key)
      if (existing) return { done: true as const, status: 200, item: await prior(c, existing, hash) }
    } else {
      const locked = await fetchUploadForUpdate(c, req!)
      if (locked.status === 'completed')
        return { done: true as const, status: 200, item: await prior(c, locked, hash) }
    }
    const item = (
      await c.query('select * from items where id=$1 and owner_id=$2 and deleted_at is null for update', [
        o.item_id,
        uid,
      ])
    ).rows[0]
    check(item, 404, 'NOT_FOUND')
    // The item row serializes allocation. Failed submissions still own their number.
    const version = (
      await c.query('select max(version_no)+1 as next from media_versions where item_id=$1', [item.id])
    ).rows[0].next
    const mediaId = randomUUID()
    const storage = storageKeyFor(uid, item.id, version, u.filename)
    await c.query(
      "insert into media_versions(id,item_id,version_no,storage_key,mime_type,size_bytes,sha256,processing_state) values($1,$2,$3,$4,$5,$6,$7,'pending')",
      [mediaId, item.id, version, storage, u.declared_mime, u.size_bytes, hash],
    )
    return { done: false as const, item, version, mediaId, storage }
  })
  if (reserved.done) return { status: reserved.status, item: reserved.item }

  let placed = false
  let committed = false
  try {
    await placeObject(reserved.storage)
    placed = true
    const result = await tx(async (c) => {
      if (isDirect) {
        const existing = await lockKey(c, uid, key)
        if (existing) {
          await c.query('delete from media_versions where id=$1', [reserved.mediaId])
          return { status: 200, item: await prior(c, existing, hash) }
        }
        await c.query(
          `insert into uploads(id,owner_id,idempotency_key,item_id,storage_driver,options,checksum,cleaned_at,s3_upload_id,storage_key,filename,declared_mime,size_bytes,part_size,status,expires_at)
 values($1,$2,$3,$4,$5,$6,$7,now(),null,$8,$9,$10,$11,$12,'completed',now()+interval '48 hours')`,
          [
            u.id,
            uid,
            key,
            reserved.item.id,
            driver,
            { ...o, version_no: reserved.version },
            hash,
            u.storage_key,
            u.filename,
            u.declared_mime,
            u.size_bytes,
            u.part_size,
          ],
        )
      } else {
        const locked = await fetchUploadForUpdate(c, req!)
        if (locked.status === 'completed') {
          await c.query('delete from media_versions where id=$1', [reserved.mediaId])
          return { status: 200, item: await prior(c, locked, hash) }
        }
        await c.query(
          "update uploads set item_id=$2,status='completed',checksum=$3,options=options||jsonb_build_object('version_no',$4::int) where id=$1",
          [u.id, reserved.item.id, hash, reserved.version],
        )
      }
      await c.query("insert into jobs(kind,payload,state) values('process_media',$1,'queued')", [
        { mediaId: reserved.mediaId },
      ])
      return {
        status: 201,
        item: { ...summary(reserved.item), version_no: reserved.version, status: 'processing', type },
        u: isDirect ? undefined : u,
      }
    })
    committed = result.status === 201
    return result
  } catch (err) {
    await db.query('delete from media_versions where id=$1', [reserved.mediaId]).catch(() => {})
    throw err
  } finally {
    if (placed && !committed) await store.remove(reserved.storage).catch(() => {})
  }
}

uploads.use((req, res, next) => {
  owner(req)
  next()
})

uploads.post(['/items', '/items/:id/versions'], multipart, async (req, res) => {
  const file = req.file
  check(file, 400, 'FILE_REQUIRED')
  try {
    check(file.size <= limit, 413, 'FILE_TOO_LARGE')
    check(req.params.id || file.size < partSize, 413, 'USE_MULTIPART')
    const uid = owner(req),
      key = req.params.id && !req.get('Idempotency-Key') ? randomUUID() : keyOf(req)
    const hash = field(req.body.sha256, 64, 64)
    const reply = await serialize('key:' + uid + ':' + key, async () => {
      const pre = (
        await db.query('select * from uploads where owner_id=$1 and idempotency_key=$2', [uid, key])
      ).rows[0]
      if (pre) return { status: 200, item: await prior(db, pre, hash) }
      check(Number.isSafeInteger(file.size) && file.size > 0 && file.size <= limit, 413, 'INVALID_SIZE')
      // Argon2 hashing and file SHA-256 verification run completely outside any DB tx!
      const opts = await options({ ...req.body, filename: file.originalname, item_id: req.params.id })
      const actual = await store.checksum(file.path)
      check(
        hash === actual,
        422,
        'CHECKSUM_MISMATCH',
        'Uploaded file SHA-256 did not match the declared checksum.',
      )
      const uploadId = randomUUID()
      const u = {
        id: uploadId,
        owner_id: uid,
        options: opts,
        storage_key: 'staging/' + uploadId,
        filename: file.originalname,
        declared_mime: file.mimetype,
        size_bytes: file.size,
        part_size: Math.max(partSize, Math.ceil(file.size / 1000)),
      }
      return commitUpload({
        u,
        uid,
        key,
        hash: actual,
        isDirect: true,
        placeObject: (storageKey) => store.put(storageKey, file.path),
      })
    })
    res.status(reply.status).json({ item: reply.item })
  } finally {
    await rm(file.path, { force: true })
  }
})

uploads.post('/uploads', async (req, res) => {
  const uid = owner(req),
    key = keyOf(req),
    body = req.body
  const result = await serialize('key:' + uid + ':' + key, async () => {
    const pre = (await db.query('select * from uploads where owner_id=$1 and idempotency_key=$2', [uid, key]))
      .rows[0]
    if (pre) {
      checkExistingInit(pre, body)
      return describe(pre)
    }
    const name = field(body.filename, 512),
      mime = field(body.mime_type),
      bytes = body.size_bytes
    check(Number.isSafeInteger(bytes) && bytes > 0 && bytes <= limit, 413, 'INVALID_SIZE')
    // Argon2 hashing and S3 CreateMultipartUpload run completely outside any DB tx!
    const opts = await options(body)
    if (opts.item_id) {
      check(
        (
          await db.query('select 1 from items where id=$1 and owner_id=$2 and deleted_at is null', [
            opts.item_id,
            uid,
          ])
        ).rowCount,
        404,
        'NOT_FOUND',
      )
    }
    const id = randomUUID(),
      path = 'staging/' + id
    const sid = await store.start(path)
    let created = false
    let u: any
    try {
      u = await tx(async (c) => {
        const old = await lockKey(c, uid, key)
        if (old) {
          checkExistingInit(old, body)
          return old
        }
        if (opts.item_id) {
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
        }
        created = true
        return (
          await c.query(
            `insert into uploads(id,owner_id,idempotency_key,storage_driver,options,s3_upload_id,storage_key,filename,declared_mime,size_bytes,part_size,status,expires_at)
 values($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,'initiated',now()+interval '48 hours') returning *`,
            [
              id,
              uid,
              key,
              driver,
              opts,
              sid,
              path,
              name,
              mime,
              bytes,
              Math.max(partSize, Math.ceil(bytes / 1000)),
            ],
          )
        ).rows[0]
      })
    } finally {
      if (!created) await store.purge({ storage_key: path, s3_upload_id: sid }).catch(() => {})
    }
    return describe(u, created ? [] : undefined)
  })
  res.status(201).json(result)
})

uploads.get('/uploads/:id', async (req, res) => {
  res.json(await describe(await readUpload(req)))
})

uploads.put(
  '/uploads/:id/parts/:num',
  express.raw({ type: () => true, limit: Math.max(partSize, Math.ceil(limit / 1000)) }),
  async (req, res) => {
    const n = Number(req.params.num),
      bytes = req.body
    check(driver === 'local' && Buffer.isBuffer(bytes) && Number.isInteger(n) && n > 0)
    const etag = '"' + sha(bytes) + '"'
    const row = (
      await db.query(
        `select u.*, p.etag as part_etag
         from uploads u
         left join upload_parts p on p.upload_id = u.id and p.part_number = $3
         where u.id = $1 and u.owner_id = $2`,
        [req.params.id, owner(req), n],
      )
    ).rows[0]
    const u = checkUploadAccessible(row)
    check(
      u.status === 'initiated' && n <= partsOf(u) && bytes.length === store.sizeOfPart(u, n),
      422,
      'PART_SIZE',
    )
    if (u.part_etag) {
      check(u.part_etag === etag, 409, 'PART_CONFLICT')
      res.set('ETag', etag).status(200).end()
      return
    }
    // Write part bytes to disk completely outside any DB tx and without FOR UPDATE locks!
    const partPath = store.pathFor(u.storage_key + '/' + n)
    const tmpPath = partPath + '.tmp-' + randomUUID()
    try {
      try {
        await writeFile(tmpPath, bytes)
      } catch (err: any) {
        if (err?.code === 'ENOENT') {
          await readUpload(req)
          check(false, 422, 'PART_SIZE')
        }
        throw err
      }
      await serialize('part:' + u.id + ':' + n, async () => {
        let linked = false
        try {
          await link(tmpPath, partPath)
          linked = true
        } catch (err: any) {
          if (err?.code === 'ENOENT') {
            await readUpload(req)
            check(false, 422, 'PART_SIZE')
          }
          if (err?.code !== 'EEXIST') throw err
          const cur = (
            await db.query('select etag from upload_parts where upload_id=$1 and part_number=$2', [u.id, n])
          ).rows[0]
          if (cur) {
            check(cur.etag === etag, 409, 'PART_CONFLICT')
            return
          }
          await rename(tmpPath, partPath)
          linked = true
        }
        const ins = await db.query(
          `insert into upload_parts(upload_id,part_number,etag,size_bytes)
           select id,$2,$3,$4 from uploads where id=$1 and status='initiated' and expires_at>now()
           on conflict (upload_id,part_number) do nothing
           returning etag`,
          [u.id, n, etag, bytes.length],
        )
        if (!ins.rowCount) {
          const raced = (
            await db.query('select etag from upload_parts where upload_id=$1 and part_number=$2', [u.id, n])
          ).rows[0]
          if (raced) {
            check(raced.etag === etag, 409, 'PART_CONFLICT')
            return
          }
          if (linked) await rm(partPath, { force: true })
          await readUpload(req)
          check(false, 422, 'PART_SIZE')
        }
      })
    } finally {
      await rm(tmpPath, { force: true })
    }
    res.set('ETag', etag).status(200).end()
  },
)

uploads.post('/uploads/:id/complete', async (req, res) => {
  keyOf(req)
  const hash = field(req.body?.sha256, 64, 64)
  const uid = owner(req)
  const result = await serialize('complete:' + req.params.id, async () => {
    const u = await readUpload(req)
    if (u.status === 'completed') return { status: 200, item: await prior(db, u, hash) }
    const parts = await getParts(db, u)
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

    if (driver === 's3') {
      // S3 mode: complete multipart -> stream-hash directly (0 MB local disk!) -> server-side CopyObject -> <1 ms tx!
      try {
        await store.completeMultipart(u, parts ?? null)
        const { sha256: actual, size } = await store.hashObject(u.storage_key)
        check(size === Number(u.size_bytes), 422, 'SIZE_MISMATCH')
        check(
          hash === actual,
          422,
          'CHECKSUM_MISMATCH',
          'Uploaded file SHA-256 did not match the declared checksum.',
        )
        return await commitUpload({
          u,
          uid,
          key: u.idempotency_key,
          hash: actual,
          isDirect: false,
          req,
          placeObject: (storageKey) => store.copy(u.storage_key, storageKey, size),
        })
      } catch (err: any) {
        if (err?.name === 'NoSuchKey' || err?.name === 'NoSuchUpload') {
          const latest = (
            await db.query('select * from uploads where id=$1 and owner_id=$2', [req.params.id, uid])
          ).rows[0]
          if (latest?.status === 'completed') return { status: 200, item: await prior(db, latest, hash) }
        }
        throw err
      }
    }

    // Local mode: single-pass stream-concatenate + SHA-256 to same-FS temp -> atomic rename -> <1 ms tx!
    const tmpFile = join(store.root, '.tmp-' + randomUUID())
    try {
      const { sha256: actual } = await store.assembleAndHashLocal(u, parts!, tmpFile)
      check(
        hash === actual,
        422,
        'CHECKSUM_MISMATCH',
        'Uploaded file SHA-256 did not match the declared checksum.',
      )
      return await commitUpload({
        u,
        uid,
        key: u.idempotency_key,
        hash: actual,
        isDirect: false,
        req,
        placeObject: (storageKey) => store.commitLocalFile(tmpFile, storageKey),
      })
    } catch (err: any) {
      if (err?.code === 'ENOENT') {
        const latest = (
          await db.query('select * from uploads where id=$1 and owner_id=$2', [req.params.id, uid])
        ).rows[0]
        if (latest?.status === 'completed') return { status: 200, item: await prior(db, latest, hash) }
      }
      throw err
    } finally {
      await rm(tmpFile, { force: true })
    }
  })

  if (result.u) {
    try {
      await store.purge({ ...result.u, status: 'completed' })
      await db.query('update uploads set cleaned_at=now() where id=$1', [result.u.id])
    } catch {
      console.warn('Staging cleanup deferred')
    }
  }
  res.status(result.status).json({ item: result.item })
})
