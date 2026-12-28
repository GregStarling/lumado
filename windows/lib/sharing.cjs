const path = require('path'),
  fs = require('fs'),
  { randomUUID, createHash } = require('crypto')
const { atomic, json, assertId, suffix } = require('./store.cjs')
const { setTimeout: delay } = require('node:timers/promises')
const mime = { png: 'image/png', gif: 'image/gif', mp4: 'video/mp4', file: 'application/octet-stream' }
function address(s, query = false) {
  const u = new URL(s)
  if (u.protocol !== 'https:' || u.username || u.password || u.hash || (!query && u.search))
    throw Error('Use an HTTPS destination without credentials or fragments.')
  return u
}
async function checked(url, options) {
  const r = await fetch(url, {
    ...options,
    signal: AbortSignal.any([...(options.signal ? [options.signal] : []), AbortSignal.timeout(120000)]),
    redirect: 'error',
  })
  if (!r.ok)
    throw Error('Request failed (' + r.status + '). Check the destination, access and storage settings.')
  return r
}
async function login(d) {
  const url = address(d.endpoint, true),
    invite = url.searchParams.get('invite')
  if (
    invite
      ? url.pathname !== '/register' || !/^inv_[A-Za-z0-9_-]{43}$/.test(invite)
      : url.pathname !== '/' || url.search
  )
    throw Error('Use the invitation link or the server origin.')
  const base = url.origin + '/api/v1/auth/',
    headers = { 'Content-Type': 'application/json', Origin: url.origin }
  const post = (route, body) => checked(base + route, { method: 'POST', headers, body: JSON.stringify(body) })
  const result = await post(invite ? 'register' : 'login', {
    email: d.email,
    password: d.password,
    ...(invite ? { invite_token: invite, display_name: d.name } : {}),
  })
  const { csrf } = await result.json()
  headers.Cookie = result.headers
    .getSetCookie()
    .map((c) => c.split(';')[0])
    .join('; ')
  headers['X-CSRF-Token'] = csrf
  try {
    const auth = await (await post('tokens', { name: 'Lumado for Windows' })).json()
    if (!auth.token?.startsWith('glt_')) throw Error('No device token returned.')
    return auth.token
  } finally {
    await post('logout', {}).catch(() => {})
  }
}
async function uploadServer(job, file, cfg, secret, signal, checkpoint) {
  const root = cfg.endpoint + '/api/v1/'
  async function api(route, body) {
    const headers = { Authorization: 'Bearer ' + secret }
    if (body) {
      headers['Idempotency-Key'] = job.id
      if (!(body instanceof FormData)) {
        headers['Content-Type'] = 'application/json'
        body = JSON.stringify(body)
      }
    }
    const response = await checked(root + route, { method: body ? 'POST' : 'GET', signal, headers, body })
    return response.json()
  }
  const valid = (id) => {
    if (typeof id !== 'string' || !/^[\w-]+$/.test(id)) throw Error('Invalid server response.')
    return id
  }
  if (!job.processing) {
    const size = fs.statSync(file).size,
      hasher = createHash('sha256')
    for await (const chunk of fs.createReadStream(file, { signal })) hasher.update(chunk)
    const sha256 = hasher.digest('hex'),
      filename = job.id + '.' + suffix(job)
    let result
    if (size < 5 * 1024 * 1024) {
      const form = new FormData()
      form.set('sha256', sha256)
      if (!job.item) {
        form.set('title', job.title)
        form.set('visibility', cfg.visibility)
      }
      form.set('file', new Blob([fs.readFileSync(file)], { type: mime[job.type] }), filename)
      result = await api(job.item ? 'items/' + valid(job.item) + '/versions' : 'items', form)
    } else {
      let info = job.upload
        ? await api('uploads/' + valid(job.upload))
        : await api('uploads', {
            title: job.title,
            filename,
            size_bytes: size,
            mime_type: mime[job.type],
            visibility: cfg.visibility,
            item_id: job.item || undefined,
          })
      if (!info.item) {
        const upload = valid(info.upload_id),
          length = info.part_size
        if (!Number.isSafeInteger(length) || length <= 0 || length > 128 * 1024 * 1024)
          throw Error('Invalid part size')
        job.upload = upload
        job.tags ??= {}
        checkpoint()
        const total = Math.ceil(size / length),
          fd = fs.openSync(file, 'r')
        try {
          while (!info.item) {
            for (const t of info.completed_part_etags || []) job.tags[t.part_number] = t.etag
            if (Object.keys(job.tags).length === total) break
            let advanced = false
            for (const part of info.next_parts || []) {
              const n = part.part_number
              if (!Number.isSafeInteger(n) || n < 1 || n > total) throw Error('Invalid part number')
              if (job.tags[n]) continue
              const pos = (n - 1) * length,
                buffer = Buffer.alloc(Math.min(length, size - pos))
              if (fs.readSync(fd, buffer, 0, buffer.length, pos) !== buffer.length)
                throw Error('Incomplete snapshot')
              const target = address(new URL(part.url, cfg.endpoint), true)
              const headers = { 'Content-Type': 'application/octet-stream' }
              if (target.href === root + 'uploads/' + upload + '/parts/' + n)
                headers.Authorization = 'Bearer ' + secret
              const r = await checked(target, { method: 'PUT', body: buffer, signal, headers })
              const tag = r.headers.get('etag')
              if (!tag) throw Error('Missing upload confirmation')
              job.tags[n] = tag
              job.progress = Math.round((100 * Object.keys(job.tags).length) / total)
              checkpoint()
              advanced = true
            }
            if (!advanced) throw Error('Unable to resume multipart upload')
            if (Object.keys(job.tags).length === total) break
            info = await api('uploads/' + upload)
          }
        } finally {
          fs.closeSync(fd)
        }
        if (!info.item)
          result = await api('uploads/' + upload + '/complete', {
            sha256,
            parts: Object.entries(job.tags).map(([n, etag]) => ({ part_number: +n, etag })),
          })
      }
      if (info.item) result = info.item
    }
    const item = result.item || result
    job.item = valid(item.id)
    job.processing = { version: item.version_no, url: address(item.share_url).href }
    if (!Number.isInteger(item.version_no)) throw Error('Server did not confirm this version.')
    checkpoint()
  }
  const { version, url } = job.processing
  for (let i = 0; i < 20; i++) {
    if (i) await delay(Math.min(2000, i * 250), null, { signal })
    const status = await api('items/' + valid(job.item) + '?version=' + version)
    if (status.id !== job.item || status.version_no !== version || status.status === 'failed')
      throw Error('The server could not confirm this version.')
    if (status.status === 'ready') {
      if (status.current_version !== version) throw Error('A newer revision is already live.')
      return url
    }
  }
  throw Error('Still processing on the server. Retry to check again.')
}
async function uploadS3(job, file, cfg, secret, signal, checkpoint) {
  const {
    S3Client,
    PutObjectCommand,
    CreateMultipartUploadCommand,
    UploadPartCommand,
    CompleteMultipartUploadCommand,
    HeadObjectCommand,
  } = require('@aws-sdk/client-s3')
  const key = job.id + '.' + suffix(job)
  const prefix = cfg.prefix
    ?.replaceAll('{yyyy}', job.date.slice(0, 4))
    .replaceAll('{mm}', job.date.slice(5, 7))
  const url = cfg.publicBase + '/' + (prefix ? prefix + '/' : '') + key
  if (!job.sent) {
    const client = new S3Client({
      region: cfg.region,
      endpoint: cfg.endpoint,
      forcePathStyle: true,
      followRegionRedirects: false,
      credentials: { accessKeyId: cfg.accessKey, secretAccessKey: secret },
    })
    const target = { Bucket: cfg.bucket, Key: (prefix ? prefix + '/' : '') + key }
    const metadata = {
      ...target,
      ContentType: mime[job.type],
      Metadata: { 'lumado-id': job.id },
      ...(job.type === 'file' ? { ContentDisposition: 'attachment; filename="' + key + '"' } : {}),
      ...(cfg.acl ? { ACL: 'public-read' } : {}),
    }
    const send = (command) => client.send(command, { abortSignal: signal })
    // Storage forgets a session once it is completed or expires. If the reply to
    // our completion was lost, the object is already there and carries our marker.
    // Otherwise start over. A network failure proves neither, so keep the session.
    async function missingSession(error) {
      if (error.name !== 'NoSuchUpload' && error.$metadata?.httpStatusCode !== 404) throw error
      const stored = await send(new HeadObjectCommand(target)).catch((e) => {
        if (!e.$metadata?.httpStatusCode || e.$metadata.httpStatusCode >= 500) throw e
      })
      if (stored?.Metadata?.['lumado-id'] === job.id) return
      delete job.s3id
      job.parts = []
      job.progress = 0
      checkpoint()
      throw Error('The upload session expired. Restarting the upload.')
    }
    try {
      const size = fs.statSync(file).size,
        partSize = 8 * 1024 * 1024
      if (size < 5 * 1024 * 1024) {
        await send(new PutObjectCommand({ ...metadata, Body: fs.readFileSync(file) }))
      } else {
        const count = Math.ceil(size / partSize)
        if (count > 10000) throw Error('This file exceeds the multipart limit.')
        if (!job.s3id) {
          const { UploadId } = await send(new CreateMultipartUploadCommand(metadata))
          if (!UploadId) throw Error('Missing upload ID')
          job.s3id = UploadId
          job.parts = []
          checkpoint()
        }
        try {
          const fd = fs.openSync(file, 'r')
          try {
            for (let part = job.parts.length + 1; part <= count; part++) {
              const pos = (part - 1) * partSize,
                buf = Buffer.alloc(Math.min(partSize, size - pos))
              if (fs.readSync(fd, buf, 0, buf.length, pos) !== buf.length) throw Error('Missing bytes')
              const { ETag } = await send(
                new UploadPartCommand({ ...target, UploadId: job.s3id, PartNumber: part, Body: buf }),
              )
              if (!ETag) throw Error('Missing part confirmation')
              job.parts.push({ PartNumber: part, ETag })
              job.progress = Math.floor((100 * part) / count)
              checkpoint()
            }
          } finally {
            fs.closeSync(fd)
          }
          await send(
            new CompleteMultipartUploadCommand({
              ...target,
              UploadId: job.s3id,
              MultipartUpload: { Parts: job.parts },
            }),
          )
        } catch (error) {
          await missingSession(error)
        }
      }
    } finally {
      client.destroy()
    }
    job.sent = true
    checkpoint()
  }
  await checked(url, { method: 'HEAD', signal })
  const test = await checked(url, { headers: { Range: 'bytes=0-0' }, signal })
  await test.body?.cancel()
  return url
}
function createQueue({ dir, db, safeStorage, changed, upload, completed }) {
  const folder = path.join(dir, 'Outbox')
  fs.mkdirSync(folder, { recursive: true })
  const stateFile = path.join(folder, 'jobs.json')
  const state = json(stateFile, { current: 'local', destinations: {}, jobs: [] })
  let active = null,
    stopped = false
  const persist = () => {
    atomic(stateFile, JSON.stringify(state))
    changed()
  }
  function switchTo(id, profiles = state.destinations) {
    const next = { ...state, current: id, destinations: profiles }
    atomic(stateFile, JSON.stringify(next))
    active?.controller.abort()
    Object.assign(state, next)
    changed()
  }
  const settings = () => {
    const { sealed, ...publicInfo } = state.destinations[state.current] || { mode: 'local' }
    return { ...publicInfo, id: state.current }
  }
  const file = (j) => path.join(folder, assertId(j.id) + '.' + j.type)
  function configure(d) {
    if (d.mode === 'local') {
      switchTo('local')
      return
    }
    if (!['server', 's3'].includes(d.mode)) throw Error('Unknown destination')
    if (!safeStorage.isEncryptionAvailable()) throw Error('Windows credential protection is unavailable.')
    const endpoint = address(d.endpoint).origin
    if (address(d.endpoint).pathname !== '/')
      throw Error('Enter the server or storage origin without a path.')
    const dest = { mode: d.mode, endpoint, visibility: d.visibility === 'public' ? 'public' : 'private' }
    if (d.mode === 's3') {
      if (
        !d.accessKey ||
        !d.bucket ||
        !d.region ||
        !/^[\w.-]+$/.test(d.bucket) ||
        !/^[-\w/]*$/.test((d.prefix || '').replace(/\{yyyy\}|\{mm\}/g, ''))
      )
        throw Error('Check the S3 fields.')
      Object.assign(dest, {
        region: d.region,
        bucket: d.bucket,
        publicBase: address(d.publicBase).href.replace(/\/$/, ''),
        prefix: d.prefix?.replace(/^\/+|\/+$/g, ''),
        accessKey: d.accessKey,
        acl: !!d.acl,
        visibility: 'public',
      })
    }
    const id = createHash('sha256').update(JSON.stringify(dest)).digest('hex')
    const old = state.destinations[id]
    if (!old && !d.secret) throw Error('Provide credentials for this destination.')
    if (d.secret && state.jobs.some((j) => !j.url && j.destination === id))
      throw Error('Resume with the saved credentials or cancel pending uploads before changing accounts.')
    if (d.secret && d.mode === 'server' && !d.secret.startsWith('glt_'))
      throw Error('Use a Lumado device token.')
    dest.sealed = d.secret ? safeStorage.encryptString(d.secret).toString('base64') : old.sealed
    switchTo(id, { ...state.destinations, [id]: dest })
  }
  async function pump() {
    if (active || stopped || state.current === 'local') return
    const j = state.jobs.find((j) => j.destination === state.current && !j.url && j.next <= Date.now())
    if (!j) return
    const controller = new AbortController(),
      cfg = state.destinations[j.destination]
    active = { id: j.id, controller }
    try {
      const secret = safeStorage.decryptString(Buffer.from(cfg.sealed, 'base64'))
      j.status = 'Uploading'
      persist()
      const url = await (upload || (cfg.mode === 'server' ? uploadServer : uploadS3))(
        j,
        file(j),
        cfg,
        secret,
        controller.signal,
        persist,
      )
      if (controller.signal.aborted) return
      j.url = address(url).href
      j.status = 'Ready'
      j.progress = 100
      persist()
      fs.rmSync(file(j), { force: true })
      completed?.(j)
    } catch (e) {
      if (!controller.signal.aborted) {
        j.failures++
        j.next = Date.now() + Math.min(3600000, 5000 * 2 ** (j.failures - 1))
        j.status = 'Retry pending. Check connection and access.'
      } else j.status = 'Paused'
    } finally {
      active = null
      persist()
    }
  }
  const timer = setInterval(() => pump().catch(() => {}), 1200)
  timer.unref()
  async function run(d) {
    if (d.action === 'list')
      return {
        settings: settings(),
        jobs: state.jobs.map(({ id, title, group, item, status, url, progress, destination }) => ({
          id,
          title,
          group,
          item,
          status,
          url,
          progress,
          destination,
        })),
        saved: Object.entries(state.destinations).map(([id, { endpoint, visibility, bucket }]) => ({
          id,
          name: [endpoint, bucket, visibility].filter(Boolean).join(' · '),
        })),
      }
    if (d.action === 'set') {
      if (d.email) {
        d.secret = await login(d)
        d.endpoint = address(d.endpoint, true).origin
      }
      configure(d)
      return
    }
    if (d.action === 'restore' || d.action === 'forget') {
      if (!Object.hasOwn(state.destinations, d.id)) throw Error('Unknown profile')
      if (d.action === 'forget') {
        if (state.jobs.some((j) => !j.url && j.destination === d.id))
          throw Error('Cancel pending uploads first.')
        const profiles = { ...state.destinations }
        delete profiles[d.id]
        switchTo(state.current === d.id ? 'local' : state.current, profiles)
      } else switchTo(d.id)
      return
    }
    if (d.action === 'enqueue') {
      if (state.current === 'local' || d.destination !== state.current)
        throw Error('Review the destination before uploading.')
      const item = db.get(d.id)
      if (
        !d.combined &&
        state.jobs.some((j) => j.destination === state.current && j.group === item.group && !j.url)
      )
        throw Error('An upload is pending for this capture. Check Uploads first.')
      const job = {
        id: randomUUID(),
        date: new Date().toISOString(),
        group: d.combined ? null : item.group,
        title: item.title,
        type: item.type,
        ...(item.type === 'file' ? { extension: suffix(item) } : {}),
        destination: state.current,
        failures: 0,
        next: 0,
        status: 'Queued',
      }
      if (d.previous) {
        const prev = state.jobs.find(
          (j) =>
            j.id === d.previous &&
            j.destination === state.current &&
            j.group === job.group &&
            j.url &&
            j.item,
        )
        if (!prev || !job.group) throw Error('Choose an existing link from the same capture.')
        job.item = prev.item
      }
      if (item.type === 'png') {
        const buf = Buffer.from(d.data)
        if (!buf.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex')))
          throw Error('A flattened PNG is required.')
        atomic(file(job), buf)
      } else fs.copyFileSync(db.fileOf(d.id), file(job))
      const next = { ...state, jobs: [job, ...state.jobs] }
      try {
        atomic(stateFile, JSON.stringify(next))
      } catch (e) {
        fs.rmSync(file(job), { force: true })
        throw e
      }
      state.jobs = next.jobs
      changed()
      pump().catch(() => {})
      return job.id
    }
    const j = state.jobs.find((j) => j.id === d.id)
    if (!j) throw Error('No such upload.')
    if (d.action === 'cancel') {
      const jobs = state.jobs.filter((v) => v !== j)
      atomic(stateFile, JSON.stringify({ ...state, jobs }))
      if (active?.id === j.id) active.controller.abort()
      state.jobs = jobs
      fs.rmSync(file(j), { force: true })
      changed()
      return
    }
    if (d.action === 'retry' && !j.url) {
      j.next = 0
      j.status = 'Queued'
    }
    persist()
  }
  return {
    run,
    settings,
    stop: () => {
      stopped = true
      clearInterval(timer)
      active?.controller.abort()
    },
  }
}
module.exports = { createQueue, address, uploadServer, uploadS3 }
