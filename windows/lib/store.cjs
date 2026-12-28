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
// Only simple extensions may form storage paths. Unknown or absent
// extensions keep the bytes as a generic download.
function suffix(item) {
  if (['png', 'mp4', 'gif'].includes(item.type)) return item.type
  if (item.type !== 'file') throw Error('Unsupported format')
  return typeof item.extension === 'string' && /^[a-z0-9]{1,16}$/.test(item.extension)
    ? item.extension
    : 'bin'
}
class Library {
  constructor(dir) {
    this.dir = dir
    fs.mkdirSync(dir, { recursive: true })
    this.file = path.join(dir, 'library.json')
    this.items = json(this.file, [])
    for (const name of fs.readdirSync(dir)) {
      if (!/^[0-9a-f-]{36}\.[a-z0-9]{1,16}\.removing$/.test(name)) continue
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
    return path.join(this.dir, assertId(id) + '.' + suffix(this.get(id)))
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
  add(data, options) {
    const item = this.stage(data, options)
    try {
      this.publish([item])
    } catch (e) {
      this.unstage([item])
      throw e
    }
    return item
  }
  publish(staged) {
    this.commit([...staged].reverse().concat(this.items))
  }
  unstage(staged) {
    for (const item of staged)
      fs.rmSync(path.join(this.dir, assertId(item.id) + '.' + suffix(item)), { force: true })
  }
  stage(data, { type = 'png', title = 'Screenshot', extension, revision, region } = {}) {
    const prev = revision && this.get(revision),
      id = randomUUID(),
      group = prev?.group || id
    if (!['png', 'mp4', 'gif', 'file'].includes(type) || !data?.length)
      throw Error('Empty or unsupported capture')
    const item = {
      id,
      group,
      type,
      ...(type === 'file'
        ? {
            extension: suffix({ type, extension }),
            size: typeof data === 'string' ? fs.statSync(data).size : data.length,
          }
        : {}),
      title: prev?.title || title,
      created: Date.now(),
      region,
      marks: [],
      version: 1 + Math.max(0, ...this.items.filter((x) => x.group === group).map((x) => x.version)),
    }
    const file = path.join(this.dir, id + '.' + suffix(item))
    if (typeof data === 'string') fs.copyFileSync(data, file, fs.constants.COPYFILE_EXCL)
    else atomic(file, data)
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
module.exports = { atomic, json, assertId, Library, suffix }
