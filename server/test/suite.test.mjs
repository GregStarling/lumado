import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { setTimeout as wait } from 'node:timers/promises'
import { runSuite } from './suite.mjs'

test('cancelled setup cannot start the suite', async () => {
  await assert.rejects(runSuite('/usr/bin/false', [], {}, AbortSignal.abort()), { name: 'AbortError' })
})

test('cancellation stops nested test workers before returning', { timeout: 10000 }, async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'lumado-worker-'))
  const controller = new AbortController()
  const { signal } = controller
  const marker = join(root, 'worker')
  const worker = `
    const fs = require("node:fs")
    process.once('SIGTERM', () => {
      setTimeout(() => {
        fs.writeFileSync(process.env.MARKER, 'stopped')
        process.exit(0)
      }, 100)
    })
    fs.writeFileSync(process.env.MARKER, 'started')
    setTimeout(() => process.exit(1), 5000)
  `
  const result = runSuite(
    '/bin/sh',
    ['-c', '"$NODE" -e "$WORKER" & wait'],
    {
      NODE: process.execPath,
      WORKER: worker,
      MARKER: marker,
    },
    signal,
  )
  t.after(async () => {
    controller.abort()
    await result.catch(() => {})
    await rm(root, { recursive: true, force: true })
  })
  for (let i = 0; i < 100 && (await readFile(marker, 'utf8').catch(() => '')) !== 'started'; i++) {
    await wait(30)
  }
  assert.equal(await readFile(marker, 'utf8'), 'started')
  // Exercise the transient process-group query error seen during macOS teardown.
  const kill = process.kill.bind(process)
  let failedQuery = false
  t.mock.method(process, 'kill', (pid, value) => {
    if (pid < 0 && value === 0 && !failedQuery) {
      failedQuery = true
      throw Object.assign(Error('group status unavailable'), { code: 'EPERM' })
    }
    return kill(pid, value)
  })
  controller.abort()
  await assert.rejects(result, { name: 'AbortError' })
  assert.equal(failedQuery, true)
  assert.equal(await readFile(marker, 'utf8'), 'stopped')
})
