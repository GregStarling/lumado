const fs = require('fs'),
  path = require('path'),
  os = require('os'),
  assert = require('assert/strict'),
  { execFileSync: run } = require('child_process'),
  crypto = require('crypto')
const { NtExecutable, NtExecutableResource, Resource, Data } = require('resedit')
const cache = process.env.LUMADO_CACHE || path.resolve('dist/cache')
const version = require('../package.json').devDependencies.electron
const signed = process.argv[2] === '--signed'
if (process.argv.length !== (signed ? 3 : 2)) throw Error('Expected no flags or --signed')
const staging = signed ? 'windows-x64-signed' : 'windows-x64'
const destination = path.resolve('dist', staging)
const app = path.join(destination, 'resources/app')
function obtain(url, hash) {
  const file = path.join(cache, url.split('/').pop())
  if (!fs.existsSync(file))
    run('curl', ['-fsSL', '--retry', '2', '--proto', '=https', url, '-o', file], { stdio: 'inherit' })
  assert.equal(
    crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex'),
    hash,
    'Download integrity failed: ' + path.basename(file),
  )
  return file
}
async function build() {
  const { configuration, verifier } = require('./signing.cjs')
  const signer = signed ? verifier(configuration(true)) : null
  const output = signed ? 'dist/signed-pending' : 'dist'
  if (signed && (fs.existsSync('dist/signed') || fs.existsSync(output)))
    throw Error('Use a clean release workspace. Signed or pending files already exist.')
  fs.mkdirSync(cache, { recursive: true })
  const ename = 'electron-v' + version + '-win32-x64.zip'
  const zip = obtain(
    'https://github.com/electron/electron/releases/download/v' + version + '/' + ename,
    JSON.parse(fs.readFileSync('node_modules/electron/checksums.json'))[ename],
  )
  const ff = obtain(
    'https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/download/autobuild-2026-12-28-13-27/ffmpeg-n8.1.4-54-gc9f829d653-win64-gpl-8.1.zip',
    'c01ee31c603e3793d9ac1f4f1a55b1d41e0b37f8f1802a8907d3d707f57b437a',
  )
  fs.rmSync(destination, { recursive: true, force: true })
  const extract = require('extract-zip')
  await extract(zip, { dir: destination })
  fs.rmSync(path.join(destination, 'resources/default_app.asar'), { force: true })
  fs.mkdirSync(app, { recursive: true })
  for (const f of [
    'package.json',
    'package-lock.json',
    'main.cjs',
    'preload.cjs',
    'lib',
    'app',
    'guide.html',
  ])
    fs.cpSync(f, path.join(app, f), { recursive: true })
  for (const [f, name] of [
    ['../COPYING.GPLv3', 'COPYING.GPLv3'],
    ['../docs/scroll-check.html', 'scroll-check.html'],
    ['node_modules/lucide-static/LICENSE', 'Lucide-LICENSE'],
  ])
    fs.copyFileSync(f, path.join(app, name))
  const ffDir = fs.mkdtempSync(path.join(os.tmpdir(), 'lumado-tools-'))
  try {
    await extract(ff, { dir: ffDir })
    const src = path.join(ffDir, fs.readdirSync(ffDir)[0])
    fs.copyFileSync(path.join(src, 'bin/ffmpeg.exe'), path.join(destination, 'resources/ffmpeg.exe'))
    fs.copyFileSync(path.join(src, 'LICENSE.txt'), path.join(destination, 'resources/FFmpeg-LICENSE.txt'))
  } finally {
    fs.rmSync(ffDir, { recursive: true, force: true })
  }
  console.log('Verified runtime and FFmpeg. Installing pinned Windows dependencies…')
  run('npm', ['ci', '--no-audit', '--no-fund', '--ignore-scripts', '--os=win32', '--cpu=x64', '--omit=dev'], {
    cwd: app,
    stdio: 'inherit',
    shell: process.platform === 'win32',
  })
  assert.ok(fs.existsSync(path.join(app, 'node_modules/@koromix/koffi-win32-x64')))
  const ico = await require('png-to-ico').default('app/gen/icon.png')
  fs.writeFileSync('dist/Lumado.ico', ico)
  const exePath = path.join(destination, 'electron.exe')
  const exe = NtExecutable.from(fs.readFileSync(exePath), { ignoreCert: true }),
    res = NtExecutableResource.from(exe)
  for (const group of Resource.IconGroupEntry.fromEntries(res.entries))
    Resource.IconGroupEntry.replaceIconsForResource(
      res.entries,
      group.id,
      group.lang,
      Data.IconFile.from(ico).icons.map((i) => i.data),
    )
  for (const ver of Resource.VersionInfo.fromEntries(res.entries)) {
    ver.setFileVersion(1, 0, 1, 4)
    ver.setProductVersion(1, 0, 1, 4)
    for (const lang of ver.getAllLanguagesForStringValues())
      ver.setStringValues(lang, {
        CompanyName: 'Active Brains LLC',
        FileDescription: 'Lumado for Windows',
        ProductName: 'Lumado',
        OriginalFilename: 'Lumado.exe',
        InternalName: 'Lumado',
        LegalCopyright: 'Lumado contributors and Electron contributors',
      })
    ver.outputToResourceEntries(res.entries)
  }
  res.outputResource(exe)
  fs.writeFileSync(path.join(destination, 'Lumado.exe'), Buffer.from(exe.generate()))
  fs.unlinkSync(exePath)
  if (signed) signer.sign(path.join(destination, 'Lumado.exe'))
  const names = fs.readdirSync(destination, { recursive: true }).map((s) => s.replaceAll('\\', '/'))
  const files = names.filter((n) => fs.statSync(path.join(destination, n)).isFile())
  const directories = names
    .filter((n) => fs.statSync(path.join(destination, n)).isDirectory())
    .sort((a, b) => b.length - a.length)
  const quote = (n) => '"$INSTDIR\\' + n.replaceAll('/', '\\').replaceAll('$', '$$$$') + '"'
  fs.writeFileSync(
    'dist/remove.nsh',
    [...files.map((n) => 'Delete ' + quote(n)), ...directories.map((n) => 'RMDir ' + quote(n))].join('\n'),
  )
  console.log('Building installer with ' + files.length + ' files')
  if (signed) fs.mkdirSync(output)
  const flag = process.platform === 'win32' ? '/' : '-'
  const options = signed ? [flag + 'DLUMADO_SIGNED'] : []
  run(process.env.MAKENSIS || 'makensis', [flag + 'V2', ...options, 'scripts/setup.nsi'], {
    stdio: 'inherit',
  })
  const name = 'Lumado-Windows-x64-Preview.exe'
  const setup = path.join(output, name)
  if (signed) {
    signer.sign(setup)
    // Verify the unpacked app and uninstaller before releasing a checksum.
    require('./verify.cjs').verifyPayload(setup, destination, signer)
  }
  fs.writeFileSync(
    setup + '.sha256',
    crypto.createHash('sha256').update(fs.readFileSync(setup)).digest('hex') +
      '  ' +
      path.basename(setup) +
      '\n',
  )
  if (signed) fs.renameSync(output, 'dist/signed')
  console.log('Created ' + (signed ? path.join('dist/signed', name) : setup))
}
build().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
