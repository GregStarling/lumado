const fs = require('node:fs'),
  path = require('node:path'),
  crypto = require('node:crypto'),
  os = require('node:os'),
  assert = require('node:assert/strict')
const { execFileSync: run } = require('node:child_process')
const { setupName } = require('./installer.cjs')
function pe(name, arch) {
  const f = fs.openSync(name, 'r')
  try {
    const header = Buffer.alloc(4096)
    fs.readSync(f, header)
    assert.equal(header.readUInt16LE(), 0x5a4d)
    const pos = header.readUInt32LE(60)
    assert.equal(header.readUInt32LE(pos), 0x4550)
    assert.equal(header.readUInt16LE(pos + 4), arch, name)
  } finally {
    fs.closeSync(f)
  }
}
const hash = (file) => crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex')
function verifyPayload(setup, root, signer) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-unpack-'))
  try {
    run(process.env.SEVENZIP || '7zz', ['x', '-y', '-o' + tmp, setup], { stdio: 'inherit' })
    const files = fs
      .readdirSync(root, { recursive: true })
      .filter((n) => fs.statSync(path.join(root, n)).isFile())
    for (const name of files) {
      const a = path.join(root, name),
        b = path.join(tmp, name)
      assert.equal(hash(a), hash(b), name)
      if (/\.(exe|dll|node)$/i.test(name)) pe(b, 0x8664)
    }
    for (const n of [
      'Lumado.exe',
      'Uninstall.exe',
      'resources/ffmpeg.exe',
      'resources/app/app/gen/icons.mjs',
      'resources/app/guide.html',
      'resources/app/node_modules/@koromix/koffi-win32-x64/win32_x64/koffi.node',
      'resources/app/node_modules/@tesseract.js-data/eng/4.0.0_best_int/eng.traineddata.gz',
    ]) {
      assert.ok(fs.statSync(path.join(tmp, n)).size > 0, n)
    }
    if (signer) {
      signer.verify(path.join(tmp, 'Lumado.exe'))
      signer.verify(path.join(tmp, 'Uninstall.exe'))
    }
    const sources = [
      'main.cjs',
      'preload.cjs',
      'package.json',
      'package-lock.json',
      'guide.html',
      ...['lib', 'app'].flatMap((folder) =>
        fs
          .readdirSync(folder, { recursive: true })
          .filter((p) => fs.statSync(path.join(folder, p)).isFile())
          .map((p) => path.join(folder, p)),
      ),
    ]
    for (const n of sources) assert.equal(hash(n), hash(path.join(tmp, 'resources/app', n)), n)
    console.log(
      files.length +
        ' payloads match, Windows app binaries are x64, source and assets match the current checkout.',
    )
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true })
  }
}
module.exports = { verifyPayload }
if (require.main === module) {
  const signed = process.argv[2] === '--signed'
  if (process.argv.length !== (signed ? 3 : 2)) throw Error('Expected no flags or --signed')
  const { configuration, verifier } = require('./signing.cjs')
  const signer = signed ? verifier(configuration()) : null
  const setup = path.join(signed ? 'dist/signed' : 'dist', setupName(signed))
  assert.equal(hash(setup), fs.readFileSync(setup + '.sha256', 'utf8').split(' ')[0])
  if (signed) signer.verify(setup)
  verifyPayload(setup, signed ? 'dist/windows-x64-signed' : 'dist/windows-x64', signer)
}
