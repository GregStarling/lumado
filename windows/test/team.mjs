// Use the repo's own isolated PostgreSQL and HTTP API. Only this test rewrites
// the synthetic HTTPS name to a disposable loopback service.
import { fixture } from '../../server/test/fixture.mjs'
import { randomUUID } from 'node:crypto'
import { mkdtempSync, rmSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import assert from 'node:assert/strict'
import { setTimeout as wait } from 'node:timers/promises'
import { Library } from '../lib/store.cjs'
import { createQueue } from '../lib/sharing.cjs'
const previousDir = process.cwd()
process.chdir('../server')
const service = await fixture()
process.chdir(previousDir)
const remote = 'https://fixture.invalid',
  request = global.fetch
const dir = mkdtempSync(join(tmpdir(), 'win-share-')),
  db = new Library(join(dir, 'db')),
  safeStorage = {
    isEncryptionAvailable: () => true,
    encryptString: (s) => Buffer.from(s),
    decryptString: (b) => b.toString(),
  }
const q = createQueue({ dir, db, safeStorage, changed() {} })
try {
  const login = async (route, body, headers = {}) =>
    request(service.origin + '/api/v1/auth/' + route, {
      method: 'POST',
      headers: { 'content-type': 'application/json', ...headers },
      body: JSON.stringify(body),
    })
  const admin = await login('setup', {
    email: 'admin@example.com',
    display_name: 'Admin',
    password: randomUUID(),
  })
  assert.equal(admin.status, 201)
  const invite = await login(
    'invites',
    {},
    { Cookie: admin.headers.get('set-cookie').split(';')[0], 'X-CSRF-Token': (await admin.json()).csrf },
  )
  assert.equal(invite.status, 201)
  global.fetch = async (url, opts) => {
    const u = new URL(url)
    assert.equal(u.origin, remote)
    if (opts.headers?.Origin) opts.headers.Origin = service.origin
    const r = await request(service.origin + u.pathname + u.search, opts)
    if (!r.ok) console.error(u.pathname, r.status)
    if (!r.headers.get('content-type')?.includes('json')) return r
    return new Response((await r.text()).replaceAll(service.origin, remote), {
      status: r.status,
      headers: r.headers,
    })
  }
  const name = 'demo@example.com',
    password = randomUUID()
  await q.run({
    action: 'set',
    mode: 'server',
    name: 'Test',
    email: name,
    password,
    endpoint: (await invite.json()).invite_url.replace(service.origin, remote),
  })
  assert.equal(q.settings().visibility, 'private')
  let previous, item, url, version
  for (let i = 0; i < 2; i++) {
    const data = readFileSync('app/gen/icon.png')
    version = db.add(data, { revision: version?.id })
    const id = await q.run({
      action: 'enqueue',
      destination: q.settings().id,
      id: version.id,
      data,
      previous,
    })
    let job
    for (let n = 0; n < 100; n++) {
      job = (await q.run({ action: 'list' })).jobs.find((j) => j.id === id)
      if (job.url || job.status.includes('Retry')) break
      await wait(150)
    }
    assert.equal(job.status, 'Ready')
    if (i) {
      assert.equal(item, job.item)
      assert.equal(job.url, url)
    }
    previous = id
    url = job.url
    item = job.item
  }
  const note = db.add(Buffer.from('plain text fixture'), {
    type: 'file',
    extension: 'txt',
    title: 'Test notes',
  })
  const requestID = await q.run({ action: 'enqueue', destination: q.settings().id, id: note.id })
  let sent
  for (let attempt = 0; attempt < 100; attempt++) {
    sent = (await q.run({ action: 'list' })).jobs.find((job) => job.id === requestID)
    if (sent.url || sent.status.includes('Retry')) break
    await wait(150)
  }
  assert.equal(sent.status, 'Ready')
  console.log('Ordinary attachment uploaded to disposable server')
  await q.run({ action: 'set', mode: 'server', email: name, password, endpoint: remote })
  console.log(
    'Disposable server: invitation, device token, private upload, replacement with stable link, sign-in passed',
  )
} finally {
  global.fetch = request
  q.stop()
  await service.close()
  rmSync(dir, { recursive: true, force: true })
}
