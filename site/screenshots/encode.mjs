// Run by render.sh after checking the app version and rendering both sets of PNGs.
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { siteMeta } from '../data.mjs'

const root = process.env.SAMPLE_ROOT
const [, , build, commit] = process.argv
const captures = {}
function encode(dir, name) {
  const source = dir + '/' + name + '.png'
  const id = name.toLowerCase()
  const png = readFileSync(join(root, source))
  const output = join(root, id + '.webp')
  const options = dir === 'fixtures' ? ['-q', '92'] : ['-metadata', 'icc', '-q', '88']
  execFileSync('cwebp', ['-quiet', '-m', '6', ...options, join(root, source), '-o', output])
  captures[id] = {
    source,
    width: png.readUInt32BE(16),
    height: png.readUInt32BE(20),
    sha256: createHash('sha256').update(readFileSync(output)).digest('hex'),
  }
}

for (const name of ['QuickCapture', 'Spotlight', 'Privacy', 'Recorder']) encode('fixtures', name)
for (const name of [
  'trail',
  'chart',
  'booking',
  'fixed',
  'compare',
  'comparison',
  'meet',
  'receipt',
])
  encode('export', name)

for (const id of Object.keys(captures)) {
  copyFileSync(join(root, id + '.webp'), 'site/assets/' + id + '.webp')
}
const manifest = { version: siteMeta.version, build, commit, captures }
writeFileSync('site/screenshots/release.json', JSON.stringify(manifest, null, 2) + '\n')
