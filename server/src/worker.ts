import pg from 'pg'
import { mkdir, mkdtemp, rm, stat } from 'node:fs/promises'
import { join, dirname, extname } from 'node:path'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { fileTypeFromBuffer } from 'file-type'
import sharp from 'sharp'
import { db, envMs, JOBS_CHANNEL, need, onJobEnqueued, tx, Issue, check } from './core.js'
import * as store from './storage.js'

const exec = promisify(execFile)
const parsedThreads = Number(process.env.FFMPEG_THREADS)
const threads = String(
  Number.isInteger(parsedThreads) && parsedThreads >= 1 && parsedThreads <= 8 ? parsedThreads : 2,
)

function envSeconds(name: string, fallback: number, min = 1, max = 300) {
  const raw = process.env[name]
  if (!raw) return fallback
  const n = Number(raw)
  if (!Number.isFinite(n)) return fallback
  return Math.min(max, Math.max(min, Math.trunc(n)))
}

const sharpTimeout = envSeconds('SHARP_TIMEOUT_SECONDS', 30)
const peekBytes = 65536
const maxPixels = 100000000
export const SHARP_LARGE_PIXELS = 16_000_000
const CLEANUP_CONCURRENCY = 16
const DEFAULT_LEASE_MS = Number(process.env.WORKER_LEASE_MS || 15 * 60 * 1000)
const DEFAULT_HEARTBEAT_MS = Number(process.env.WORKER_HEARTBEAT_MS || 30_000)
const DEFAULT_FALLBACK_POLL_MS = envMs('WORKER_FALLBACK_POLL_MS', 30_000, 50, 300_000)

const remuxProfiles = new Set(['Constrained Baseline', 'Baseline', 'Main', 'High'])
const remuxAudioProfiles = new Set(['LC', 'HE-AAC', 'HE-AACv2'])
const progressiveFieldOrders = new Set(['progressive', 'unknown'])
const maxRemuxLevel = 52

function validFrameRate(rate: unknown) {
  if (typeof rate !== 'string' || !rate) return true
  const [num, den = '1'] = rate.split('/')
  const n = Number(num),
    d = Number(den)
  return Number.isFinite(n) && Number.isFinite(d) && n > 0 && d > 0
}

export type VideoCopyPlan = 'remux' | 'copy_video_transcode_audio' | 'transcode'

export function videoCopyPlan(video: any, audio?: any): VideoCopyPlan {
  if (!video) return 'transcode'
  if (video.codec_name !== 'h264' || video.pix_fmt !== 'yuv420p') return 'transcode'
  if (!remuxProfiles.has(video.profile)) return 'transcode'
  if (video.level !== undefined && video.level !== null) {
    const level = Number(video.level)
    if (!Number.isFinite(level) || level > maxRemuxLevel) return 'transcode'
  }
  if (!Number.isInteger(video.width) || !Number.isInteger(video.height)) return 'transcode'
  if (video.width <= 0 || video.height <= 0 || video.width % 2 !== 0 || video.height % 2 !== 0)
    return 'transcode'
  if (video.field_order && !progressiveFieldOrders.has(video.field_order)) return 'transcode'
  if (!validFrameRate(video.r_frame_rate)) return 'transcode'
  if (audio) {
    if (audio.codec_name !== 'aac') return 'copy_video_transcode_audio'
    if (audio.profile && !remuxAudioProfiles.has(audio.profile)) return 'copy_video_transcode_audio'
  }
  return 'remux'
}

export function canRemuxVideo(video: any, audio?: any): boolean {
  return videoCopyPlan(video, audio) === 'remux'
}

const input = (path: string, before: string[] = [], formatWhitelist = 'mov,matroska,webm') => [
  '-v',
  'error',
  '-max_alloc',
  '268435456',
  '-protocol_whitelist',
  'file',
  '-format_whitelist',
  formatWhitelist,
  '-threads',
  threads,
  ...before,
  '-i',
  path,
]

