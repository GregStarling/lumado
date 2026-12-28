// Disposable account, disposable PostgreSQL and application server. No Keychain.
import { fixture } from './fixture.mjs'
import { randomUUID } from 'node:crypto'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import assert from 'node:assert/strict'

const { origin, close } = await fixture()
try {
  const post = (path, body, headers = {}) =>
    fetch(origin + '/api/v1/auth/' + path, {
      method: 'POST',
      body: JSON.stringify(body),
      headers: { 'content-type': 'application/json', ...headers },
    })
  const setup = await post('setup', {
    email: 'admin@example.com', display_name: 'Test', password: randomUUID(),
  })
  assert.equal(setup.status, 201)
  const invite = await post('invites', {}, {
    cookie: setup.headers.get('set-cookie').split(';')[0], 'X-CSRF-Token': (await setup.json()).csrf,
  })
  assert.equal(invite.status, 201)
  const child = spawn('swift', ['test', '-j', '4', '-Xswiftc', '-DLUMADO_TEAM_FIXTURE',
    '--filter', 'TeamConnectionTests'], {
    cwd: '..', stdio: 'inherit',
    env: { ...process.env, LUMADO_TEAM_FIXTURE: (await invite.json()).invite_url },
  })
  const [code] = await once(child, 'exit')
  assert.equal(code, 0)
} finally { await close() }
