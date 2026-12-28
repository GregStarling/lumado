const test = require('node:test'),
  assert = require('node:assert/strict'),
  fs = require('fs'),
  path = require('path'),
  os = require('os')
const { Library } = require('../lib/store.cjs'),
  { createQueue, address, uploadServer } = require('../lib/sharing.cjs')
const { setTimeout: delay } = require('node:timers/promises')
const png = Buffer.from('89504e470d0a1a0a11223344', 'hex')
function setup(upload) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'outbox-test-')),
    db = new Library(path.join(dir, 'images'))
  const id = db.add(Buffer.from('private original')).id
  const make = () =>
    createQueue({
      dir,
      db,
      upload,
      safeStorage: {
        isEncryptionAvailable: () => true,
        encryptString: (s) => Buffer.from(s),
        decryptString: (b) => b.toString(),
      },
      changed() {},
    })
  return { dir, id, make, db }
}
const profile = { action: 'set', mode: 'server', endpoint: 'https://example.invalid', secret: 'glt_fixture' }
test('local-only, explicit flattened snapshot, offline retry on reopen and independent deletion', async () => {
  let tries = 0
  const { dir, id, make, db } = setup(async (j, file) => {
    assert.deepEqual(fs.readFileSync(file), png)
    if (++tries === 1) throw Error('offline')
    return 'https://example.invalid/short'
  })
  let q = make()
  try {
    const send = { action: 'enqueue', id, data: png }
    await assert.rejects(q.run(send))
    assert.equal(tries, 0)
    await q.run(profile)
    assert.equal(q.settings().visibility, 'private')
    assert.ok(!fs.readFileSync(path.join(dir, 'Outbox/jobs.json'), 'utf8').includes(profile.secret))
    send.destination = q.settings().id
    const job = await q.run(send)
    await delay(15)
    assert.equal(tries, 1)
    await q.run({ action: 'set', mode: 'local' })
    db.remove(id)
    q.stop()
    q = make()
    await q.run({ action: 'retry', id: job })
    await delay(1300)
    assert.equal(tries, 1)
    await q.run({ action: 'restore', id: send.destination })
    await delay(1300)
    assert.equal((await q.run({ action: 'list' })).jobs[0].url, 'https://example.invalid/short')
    await q.run({ action: 'cancel', id: job })
    assert.deepEqual((await q.run({ action: 'list' })).jobs, [])
  } finally {
    q.stop()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
test('reject insecure upload URLs and prevent bearer disclosure to presigned hosts', async () => {
  assert.throws(() => address('http://example.invalid'))
  assert.throws(() => address('https://key:word@example.invalid'))
  const { dir } = setup(),
    file = path.join(dir, 'file')
  fs.writeFileSync(file, Buffer.alloc(5 * 1024 * 1024))
  const old = global.fetch,
    requests = []
  global.fetch = async (url, opts) => {
    const u = new URL(url)
    requests.push(u.pathname)
    assert.equal(opts.redirect, 'error')
    if (u.hostname === 'object.invalid') {
      assert.ok(!opts.headers.Authorization)
      assert.equal(opts.body.length, 5 * 1024 * 1024)
      return new Response('', { headers: { ETag: 'part1' } })
    }
    assert.equal(opts.headers.Authorization, 'Bearer glt_fixture')
    if (u.pathname.endsWith('/uploads'))
      return Response.json({
        upload_id: 'test',
        part_size: 6 * 1024 * 1024,
        parts: [],
        next_parts: [{ url: 'https://object.invalid/key?signature=x', part_number: 1 }],
      })
    if (u.pathname.endsWith('/complete'))
      return Response.json({ item: { version_no: 2, id: 'it', share_url: 'https://example.invalid/shared' } })
    return Response.json({ version_no: 2, id: 'it', status: 'ready', current_version: 2 })
  }
  try {
    const link = await uploadServer(
      { id: 'x', title: 'sample', type: 'png' },
      file,
      profile,
      profile.secret,
      new AbortController().signal,
      () => {},
    )
    assert.equal(link, 'https://example.invalid/shared')
    assert.equal(requests.length, 4)
  } finally {
    global.fetch = old
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
test('credential denial, disk write failure and double click do not publish unintended copies', async () => {
  let sends = 0,
    available = false
  const { dir, db, id } = setup()
  const q = createQueue({
    dir,
    db,
    changed() {},
    safeStorage: {
      isEncryptionAvailable: () => available,
      encryptString: (s) => Buffer.from(s),
      decryptString: (b) => b.toString(),
    },
    upload: async () => {
      sends++
      throw Error('no network')
    },
  })
  const rename = fs.renameSync
  try {
    await assert.rejects(q.run(profile), /credential protection/)
    available = true
    await q.run(profile)
    const req = { action: 'enqueue', destination: q.settings().id, data: png, id }
    fs.renameSync = (from, to) => {
      if (to.endsWith('jobs.json')) throw Error('Simulated disk failure')
      return rename(from, to)
    }
    await assert.rejects(q.run(req), /disk failure/)
    await assert.rejects(q.run({ action: 'set', mode: 'local' }), /disk failure/)
    assert.equal(q.settings().mode, 'server')
    fs.renameSync = rename
    await delay(1300)
    assert.equal(sends, 0)
    assert.deepEqual((await q.run({ action: 'list' })).jobs, [])
    assert.deepEqual(fs.readdirSync(path.join(dir, 'Outbox')), ['jobs.json'])
    const both = await Promise.allSettled([q.run(req), q.run(req)])
    assert.equal(both.filter((j) => j.status === 'fulfilled').length, 1)
    await delay(10)
    assert.equal(sends, 1)
  } finally {
    fs.renameSync = rename
    q.stop()
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
test('S3 multipart restarts from the last saved ETag and repeats only public verification', async () => {
  const { uploadS3 } = require('../lib/sharing.cjs')
  const { S3Client } = require('@aws-sdk/client-s3'),
    send = S3Client.prototype.send,
    fetch = global.fetch
  const { dir } = setup(),
    file = path.join(dir, 'synthetic.png')
  const cfg = {
    bucket: 'test',
    endpoint: 'https://example.invalid',
    publicBase: 'https://static.invalid',
    region: 'us-east-1',
    prefix: 'captures/{yyyy}/{mm}',
    accessKey: 'fixture',
  }
  const job = { date: '2026-04-10T00:00:00Z', type: 'png', id: 'sample' }
  const parts = [],
    checks = []
  fs.writeFileSync(file, Buffer.alloc(9 * 1024 * 1024))
  let checkpoint,
    fail = true
  S3Client.prototype.send = async (command) => {
    const { Key, PartNumber, MultipartUpload } = command.input
    assert.equal(Key, 'captures/2026/04/sample.png')
    if (PartNumber) {
      parts.push(PartNumber)
      if (fail && PartNumber === 2) {
        fail = false
        throw Error('offline')
      }
      return { ETag: 'ok' + PartNumber }
    }
    if (MultipartUpload) {
      assert.equal(MultipartUpload.Parts.length, 2)
      return {}
    }
    return { UploadId: 'session-id' }
  }
  global.fetch = async (url, opts) => {
    assert.equal(url, 'https://static.invalid/captures/2026/04/sample.png')
    assert.equal(opts.redirect, 'error')
    checks.push(opts.method || 'GET')
    if (checks.length === 1) throw Error('no public access')
    return new Response(null, { status: 200 })
  }
  const resume = (j) =>
    uploadS3(j, file, cfg, 'synthetic', new AbortController().signal, () => {
      checkpoint = structuredClone(j)
    })
  try {
    await assert.rejects(resume(job), /offline/)
    assert.deepEqual(checkpoint.parts, [{ PartNumber: 1, ETag: 'ok1' }])
    await assert.rejects(resume(checkpoint), /public access/)
    assert.ok(checkpoint.sent)
    await resume(checkpoint)
    assert.deepEqual(parts, [1, 2, 2])
    assert.deepEqual(checks, ['HEAD', 'HEAD', 'GET'])
  } finally {
    S3Client.prototype.send = send
    global.fetch = fetch
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
test('a lost S3 completion is recognized, an expired session restarts and an outage keeps its session', async () => {
  const { uploadS3 } = require('../lib/sharing.cjs')
  const { S3Client } = require('@aws-sdk/client-s3'),
    send = S3Client.prototype.send,
    fetch = global.fetch
  const { dir } = setup(),
    file = path.join(dir, 'synthetic.png')
  fs.writeFileSync(file, Buffer.alloc(9 * 1024 * 1024))
  const cfg = {
    bucket: 'test',
    endpoint: 'https://example.invalid',
    publicBase: 'https://static.invalid',
    region: 'us-east-1',
    accessKey: 'fixture',
  }
  const failure = (name, status) =>
    Object.assign(Error(name), { name, ...(status ? { $metadata: { httpStatusCode: status } } : {}) })
  const job = () => ({
    id: 'sample',
    date: '2026-04-10T00:00:00Z',
    type: 'png',
    s3id: 'old',
    parts: [
      { PartNumber: 1, ETag: 'a' },
      { PartNumber: 2, ETag: 'b' },
    ],
  })
  let head,
    calls = []
  S3Client.prototype.send = async (command) => {
    const name = command.constructor.name.replace('Command', '')
    calls.push(name)
    if (name === 'HeadObject') return head()
    if (name === 'CreateMultipartUpload') {
      assert.equal(command.input.Metadata['lumado-id'], 'sample')
      return { UploadId: 'new' }
    }
    if (command.input.UploadId === 'old') throw failure('NoSuchUpload', 404)
    return { ETag: 'fresh' }
  }
  global.fetch = async () => new Response(null, { status: 200 })
  const run = (j) => uploadS3(j, file, cfg, 'synthetic', new AbortController().signal, () => {})
  try {
    let j = job()
    head = () => ({ Metadata: { 'lumado-id': 'sample' } })
    assert.equal(await run(j), 'https://static.invalid/sample.png')
    assert.ok(j.sent)
    assert.deepEqual(calls, ['CompleteMultipartUpload', 'HeadObject'])
    for (const other of [
      () => ({ Metadata: { 'lumado-id': 'someone-else' } }),
      () => ({}),
      () => {
        throw failure('NotFound', 404)
      },
      () => {
        throw failure('Forbidden', 403)
      },
    ]) {
      j = job()
      head = other
      await assert.rejects(run(j), /expired/)
      assert.ok(!j.s3id && !j.sent)
      calls = []
      await run(j)
      assert.ok(j.sent)
      assert.deepEqual(calls, [
        'CreateMultipartUpload',
        'UploadPart',
        'UploadPart',
        'CompleteMultipartUpload',
      ])
    }
    for (const outage of [failure('TimeoutError'), failure('InternalError', 503)]) {
      j = job()
      head = () => {
        throw outage
      }
      await assert.rejects(run(j), outage)
      assert.equal(j.s3id, 'old')
      assert.equal(j.parts.length, 2)
    }
  } finally {
    S3Client.prototype.send = send
    global.fetch = fetch
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
