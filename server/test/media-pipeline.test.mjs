import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const tmpRoot = await mkdtemp(join(tmpdir(), 'lumado-unit-'))
process.env.APP_ORIGIN = 'http://127.0.0.1:4100'
process.env.CONTENT_ORIGIN = 'http://localhost:4100'
process.env.APP_SECRET = '0123456789abcdef0123456789abcdef'
process.env.DATABASE_URL = 'postgres://postgres:postgres@127.0.0.1:5432/postgres'
process.env.STORAGE_DRIVER = 'local'
process.env.LOCAL_STORAGE_PATH = join(tmpRoot, 'media')
process.env.LUMADO_TMP = join(tmpRoot, 'stage')

const { db } = await import('../dist/core.js')
const { canRemuxVideo } = await import('../dist/worker.js')
const { localPath, put, root } = await import('../dist/storage.js')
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
          width: 1920,
          height: 1080,
          field_order: 'progressive',
          r_frame_rate: '30/1',
        },
        { codec_name: 'aac' },
      ),
      true,
      `should accept ${profile}`,
    )
  }
  // Audio-less progressive H.264 and unknown field_order are valid
  assert.equal(
    canRemuxVideo({
      codec_name: 'h264',
      pix_fmt: 'yuv420p',
      profile: 'High',
      width: 3840,
      height: 2160,
      field_order: 'unknown',
      r_frame_rate: '60/1',
    }),
    true,
  )
})

test('canRemuxVideo rejects incompatible codecs, 10-bit, odd dims, interlaced, unusual profiles, non-AAC', () => {
  const base = {
    codec_name: 'h264',
    pix_fmt: 'yuv420p',
    profile: 'High',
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
  assert.equal(canRemuxVideo({ ...base, width: 1281 }), false)
  assert.equal(canRemuxVideo({ ...base, height: 721 }), false)
  assert.equal(canRemuxVideo({ ...base, width: 0 }), false)
  for (const field_order of ['tt', 'bb', 'tb', 'bt']) {
    assert.equal(canRemuxVideo({ ...base, field_order }), false, `should reject interlaced ${field_order}`)
  }
  assert.equal(canRemuxVideo({ ...base, r_frame_rate: '0/0' }), false)
  assert.equal(canRemuxVideo(base, { codec_name: 'mp3' }), false)
  assert.equal(canRemuxVideo(base, { codec_name: 'opus' }), false)
})

test('storage.localPath resolves safe local keys and rejects traversal', () => {
  assert.equal(localPath('u1/2027/01/item/v1/original.mp4'), join(root, 'u1/2027/01/item/v1/original.mp4'))
  assert.equal(localPath('../escape.mp4'), null)
  assert.equal(localPath('a/../../escape.mp4'), null)
  assert.equal(localPath('/etc/passwd'), null)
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
