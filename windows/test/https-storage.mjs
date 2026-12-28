// Local HTTPS contract test. Trust is scoped to the client child process.
// The fixture records path-style requests but does not verify the AWS signature.
import { createServer } from 'node:https'
import { once } from 'node:events'
import { spawn, execFileSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { mkdtempSync, rmSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import assert from 'node:assert/strict'
import { uploadS3 } from '../lib/sharing.cjs'

if (process.argv[2] === 'client') {
  const origin = 'https://127.0.0.1:' + Number(process.argv[3])
  const cfg = {
    endpoint: origin,
    publicBase: origin + '/files',
    bucket: 'files',
    region: 'us-east-1',
    prefix: 'demo/{yyyy}/{mm}',
    accessKey: 'fictional',
  }
  const job = { id: 'check', type: 'png', date: '2026-12-28' }
  const link = await uploadS3(
    job,
    'app/gen/icon.png',
    cfg,
    'disposable',
    new AbortController().signal,
    () => {},
  )
  assert.equal(link, origin + '/files/demo/2026/12/check.png')
} else {
  const dir = mkdtempSync(join(tmpdir(), 'lumado-store-')),
    key = join(dir, 'test.key'),
    cert = join(dir, 'test.crt')
  const input = readFileSync('app/gen/icon.png')
  let server, uploaded
  const requests = []
  try {
    execFileSync(
      'openssl',
      [
        'req',
        '-newkey',
        'rsa:2048',
        '-x509',
        '-days',
        '1',
        '-nodes',
        '-subj',
        '/CN=127.0.0.1',
        '-addext',
        'subjectAltName=IP:127.0.0.1',
        '-keyout',
        key,
        '-out',
        cert,
      ],
      { stdio: 'ignore' },
    )
    server = createServer({ key: readFileSync(key), cert: readFileSync(cert) }, async (req, res) => {
      const chunks = []
      for await (const chunk of req) chunks.push(chunk)
      const method = req.method
      requests.push([method, req.url.split('?')[0], !!req.headers.authorization])
      if (method === 'PUT') {
        uploaded = Buffer.concat(chunks)
        res.setHeader('etag', '"ok"')
      }
      if (method === 'GET') {
        res.writeHead(206, { 'Content-Range': 'bytes 0-0/' + uploaded.length })
        res.end(uploaded.subarray(0, 1))
      } else res.end()
    })
    server.listen(0, '127.0.0.1')
    await once(server, 'listening')
    const child = spawn(
      process.execPath,
      [fileURLToPath(import.meta.url), 'client', String(server.address().port)],
      { stdio: 'inherit', env: { ...process.env, NODE_EXTRA_CA_CERTS: cert } },
    )
    const [code] = await once(child, 'exit')
    assert.equal(code, 0)
    assert.deepEqual(uploaded, input)
    assert.deepEqual(
      requests,
      ['PUT', 'HEAD', 'GET'].map((m) => [m, '/files/demo/2026/12/check.png', m === 'PUT']),
    )
    console.log('Temporary HTTPS storage: AWS SDK PUT, exact image bytes, public HEAD and ranged GET OK')
  } finally {
    server?.close()
    rmSync(dir, { recursive: true, force: true })
  }
}
