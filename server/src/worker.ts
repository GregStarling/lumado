import { mkdtemp, rm, stat } from 'node:fs/promises'
import { join, dirname, extname } from 'node:path'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { fileTypeFromBuffer } from 'file-type'
import sharp from 'sharp'
import { tx, Issue, check, type Client } from './core.js'
import * as store from './storage.js'
const exec = promisify(execFile)
function envSeconds(name: string, fallback: number, min = 1, max = 300) {
  const raw = process.env[name]
  if (!raw) return fallback
  const n = Number(raw)
  if (!Number.isFinite(n)) return fallback
  return Math.min(max, Math.max(min, Math.trunc(n)))
}
const sharpTimeout = envSeconds('SHARP_TIMEOUT_SECONDS', 30)
const peekBytes = 65536
const input = (path: string, before: string[] = []) => [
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
  ...before,
  '-i',
  path,
]
const ffmpeg = (
  path: string,
  out: string[],
  { before = [], signal }: { before?: string[]; signal?: AbortSignal } = {},
) =>
  exec('ffmpeg', ['-nostdin', ...input(path, before), '-threads', '2', ...out], {
    timeout: 600000,
    killSignal: 'SIGKILL',
    signal,
  })
const maxPixels = 100000000
sharp.cache(false)
sharp.concurrency(2)
async function processFile(v: any, getTemp: () => Promise<string>, signal?: AbortSignal) {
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
  signal?.throwIfAborted()
  const detected = generic
    ? undefined
    : (await fileTypeFromBuffer(await store.peek(v.storage_key, peekBytes, signal)))?.mime
  const mime = generic ? 'application/octet-stream' : detected
  if (!generic && /^(image|video)\//.test(v.mime_type)) {
    const sameContainer = mime === 'video/mp4' && ['video/quicktime', 'video/x-m4v'].includes(v.mime_type)
    check(mime === v.mime_type || sameContainer, 422, 'FORMAT_MISMATCH')
  }
  const isImage = !!mime && ['image/png', 'image/jpeg', 'image/webp', 'image/gif'].includes(mime)
  const isVideo = !!mime && ['video/mp4', 'video/quicktime', 'video/webm', 'video/x-matroska'].includes(mime)
  if (!isImage && !isVideo) {
    check(generic || !/^(image|video)\//.test(v.mime_type), 422, 'UNSUPPORTED_MEDIA')
    renditions.view = { key: v.storage_key, bytes: Number(v.size_bytes), mime: 'application/octet-stream' }
    return { type, thumb, poster, playback, width, height, duration, renditions }
  }
  const cwd = await getTemp()
  const file = join(cwd, 'source')
  await store.load(v.storage_key, file, signal)
  async function save(role: string, name: string, mime: string) {
    signal?.throwIfAborted()
    const path = join(cwd, name),
      key = base + '/' + name
    await store.put(key, path, signal)
    renditions[role] = { key, mime, bytes: (await stat(path)).size }
    return key
  }
  if (isImage) {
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
    signal?.throwIfAborted()
    await sharp(file, { limitInputPixels: maxPixels })
      .timeout({ seconds: sharpTimeout })
      .rotate()
      .resize({ width: 400, withoutEnlargement: true })
      .webp()
      .toFile(join(cwd, 'thumb.webp'))
    thumb = await save('thumb', 'thumb.webp', 'image/webp')
    const output = animated
      ? 'view.gif'
      : mime === 'image/jpeg'
        ? 'view.jpg'
        : mime === 'image/webp'
          ? 'view.webp'
          : 'view.png'
    signal?.throwIfAborted()
    await (animated ? image.gif({ keepDuplicateFrames: true }) : image.rotate())
      .timeout({ seconds: sharpTimeout })
      .toFile(join(cwd, output))
    await save('view', output, mime)
  } else {
    type = 'video'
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
        join(cwd, 'playback.mp4'),
      ],
      { signal },
    )
    await ffmpeg(
      file,
      ['-frames:v', '1', '-vf', 'scale=min(iw\\,1280):-2', join(cwd, 'poster.jpg')],
      { before: ['-ss', duration > 2000 ? '1' : '0'], signal },
    )
    poster = await save('poster', 'poster.jpg', 'image/jpeg')
    playback = await save('view', 'playback.mp4', 'video/mp4')
  }
  return { type, thumb, poster, playback, width, height, duration, renditions }
}
async function cleanup(c: Client, signal?: AbortSignal) {
  const rows = (
    await c.query(
      "select * from uploads where cleaned_at is null and (status='completed' or (expires_at<=now() and status='initiated')) order by created_at limit 100 for update skip locked",
    )
  ).rows
  for (const u of rows) {
    if (signal?.aborted) break
    await store.purge(u)
    await c.query(
      "update uploads set cleaned_at=now(),status=case when status='completed' then status else 'expired' end where id=$1",
      [u.id],
    )
  }
  if (!signal?.aborted) await c.query('delete from sessions where expires_at<=now()')
  return rows.length
}
// Hold one transaction per worker. Worker death automatically releases the claim.
async function run(signal?: AbortSignal) {
  if (signal?.aborted) return false
  return tx(async (c) => {
    const job = (
      await c.query(
        "select * from jobs where state='queued' and run_after<=now() order by run_after,id limit 1 for update skip locked",
      )
    ).rows[0]
    if (!job) return false
    if (job.kind === 'cleanup_uploads') {
      const n = await cleanup(c, signal)
      await c.query("update jobs set run_after=now()+$2*interval '1 second' where id=$1", [
        job.id,
        n === 100 ? 1 : 900,
      ])
      return true
    }
    const v = (await c.query('select * from media_versions where id=$1', [job.payload.mediaId])).rows[0]
    let temp: string | undefined
    const getTemp = async () => (temp ??= await mkdtemp(join(store.stage, 'job-')))
    let state = 'ready',
      result
    try {
      result = await processFile(v, getTemp, signal)
    } catch (err) {
      if (signal?.aborted) throw err
      const invalid =
        err instanceof Error &&
        /Input file|corrupt|PNG load|pngload|invalid data|premature end|pixel limit|timeout:\s*\d+%|VipsImage: killed/i.test(
          err.message,
        )
      const attempts = job.attempts + 1,
        reason = err instanceof Issue ? err.code : 'MEDIA_PROCESSING_FAILED'
      const retry = attempts < job.max_attempts && !(err instanceof Issue) && !invalid
      await c.query(
        "update jobs set state=$2,last_error=$3,attempts=$4,run_after=now()+interval '1 second'*$5,updated_at=now() where id=$1",
        [job.id, retry ? 'queued' : 'failed', reason, attempts, 2 ** attempts],
      )
      if (retry) return true
      state = 'failed'
      await c.query("update media_versions set processing_state='failed',error_message=$2 where id=$1", [
        v.id,
        reason,
      ])
    } finally {
      if (temp) await rm(temp, { recursive: true, force: true })
    }
    if (result) {
      const r = result
      await c.query(
        "update media_versions set processing_state='ready',thumb_key=$2,poster_key=$3,playback_key=$4,width=$5,height=$6,duration_ms=$7,renditions=$8 where id=$1",
        [v.id, r.thumb, r.poster, r.playback, r.width, r.height, r.duration, r.renditions],
      )
      await c.query("update jobs set state='done',updated_at=now(),attempts=attempts+1 where id=$1", [job.id])
    }
    await c.query(
      `update items set status=$3,type=coalesce($4,type),updated_at=now(),
      version_lock=version_lock+case when current_version<$2 then 1 else 0 end,current_version=$2
      where id=$1 and (current_version=$2 or ($3='ready' and current_version<$2))`,
      [v.item_id, v.version_no, state, result?.type],
    )
    return true
  })
}
export function startWorker() {
  const controller = new AbortController()
  const { signal } = controller
  let timer: NodeJS.Timeout | undefined
  let active: Promise<void> | undefined
  async function step() {
    if (signal.aborted) return
    let delay = 350
    try {
      if (await run(signal)) delay = 0
    } catch (err: any) {
      if (signal.aborted) return
      console.error('Worker retry', err.code || err.name)
      delay = 3000
    }
    if (!signal.aborted) {
      timer = setTimeout(() => {
        timer = undefined
        active = step()
      }, delay)
    }
  }
  active = step()
  return async () => {
    controller.abort()
    if (timer) {
      clearTimeout(timer)
      timer = undefined
    }
    await active
  }
}
