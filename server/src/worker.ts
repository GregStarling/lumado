import { mkdir, mkdtemp, rm, stat } from 'node:fs/promises'
import { join, dirname, extname } from 'node:path'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { fileTypeFromFile } from 'file-type'
import sharp from 'sharp'
import { tx, Issue, check, type Client } from './core.js'
import * as store from './storage.js'
const exec = promisify(execFile)
const parsedThreads = Number(process.env.FFMPEG_THREADS)
const threads = String(
  Number.isInteger(parsedThreads) && parsedThreads >= 1 && parsedThreads <= 8 ? parsedThreads : 2,
)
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
  threads,
  '-i',
  path,
]
const ffmpeg = (path: string, ...out: string[]) =>
  exec('ffmpeg', ['-nostdin', ...input(path), '-threads', threads, ...out], {
    timeout: 600000,
    killSignal: 'SIGKILL',
  })
const maxPixels = 100000000
sharp.cache(false)
sharp.concurrency(2)
async function processFile(v: any, cwd: string) {
  const direct = store.localPath(v.storage_key)
  const file = direct ?? join(cwd, 'source'),
    base = dirname(v.storage_key)
  if (!direct) await store.load(v.storage_key, file)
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
    const path = join(cwd, name),
      key = base + '/' + name
    const bytes = (await stat(path)).size
    await store.put(key, path, { move: true })
    renditions[role] = { key, mime, bytes }
    return key
  }
  const ext = extname(v.storage_key)
  const generic = ['.svg', '.xml', '.html', '.htm', '.js'].includes(ext) || v.mime_type === 'image/svg+xml'
  const mime = generic ? 'application/octet-stream' : detected
  if (!generic && /^(image|video)\//.test(v.mime_type)) {
    const sameContainer =
      (mime === 'video/mp4' && ['video/quicktime', 'video/x-m4v'].includes(v.mime_type)) ||
      (mime === 'video/matroska' && v.mime_type === 'video/x-matroska') ||
      (mime === 'video/x-matroska' && v.mime_type === 'video/matroska')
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
    const output = animated
      ? 'view.gif'
      : mime === 'image/jpeg'
        ? 'view.jpg'
        : mime === 'image/webp'
          ? 'view.webp'
          : 'view.png'
    if (animated) {
      await first
        .clone()
        .rotate()
        .resize({ width: 400, withoutEnlargement: true })
        .webp()
        .toFile(join(cwd, 'thumb.webp'))
      await image.gif({ keepDuplicateFrames: true }).toFile(join(cwd, output))
    } else {
      const baseImage = first.rotate()
      await baseImage
        .clone()
        .resize({ width: 400, withoutEnlargement: true })
        .webp()
        .toFile(join(cwd, 'thumb.webp'))
      await baseImage.clone().toFile(join(cwd, output))
    }
    thumb = await save('thumb', 'thumb.webp', 'image/webp')
    await save('view', output, mime)
  } else if (
    mime &&
    ['video/mp4', 'video/quicktime', 'video/webm', 'video/matroska', 'video/x-matroska'].includes(mime)
  ) {
    type = 'video'
    const { stdout } = await exec(
      'ffprobe',
      [
        ...input(file),
        '-show_entries',
        'stream=codec_type,codec_name,pix_fmt,profile,level,width,height,field_order,r_frame_rate:format=duration',
        '-of',
        'json',
      ],
      { timeout: 30000, killSignal: 'SIGKILL' },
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
        await ffmpeg(
          file,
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
        )
        copied = (await stat(playbackPath)).size > 0
      } catch {
        copied = false
      }
      if (!copied) await rm(playbackPath, { force: true })
    }
    if (!copied) {
      await ffmpeg(
        file,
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
      )
    }
    const posterPath = join(cwd, 'poster.jpg')
    await ffmpeg(
      file,
      '-ss',
      duration > 2000 ? '1' : '0',
      '-frames:v',
      '1',
      '-vf',
      'scale=min(iw\\,1280):-2',
      posterPath,
    )
    await sharp(posterPath, { limitInputPixels: maxPixels })
      .resize({ width: 400, withoutEnlargement: true })
      .webp()
      .toFile(join(cwd, 'thumb.webp'))
    poster = await save('poster', 'poster.jpg', 'image/jpeg')
    thumb = await save('thumb', 'thumb.webp', 'image/webp')
    playback = await save('view', 'playback.mp4', 'video/mp4')
  } else {
    check(generic || !/^(image|video)\//.test(v.mime_type), 422, 'UNSUPPORTED_MEDIA')
    renditions.view = { key: v.storage_key, bytes: Number(v.size_bytes), mime: 'application/octet-stream' }
  }
  return { type, thumb, poster, playback, width, height, duration, renditions }
}
async function cleanup(c: Client) {
  const rows = (
    await c.query(
      "select * from uploads where cleaned_at is null and (status='completed' or (expires_at<=now() and status='initiated')) order by created_at limit 100 for update skip locked",
    )
  ).rows
  for (const u of rows) {
    await store.purge(u)
    await c.query(
      "update uploads set cleaned_at=now(),status=case when status='completed' then status else 'expired' end where id=$1",
      [u.id],
    )
  }
  await c.query('delete from sessions where expires_at<=now()')
  return rows.length
}
// Hold one transaction per worker. Worker death automatically releases the claim.
async function run() {
  return tx(async (c) => {
    const job = (
      await c.query(
        "select * from jobs where state='queued' and run_after<=now() order by run_after,id limit 1 for update skip locked",
      )
    ).rows[0]
    if (!job) return false
    if (job.kind === 'cleanup_uploads') {
      const n = await cleanup(c)
      await c.query("update jobs set run_after=now()+$2*interval '1 second' where id=$1", [
        job.id,
        n === 100 ? 1 : 900,
      ])
      return true
    }
    const v = (await c.query('select * from media_versions where id=$1', [job.payload.mediaId])).rows[0]
    await mkdir(store.stage, { recursive: true, mode: 0o700 })
    const temp = await mkdtemp(join(store.stage, 'job-'))
    let state = 'ready',
      result
    try {
      result = await processFile(v, temp)
    } catch (err) {
      const invalid =
        err instanceof Error &&
        /Input file|corrupt|PNG load|pngload|invalid data|premature end|pixel limit/i.test(err.message)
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
      await rm(temp, { recursive: true, force: true })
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
  let stopped = false,
    timer: NodeJS.Timeout
  async function step() {
    let delay = 350
    try {
      if (await run()) delay = 0
    } catch (err: any) {
      console.error('Worker retry', err.code || err.name)
      delay = 3000
    }
    if (!stopped) timer = setTimeout(step, delay)
  }
  void step()
  return () => {
    stopped = true
    clearTimeout(timer)
  }
}
