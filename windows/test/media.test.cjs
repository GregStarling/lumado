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
