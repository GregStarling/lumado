// Start and discard a local object store and Lumado service for scripts/check.sh.
// Run from server. No external accounts or existing buckets are used.
import { CreateBucketCommand, PutBucketPolicyCommand, S3Client } from '@aws-sdk/client-s3'
import { spawn } from 'node:child_process'
import { randomBytes, randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { access, mkdir, mkdtemp, rm } from 'node:fs/promises'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import { fixture } from './fixture.mjs'
import { runSuite } from './suite.mjs'

async function port() {
  const server = createServer().listen(0, '127.0.0.1')
  await once(server, 'listening')
  const n = server.address().port
  await new Promise((done) => server.close(done))
  return n
}

async function localAccount(origin) {
  async function post(path, body, headers = {}) {
    const res = await fetch(origin + '/api/v1/auth/' + path, {
      method: 'POST',
      redirect: 'error',
      headers: { 'content-type': 'application/json', ...headers },
      body: JSON.stringify(body),
    })
    if (!res.ok) throw Error('Local fixture setup failed at ' + path + ' ' + res.status)
    return {
      data: await res.json(),
      cookie: res.headers.get('set-cookie')?.split(';')[0],
    }
  }
  const session = await post('setup', {
    email: 'fixture@example.com',
    display_name: 'Fixture',
    password: randomUUID(),
  })
  const token = await post(
    'tokens',
    { name: 'Transient Mac' },
    {
      cookie: session.cookie,
      'X-CSRF-Token': session.data.csrf,
    },
  )
  return token.data.token
}

if (!process.env.LUMADO_RUSTFS) throw Error('Set LUMADO_RUSTFS to a local RustFS executable')
const binary = resolve(process.env.LUMADO_RUSTFS)
await access(binary)
const address = '127.0.0.1:' + (await port())
const accessKeyId = randomBytes(10).toString('hex')
const secretAccessKey = randomBytes(18).toString('hex')
const endpoint = 'http://' + address
const bucket = (name) => 'http://' + accessKeyId + ':' + secretAccessKey + '@' + address + '/' + name
const scratch = await mkdtemp(join(tmpdir(), 'lumado-disposable-'))
const data = join(scratch, 'objects')
await mkdir(data)
const storage = spawn(binary, ['server', '--address', address, data], {
  cwd: scratch,
  stdio: 'ignore',
  env: {
    HOME: scratch,
    PATH: process.env.PATH,
    TMPDIR: scratch,
    RUSTFS_CONSOLE_ENABLE: 'false',
    RUSTFS_ACCESS_KEY: accessKeyId,
    RUSTFS_SECRET_KEY: secretAccessKey,
  },
})
const stopped = once(storage, 'exit').catch(() => {})
let instance
const cancellation = new AbortController()
const { signal } = cancellation
const stop = () => cancellation.abort(Error('Integrated checks cancelled'))
process.on('SIGTERM', stop)
process.on('SIGINT', stop)
try {
  await once(storage, 'spawn')
  const client = new S3Client({
    endpoint,
    region: 'us-east-1',
    forcePathStyle: true,
    credentials: { accessKeyId, secretAccessKey },
    maxAttempts: 1,
  })
  for (let i = 0; ; i++) {
    signal.throwIfAborted()
    if (storage.exitCode !== null || storage.signalCode || i === 120)
      throw Error('Local RustFS failed to start')
    if (
      await fetch(endpoint + '/health/ready', {
        redirect: 'error',
        signal: AbortSignal.timeout(500),
      }).then(
        (r) => r.ok,
        () => false,
      )
    )
      break
    await wait(150)
  }
  for (const Bucket of ['public-test', 'server-test', 'api-test']) {
    signal.throwIfAborted()
    await client.send(new CreateBucketCommand({ Bucket }))
  }
  await client.send(
    new PutBucketPolicyCommand({
      Bucket: 'public-test',
      Policy: JSON.stringify({
        Version: '2012-10-17',
        Statement: [
          {
            Effect: 'Allow',
            Principal: '*',
            Action: ['s3:GetObject'],
            Resource: ['arn:aws:s3:::public-test/*'],
          },
        ],
      }),
    }),
  )
  client.destroy()
  process.env.LUMADO_TEST_S3 = bucket('server-test')
  signal.throwIfAborted()
  instance = await fixture({ s3: true })
  signal.throwIfAborted()
  const token = await localAccount(instance.origin)
  await runSuite(
    '../scripts/check.sh',
    [],
    {
      ...process.env,
      LUMADO_TEST_PUBLIC_S3: bucket('public-test'),
      LUMADO_TEST_S3: bucket('api-test'),
      LUMADO_TEST_SERVER_PORT: new URL(instance.origin).port,
      LUMADO_TEST_FIXTURE_TOKEN: token,
    },
    signal,
  )
} finally {
  try {
    await instance?.close()
  } finally {
    storage.kill('SIGTERM')
    const timer = setTimeout(() => storage.kill('SIGKILL'), 5000)
    await stopped
    clearTimeout(timer)
    await rm(scratch, { recursive: true, force: true })
    process.off('SIGTERM', stop)
    process.off('SIGINT', stop)
    console.log('Disposed of local test server and object store')
  }
}
signal.throwIfAborted()