const ffmpeg = (
  path: string,
  out: string[],
  {
    before = [],
    formatWhitelist = 'mov,matroska,webm',
    signal,
  }: { before?: string[]; formatWhitelist?: string; signal?: AbortSignal } = {},
) =>
  exec('ffmpeg', ['-nostdin', ...input(path, before, formatWhitelist), '-threads', threads, ...out], {
    timeout: 600000,
    killSignal: 'SIGKILL',
    signal,
  })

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

async function processFile(v: any, getTemp: () => Promise<string>, signal: AbortSignal) {
  signal.throwIfAborted()
  const base = dirname(v.storage_key)
  let type = 'file',
    width,
    height,
    duration,
    thumb,
    poster,
    playback
  const renditions: Record<string, { key: string; mime: string; bytes: number }> = {}
  const ext = extname(v.storage_key).toLowerCase()
  const generic = ['.svg', '.xml', '.html', '.htm', '.js'].includes(ext) || v.mime_type === 'image/svg+xml'
  const detected = generic
    ? undefined
    : (await fileTypeFromBuffer(await store.peek(v.storage_key, peekBytes, signal)))?.mime
  const mime = generic ? 'application/octet-stream' : detected
  if (!generic && /^(image|video)\//.test(v.mime_type)) {
    const sameContainer =
      (mime === 'video/mp4' && ['video/quicktime', 'video/x-m4v'].includes(v.mime_type)) ||
      (mime === 'video/matroska' && v.mime_type === 'video/x-matroska') ||
      (mime === 'video/x-matroska' && v.mime_type === 'video/matroska')
    check(mime === v.mime_type || sameContainer, 422, 'FORMAT_MISMATCH')
  }
  const isImage = !!mime && ['image/png', 'image/jpeg', 'image/webp', 'image/gif'].includes(mime)
  const isVideo =
    !!mime &&
    ['video/mp4', 'video/quicktime', 'video/webm', 'video/matroska', 'video/x-matroska'].includes(mime)
  if (!isImage && !isVideo) {
    check(generic || !/^(image|video)\//.test(v.mime_type), 422, 'UNSUPPORTED_MEDIA')
    renditions.view = { key: v.storage_key, bytes: Number(v.size_bytes), mime: 'application/octet-stream' }
    return { type, thumb, poster, playback, width, height, duration, renditions }
  }

  const cwd = await getTemp()
  const direct = store.localPath(v.storage_key)
  const file = direct ?? join(cwd, 'source')
  if (!direct) await store.load(v.storage_key, file, signal)

  async function save(role: string, name: string, assetMime: string) {
    signal.throwIfAborted()
    const path = join(cwd, name),
      key = base + '/' + name
    const bytes = (await stat(path)).size
    await store.put(key, path, { move: true, signal })
    renditions[role] = { key, mime: assetMime, bytes }
    return key
  }

  if (isImage) {
    const isGif = mime === 'image/gif'
    type = isGif ? 'gif' : 'image'
    const first = sharp(file, { limitInputPixels: maxPixels })
    const m = await first.metadata()
    const animationBudget = 1_000_000_000
    const pages = m.pages || 1
    if (isGif) check(m.width * m.height * pages <= animationBudget, 422, 'ANIMATION_TOO_LARGE')
    const animated = isGif && pages > 1
    width = m.width
    height = m.pageHeight || m.height
    if ([5, 6, 7, 8].includes(m.orientation || 0)) [width, height] = [height, width]
    if (animated) {
      duration = m.delay?.reduce((a, b) => a + b, 0)
      await sharpGate.run((width || 0) * (height || 0), async () => {
        signal.throwIfAborted()
        await sharp(file, { limitInputPixels: maxPixels })
          .timeout({ seconds: sharpTimeout })
          .rotate()
          .resize({ width: 400, withoutEnlargement: true })
          .webp()
          .toFile(join(cwd, 'thumb.webp'))
      })
      signal.throwIfAborted()
      await ffmpeg(
        file,
        [
          '-an',
          '-map_metadata',
          '-1',
          '-map_chapters',
          '-1',
          '-vf',
          'scale=max(2\\,trunc(iw/2)*2):max(2\\,trunc(ih/2)*2)',
          '-pix_fmt',
          'yuv420p',
          '-c:v',
          'libx264',
          '-preset',
          'veryfast',
          '-crf',
          '22',
          '-movflags',
          '+faststart',
          join(cwd, 'view.mp4'),
        ],
        { formatWhitelist: 'gif', signal },
      )
      thumb = await save('thumb', 'thumb.webp', 'image/webp')
      playback = await save('view', 'view.mp4', 'video/mp4')
      // Preserve original GIF untouched for original download.
      renditions.download = { key: v.storage_key, mime: 'image/gif', bytes: Number(v.size_bytes) }
    } else {
      const pixels = (m.width || 0) * (m.pageHeight || m.height || 0)
      const output = isGif
        ? 'view.gif'
        : mime === 'image/jpeg'
          ? 'view.jpg'
          : mime === 'image/webp'
            ? 'view.webp'
            : 'view.png'
      const largeJpeg = mime === 'image/jpeg' && pixels > SHARP_LARGE_PIXELS
      await sharpGate.run(pixels, async () => {
        signal.throwIfAborted()
        await sharp(file, { limitInputPixels: maxPixels })
          .timeout({ seconds: sharpTimeout })
          .rotate()
          .resize({ width: 400, withoutEnlargement: true })
          .webp()
          .toFile(join(cwd, 'thumb.webp'))
        signal.throwIfAborted()
        const viewPipe = isGif
          ? sharp(file, { limitInputPixels: maxPixels }).rotate().gif()
          : largeJpeg
            ? sharp(file, { limitInputPixels: maxPixels }).rotate().jpeg({ optimiseCoding: false })
            : sharp(file, { limitInputPixels: maxPixels }).rotate()
        await viewPipe.timeout({ seconds: sharpTimeout }).toFile(join(cwd, output))
      })
      thumb = await save('thumb', 'thumb.webp', 'image/webp')
      await save('view', output, mime!)
    }
  } else {
    type = 'video'
    signal.throwIfAborted()
    const { stdout } = await exec(
      'ffprobe',
      [
        ...input(file),
        '-show_entries',
        'stream=codec_type,codec_name,pix_fmt,profile,level,width,height,field_order,r_frame_rate:format=duration',
        '-of',
        'json',
      ],
      { timeout: 30000, killSignal: 'SIGKILL', signal },
    )
    const probe = JSON.parse(stdout),
      vs = probe.streams.find((s: any) => s.codec_type === 'video'),
      as = probe.streams.find((s: any) => s.codec_type === 'audio')
    check(vs && vs.width * vs.height <= maxPixels, 422, 'INVALID_VIDEO')
    width = vs.width
    height = vs.height
    duration = Math.round(Number(probe.format.duration) * 1000)
    check(Number.isSafeInteger(duration) && duration > 0 && duration < 2147483648, 422, 'INVALID_DURATION')
    const playbackPath = join(cwd, 'playback.mp4')
    const plan = videoCopyPlan(vs, as)
    let copied = false
    if (plan !== 'transcode') {
      try {
        signal.throwIfAborted()
        await ffmpeg(
          file,
          [
            '-map',
            '0:v:0',
            '-map',
            plan === 'remux' ? '0:a:0?' : '0:a:0',
            '-map_metadata',
            '-1',
            '-map_chapters',
            '-1',
            ...(plan === 'remux' ? ['-c', 'copy'] : ['-c:v', 'copy', '-c:a', 'aac', '-b:a', '128k']),
            '-movflags',
            '+faststart',
            playbackPath,
          ],
          { signal },
        )
        copied = (await stat(playbackPath)).size > 0
      } catch (err) {
        if (signal.aborted) throw err
        copied = false
      }
      if (!copied) await rm(playbackPath, { force: true })
    }
    if (!copied) {
      signal.throwIfAborted()
      await ffmpeg(
        file,
        [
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
          playbackPath,
        ],
        { signal },
      )
    }
    const posterPath = join(cwd, 'poster.jpg')
    const extractPoster = async (seek: string) => {
      await rm(posterPath, { force: true })
      await ffmpeg(
        file,
        ['-frames:v', '1', '-vf', 'scale=min(iw\\,1280):-2', posterPath],
        { before: ['-ss', seek], signal },
      )
      const info = await stat(posterPath).catch(() => null)
      return !!info && info.size > 0
    }
    let hasPoster = false
    if (duration > 2000) {
      try {
        hasPoster = await extractPoster('1')
      } catch (err) {
        if (signal.aborted) throw err
        hasPoster = false
      }
    }
    if (!hasPoster) {
      const ok = await extractPoster('0')
      check(ok, 422, 'INVALID_VIDEO')
    }
    await sharpGate.run(1280 * 720, async () => {
      signal.throwIfAborted()
      await sharp(posterPath, { limitInputPixels: maxPixels })
        .timeout({ seconds: sharpTimeout })
        .resize({ width: 400, withoutEnlargement: true })
        .webp()
        .toFile(join(cwd, 'thumb.webp'))
    })
    poster = await save('poster', 'poster.jpg', 'image/jpeg')
    thumb = await save('thumb', 'thumb.webp', 'image/webp')
    playback = await save('view', 'playback.mp4', 'video/mp4')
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

async function cleanup(signal: AbortSignal) {
  signal.throwIfAborted()
  const rows = (
    await db.query(
      "select * from uploads where cleaned_at is null and (status in ('completed','aborted') or (expires_at<=now() and status='initiated')) order by created_at limit 100",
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
             status = case when status in ('completed','aborted') then status else 'expired' end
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

async function runOne(
  lane: Lane,
  opts: { leaseMs: number; heartbeatMs: number; signal: AbortSignal; scheduleWake: (ms: number) => void },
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
        if (nextDelay <= 60) opts.scheduleWake(nextDelay * 1000 + 25)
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

    let temp: string | undefined
    const getTemp = async () => {
      if (!temp) {
        await mkdir(store.stage, { recursive: true, mode: 0o700 })
        temp = await mkdtemp(join(store.stage, 'job-'))
      }
      return temp
    }
    let result: Awaited<ReturnType<typeof processFile>> | undefined
    let failure: unknown
    try {
      result = await processFile(v, getTemp, opts.signal)
    } catch (err) {
      failure = err
    } finally {
      if (temp) await rm(temp, { recursive: true, force: true })
    }

    // Graceful shutdown (SIGTERM/SIGINT): release lease immediately (<1 ms) without burning an attempt.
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
        await c.query('select pg_notify($1, $2)', [JOBS_CHANNEL, 'release'])
      })
      return false
    }

    let retryBackoffSec = 0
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
        /Input file|corrupt|PNG load|pngload|invalid data|premature end|pixel limit|timeout:\s*\d+%|VipsImage: killed/i.test(
          err.message,
        )
      const attempts = job.attempts,
        reason = err instanceof Issue ? err.code : 'MEDIA_PROCESSING_FAILED'
      const retry = attempts < job.max_attempts && !(err instanceof Issue) && !invalid
      const backoffSec = 2 ** attempts
      await c.query(
        "update jobs set state=$2,last_error=$3,run_after=now()+interval '1 second'*$4,updated_at=now() where id=$1",
        [job.id, retry ? 'queued' : 'failed', reason, backoffSec],
      )
      if (retry) {
        retryBackoffSec = backoffSec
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
    if (retryBackoffSec > 0) opts.scheduleWake(retryBackoffSec * 1000 + 25)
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
  fallbackPollMs?: number
  leaseMs?: number
  heartbeatMs?: number
}

export function startWorker(opts: WorkerOptions = {}) {
  const fastCount = opts.fastLanes ?? 2
  const heavyCount = opts.heavyLanes ?? 1
  const leaseMs = opts.leaseMs ?? DEFAULT_LEASE_MS
  const heartbeatMs = opts.heartbeatMs ?? DEFAULT_HEARTBEAT_MS
  const configuredFallback = opts.fallbackPollMs ?? opts.pollMs ?? DEFAULT_FALLBACK_POLL_MS
  const fallbackPollMs = Math.min(configuredFallback, Math.max(50, Math.floor(leaseMs / 2)))
  const controller = new AbortController()
  const { signal } = controller
  let stopped = false
  const sleepers = new Set<() => void>()
  const scheduledWakes = new Set<NodeJS.Timeout>()
  let pendingNotify = false

  function wakeAll() {
    if (stopped) return
    if (sleepers.size === 0) {
      pendingNotify = true
      return
    }
    pendingNotify = false
    for (const wake of [...sleepers]) wake()
  }

  function scheduleWake(ms: number) {
    if (stopped) return
    const t = setTimeout(() => {
      scheduledWakes.delete(t)
      wakeAll()
    }, Math.max(10, ms))
    t.unref?.()
    scheduledWakes.add(t)
  }

  function sleep(ms: number) {
    return new Promise<void>((resolve) => {
      if (stopped) return resolve()
      if (pendingNotify) {
        pendingNotify = false
        return resolve()
      }
      const wake = () => {
        clearTimeout(t)
        sleepers.delete(wake)
        resolve()
      }
      const t = setTimeout(wake, ms)
      t.unref?.()
      sleepers.add(wake)
    })
  }

  // Dedicated PostgreSQL LISTEN client with automatic reconnect for <1 ms cross-process wakeup
  // and 0 idle polling queries.
  let listenClient: pg.Client | null = null
  let reconnectTimer: NodeJS.Timeout | undefined
  let reconnectBackoffMs = 250

  async function connectListener() {
    if (stopped) return
    const client = new pg.Client({
      connectionString: need('DATABASE_URL'),
      connectionTimeoutMillis: 10000,
      keepAlive: true,
      keepAliveInitialDelayMillis: 10000,
    })
    listenClient = client
    let closed = false
    const onDisconnect = (err?: any) => {
      if (closed) return
      closed = true
      if (listenClient === client) listenClient = null
      client.end().catch(() => {})
      if (stopped) return
      if (err) console.error('Worker LISTEN disconnect:', err?.code || err?.message || err)
      const waitMs = reconnectBackoffMs
      reconnectBackoffMs = Math.min(5000, reconnectBackoffMs * 2)
      reconnectTimer = setTimeout(() => {
        reconnectTimer = undefined
        void connectListener()
      }, waitMs)
      reconnectTimer.unref?.()
    }
    client.on('error', onDisconnect)
    client.on('end', () => onDisconnect())
    client.on('notification', () => wakeAll())
    try {
      await client.connect()
      if (stopped) {
        await client.end().catch(() => {})
        return
      }
      await client.query(`LISTEN ${JOBS_CHANNEL}`)
      reconnectBackoffMs = 250
      // Catch any jobs enqueued while the listener was connecting or reconnecting.
      wakeAll()
    } catch (err: any) {
      onDisconnect(err)
    }
  }

  const offLocalWake = onJobEnqueued(wakeAll)
  void connectListener()

  async function laneLoop(lane: Lane) {
    while (!stopped) {
      let delay = fallbackPollMs
      try {
        if (await runOne(lane, { leaseMs, heartbeatMs, signal, scheduleWake })) delay = 0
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
    offLocalWake()
    controller.abort()
    if (reconnectTimer) {
      clearTimeout(reconnectTimer)
      reconnectTimer = undefined
    }
    for (const t of scheduledWakes) clearTimeout(t)
    scheduledWakes.clear()
    const client = listenClient
    listenClient = null
    if (client) {
      client.removeAllListeners('end')
      client.removeAllListeners('error')
      client.on('error', () => {})
      await client.end().catch(() => {})
    }
    for (const wake of [...sleepers]) wake()
    await Promise.all(lanes)
  }
}
