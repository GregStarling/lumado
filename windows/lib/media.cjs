const fs = require('fs'),
  path = require('path'),
  { spawn } = require('child_process'),
  { randomUUID } = require('crypto')
const { assertId, json, atomic } = require('./store.cjs')
const binary =
  process.platform === 'win32' &&
  process.resourcesPath &&
  fs.existsSync(path.join(process.resourcesPath, 'ffmpeg.exe'))
    ? path.join(process.resourcesPath, 'ffmpeg.exe')
    : 'ffmpeg'
function exec(cmd, args, cwd, inspect = false, signal) {
  return new Promise((resolve, reject) => {
    signal?.throwIfAborted()
    const child = spawn(cmd, args, { cwd, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] })
    const stop = () => child.kill()
    signal?.addEventListener('abort', stop, { once: true })
    let out = '',
      error = ''
    child.stdout.on('data', (v) => (out += v))
    child.stderr.on('data', (v) => (error = (error + v).slice(inspect ? 0 : -640)))
    child.on('error', reject)
    child.on('close', (code) => {
      signal?.removeEventListener('abort', stop)
      if (signal?.aborted) return reject(signal.reason)
      if (code || (inspect && /truncat|premature|corrupt|invalid data|error (?:while|during)/i.test(error)))
        return reject(Error(error || 'Media conversion failed. Original files are unchanged.'))
      if (!inspect) return resolve(out)
      const size = error.match(/Video:.*?\b(\d{1,5}x\d{1,5})\b/)
      if (!size) return reject(Error('Missing video dimensions.'))
      resolve(size[1] + (/Audio:/.test(error) ? ':audio' : ':silent'))
    })
  })
}
const common = ['-hide_banner', '-loglevel', 'error', '-nostdin', '-y']
const mp4 = [
  '-c:v',
  'libx264',
  '-preset',
  'veryfast',
  '-crf',
  '18',
  '-pix_fmt',
  'yuv420p',
  '-c:a',
  'aac',
  '-ar',
  '48000',
  '-movflags',
  '+faststart',
]
const safeInput = (file) => [
  '-protocol_whitelist',
  'file',
  '-format_whitelist',
  'mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,png_pipe,jpeg_pipe,gif,tiff_pipe,webp_pipe,bmp_pipe,image2,heif',
  '-i',
  file,
]
const even = 'scale=trunc(iw/2)*2:trunc(ih/2)*2'
function subtitle(lines) {
  let last = 0
  const format = (t) => new Date(Math.round(t * 1000)).toISOString().slice(11, 23).replace('.', ',')
  const stamp = (s) =>
    s
      .replace(',', '.')
      .split(':')
      .reduce((n, v) => 60 * n + Number(v), 0)
  const all = lines.replace(/\r/g, '').trim()
  if (!all) throw Error('Enter at least one caption.')
  const groups = all.includes('-->')
    ? all.split(/\n\s*\n/).map((g) =>
        g
          .replace(/^\d+\n/, '')
          .replace(/\s+-->\s+/, ' ')
          .replace(/\n/g, ' '),
      )
    : all.split('\n')
  return groups
    .map((g, i) => {
      const m = g.trim().match(/^([\d.,:]+)\s+([\d.,:]+)\s+(.+)$/)
      if (!m) throw Error('Use start, end and text on each line, for example 0 2.5 Welcome.')
      const a = stamp(m[1]),
        b = stamp(m[2])
      if (!Number.isFinite(a + b) || a < last || b <= a || b >= 86400 || m[3].length > 84)
        throw Error('Check caption times, order and the 84-character limit on line ' + (i + 1) + '.')
      last = b
      return i + 1 + '\n' + format(a) + ' --> ' + format(b) + '\n' + m[3] + '\n'
    })
    .join('\n')
}
function gif(opts) {
  const fps = [10, 15, 20].includes(+opts.fps) ? +opts.fps : 15
  const size = [800, 1280].includes(+opts.size)
    ? ",scale='min(" + Number(opts.size) + ",iw)':-2:flags=lanczos"
    : ''
  // Per-frame palettes keep memory bounded on long screen captures.
  return [
    '-t',
    '60',
    '-filter_complex',
    '[0:v]fps=' + fps + size + ',split[a][b];[a]palettegen=stats_mode=single[p];[b][p]paletteuse=new=1',
    '-an',
    '-loop',
    '0',
  ]
}
// Windows blocks script files by default on client editions, so a -File launch
// is refused under the default policy. Passing the text as a command is allowed there.
// It changes no policy, and language restrictions still apply.
function speechArgs() {
  const script = fs.readFileSync(path.join(__dirname, 'transcribe.ps1'), 'utf8')
  return ['-NoProfile', '-NonInteractive', '-Command', script]
}
function media({ dir, db, add }) {
  const pending = path.join(dir, 'In progress')
  fs.mkdirSync(pending, { recursive: true })
  const folder = (id) => path.join(pending, assertId(id))
  const ff = (args, cwd, signal) => exec(binary, [...common, ...args], cwd, false, signal)
  const jobs = new Map()
  const sessions = new Map(),
    busy = new Set()
  async function transcode(file, opts, args, ext) {
    const tmp = fs.mkdtempSync(path.join(dir, 'edit-'))
    try {
      const out = path.join(tmp, 'out.' + ext)
      if (opts.subs) atomic(path.join(tmp, 'subtitles.srt'), subtitle(opts.subs))
      await ff([...safeInput(file), ...args, out], tmp, opts.signal)
      opts.signal?.throwIfAborted()
      return (opts.stage || add)(out, {
        type: ext,
        title: opts.title,
        revision: opts.revision,
        region: opts.region,
      })
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true })
    }
  }
  async function importFile(file, movie, opts) {
    return transcode(file, opts, movie ? ['-vf', even, ...mp4] : ['-frames:v', '1'], movie ? 'mp4' : 'png')
  }
  async function finish(id, signal) {
    const p = folder(id),
      options = json(path.join(p, 'options.json'), null)
    const files = fs.readdirSync(p)
    const pairedFiles = files.some((name) => name.startsWith('paired-') && name.endsWith('.webm'))
    // Missing settings must never turn two stacked views into one export or
    // authorize deletion. A distinct prefix also protects new takes on rollback.
    if (
      !options ||
      typeof options !== 'object' ||
      Array.isArray(options) ||
      ('paired' in options && typeof options.paired !== 'boolean') ||
      (options.paired && (options.gif || !(options.zoom || options.halo))) ||
      (pairedFiles &&
        (!options.paired || files.some((name) => /^(original|presentation)-.*\.webm$/.test(name))))
    ) {
      throw Error('Recording settings are missing or inconsistent. The original parts were kept.')
    }
    if (busy.has(id)) throw Error('This recording is already exporting.')
    busy.add(id)
    sessions.delete(id)
    try {
      const results = [],
        warnings = []
      for (const prefix of ['original', 'presentation']) {
        // Preview 3 used original-* with paired=true. Earlier releases
        // kept the two views in separate original-* and presentation-* files.
        const source = pairedFiles ? 'paired' : options.paired ? 'original' : prefix
        const parts = files.filter((name) => name.startsWith(source + '-') && name.endsWith('.webm')).sort()
        if (!parts.length) {
          if (prefix === 'original' || (!options.gif && (options.zoom || options.halo)))
            warnings.push('Missing ' + prefix)
          continue
        }
        const clips = []
        let profile
        if (parts.some((f, i) => Number(f.slice(source.length + 1, -5)) !== i))
          warnings.push('Missing ' + prefix + ' part')
        for (const [i, f] of parts.entries()) {
          const out = prefix + i + '.mp4'
          try {
            const shape = await exec(
              binary,
              [
                '-hide_banner',
                '-loglevel',
                'info',
                '-nostdin',
                '-xerror',
                '-nostats',
                '-y',
                ...safeInput(f),
                '-vf',
                (options.paired ? 'crop=iw:ih/2:0:' + (prefix === 'original' ? '0' : 'ih/2') + ',' : '') +
                  even +
                  ',fps=30',
                ...mp4,
                out,
              ],
              p,
              true,
              signal,
            )
            if (profile && profile !== shape) throw Error('Incompatible recording part')
            if ((options.mic || options.system) && shape.endsWith(':silent'))
              warnings.push('Missing sound in ' + f)
            profile = shape
            if (fs.statSync(path.join(p, out)).size < 800) throw Error('empty')
            clips.push(out)
          } catch {
            signal?.throwIfAborted()
            warnings.push(f)
          }
        }
        if (!clips.length) continue
        atomic(path.join(p, 'parts.txt'), clips.map((f) => "file '" + f + "'").join('\n'))
        const ext = options.gif ? 'gif' : 'mp4',
          result = path.join(p, prefix + '.' + ext)
        await ff(
          [
            '-f',
            'concat',
            '-safe',
            '1',
            '-i',
            'parts.txt',
            ...(options.gif ? gif(options) : ['-c', 'copy', '-movflags', '+faststart']),
            result,
          ],
          p,
          signal,
        )
        // Wait for both views before adding either to the library. A canceled
        // conversion must leave the original parts available for a retry.
        results.push([
          result,
          {
            title:
              prefix === 'presentation'
                ? 'Presentation'
                : options.gif
                  ? 'Animated capture'
                  : 'Screen recording',
            type: ext,
          },
        ])
      }
      signal?.throwIfAborted()
      if (!results.length) throw Error('No playable parts. The unfinished folder is still available.')
      const created = results.map(([file, opts]) => add(file, opts))
      if (!warnings.length) fs.rmSync(p, { recursive: true })
      return { id: created.at(-1).id, warnings }
    } finally {
      busy.delete(id)
    }
  }
  async function run(d) {
    if (d.action === 'cancel') {
      jobs.get(d.job)?.abort(Error('Canceled. Original files are unchanged.'))
      return
    }
    if (!d.job) return perform(d)
    const key = assertId(d.job)
    if (jobs.has(key)) throw Error('Already processing.')
    const worker = new AbortController()
    jobs.set(key, worker)
    try {
      return await perform(d, worker.signal)
    } finally {
      jobs.delete(key)
    }
  }
  async function perform(d, signal) {
    const { action, id } = d
    if (action === 'start') {
      const key = randomUUID()
      fs.mkdirSync(folder(key))
      atomic(path.join(folder(key), 'options.json'), JSON.stringify(d.options))
      sessions.set(key, d.options.paired === true)
      return key
    }
    if (action === 'chunk') {
      if (!sessions.has(id) || !Number.isSafeInteger(d.part) || d.part < 0)
        throw Error('Recording is closed.')
      fs.appendFileSync(
        path.join(
          folder(id),
          (sessions.get(id) ? 'paired' : d.effects ? 'presentation' : 'original') +
            '-' +
            String(d.part).padStart(6, '0') +
            '.webm',
        ),
        Buffer.from(d.bytes),
      )
      return
    }
    if (action === 'recover')
      return fs
        .readdirSync(pending)
        .filter((f) => /^[a-f0-9-]{36}$/.test(f) && !busy.has(f))
        .map((id) => ({ id, time: fs.statSync(folder(id)).birthtimeMs }))
    if (action === 'finish') return finish(id, signal)
    if (action === 'discard') {
      if (busy.has(id)) throw Error('Export in progress')
      sessions.delete(id)
      fs.rmSync(folder(id), { recursive: true })
      return
    }
    if (action === 'folder') return require('electron').shell.openPath(folder(id))
    if (action === 'srt') return subtitle(d.lines)
    if (action === 'selectSrt') {
      const r = await require('electron').dialog.showOpenDialog({
        filters: [{ name: 'SubRip', extensions: ['srt'] }],
        properties: ['openFile'],
      })
      if (!r.canceled) return subtitle(fs.readFileSync(r.filePaths[0], 'utf8'))
      return
    }
    const item = db.get(id),
      file = db.fileOf(id)
    if (item.type !== 'mp4') throw Error('Choose a video.')
    if (action === 'transcribe') {
      if (process.platform !== 'win32') throw Error('Windows speech recognition is required.')
      const tmp = fs.mkdtempSync(path.join(dir, 'audio-'))
      try {
        await ff([...safeInput(file), '-vn', '-ac', '1', '-ar', '16000', 'speech.wav'], tmp, signal)
        return await exec(
          path.join(process.env.SystemRoot, 'System32/WindowsPowerShell/v1.0/powershell.exe'),
          speechArgs(),
          tmp,
          false,
          signal,
        )
      } finally {
        fs.rmSync(tmp, { recursive: true, force: true })
      }
    }
    if (action === 'trim') {
      if (!Number.isFinite(d.start + d.end) || d.start < 0 || d.start >= d.end)
        throw Error('Choose a valid time range.')
      return (
        await transcode(
          file,
          { signal, title: item.title + ' · Trim' },
          ['-ss', String(d.start), '-t', String(d.end - d.start), '-vf', even, ...mp4],
          'mp4',
        )
      ).id
    }
    if (action === 'convert')
      return (await transcode(file, { signal, title: item.title + ' · GIF' }, gif(d), 'gif')).id
    if (action === 'captions')
      return (
        await transcode(
          file,
          { signal, title: item.title + ' · Captioned', subs: subtitle(d.lines) },
          ['-vf', even + ',subtitles=subtitles.srt', ...mp4],
          'mp4',
        )
      ).id
    throw Error('Unknown media action.')
  }
  return { run, importFile }
}
module.exports = { media, subtitle, speechArgs }
