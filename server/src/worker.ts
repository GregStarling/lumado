import { mkdtemp, rm, stat } from 'node:fs/promises'
import { join, dirname, extname } from 'node:path'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { fileTypeFromFile } from 'file-type'
import sharp from 'sharp'
import { db, tx, Issue, check } from './core.js'
import * as store from './storage.js'

const exec = promisify(execFile)
const input = (path: string) => [
  '-v',
  'error',
  '-max_alloc',
  '268435456',
  '-protocol_whitelist',
  'file',
  '-format_whitelist',
  'mov,matroska,webm',
  '-threads',
  '2',
  '-i',
  path,
]
const ffmpeg = (path: string, signal: AbortSignal, ...out: string[]) =>
  exec('ffmpeg', ['-nostdin', ...input(path), '-threads', '2', ...out], {
    timeout: 600000,
    killSignal: 'SIGKILL',
    signal,
  })
const maxPixels = 100000000
export const SHARP_LARGE_PIXELS = 16_000_000
const CLEANUP_CONCURRENCY = 16
const DEFAULT_LEASE_MS = Number(process.env.WORKER_LEASE_MS || 15 * 60 * 1000)
const DEFAULT_HEARTBEAT_MS = Number(process.env.WORKER_HEARTBEAT_MS || 30_000)

sharp.cache(false)
sharp.concurrency(2)

/**
 * Weighted FIFO concurrency gate for Sharp native decodes/encodes:
 * - Images <= 16 MP acquire 1 of 2 permits (max 2 concurrent, leaving >=2 libuv threads free for HTTP in ROLE=all).
 * - Images > 16 MP acquire both permits (max 1 concurrent, strictly bounding peak native RSS on huge images).
 */
export function createSharpGate(capacity = 2, largePixels = SHARP_LARGE_PIXELS) {
  let available = capacity
  const queue: Array<{ cost: number; grant: () => void }> = []

  function drain() {
    while (queue.length > 0 && available >= queue[0].cost) {
      const next = queue.shift()!
      available -= next.cost
      next.grant()
    }
  }

  return {
    async run<T>(pixels: number, fn: () => Promise<T>): Promise<T> {
      const cost = pixels > largePixels ? capacity : 1
      if (queue.length === 0 && available >= cost) {
        available -= cost
      } else {
        await new Promise<void>((resolve) => {
          queue.push({ cost, grant: resolve })
        })
      }
      try {
        return await fn()
      } finally {
        available += cost
        drain()
      }
    },
  }
}

const sharpGate = createSharpGate()

