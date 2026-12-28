const fs = require('node:fs'),
  path = require('node:path'),
  { randomUUID } = require('node:crypto')
function atomic(file, data) {
  const tmp = file + '.' + randomUUID() + '.tmp'
  try {
    fs.writeFileSync(tmp, data, { mode: 0o600, flush: true })
    fs.renameSync(tmp, file)
  } finally {
    fs.rmSync(tmp, { force: true })
  }
}
function json(file, initial) {
  if (!fs.existsSync(file)) return initial
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'))
  } catch {
    throw Error('Cannot read ' + path.basename(file) + '. The original was left in place.')
  }
}
function assertId(id) {
  if (typeof id !== 'string' || !/^[0-9a-f-]{36}$/.test(id)) throw Error('Invalid identifier')
  return id
}
class Library {
  constructor(dir) {
    this.dir = dir
    fs.mkdirSync(dir, { recursive: true })
    this.file = path.join(dir, 'library.json')
    this.items = json(this.file, [])
    for (const name of fs.readdirSync(dir)) {
      if (!/^[0-9a-f-]{36}\.(png|mp4|gif)\.removing$/.test(name)) continue
      const file = path.join(dir, name)
      if (this.items.some((v) => v.id === name.split('.')[0])) fs.renameSync(file, file.slice(0, -9))
      else fs.rmSync(file)
    }
  }
  get(id) {
    const item = this.items.find((v) => v.id === id)
    if (!item) throw Error('This version is no longer available.')
    return item
  }
  fileOf(id) {
    const { type } = this.get(id)
    if (!['png', 'mp4', 'gif'].includes(type)) throw Error('Unsupported format')
    return path.join(this.dir, assertId(id) + '.' + type)
  }
  list() {
    return this.items.map(({ marks, ocr, ...rest }) => ({
      ...rest,
      text: ocr?.text || '',
      marked: !!marks.length,
    }))
  }
  commit(items) {
    atomic(this.file, JSON.stringify(items))
    this.items = items
  }
  add(data, { type = 'png', title = 'Screenshot', revision, region } = {}) {
    const prev = revision && this.get(revision),
      id = randomUUID(),
      group = prev?.group || id
    if (!['png', 'mp4', 'gif'].includes(type) || !data?.length) throw Error('Empty or unsupported capture')
    const item = {
      id,
      group,
      type,
      title: prev?.title || title,
      created: Date.now(),
      region,
      marks: [],
      version: 1 + Math.max(0, ...this.items.filter((x) => x.group === group).map((x) => x.version)),
    }
    const file = path.join(this.dir, id + '.' + type)
    if (typeof data === 'string') fs.copyFileSync(data, file, fs.constants.COPYFILE_EXCL)
    else atomic(file, data)
    try {
      this.commit([item, ...this.items])
    } catch (e) {
      fs.rmSync(file)
      throw e
    }
    return item
  }
  update(id, { title, marks, ocr }) {
    const { group } = this.get(id)
    if (title !== undefined && !title.trim()) throw Error('Enter a title')
    this.commit(
      this.items.map((v) => {
        const next = { ...v }
        if (title && group === v.group) next.title = title.trim().slice(0, 180)
        if (v.id === id) {
          if (marks) {
            next.marks = marks
            delete next.ocr
          }
          if (ocr) next.ocr = ocr
        }
        return next
      }),
    )
    return this.get(id)
  }
  remove(id) {
    const file = this.fileOf(id),
      trash = file + '.removing'
    if (fs.existsSync(file)) fs.renameSync(file, trash)
    try {
      this.commit(this.items.filter((v) => v.id !== id))
    } catch (e) {
      if (fs.existsSync(trash)) fs.renameSync(trash, file)
      throw e
    }
    fs.rmSync(trash, { force: true })
  }
}
module.exports = { atomic, json, assertId, Library }
