import EmbeddedPostgres from 'embedded-postgres'
import { createServer } from 'node:net'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { randomBytes } from 'node:crypto'
import { setTimeout as wait } from 'node:timers/promises'
async function port() {
  const s = createServer().listen(0, '127.0.0.1')
  await once(s, 'listening')
  const n = s.address().port
  await new Promise((r) => s.close(r))
  return n
}
export async function fixture({ s3 = false, portOverride } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'lumado-test-'))
  const p = await port(),
    web = portOverride || (await port())
  const password = randomBytes(16).toString('hex')
  const pg = new EmbeddedPostgres({
    databaseDir: join(root, 'db'),
    user: 'postgres',
    password,
    port: p,
    persistent: false,
    initdbFlags: ['--no-sync'],
    postgresFlags: ['-h', '127.0.0.1'],
    authMethod: 'scram-sha-256',
    onLog: () => {},
    autoRehydrateSymlinks: true,
  })
  const origin = 'http://127.0.0.1:' + web
  let subprocess
  async function close() {
    if (subprocess && subprocess.exitCode === null && !subprocess.signalCode) {
      const done = once(subprocess, 'exit')
      subprocess.kill()
      await done
    }
    await pg.stop()
    await rm(root, { recursive: true, force: true })
  }
  try {
    await pg.initialise()
    await pg.start()
    const env = {
      PATH: process.env.PATH,
      LANG: 'en_US.UTF-8',
      HOME: root,
      APP_ORIGIN: origin,
      CONTENT_ORIGIN: 'http://localhost:' + web,
      PORT: String(web),
      APP_SECRET: randomBytes(32).toString('hex'),
      LUMADO_TMP: join(root, 'tmp'),
      LOCAL_STORAGE_PATH: join(root, 'files'),
      DATABASE_URL: 'postgres://postgres:' + password + '@127.0.0.1:' + p + '/postgres',
    }
    if (s3) {
      const url = new URL(process.env.LUMADO_TEST_S3)
      if (url.hostname !== '127.0.0.1' || url.protocol !== 'http:')
        throw Error('Only test with a local disposable S3 bucket')
      Object.assign(env, {
        STORAGE_DRIVER: 's3',
        S3_ENDPOINT: url.origin,
        S3_ACCESS_KEY_ID: url.username,
        S3_SECRET_ACCESS_KEY: url.password,
        S3_BUCKET: url.pathname.slice(1),
        S3_REGION: 'us-east-1',
      })
    }
    subprocess = spawn(process.execPath, ['dist/index.js'], { env, stdio: ['ignore', 'inherit', 'inherit'] })
    for (let i = 0; i < 100; i++) {
      if (subprocess.exitCode !== null) throw Error('Server exited during startup')
      if (
        await fetch(origin + '/health').then(
          (r) => r.ok,
          () => false,
        )
      )
        return { close, origin, root }
      await wait(100)
    }
    throw Error('Timeout starting Lumado')
  } catch (e) {
    await close()
    throw e
  }
}
