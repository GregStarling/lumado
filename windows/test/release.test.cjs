const test = require('node:test'),
  assert = require('node:assert/strict'),
  fs = require('node:fs'),
  os = require('node:os'),
  path = require('node:path')
const { build, parts, releaseName, previewName } = require('../lib/version.cjs')
const { setupName, compilerArgs } = require('../scripts/installer.cjs')
const updates = require('../lib/updates.cjs')
const { speechArgs } = require('../lib/media.cjs')
const { fileName, dragFiles } = require('../lib/dragout.cjs')
test('one version drives the installer and the name the update check looks for', async () => {
  assert.equal(parts.length, 4)
  assert.equal(updates.build, build)
  assert.equal(setupName(true), releaseName())
  assert.equal(setupName(false), previewName())
  assert.ok(compilerArgs(true).some((a) => a.endsWith('DVERSION=' + build)))
  const newer = parts.with(3, parts[3] + 1).join('.')
  const offered = async (name) =>
    updates.check(async () => ({
      ok: true,
      json: async () => [
        {
          tag_name: 'windows-v' + newer,
          draft: false,
          prerelease: false,
          assets: [name, name + '.sha256'].map((n) => ({ name: n, state: 'uploaded', size: 9 })),
        },
      ],
    }))
  assert.deepEqual(await offered(releaseName(newer)), { latest: newer, newer: true })
  assert.deepEqual(await offered(previewName(newer)), { latest: null, newer: false })
  const script = fs.readFileSync(path.join(__dirname, '../scripts/setup.nsi'), 'utf8')
  assert.ok(/^[\t\r\n -~]*$/.test(script), 'setup.nsi must stay ASCII')
  assert.ok(!/\d+\.\d+\.\d+\.\d+/.test(script), 'setup.nsi must not repeat the version')
})
test('speech runs as a command, because script files are blocked by default', () => {
  const args = speechArgs()
  assert.ok(!args.includes('-File') && !args.some((a) => /ExecutionPolicy|EncodedCommand/i.test(a)))
  assert.equal(args.at(-2), '-Command')
  assert.match(args.at(-1), /SpeechRecognitionEngine/)
  // Double quotes would need separate escaping on a Windows command line.
  assert.ok(!args.at(-1).includes('"'))
})
test('dragged captures get a readable, legal name and are removed with their capture', () => {
  assert.equal(fileName('Q3: plan / draft?. '), 'Q3- plan - draft-')
  assert.equal(fileName('con'), 'Lumado con')
  assert.equal(fileName('...'), 'Lumado')
  assert.equal(fileName('v1.2 notes'), 'v1.2 notes')
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'drag-'))
  try {
    const source = path.join(dir, 'source.png'),
      id = require('node:crypto').randomUUID()
    fs.writeFileSync(source, 'pixels')
    const drags = dragFiles(dir)
    const file = drags.prepare(id, 'A/B', source)
    assert.equal(path.basename(file), 'A-B.png')
    assert.equal(fs.readFileSync(file, 'utf8'), 'pixels')
    assert.equal(drags.prepare(id, 'A/B', source), file)
    drags.forget(id)
    assert.ok(!fs.existsSync(file))
    drags.prepare(id, 'A/B', source)
    dragFiles(dir)
    assert.ok(!fs.existsSync(file), 'copies left by a crash are cleared at launch')
    assert.throws(() => drags.prepare('../x', 'A', source))
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
