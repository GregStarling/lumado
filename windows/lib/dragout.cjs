const fs = require('node:fs'),
  path = require('node:path')
const { assertId } = require('./store.cjs')
// Keep titles readable while removing what Windows refuses in a file name.
function fileName(title) {
  const name = title
    .replace(/[<>:"/\\|?*\u0000-\u001f]/g, '-')
    .slice(0, 110)
    .replace(/[. ]+$/, '')
  return /^(con|prn|aux|nul|com\d|lpt\d)?(\.|$)/i.test(name) ? ('Lumado ' + name).trim() : name
}
// The receiving app may read the file long after the drop, so each copy stays
// until its capture is deleted or Lumado closes. A file still in use is retried
// at the next launch.
function dragFiles(dir) {
  const root = path.join(dir, 'Drag')
  const drop = (folder) => {
    try {
      fs.rmSync(folder, { recursive: true, force: true })
    } catch {}
  }
  drop(root)
  return {
    prepare(id, title, source) {
      const folder = path.join(root, assertId(id))
      const file = path.join(folder, fileName(title) + path.extname(source))
      fs.mkdirSync(folder, { recursive: true })
      if (!fs.existsSync(file)) fs.copyFileSync(source, file)
      return file
    },
    forget: (id) => drop(path.join(root, assertId(id))),
    clear: () => drop(root),
  }
}
module.exports = { fileName, dragFiles }
