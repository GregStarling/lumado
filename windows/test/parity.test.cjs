const test = require('node:test')
const assert = require('node:assert/strict')
const { Stitcher } = require('../lib/scroll.cjs')
const { taskFrom, jumpList, dropBounds, trayActions } = require('../lib/desktop.cjs')
test('taskbar routes are fixed and the tray reflects recorder state', () => {
  const all = jumpList('C:\\Program Files\\Lumado\\Lumado.exe')
  assert.equal(all.length, 9)
  for (const task of all) {
    assert.equal(taskFrom([task.arguments]), task.arguments.split('=')[1])
    assert.equal(task.program, 'C:\\Program Files\\Lumado\\Lumado.exe')
  }
  for (const arg of ['quit', 'delete', 'toString', '__proto__', 'record --something'])
    assert.equal(taskFrom(['--lumado-task=' + arg]), 'quick')
  assert.ok(trayActions('idle').dropTarget)
  assert.ok(!trayActions('idle').stop)
  assert.ok(!trayActions('countdown').stop)
  assert.ok(trayActions('countdown').cancelCountdown)
  assert.equal(trayActions('recording').pause, 'Pause recording')
  assert.equal(trayActions('paused').pause, 'Resume recording')
  assert.ok(trayActions('paused').stop)
  assert.deepEqual(Object.keys(trayActions('finishing')), ['controls'])
  const work = { x: -1536, y: -240, width: 1536, height: 820 }
  for (const icon of [null, { x: -10, y: 590, width: 22 }, { x: -1578, y: -211, width: 22 }]) {
    const rect = dropBounds(work, icon)
    assert.ok(rect.x >= work.x && rect.x + rect.width <= 0 && rect.y >= work.y && rect.y + rect.height <= 580)
  }
})
test('scrolling tolerates a compact overlay without mutating source pixels, and rejects ambiguous content', () => {
  const w = 400,
    h = 400,
    n = w * 4,
    strip = require('node:crypto').randomBytes(n * 1050)
  const page = (y) => Buffer.from(strip.subarray(y * n, (y + h) * n))
  const patch = (f, x, y, width = 10, height = 13) => {
    for (let j = 0; j < height; j++) f.fill(0, (y + j) * n + 4 * x, (y + j) * n + 4 * (x + width))
    return f
  }
  const first = patch(page(0), 135, 245)
  const before = Buffer.from(first),
    s = new Stitcher(first, w, h)
  assert.equal(s.append(page(0)), 'still')
  assert.equal(s.append(page(150)), 'joined')
  assert.deepEqual(first, before)
  assert.equal(s.height, 550)
  for (let row = 0; row < s.height; row++)
    assert.ok(
      s.pixels.subarray(row * n, (row + 1) * n).equals(strip.subarray(row * n, (row + 1) * n)) ||
        s.pixels.subarray(row * n, (row + 1) * n).equals(first.subarray(row * n, (row + 1) * n)),
    )
  for (const bad of [
    patch(page(300), 51, 113, 84, 12),
    patch(page(300), 20, 80, 9, 120),
    patch(patch(patch(page(300), 40, 81), 138, 106), 230, 159),
    page(0),
    page(500),
  ]) {
    assert.equal(s.append(bad), 'lost')
    assert.equal(s.height, 550)
  }
  assert.equal(s.append(page(150)), 'still')
  assert.equal(s.append(page(300)), 'joined')
  const tile = require('node:crypto').randomBytes(n * 24)
  const repeated = Buffer.concat(Array(23).fill(tile))
  const table = new Stitcher(repeated.subarray(0, n * h), w, h)
  assert.equal(table.append(patch(Buffer.from(repeated.subarray(5 * n, (h + 5) * n)), 138, 120)), 'lost')
})
test('controls use a clear corner on a mixed-DPI desktop or move beside a full-screen capture', () => {
  const { controlBounds } = require('../lib/desktop.cjs')
  const display = (id, x, y, width, height) => ({
    id,
    bounds: { x, y, width, height },
    workArea: { x, y, width, height: height - 40 },
  })
  const ds = [display(10, 0, 0, 1920, 1080), display(11, -1280, -200, 1280, 720)]
  const area = {
    id: '11',
    x: -1920,
    y: -300,
    originX: -1920,
    originY: -300,
    width: 900,
    height: 1080,
    displayWidth: 1920,
    displayHeight: 1080,
  }
  const inside = controlBounds(ds, area)
  assert.ok(inside.x >= -680 && inside.x + inside.width <= 0)
  const other = controlBounds(ds, { ...area, width: 1920 })
  assert.ok(other.x >= 0 && other.x + other.width <= 1920)
  assert.equal(controlBounds([ds[0]], area), null)
})
test('ordinary attachments preserve bytes, survive interrupted deletion and cannot escape the library', () => {
  const { Library, suffix } = require('../lib/store.cjs')
  const fs = require('fs'),
    path = require('path')
  const dir = fs.mkdtempSync(path.join(require('os').tmpdir(), 'lumado-files-'))
  try {
    const db = new Library(dir)
    const bytes = Buffer.from('document data')
    const file = db.add(bytes, { type: 'file', extension: 'pdf' })
    assert.equal(path.extname(db.fileOf(file.id)), '.pdf')
    fs.renameSync(db.fileOf(file.id), db.fileOf(file.id) + '.removing')
    const after = new Library(dir)
    assert.deepEqual(fs.readFileSync(after.fileOf(file.id)), bytes)
    for (const ext of ['../../outside', 'test:alt', 'sub\\folder', ''])
      assert.equal(suffix({ type: 'file', extension: ext }), 'bin')
    after.remove(file.id)
    assert.ok(!fs.existsSync(db.fileOf(file.id)))
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
test('Start shortcut gets the same app identity without replacing a user shortcut for another target', () => {
  const { associateShortcut, appID } = require('../lib/desktop.cjs')
  const program = 'C:\\Apps\\Lumado.exe'
  const details = { target: program.toLowerCase() }
  const updates = []
  const shell = {
    readShortcutLink: () => details,
    writeShortcutLink: (...args) => {
      updates.push(args)
      return true
    },
  }
  assert.equal(associateShortcut(shell, 'Lumado.lnk', program), true)
  details.appUserModelId = appID
  assert.equal(associateShortcut(shell, 'Lumado.lnk', program), true)
  details.target = 'another.exe'
  assert.equal(associateShortcut(shell, 'Lumado.lnk', program), false)
  assert.deepEqual(updates, [['Lumado.lnk', 'update', { target: program, appUserModelId: appID }]])
})
test('manual Windows update check isolates the stable channel and distinguishes network failures', async () => {
  const { check, build } = require('../lib/updates.cjs')
  const entry = (version) => ({
    tag_name: 'windows-v' + version,
    draft: false,
    prerelease: false,
    assets: ['', '.sha256'].map((extra) => ({
      name: 'Lumado-Windows-x64-' + version + '.exe' + extra,
      state: 'uploaded',
      size: 100,
    })),
    html_url: 'https://invalid.example/',
  })
  const run = (items) =>
    check(async (url, options) => {
      assert.equal(new URL(url).hostname, 'api.github.com')
      assert.equal(options.credentials, 'omit')
      assert.equal(options.redirect, 'error')
      return { ok: true, json: async () => items }
    })
  const mac = { ...entry('8.0.0.0'), tag_name: 'v8.0.0', assets: [{ name: 'Lumado.dmg' }] }
  const incomplete = entry('6.0.0.0')
  incomplete.assets.pop()
  const ignored = [
    mac,
    incomplete,
    { ...entry('9.0.0.0'), prerelease: true },
    { ...entry('5.0.0.0'), draft: true },
    { ...entry('4.0.0.0'), tag_name: 'windows-v4.0.0.0/other' },
  ]
  assert.deepEqual(await run(ignored), { latest: null, newer: false })
  assert.deepEqual(await run([entry(build), entry('0.9.9.9')]), { latest: build, newer: false })
  assert.deepEqual(await run([entry('2.0.0.10'), entry('2.0.0.9'), ...ignored]), {
    latest: '2.0.0.10',
    newer: true,
  })
  await assert.rejects(
    check(async () => ({ ok: false })),
    /check Windows releases/,
  )
})