async function processFile(v: any, cwd: string, signal: AbortSignal) {
  signal.throwIfAborted()
  const file = join(cwd, 'source'),
    base = dirname(v.storage_key)
  await store.load(v.storage_key, file)
  signal.throwIfAborted()
  const detected = (await fileTypeFromFile(file))?.mime
  let type = 'file',
    width,
    height,
    duration,
    thumb,
    poster,
    playback
  const renditions: Record<string, { key: string; mime: string; bytes: number }> = {}
  async function save(role: string, name: string, mime: string) {
    signal.throwIfAborted()
    const path = join(cwd, name),
      key = base + '/' + name
    await store.put(key, path)
    renditions[role] = { key, mime, bytes: (await stat(path)).size }
    return key
  }
  const ext = extname(v.storage_key)
  const generic = ['.svg', '.xml', '.html', '.htm', '.js'].includes(ext) || v.mime_type === 'image/svg+xml'
  const mime = generic ? 'application/octet-stream' : detected
  if (!generic && /^(image|video)\//.test(v.mime_type)) {
    const sameContainer = mime === 'video/mp4' && ['video/quicktime', 'video/x-m4v'].includes(v.mime_type)
    check(mime === v.mime_type || sameContainer, 422, 'FORMAT_MISMATCH')
  }
  if (mime && ['image/png', 'image/jpeg', 'image/webp', 'image/gif'].includes(mime)) {
    const animated = mime === 'image/gif'
    type = animated ? 'gif' : 'image'
    // Sharp stacks all animated frames vertically. Bound the canvas and the total work separately.
    const first = sharp(file, { limitInputPixels: maxPixels })
    const m = await first.metadata()
    const animationBudget = 1_000_000_000
    if (animated) check(m.width * m.height * (m.pages || 1) <= animationBudget, 422, 'ANIMATION_TOO_LARGE')
    const image = animated
      ? sharp(file, { limitInputPixels: animationBudget, animated: true, sequentialRead: true })
      : first
    width = m.width
    height = m.pageHeight || m.height
    if ([5, 6, 7, 8].includes(m.orientation || 0)) [width, height] = [height, width]
    if (animated) duration = m.delay?.reduce((a, b) => a + b, 0)
    const pixels = (m.width || 0) * (m.pageHeight || m.height || 0) * (animated ? m.pages || 1 : 1)
    const output = animated
      ? 'view.gif'
      : mime === 'image/jpeg'
        ? 'view.jpg'
        : mime === 'image/webp'
          ? 'view.webp'
          : 'view.png'
    await sharpGate.run(pixels, async () => {
      signal.throwIfAborted()
      await sharp(file, { limitInputPixels: maxPixels })
        .rotate()
        .resize({ width: 400, withoutEnlargement: true })
        .webp()
        .toFile(join(cwd, 'thumb.webp'))
      signal.throwIfAborted()
      await (animated ? image.gif({ keepDuplicateFrames: true }) : image.rotate()).toFile(join(cwd, output))
    })
    thumb = await save('thumb', 'thumb.webp', 'image/webp')
    await save('view', output, mime)
  } else if (mime && ['video/mp4', 'video/quicktime', 'video/webm', 'video/x-matroska'].includes(mime)) {
    type = 'video'
    signal.throwIfAborted()
    const { stdout } = await exec(
      'ffprobe',
      [...input(file), '-show_entries', 'stream=codec_type,width,height:format=duration', '-of', 'json'],
      { timeout: 30000, killSignal: 'SIGKILL', signal },
    )
    const probe = JSON.parse(stdout),
      v = probe.streams.find((s: any) => s.codec_type === 'video')
    check(v && v.width * v.height <= maxPixels, 422, 'INVALID_VIDEO')
    width = v.width
    height = v.height
    duration = Math.round(Number(probe.format.duration) * 1000)
    check(Number.isSafeInteger(duration) && duration > 0 && duration < 2147483648, 422, 'INVALID_DURATION')
    signal.throwIfAborted()
    await ffmpeg(
      file,
      signal,
      '-map',
      '0:v:0',
      '-map',
      '0:a:0?',
      '-map_metadata',
      '-1',
      '-map_chapters',
      '-1',
      '-vf',
      'pad=ceil(iw/2)*2:ceil(ih/2)*2',
      '-pix_fmt',
      'yuv420p',
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-crf',
      '19',
      '-c:a',
      'aac',
      '-movflags',
      '+faststart',
      join(cwd, 'playback.mp4'),
    )
    signal.throwIfAborted()
    await ffmpeg(
      file,
      signal,
      '-ss',
      duration > 2000 ? '1' : '0',
      '-frames:v',
      '1',
      '-vf',
      'scale=min(iw\\,1280):-2',
      join(cwd, 'poster.jpg'),
    )
    poster = await save('poster', 'poster.jpg', 'image/jpeg')
    playback = await save('view', 'playback.mp4', 'video/mp4')
  } else {
    check(generic || !/^(image|video)\//.test(v.mime_type), 422, 'UNSUPPORTED_MEDIA')
    renditions.view = { key: v.storage_key, bytes: Number(v.size_bytes), mime: 'application/octet-stream' }
  }
  return { type, thumb, poster, playback, width, height, duration, renditions }
}

async function mapBounded<T>(
  items: T[],
  concurrency: number,
  fn: (item: T) => Promise<void>,
  signal?: AbortSignal,
) {
  let idx = 0
  const workers = Array.from({ length: Math.min(concurrency, items.length) }, async () => {
    while (idx < items.length && !signal?.aborted) {
      const item = items[idx++]
      await fn(item)
    }
  })
  await Promise.all(workers)
}

/**
 * Parallel cleanup_uploads completely outside any long DB transaction:
 * 1. Plain SELECT up to 100 expired/completed uncleaned uploads
 * 2. Bounded-concurrency (16) S3/local purge outside tx
 * 3. Single <2 ms bulk UPDATE + expired sessions delete
 */
async function cleanup(signal: AbortSignal) {
  signal.throwIfAborted()
  const rows = (
    await db.query(
      "select * from uploads where cleaned_at is null and (status='completed' or (expires_at<=now() and status='initiated')) order by created_at limit 100",
    )
  ).rows
  const cleaned: string[] = []
  let failures = 0
  if (rows.length) {
    await mapBounded(
      rows,
      CLEANUP_CONCURRENCY,
      async (u) => {
        if (signal.aborted) return
        try {
          await store.purge(u)
          cleaned.push(u.id)
        } catch (err: any) {
          failures++
          console.error('Upload cleanup failed', u.id, err?.code || err?.name)
        }
      },
      signal,
    )
  }
  await tx(async (c) => {
    if (cleaned.length) {
      await c.query(
        `update uploads
         set cleaned_at = now(),
             status = case when status = 'completed' then status else 'expired' end
         where id = any($1::uuid[]) and cleaned_at is null`,
        [cleaned],
      )
    }
    if (!signal.aborted) {
      await c.query('delete from sessions where expires_at<=now()')
    }
  })
  return { count: rows.length, cleaned: cleaned.length, failures }
}

type Lane = 'fast' | 'heavy'

export const CLAIM_FAST_SQL = `
  select j.*
  from jobs j
  where (
    (j.state = 'queued' and j.run_after <= now())
    or (j.state = 'running' and j.updated_at < now() - ($1 * interval '1 millisecond'))
  )
  and (
    j.kind = 'cleanup_uploads'
    or (
      j.kind = 'process_media'
      and not exists (
        select 1 from media_versions mv
        where mv.id = (j.payload->>'mediaId')::uuid
          and mv.mime_type like 'video/%'
      )
    )
  )
  order by j.run_after, j.id
  limit 1
  for update skip locked
`

export const CLAIM_HEAVY_SQL = `
  select j.*
  from jobs j
  where (
    (j.state = 'queued' and j.run_after <= now())
    or (j.state = 'running' and j.updated_at < now() - ($1 * interval '1 millisecond'))
  )
  order by
    case when j.kind = 'process_media' and exists (
      select 1 from media_versions mv
      where mv.id = (j.payload->>'mediaId')::uuid
        and mv.mime_type like 'video/%'
    ) then 0 else 1 end,
    j.run_after,
    j.id
  limit 1
  for update skip locked
`

async function claimJob(lane: Lane, leaseMs: number) {
  return tx(async (c) => {
    const job = (await c.query(lane === 'fast' ? CLAIM_FAST_SQL : CLAIM_HEAVY_SQL, [leaseMs])).rows[0]
    if (!job) return null

    // If a crashed running process_media job already exhausted max_attempts, fail it cleanly without re-running.
    if (job.kind === 'process_media' && job.state === 'running' && job.attempts >= job.max_attempts) {
      const reason = 'WORKER_TIMEOUT'
      await c.query("update jobs set state='failed',last_error=$2,updated_at=now() where id=$1", [
        job.id,
        reason,
      ])
      const v = (await c.query('select * from media_versions where id=$1', [job.payload.mediaId])).rows[0]
      if (v) {
        await c.query("update media_versions set processing_state='failed',error_message=$2 where id=$1", [
          v.id,
          reason,
        ])
        await c.query(
          `update items set status='failed',updated_at=now()
           where id=$1 and current_version=$2`,
          [v.item_id, v.version_no],
        )
      }
      return { handled: true as const }
    }

    const updated = (
      await c.query(
        `update jobs
         set state = 'running',
             attempts = case when kind = 'cleanup_uploads' then attempts else attempts + 1 end,
             updated_at = now()
         where id = $1
         returning *`,
        [job.id],
      )
    ).rows[0]

    let version = null
    if (updated.kind === 'process_media') {
      version = (await c.query('select * from media_versions where id=$1', [updated.payload.mediaId])).rows[0]
      if (version) {
        await c.query(
          "update media_versions set processing_state='processing' where id=$1 and processing_state='pending'",
          [version.id],
        )
      }
    }
    return { handled: false as const, job: updated, version }
  })
}

// Lease-based job runner: short <1 ms claim tx -> process outside tx with heartbeat -> short <1 ms finish tx.
async function runOne(
  lane: Lane,
  opts: { leaseMs: number; heartbeatMs: number; signal: AbortSignal },
): Promise<boolean> {
  if (opts.signal.aborted) return false
  const claimed = await claimJob(lane, opts.leaseMs)
  if (!claimed) return false
  if (claimed.handled) return true

  const { job, version: v } = claimed
  let hbPending: Promise<unknown> = Promise.resolve()
  const hb = setInterval(() => {
    if (opts.signal.aborted) return
    hbPending = db
      .query("update jobs set updated_at=now() where id=$1 and state='running'", [job.id])
      .catch(() => {})
  }, opts.heartbeatMs)
  hb.unref?.()

  try {
    if (job.kind === 'cleanup_uploads') {
      try {
        const res = await cleanup(opts.signal)
        if (opts.signal.aborted) {
          await db.query(
            "update jobs set state='queued',updated_at=now() where id=$1 and state='running'",
            [job.id],
          )
          return false
        }
        const nextDelay = res.cleaned === 100 ? 1 : res.cleaned === 0 && res.failures > 0 ? 60 : 900
        await db.query(
          "update jobs set state='queued',last_error=null,run_after=now()+$2*interval '1 second',updated_at=now() where id=$1",
          [job.id, nextDelay],
        )
      } catch (err: any) {
        if (opts.signal.aborted) {
          await db.query(
            "update jobs set state='queued',updated_at=now() where id=$1 and state='running'",
            [job.id],
          )
          return false
        }
        const reason = err instanceof Error ? err.message.slice(0, 200) : 'CLEANUP_FAILED'
        await db.query(
          "update jobs set state='queued',last_error=$2,run_after=now()+interval '60 seconds',updated_at=now() where id=$1",
          [job.id, reason],
        )
        throw err
      }
      return true
    }

    if (!v) {
      await db.query("update jobs set state='done',updated_at=now() where id=$1", [job.id])
      return true
    }

    const temp = await mkdtemp(join(store.stage, 'job-'))
    let result: Awaited<ReturnType<typeof processFile>> | undefined
    let failure: unknown
    try {
      result = await processFile(v, temp, opts.signal)
    } catch (err) {
      failure = err
    } finally {
      await rm(temp, { recursive: true, force: true })
    }

    // Graceful shutdown (SIGTERM/SIGINT): release lease immediately (<1 ms) without burning an attempt
    // or stranding the job in 'running' until WORKER_LEASE_MS expires.
    if (failure && opts.signal.aborted) {
      await tx(async (c) => {
        await c.query(
          "update jobs set state='queued',attempts=greatest(0,attempts-1),updated_at=now() where id=$1 and state='running'",
          [job.id],
        )
        await c.query(
          "update media_versions set processing_state='pending' where id=$1 and processing_state='processing'",
          [v.id],
        )
      })
      return false
    }

    // Short <1 ms completion/failure transaction
    await tx(async (c) => {
      if (result) {
        const r = result
        await c.query(
          "update media_versions set processing_state='ready',thumb_key=$2,poster_key=$3,playback_key=$4,width=$5,height=$6,duration_ms=$7,renditions=$8 where id=$1",
          [v.id, r.thumb, r.poster, r.playback, r.width, r.height, r.duration, r.renditions],
        )
        await c.query("update jobs set state='done',last_error=null,updated_at=now() where id=$1", [job.id])
        await c.query(
          `update items set status='ready',type=coalesce($3,type),updated_at=now(),
           version_lock=version_lock+case when current_version<$2 then 1 else 0 end,current_version=$2
           where id=$1 and (current_version=$2 or current_version<$2)`,
          [v.item_id, v.version_no, r.type],
        )
        return
      }

      const err = failure
      const invalid =
        err instanceof Error &&
        /Input file|corrupt|PNG load|pngload|invalid data|premature end|pixel limit/i.test(err.message)
      const attempts = job.attempts,
        reason = err instanceof Issue ? err.code : 'MEDIA_PROCESSING_FAILED'
      const retry = attempts < job.max_attempts && !(err instanceof Issue) && !invalid
      await c.query(
        "update jobs set state=$2,last_error=$3,run_after=now()+interval '1 second'*$4,updated_at=now() where id=$1",
        [job.id, retry ? 'queued' : 'failed', reason, 2 ** attempts],
      )
      if (retry) {
        await c.query("update media_versions set processing_state='pending' where id=$1", [v.id])
        return
      }
      await c.query("update media_versions set processing_state='failed',error_message=$2 where id=$1", [
        v.id,
        reason,
      ])
      await c.query(
        `update items set status='failed',updated_at=now()
         where id=$1 and current_version=$2`,
        [v.item_id, v.version_no],
      )
    })
    return true
  } finally {
    clearInterval(hb)
    await hbPending
  }
}

export interface WorkerOptions {
  fastLanes?: number
  heavyLanes?: number
  pollMs?: number
  leaseMs?: number
  heartbeatMs?: number
}

export function startWorker(opts: WorkerOptions = {}) {
  const fastCount = opts.fastLanes ?? 2
  const heavyCount = opts.heavyLanes ?? 1
  const pollMs = opts.pollMs ?? 350
  const leaseMs = opts.leaseMs ?? DEFAULT_LEASE_MS
  const heartbeatMs = opts.heartbeatMs ?? DEFAULT_HEARTBEAT_MS
  const controller = new AbortController()
  const { signal } = controller
  let stopped = false
  const sleepers = new Set<() => void>()

  function sleep(ms: number) {
    return new Promise<void>((resolve) => {
      if (stopped) return resolve()
      const wake = () => {
        clearTimeout(t)
        sleepers.delete(wake)
        resolve()
      }
      const t = setTimeout(wake, ms)
      sleepers.add(wake)
    })
  }

  async function laneLoop(lane: Lane) {
    while (!stopped) {
      let delay = pollMs
      try {
        if (await runOne(lane, { leaseMs, heartbeatMs, signal })) delay = 0
      } catch (err: any) {
        if (!stopped && !signal.aborted) {
          console.error('Worker retry', err?.code || err?.name)
          delay = 3000
        }
      }
      if (!stopped && delay > 0) await sleep(delay)
    }
  }

  const lanes: Promise<void>[] = []
  for (let i = 0; i < fastCount; i++) lanes.push(laneLoop('fast'))
  for (let i = 0; i < heavyCount; i++) lanes.push(laneLoop('heavy'))

  return async () => {
    stopped = true
    controller.abort()
    for (const wake of [...sleepers]) wake()
    await Promise.all(lanes)
  }
}
