const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { execFileSync: run } = require('node:child_process')
const { checkMetadata, verifier } = require('../scripts/signing.cjs')

test('accept only regional Microsoft Artifact Signing endpoints and a named profile', () => {
  const valid = {
    Endpoint: 'https://eus.codesigning.azure.net/',
    CodeSigningAccountName: 'example',
    CertificateProfileName: 'public-trust',
  }
  checkMetadata(valid)
  for (const Endpoint of [
    'https://eus.codesigning.azure.net.example.org',
    'https://eus.codesigning.azure.net@sample.org',
    'http://eus.codesigning.azure.net',
    'https://example.org/',
    '',
  ])
    assert.throws(() => checkMetadata({ ...valid, Endpoint }), /endpoint/)
  for (const k of ['CertificateProfileName', 'CodeSigningAccountName'])
    assert.throws(() => checkMetadata({ ...valid, [k]: ' ' }), /Missing/)
})

test('signing requires successful trust, publisher and timestamp checks before returning', () => {
  const config = {
    tool: 'test-tool',
    powershell: 'test-powershell',
    subject: 'CN=Active Brains LLC, C=US',
    dlib: 'sdk path/dlib.dll',
    metadata: 'private profile.json',
  }
  const valid = { Status: 'Valid', Timestamp: true, Subject: config.subject, Publisher: 'Active Brains LLC' }
  const file = path.resolve('example path', 'Lumado.exe')
  const calls = []
  function simulate(result) {
    return verifier(config, (program, args, { env }) => {
      calls.push([program, args])
      if (program === config.powershell) {
        assert.equal(env.LUMADO_VERIFY_FILE, file)
        return JSON.stringify(result)
      }
    }).sign(file)
  }
  simulate(valid)
  assert.deepEqual(calls[0], [
    config.tool,
    [
      'sign',
      '/v',
      '/fd',
      'SHA256',
      '/tr',
      'http://timestamp.acs.microsoft.com',
      '/td',
      'SHA256',
      '/dlib',
      config.dlib,
      '/dmdf',
      config.metadata,
      file,
    ],
  ])
  assert.deepEqual(calls[1], [config.tool, ['verify', '/pa', '/all', '/tw', '/v', file]])
  assert.equal(calls[2][0], config.powershell)
  for (const changed of [
    { Timestamp: false },
    { Status: 'UnknownError' },
    { Status: 'NotSigned' },
    { Publisher: 'Another company' },
    { Subject: 'CN=Active Brains LLC, C=GB' },
  ])
    assert.throws(() => simulate({ ...valid, ...changed }), /Unexpected publisher|Invalid or untimestamped/)
  for (const failure of ['sign', 'verify', '-NoProfile']) {
    assert.throws(
      () =>
        verifier(config, (_bin, args) => {
          if (args[0] === failure) throw Error('subprocess failed')
        }).sign(file),
      /subprocess failed/,
    )
  }
  assert.throws(() => verifier({ ...config, dlib: null }).sign(file), /configuration/)
})

test(
  'NSIS refuses a failed uninstaller hook and packages the exact hook output',
  {
    skip:
      !(process.env.MAKENSIS && process.env.SEVENZIP) &&
      'set MAKENSIS and SEVENZIP to run the packaging fixture',
  },
  () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'Lumado packaging '))
    const at = (...a) => path.join(dir, ...a)
    try {
      fs.mkdirSync(at('scripts'))
      const installer = fs.readFileSync(path.join(__dirname, '../scripts/setup.nsi'), 'utf8')
      // The test uses NSIS default icons and a single dummy payload, never a real signer.
      fs.writeFileSync(at('scripts/setup.nsi'), installer.replace(/^(?:Uninstall)?Icon .*$/gm, ''))
      fs.mkdirSync(at('dist/signed-pending'), { recursive: true })
      fs.mkdirSync(at('dist/windows-x64-signed'))
      fs.writeFileSync(at('dist/windows-x64-signed/Lumado.exe'), 'fixture')
      fs.writeFileSync(at('dist/remove.nsh'), '\n')
      const hook = at('scripts/signing.cjs')
      const flag = process.platform === 'win32' ? '/' : '-'
      const compile = () =>
        run(process.env.MAKENSIS, [flag + 'V2', flag + 'DLUMADO_SIGNED', 'scripts/setup.nsi'], {
          cwd: dir,
          stdio: 'pipe',
        })
      fs.writeFileSync(hook, "require('fs').writeFileSync('called',process.argv[2]); process.exit(9)")
      assert.throws(compile)
      assert.equal(fs.readFileSync(at('scripts/called'), 'utf8'), 'uninstaller')
      fs.writeFileSync(hook, "require('fs').copyFileSync(process.argv[3], 'before-pack.exe')")
      compile()
      run(
        process.env.SEVENZIP,
        ['x', '-y', '-oextracted', 'dist/signed-pending/Lumado-Windows-x64-Preview.exe'],
        { cwd: dir, stdio: 'pipe' },
      )
      assert.deepEqual(
        fs.readFileSync(at('scripts/before-pack.exe')),
        fs.readFileSync(at('extracted/Uninstall.exe')),
      )
      assert.equal(fs.readFileSync(at('extracted/Lumado.exe'), 'utf8'), 'fixture')
    } finally {
      fs.rmSync(dir, { recursive: true, force: true })
    }
  },
)

test(
  'signed commands on a non-Windows host stop before staging any package',
  { skip: process.platform === 'win32' },
  () => {
    const cwd = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-signing-'))
    try {
      for (const program of ['package.cjs', 'verify.cjs']) {
        assert.throws(
          () =>
            run(process.execPath, [path.join(__dirname, '../scripts', program), '--signed'], {
              cwd,
              stdio: 'pipe',
            }),
          /Windows x64 release host/,
        )
        assert.deepEqual(fs.readdirSync(cwd), [])
      }
    } finally {
      fs.rmSync(cwd, { recursive: true, force: true })
    }
  },
)
