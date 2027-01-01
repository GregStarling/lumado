import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createServer } from 'node:http'
import { mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { promisify } from 'node:util'

const execFileAsync = promisify(execFile)

const tmpRoot = await mkdtemp(join(tmpdir(), 'lumado-unit-'))
process.env.APP_ORIGIN = 'http://127.0.0.1:4100'
process.env.CONTENT_ORIGIN = 'http://localhost:4100'
process.env.APP_SECRET = '0123456789abcdef0123456789abcdef'
process.env.DATABASE_URL = 'postgres://postgres:postgres@127.0.0.1:5432/postgres'
process.env.STORAGE_DRIVER = 'local'
process.env.LOCAL_STORAGE_PATH = join(tmpRoot, 'media')
process.env.LUMADO_TMP = join(tmpRoot, 'stage')

const { db } = await import('../dist/core.js')
const { canRemuxVideo, videoCopyPlan } = await import('../dist/worker.js')
const { localPath, put, root, stage, stream } = await import('../dist/storage.js')
const { previewURL } = await import('../dist/items.js')

test.after(async () => {
  await db.end()
  await rm(tmpRoot, { recursive: true, force: true })
})

test('canRemuxVideo accepts browser-safe progressive H.264/yuv420p/AAC streams', () => {
  for (const profile of ['Constrained Baseline', 'Baseline', 'Main', 'High']) {
    assert.equal(
      canRemuxVideo(
        {
          codec_name: 'h264',
          pix_fmt: 'yuv420p',
          profile,
          level: 51,
          width: 1920,
          height: 1080,
          field_order: 'progressive',
          r_frame_rate: '30/1',
        },
        { codec_name: 'aac', profile: 'LC' },
      ),
      true,
      `should accept ${profile}`,
    )
  }
  for (const audioProfile of ['LC', 'HE-AAC', 'HE-AACv2', undefined]) {
    assert.equal(
      canRemuxVideo(
        {
          codec_name: 'h264',
          pix_fmt: 'yuv420p',
          profile: 'High',
          level: 52,
          width: 3840,
          height: 2160,
          field_order: 'progressive',
          r_frame_rate: '60/1',
        },
        { codec_name: 'aac', profile: audioProfile },
      ),
      true,
      `should accept audio profile ${audioProfile}`,
    )
  }
  // Audio-less progressive H.264, unknown field_order, and unset/0 level are valid
  assert.equal(
    canRemuxVideo({
      codec_name: 'h264',
      pix_fmt: 'yuv420p',
      profile: 'High',
      level: 0,
      width: 3840,
      height: 2160,
      field_order: 'unknown',
      r_frame_rate: '60/1',
    }),
    true,
  )
})

test('canRemuxVideo rejects incompatible codecs, 10-bit, high H.264 level, odd dims, interlaced, unusual profiles, non-AAC/exotic AAC', () => {
  const base = {
    codec_name: 'h264',
    pix_fmt: 'yuv420p',
    profile: 'High',
    level: 51,
    width: 1280,
    height: 720,
    field_order: 'progressive',
    r_frame_rate: '30/1',
  }
  assert.equal(canRemuxVideo(null), false)
  assert.equal(canRemuxVideo({ ...base, codec_name: 'hevc' }), false)
  assert.equal(canRemuxVideo({ ...base, codec_name: 'vp9' }), false)
  assert.equal(canRemuxVideo({ ...base, pix_fmt: 'yuv420p10le' }), false)
  assert.equal(canRemuxVideo({ ...base, pix_fmt: 'yuv444p' }), false)
  assert.equal(canRemuxVideo({ ...base, profile: 'High 10' }), false)
  assert.equal(canRemuxVideo({ ...base, profile: 'High 4:4:4 Predictive' }), false)
  assert.equal(canRemuxVideo({ ...base, level: 53 }), false)
  assert.equal(canRemuxVideo({ ...base, level: 60 }), false)
  assert.equal(canRemuxVideo({ ...base, level: 'invalid' }), false)
  assert.equal(canRemuxVideo({ ...base, width: 1281 }), false)
  assert.equal(canRemuxVideo({ ...base, height: 721 }), false)
  assert.equal(canRemuxVideo({ ...base, width: 0 }), false)
  for (const field_order of ['tt', 'bb', 'tb', 'bt']) {
    assert.equal(canRemuxVideo({ ...base, field_order }), false, `should reject interlaced ${field_order}`)
  }
  assert.equal(canRemuxVideo({ ...base, r_frame_rate: '0/0' }), false)
  assert.equal(canRemuxVideo(base, { codec_name: 'mp3' }), false)
  assert.equal(canRemuxVideo(base, { codec_name: 'opus' }), false)
  for (const exoticAudioProfile of ['Main', 'SSR', 'LTP']) {
    assert.equal(
      canRemuxVideo(base, { codec_name: 'aac', profile: exoticAudioProfile }),
      false,
      `should reject exotic AAC profile ${exoticAudioProfile}`,
    )
  }
})

test('videoCopyPlan selects remux, copy_video_transcode_audio, or transcode accurately', () => {
  const validVideo = {
    codec_name: 'h264',
    pix_fmt: 'yuv420p',
    profile: 'High',
    level: 51,
    width: 1920,
    height: 1080,
    field_order: 'progressive',
    r_frame_rate: '30/1',
  }
  // Full remux: compliant H.264 + no audio or allowlisted AAC
  assert.equal(videoCopyPlan(validVideo), 'remux')
  for (const profile of ['LC', 'HE-AAC', 'HE-AACv2', undefined]) {
    assert.equal(videoCopyPlan(validVideo, { codec_name: 'aac', profile }), 'remux')
  }
  // Selective video copy + audio transcode: compliant H.264 + non-AAC or exotic AAC
  for (const audio of [
    { codec_name: 'pcm_s16le' },
    { codec_name: 'opus' },
    { codec_name: 'flac' },
    { codec_name: 'mp3' },
    { codec_name: 'ac3' },
    { codec_name: 'aac', profile: 'Main' },
    { codec_name: 'aac', profile: 'SSR' },
    { codec_name: 'aac', profile: 'LTP' },
  ]) {
    assert.equal(
      videoCopyPlan(validVideo, audio),
      'copy_video_transcode_audio',
      `should copy video & transcode audio for ${JSON.stringify(audio)}`,
    )
    assert.equal(canRemuxVideo(validVideo, audio), false)
  }
  // Full transcode: non-compliant video regardless of audio codec
  for (const badVideo of [
    null,
    { ...validVideo, codec_name: 'hevc' },
    { ...validVideo, codec_name: 'vp9' },
    { ...validVideo, pix_fmt: 'yuv420p10le' },
    { ...validVideo, profile: 'High 10' },
    { ...validVideo, level: 53 },
    { ...validVideo, width: 1921 },
    { ...validVideo, height: 1081 },
    { ...validVideo, field_order: 'tt' },
    { ...validVideo, r_frame_rate: '0/0' },
  ]) {
    assert.equal(videoCopyPlan(badVideo, { codec_name: 'pcm_s16le' }), 'transcode')
    assert.equal(videoCopyPlan(badVideo, { codec_name: 'aac', profile: 'LC' }), 'transcode')
  }
})

test('storage.localPath resolves safe local keys and rejects traversal or internal .tmp', async () => {
  assert.equal(localPath('u1/2027/01/item/v1/original.mp4'), join(root, 'u1/2027/01/item/v1/original.mp4'))
  assert.equal(localPath(''), null)
  assert.equal(localPath('.'), null)
  assert.equal(localPath('../escape.mp4'), null)
  assert.equal(localPath('a/../../escape.mp4'), null)
  assert.equal(localPath('/etc/passwd'), null)
  assert.equal(localPath('.tmp'), null)
  assert.equal(localPath('.tmp/job-123/playback.mp4'), null)
  assert.equal(localPath('u1/../.tmp/job-123/playback.mp4'), null)
  await assert.rejects(stream('.tmp/secret.mp4'), { status: 404, code: 'NOT_FOUND' })
  // Explicit LUMADO_TMP override from test setup is honored
  assert.equal(stage, join(tmpRoot, 'stage'))
})

test('storage.stage defaults to LOCAL_STORAGE_PATH/.tmp for local driver and honors LUMADO_TMP / S3 defaults', async () => {
  const distDir = fileURLToPath(new URL('../dist', import.meta.url))
  const storageUrl = pathToFileURL(join(distDir, 'storage.js')).href
  const coreUrl = pathToFileURL(join(distDir, 'core.js')).href
  const localRoot = join(tmpRoot, 'default-local-media')
  const customStage = join(localRoot, 'custom-stage')
  const baseEnv = { ...process.env }
  delete baseEnv.LUMADO_TMP

  const runProbe = async (extraEnv) => {
    const script = `
      const { db } = await import(${JSON.stringify(coreUrl)})
      const { root, stage, localPath } = await import(${JSON.stringify(storageUrl)})
      try {
        console.log(JSON.stringify({
          root,
          stage,
          tmpExposed: localPath('.tmp/job-1/out.mp4'),
          customExposed: localPath('custom-stage/job-1/out.mp4'),
          normalPath: localPath('u1/2027/01/item/v1/original.mp4'),
        }))
      } finally {
        await db.end()
      }
    `
    const { stdout } = await execFileAsync(process.execPath, ['--input-type=module', '-e', script], {
      env: { ...baseEnv, ...extraEnv },
    })
    return JSON.parse(stdout.trim())
  }

  // 1. Local driver without LUMADO_TMP defaults stage to <LOCAL_STORAGE_PATH>/.tmp
  const localDefault = await runProbe({
    STORAGE_DRIVER: 'local',
    LOCAL_STORAGE_PATH: localRoot,
  })
  assert.equal(localDefault.stage, join(localDefault.root, '.tmp'))
  assert.equal(localDefault.tmpExposed, null)
  assert.equal(localDefault.normalPath, join(localDefault.root, 'u1/2027/01/item/v1/original.mp4'))

  // 2. Local driver with LUMADO_TMP inside root honors override and blocks localPath exposure
  const localOverride = await runProbe({
    STORAGE_DRIVER: 'local',
    LOCAL_STORAGE_PATH: localRoot,
    LUMADO_TMP: customStage,
  })
  assert.equal(localOverride.stage, customStage)
  assert.equal(localOverride.tmpExposed, null)
  assert.equal(localOverride.customExposed, null)

  // 3. S3 driver without LUMADO_TMP keeps OS tmpdir default
  const s3Default = await runProbe({
    STORAGE_DRIVER: 's3',
    S3_ENDPOINT: 'http://127.0.0.1:9000',
    S3_REGION: 'us-east-1',
    S3_BUCKET: 'lumado-unit-bucket',
    S3_ACCESS_KEY_ID: 'test-key',
    S3_SECRET_ACCESS_KEY: 'test-secret',
  })
  assert.equal(s3Default.stage, join(tmpdir(), 'lumado-processing'))
})

test('storage.put preserves default copy contract and supports move fast-path', async () => {
  const srcCopy = join(tmpRoot, 'copy-src.bin')
  await writeFile(srcCopy, 'preserve-me')
  await put('unit/copied.bin', srcCopy)
  assert.equal(await readFile(srcCopy, 'utf8'), 'preserve-me')
  assert.equal(await readFile(localPath('unit/copied.bin'), 'utf8'), 'preserve-me')

  const srcMove = join(tmpRoot, 'move-src.bin')
  await writeFile(srcMove, 'move-me')
  await put('unit/moved.bin', srcMove, { move: true })
  await assert.rejects(stat(srcMove), { code: 'ENOENT' })
  assert.equal(await readFile(localPath('unit/moved.bin'), 'utf8'), 'move-me')
})

test('previewURL uses thumb for new videos and falls back to poster for legacy videos without thumb_key', () => {
  const item = { id: 'item-1', current_version: 1, version_lock: 1 }
  assert.equal(previewURL({ ...item, type: 'file' }), null)
  assert.match(previewURL({ ...item, type: 'image' }), /\/media\/item-1\/1\/thumb\?/)
  assert.match(previewURL({ ...item, type: 'gif' }), /\/media\/item-1\/1\/thumb\?/)
  assert.match(
    previewURL({ ...item, type: 'video', thumb_key: 'u/2027/01/item-1/v1/thumb.webp' }),
    /\/media\/item-1\/1\/thumb\?/,
  )
  assert.match(previewURL({ ...item, type: 'video', thumb_key: null }), /\/media\/item-1\/1\/poster\?/)
  assert.match(previewURL({ ...item, type: 'video' }), /\/media\/item-1\/1\/poster\?/)
})

test('S3 storage driver returns null from localPath and preserves source file on put(..., { move: true })', async () => {
  const received = []
  const server = createServer((req, res) => {
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      received.push({ method: req.method, url: req.url, body: Buffer.concat(chunks).toString('utf8') })
      res.writeHead(200, { ETag: '"s3-unit-etag"' })
      res.end()
    })
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  const { port } = server.address()
  const srcFile = join(tmpRoot, 's3-move-src.bin')
  await writeFile(srcFile, 's3-payload-bytes')

  const distDir = fileURLToPath(new URL('../dist', import.meta.url))
  const storageUrl = pathToFileURL(join(distDir, 'storage.js')).href
  const coreUrl = pathToFileURL(join(distDir, 'core.js')).href
  const script = `
    import assert from 'node:assert/strict'
    const { db } = await import(${JSON.stringify(coreUrl)})
    const { localPath, put } = await import(${JSON.stringify(storageUrl)})
    try {
      assert.equal(localPath('u1/2027/01/item/v1/original.mp4'), null)
      assert.equal(localPath('../escape.mp4'), null)
      await put('unit/s3-move.bin', ${JSON.stringify(srcFile)}, { move: true })
    } finally {
      await db.end()
    }
  `
  try {
    await execFileAsync(process.execPath, ['--input-type=module', '-e', script], {
      env: {
        ...process.env,
        STORAGE_DRIVER: 's3',
        S3_ENDPOINT: `http://127.0.0.1:${port}`,
        S3_REGION: 'us-east-1',
        S3_BUCKET: 'lumado-unit-bucket',
        S3_ACCESS_KEY_ID: 'test-key',
        S3_SECRET_ACCESS_KEY: 'test-secret',
      },
    })
    assert.equal(received.length, 1)
    assert.equal(received[0].method, 'PUT')
    assert.equal(new URL(received[0].url, 'http://127.0.0.1').pathname, '/lumado-unit-bucket/unit/s3-move.bin')
    assert.equal(received[0].body, 's3-payload-bytes')
    // Source file must remain intact on S3 even when { move: true } is passed
    assert.equal(await readFile(srcFile, 'utf8'), 's3-payload-bytes')
  } finally {
    await new Promise((resolve) => server.close(resolve))
  }
})
