const test = require('node:test'),
  assert = require('node:assert/strict'),
  fs = require('fs'),
  path = require('path'),
  os = require('os'),
  { execFileSync: run } = require('child_process')
const { Library } = require('../lib/store.cjs'),
  { media, subtitle } = require('../lib/media.cjs')
test('SRT timing, order, manual lines and import', () => {
  const srt = subtitle('0.25 1.00 Start\n1 2.25 Done')
  assert.match(srt, /00:00:00,250 --> 00:00:01,000/)
  assert.equal(subtitle(srt), srt)
  assert.throws(() => subtitle('1 2 First\n1.9 4 Overlap'))
  assert.throws(() => subtitle('broken'))
})
test('two takes, presentation, corrupt part, recovery, audio/video, trim, GIF and burned captions', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'media-test-'))
  const db = new Library(path.join(dir, 'test'))
  const make = () => media({ dir, db, add: (...args) => db.add(...args) }).run
  try {
    const file = path.join(dir, 'part.webm')
    run('ffmpeg', [
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'color=black:s=320x180:r=30:d=1',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=660:duration=1',
      '-c:v',
      'libvpx',
      '-c:a',
      'libopus',
      file,
    ])
    const bytes = fs.readFileSync(file)
    const take = make(),
      id = await take({ action: 'start', options: {} })
    for (const part of [0, 1])
      for (const effects of [false, true]) await take({ id, action: 'chunk', part, bytes, effects })
    await take({ id, action: 'chunk', part: 2, bytes: Buffer.from('truncated') })
    const resume = make()
    assert.equal((await resume({ action: 'recover' }))[0].id, id)
    const interrupted = resume({ id, action: 'finish', job: id })
    await resume({ action: 'cancel', job: id })
    await assert.rejects(interrupted, /Canceled/)
    assert.equal(db.list().length, 0)
    assert.deepEqual(fs.readFileSync(path.join(dir, 'In progress', id, 'original-000000.webm')), bytes)
    const result = await resume({ id, action: 'finish' })
    assert.equal(result.warnings.length, 1)
    assert.equal(db.list().length, 2)
    const read = (id) =>
      JSON.parse(
        run('ffprobe', ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', db.fileOf(id)]),
      )
    const movie = result.id,
      meta = read(movie)
    assert.deepEqual(
      meta.streams.map((s) => s.codec_name),
      ['h264', 'aac'],
    )
    assert.ok(Math.abs(meta.format.duration - 2) < 0.15, meta.format.duration)
    const sound = run('ffmpeg', ['-loglevel', 'error', '-i', db.fileOf(movie), '-vn', '-f', 's16le', '-'])
    assert.ok(sound.some((n) => n !== 0))
    const canceled = resume({ id: movie, job: id, action: 'captions', lines: '0 0.5 Cancel me' })
    await resume({ action: 'cancel', job: id })
    await assert.rejects(canceled, /Canceled/)
    assert.equal(db.list().length, 2)
    const trimmed = read(await resume({ id: movie, action: 'trim', start: 0.2, end: 1.25 }))
    assert.ok(Math.abs(trimmed.format.duration - 1.05) < 0.08)
    const gif = read(await resume({ id: movie, action: 'convert', fps: 10, size: 800 }))
    assert.equal(gif.streams.length, 1)
    assert.equal(gif.streams[0].codec_name, 'gif')
    assert.ok(+gif.streams[0].nb_frames >= 19)
    const caption = await resume({ id: movie, action: 'captions', lines: '0.2 1.4 Lumado' })
    const pixels = (id, t) =>
      run('ffmpeg', [
        '-v',
        'error',
        '-ss',
        t,
        '-i',
        db.fileOf(id),
        '-frames:v',
        '1',
        '-pix_fmt',
        'gray',
        '-f',
        'rawvideo',
        '-',
      ])
    assert.ok(pixels(caption, '0.7').some((v) => v > 100))
    assert.ok(!pixels(movie, '0.7').some((v) => v > 100))
    assert.ok(!pixels(caption, '1.65').some((v) => v > 100))
    assert.equal((await resume({ action: 'recover' })).length, 1)
    await resume({ id, action: 'discard' })
    assert.deepEqual(await resume({ action: 'recover' }), [])
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
test('discontinuous, incompatible and truncated recordings retain originals', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rescue-')),
    db = new Library(path.join(dir, 'library'))
  const send = media({ dir, db, add: (...a) => db.add(...a) }).run
  try {
    const frame = (size, sound) =>
      run('ffmpeg', [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=' + size + ':r=30:d=1',
        ...(sound ? ['-f', 'lavfi', '-i', 'sine=frequency=420:d=1', '-c:a', 'libopus'] : []),
        '-c:v',
        'libvpx',
        '-f',
        'webm',
        '-',
      ])
    const a = frame('320x180', false)
    for (const [num, bytes] of [
      [1, frame('420x240', true)],
      [1, frame('320x180', true)],
      [2, a],
      [1, a.subarray(0, Math.floor(a.length / 2))],
    ]) {
      const id = await send({ action: 'start', options: {} })
      await send({ id, action: 'chunk', part: 0, bytes: a })
      await send({ id, action: 'chunk', part: num, bytes })
      const result = await send({ action: 'finish', id })
      assert.ok(result.warnings.length)
      assert.ok(fs.existsSync(path.join(dir, 'In progress', id, 'original-000000.webm')))
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

test('paired recording recovers matching audio and the correct half of each segment', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-pair-'))
  const db = new Library(path.join(dir, 'test'))
  const make = () => media({ dir, db, add: (...args) => db.add(...args) }).run
  try {
    const f = path.join(dir, 'paired.webm')
    const take = make()
    const id = await take({ action: 'start', options: { paired: true, halo: true, system: true } })
    for (const part of [0, 1, 2]) {
      const top = part === 1 ? 'white' : 'black'
      const bottom = part === 1 ? 'black' : 'white'
      run('ffmpeg', [
        '-v',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'color=' + top + ':s=320x180:r=30:d=0.6[a];color=' + bottom + ':s=320x180:r=30:d=0.6[b];[a][b]vstack',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=880:duration=0.6',
        '-c:v',
        'libvpx',
        '-c:a',
        'libopus',
        f,
      ])
      await take({ id, action: 'chunk', part, bytes: fs.readFileSync(f) })
    }
    const fresh = make()
    const result = await fresh({ action: 'finish', id })
    assert.deepEqual(result.warnings, [])
    assert.equal(db.list().length, 2)
    const audio = []
    for (const item of db.list()) {
      const source = db.fileOf(item.id)
      const probe = JSON.parse(run('ffprobe', ['-v', 'error', '-show_streams', '-of', 'json', source]))
      assert.deepEqual(
        probe.streams.map((s) => s.codec_name),
        ['h264', 'aac'],
      )
      assert.deepEqual([probe.streams[0].width, probe.streams[0].height], [320, 180])
      const clean = item.title === 'Screen recording'
      for (const part of [0, 1, 2]) {
        const gray = run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          String(0.3 + part * 0.6),
          '-i',
          source,
          '-vf',
          'scale=8:8',
          '-frames:v',
          '1',
          '-f',
          'rawvideo',
          '-pix_fmt',
          'gray',
          '-',
        ])
        assert.equal(gray.length, 64)
        assert.ok(gray.every((value) => (clean === (part !== 1) ? value < 10 : value > 245)))
      }
      audio.push(run('ffmpeg', ['-v', 'error', '-i', source, '-vn', '-f', 's16le', '-']))
    }
    assert.ok(audio[0].length > 140000)
    assert.deepEqual(audio[0], audio[1])
    assert.deepEqual(await fresh({ action: 'recover' }), [])
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

test('missing or damaged recording settings keep paired source files and never publish a stacked movie', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'media-settings-'))
  const db = new Library(path.join(dir, 'test'))
  const make = () => media({ dir, db, add: (...args) => db.add(...args) }).run
  try {
    const bytes = run('ffmpeg', [
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=320x360:r=10:d=0.5',
      '-c:v',
      'libvpx',
      '-f',
      'webm',
      '-',
    ])
    const take = make()
    const options = { paired: true, halo: true }
    const id = await take({ action: 'start', options })
    await take({ id, action: 'chunk', part: 0, bytes })
    const p = path.join(dir, 'In progress', id)
    const raw = path.join(
      p,
      fs.readdirSync(p).find((f) => f.endsWith('.webm')),
    )
    const settings = path.join(p, 'options.json')
    const fresh = make()
    for (const bad of [
      undefined,
      '{',
      'null',
      'false',
      '[]',
      '{"paired":"false"}',
      '{}',
      '{"paired":false}',
    ]) {
      if (bad === undefined) fs.unlinkSync(settings)
      else fs.writeFileSync(settings, bad)
      await assert.rejects(fresh({ id, action: 'finish' }), /options\.json|settings/i)
      assert.deepEqual(fs.readFileSync(raw), bytes)
      assert.equal(db.list().length, 0)
      assert.equal((await fresh({ action: 'recover' }))[0].id, id)
    }
    // Preview 3 originally wrote a paired take under the old base filename.
    fs.writeFileSync(settings, JSON.stringify(options))
    fs.renameSync(raw, path.join(p, 'original-000000.webm'))
    assert.deepEqual((await fresh({ id, action: 'finish' })).warnings, [])
    assert.equal(db.list().length, 2)
    for (const item of db.list()) {
      const streams = JSON.parse(
        run('ffprobe', ['-v', 'error', '-show_streams', '-of', 'json', db.fileOf(item.id)]),
      ).streams
      assert.deepEqual([streams[0].width, streams[0].height], [320, 180])
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
