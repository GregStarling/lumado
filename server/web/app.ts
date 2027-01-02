'use strict'
const $ = (s: string, root: ParentNode = document): any => root.querySelector(s)
const main = $('main')
const params = new URLSearchParams(location.search)
const code = location.pathname.slice(1)
let state, noticeTimer
const esc = (value) =>
  String(value ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
const dateFormatter = new Intl.DateTimeFormat(undefined, {
  year: 'numeric',
  month: 'short',
  day: 'numeric',
})
const date = (value) => dateFormatter.format(new Date(value))
const plusIcon =
  '<svg class="icon" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M8 3v10M3 8h10"/></svg>'
const playIcon =
  '<svg class="icon-sm" viewBox="0 0 12 12" fill="currentColor" aria-hidden="true"><path d="M3 2.2v7.6L10 6z"/></svg>'
const titleOf = (i) => esc(i.title || 'Untitled')
const typeLabel = (t) => (t === 'gif' ? 'GIF' : t ? t[0].toUpperCase() + t.slice(1) : 'File')
const visibilityText = (v) =>
  v === 'password' ? 'Password' : v === 'public' ? 'Public' : 'Private'
const visibilityBadge = (v) =>
  v === 'password' ? '<span class="tag">Password</span>' : '<small class="quiet">' + visibilityText(v) + '</small>'
function notice(message) {
  const el = $('#notice')
  el.textContent = message
  el.hidden = false
  clearTimeout(noticeTimer)
  noticeTimer = setTimeout(() => (el.hidden = true), 4500)
}
function action(selector, fn, root: ParentNode = document) {
  const el = $(selector, root)
  if (!el) return
  el.onclick = async () => {
    // Native disabled buttons lose focus, including the return target of a modal.
    if (el.getAttribute('aria-disabled') === 'true') return
    el.setAttribute('aria-disabled', 'true')
    try {
      await fn(el)
    } catch (err) {
      notice(err.message)
    } finally {
      el.removeAttribute('aria-disabled')
    }
  }
}
function submit(selector, fn, root: ParentNode = document) {
  const form = $(selector, root)
  if (!form) return
  form.onsubmit = async (e) => {
    e.preventDefault()
    const button = $('button[type=submit]', form) || $('button:last-of-type', form)
    if (button?.getAttribute('aria-disabled') === 'true') return
    const error = $('.error', form)
    if (error) error.textContent = ''
    if (button) button.setAttribute('aria-disabled', 'true')
    try {
      await fn(Object.fromEntries(new FormData(form)), form)
    } catch (err) {
      if (error) error.textContent = err.message
      else notice(err.message)
    } finally {
      button?.removeAttribute('aria-disabled')
    }
  }
}
async function api(
  path: string,
  body?: unknown,
  method = body ? 'POST' : 'GET',
  extra = {},
  signal?: AbortSignal,
) {
  const json = body && !(body instanceof FormData)
  const headers: Record<string, string> = { ...extra }
  if (state?.csrf) headers['X-CSRF-Token'] = state.csrf
  if (json) headers['Content-Type'] = 'application/json'
  const res = await fetch('/api/v1' + path, {
    method,
    headers,
    signal,
    body: json ? JSON.stringify(body) : (body as FormData | undefined),
  })
  if (res.status === 204) return {}
  const data = await res.json()
  if (!res.ok)
    throw Object.assign(new Error(data.error?.message || 'Request failed.'), {
      code: data.error?.code,
    })
  return data
}
async function copy(value) {
  try {
    await navigator.clipboard.writeText(value)
    notice('Copied to clipboard.')
  } catch {
    prompt('Copy this value', value)
  }
}
function failed(err) {
  main.innerHTML =
    '<section class="auth stack"><h1>Unable to open</h1><p></p><a href="/">Go to Lumado</a></section>'
  $('.auth p').textContent = err.message
}
function login() {
  const setup = state.setup_required,
    register = code === 'register',
    newUser = setup || register
  const title = setup ? 'Set up Lumado' : register ? 'Join Lumado' : 'Welcome back'
  const destination = /^[a-zA-Z0-9]{10}$/.test(params.get('return') || '') ? '/' + params.get('return') : '/'
  main.innerHTML = `<section class="auth stack"><h1>${title}</h1>${setup ? '<p>Create the administrator account for this server. You can invite people later.</p>' : ''}
 <form id="signin">
 ${newUser ? '<label>Display name<input name="display_name" autocomplete="name" required maxlength="100"></label>' : ''}
 <label>Email<input name="email" type="email" required autocomplete="email"></label>
 <label>Password<input name="password" type="password" autocomplete="${newUser ? 'new-password' : 'current-password'}"${newUser ? ' placeholder="At least 8 characters"' : ''} minlength="8" required></label>
 <button class="primary" type="submit">${setup ? 'Create administrator' : register ? 'Create account' : 'Sign in'}</button>
 <p class="error" role="alert"></p></form>
 ${register ? '<a href="/login">Already registered? Sign in</a>' : state.signup_allowed && !newUser ? '<a href="/register">Create account</a>' : ''}
 </section>`
  submit('#signin', async (data) => {
    if (register) data.invite_token = params.get('invite')
    await api(setup ? '/auth/setup' : register ? '/auth/register' : '/auth/login', data)
    location.assign(destination)
  })
}

type Settled<T> = { ok: boolean; value?: T; error?: any }
function settle<T>(promise: Promise<T>): Promise<Settled<T>> {
  return promise.then(
    (value) => ({ ok: true, value }),
    (error) => ({ ok: false, error }),
  )
}
function unwrap<T>(res: Settled<T>): T {
  if (!res.ok) throw res.error
  return res.value!
}
function librarySearch(query: string, type: string, cursor?: string) {
  const search = new URLSearchParams({ q: query })
  if (type) search.set('type', type)
  if (cursor) search.set('cursor', cursor)
  return search
}

async function settings(prefetched?: Promise<Settled<any>>) {
  const { tokens } = prefetched ? unwrap(await prefetched) : await api('/auth/tokens')
  main.innerHTML = `<section class="page stack"><div class="title"><div><h1>Settings</h1><div class="meta"><span>${esc(state.user.display_name)}</span><span>${esc(state.user.email)}</span></div></div><button id="signout">Sign out</button></div>
 <div class="settings-grid${state.user.is_admin ? '' : ' single'}">
 <section class="box stack"><h2>Connect your Mac</h2>
 <p>In Lumado on your Mac, choose your own Lumado server. Enter this address and a new access token.</p>
 <div class="row"><code>${esc(location.origin)}</code><button class="ghost" id="copy">Copy address</button></div>
 <form id="token"><label>Device name<input name="name" placeholder="Studio Mac" required maxlength="120"></label>
 <button class="primary">Create access token</button></form>
 <div id="newtoken" class="secret stack" hidden></div>
 <div id="tokens" class="stack">${tokens.map((t) => `<div class="token row"><div><h3>${esc(t.name)}</h3><div class="meta"><code>${esc(t.token_prefix)}…</code><small>${t.last_used_at ? 'Used ' + date(t.last_used_at) : 'Not used yet'}</small></div></div><button class="danger" data-id="${t.id}">Revoke</button></div>`).join('')}</div></section>
 ${
   state.user.is_admin
     ? `<section class="box stack"><h2>Invite someone</h2>
 <p>Only one person can use this link. It expires in seven days.</p>
 <form id="invite"><button>Create invitation link</button></form><div id="newinvite" class="stack secret" hidden></div>
 </section>`
     : ''
 }</div></section>`
  action('#signout', async () => {
    await api('/auth/logout', {})
    location.assign('/')
  })
  action('#copy', () => copy(location.origin))
  function secret(id, value, caption) {
    const el = $(id)
    const label = id === '#newtoken' ? 'Copy access token' : 'Copy invitation link'
    el.hidden = false
    el.innerHTML = '<div>' + caption + '</div><code>' + esc(value) + '</code><button>' + label + '</button>'
    const button = $('button', el)
    const description = $('div', el)
    description.id = el.id + '-description'
    button.setAttribute('aria-describedby', description.id)
    action('button', () => copy(value), el)
    button.focus()
  }
  submit('#token', async ({ name }) => {
    const { token } = await api('/auth/tokens', { name })
    await settings()
    secret('#newtoken', token, 'Save this token now. It is shown only once.')
  })
  submit('#invite', async () =>
    secret('#newinvite', (await api('/auth/invites', {})).invite_url, 'Invitation link'),
  )
  for (const el of document.querySelectorAll<HTMLButtonElement>('.token button')) {
    action(
      'button',
      async () => {
        if (confirm('Revoke this device’s access?')) {
          await api('/auth/tokens/' + el.dataset.id, null, 'DELETE')
          await settings()
          $('#token input').focus()
        }
      },
      el.parentElement,
    )
  }
}

const visibility = (current) => `<label>Who can view<select name="visibility">${[
  ['private', 'Only me'],
  ['password', 'Anyone with the password'],
  ['public', 'Anyone with the link'],
]
  .map(
    ([value, label]) =>
      '<option value="' + value + '"' + (value === current ? ' selected' : '') + '>' + label + '</option>',
  )
  .join('')}</select></label>
<label id="passrow" ${current === 'password' ? '' : 'hidden'}>${current === 'password' ? 'New password (optional)' : 'Password'}<input name="password" type="password" autocomplete="new-password" minlength="8"></label>`
function wireVisibility(form) {
  const select = $('select[name=visibility]', form)
  if (!select) return
  const current = select.value
  select.onchange = () => {
    $('#passrow', form).hidden = select.value !== 'password'
    $('input[name=password]', form).required = select.value === 'password' && current !== 'password'
  }
}

const SHA256_K = new Int32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
])
class Sha256 {
  private h0 = 0x6a09e667 | 0
  private h1 = 0xbb67ae85 | 0
  private h2 = 0x3c6ef372 | 0
  private h3 = 0xa54ff53a | 0
  private h4 = 0x510e527f | 0
  private h5 = 0x9b05688c | 0
  private h6 = 0x1f83d9ab | 0
  private h7 = 0x5be0cd19 | 0
  private readonly w = new Int32Array(64)
  private readonly buf = new Uint8Array(64)
  private bufLen = 0
  private totalBytes = 0
  private compress(block: Uint8Array, off: number) {
    const w = this.w
    for (let i = 0; i < 16; i++) {
      const j = off + (i << 2)
      w[i] = (block[j] << 24) | (block[j + 1] << 16) | (block[j + 2] << 8) | block[j + 3]
    }
    for (let i = 16; i < 64; i++) {
      const x = w[i - 15],
        y = w[i - 2]
      const s0 = ((x >>> 7) | (x << 25)) ^ ((x >>> 18) | (x << 14)) ^ (x >>> 3)
      const s1 = ((y >>> 17) | (y << 15)) ^ ((y >>> 19) | (y << 13)) ^ (y >>> 10)
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) | 0
    }
    let a = this.h0,
      b = this.h1,
      c = this.h2,
      d = this.h3,
      e = this.h4,
      f = this.h5,
      g = this.h6,
      h = this.h7
    for (let i = 0; i < 64; i++) {
      const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7))
      const ch = (e & f) ^ (~e & g)
      const t1 = (h + S1 + ch + SHA256_K[i] + w[i]) | 0
      const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10))
      const maj = (a & b) ^ (a & c) ^ (b & c)
      const t2 = (S0 + maj) | 0
      h = g
      g = f
      f = e
      e = (d + t1) | 0
      d = c
      c = b
      b = a
      a = (t1 + t2) | 0
    }
    this.h0 = (this.h0 + a) | 0
    this.h1 = (this.h1 + b) | 0
    this.h2 = (this.h2 + c) | 0
    this.h3 = (this.h3 + d) | 0
    this.h4 = (this.h4 + e) | 0
    this.h5 = (this.h5 + f) | 0
    this.h6 = (this.h6 + g) | 0
    this.h7 = (this.h7 + h) | 0
  }
  update(chunk: Uint8Array) {
    const len = chunk.length
    if (!len) return
    this.totalBytes += len
    let pos = 0
    if (this.bufLen > 0) {
      const take = Math.min(64 - this.bufLen, len)
      this.buf.set(chunk.subarray(0, take), this.bufLen)
      this.bufLen += take
      pos = take
      if (this.bufLen === 64) {
        this.compress(this.buf, 0)
        this.bufLen = 0
      }
    }
    for (; pos + 64 <= len; pos += 64) this.compress(chunk, pos)
    if (pos < len) {
      this.buf.set(chunk.subarray(pos), 0)
      this.bufLen = len - pos
    }
  }
  digestHex() {
    const bitLenHi = Math.floor(this.totalBytes / 0x20000000) >>> 0
    const bitLenLo = (this.totalBytes << 3) >>> 0
    this.buf[this.bufLen++] = 0x80
    if (this.bufLen > 56) {
      this.buf.fill(0, this.bufLen, 64)
      this.compress(this.buf, 0)
      this.bufLen = 0
    }
    this.buf.fill(0, this.bufLen, 56)
    this.buf[56] = (bitLenHi >>> 24) & 0xff
    this.buf[57] = (bitLenHi >>> 16) & 0xff
    this.buf[58] = (bitLenHi >>> 8) & 0xff
    this.buf[59] = bitLenHi & 0xff
    this.buf[60] = (bitLenLo >>> 24) & 0xff
    this.buf[61] = (bitLenLo >>> 16) & 0xff
    this.buf[62] = (bitLenLo >>> 8) & 0xff
    this.buf[63] = bitLenLo & 0xff
    this.compress(this.buf, 0)
    const hex = (n: number) => (n >>> 0).toString(16).padStart(8, '0')
    return (
      hex(this.h0) +
      hex(this.h1) +
      hex(this.h2) +
      hex(this.h3) +
      hex(this.h4) +
      hex(this.h5) +
      hex(this.h6) +
      hex(this.h7)
    )
  }
}

const SUBTLE_HASH_LIMIT = 32 * 1024 * 1024
const WORKER_HASH_MIN_BYTES = 1024 * 1024
const HASH_CHUNK_BYTES = 2 * 1024 * 1024
const HASH_STREAM_BUF_BYTES = 1024 * 1024
const UPLOAD_CONCURRENCY = 4
const UPLOAD_MAX_RETRIES = 3
const UPLOAD_PART_INACTIVITY_MS = 30_000
const PART_URL_REFRESH_BUFFER_MS = 120_000

function partInactivityMs() {
  const override = (globalThis as any).__LUMADO_PART_TIMEOUT_MS
  return typeof override === 'number' && override > 0 ? override : UPLOAD_PART_INACTIVITY_MS
}

function bytesToHex(bytes: Uint8Array) {
  let hex = ''
  for (let i = 0; i < bytes.length; i++) hex += bytes[i].toString(16).padStart(2, '0')
  return hex
}

function sleepAbortable(ms: number, signal?: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    if (signal?.aborted) return reject(signal.reason ?? new DOMException('Aborted', 'AbortError'))
    const onAbort = () => {
      clearTimeout(timer)
      reject(signal!.reason ?? new DOMException('Aborted', 'AbortError'))
    }
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', onAbort)
      resolve()
    }, ms)
    signal?.addEventListener('abort', onAbort, { once: true })
  })
}

function hashInWorker(
  file: Blob,
  signal?: AbortSignal,
  onProgress?: (pct: number) => void,
): Promise<string | null> {
  if (typeof Worker !== 'function') return Promise.resolve(null)
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(signal.reason ?? new DOMException('Aborted', 'AbortError'))
      return
    }
    let worker: Worker
    try {
      worker = new Worker('/hash-worker.js')
    } catch {
      resolve(null)
      return
    }
    let settled = false
    const cleanup = () => {
      signal?.removeEventListener('abort', onAbort)
      worker.onmessage = null
      worker.onerror = null
      worker.onmessageerror = null
      worker.terminate()
    }
    const onAbort = () => {
      if (settled) return
      settled = true
      cleanup()
      reject(signal!.reason ?? new DOMException('Aborted', 'AbortError'))
    }
    signal?.addEventListener('abort', onAbort, { once: true })
    worker.onmessage = (ev: MessageEvent) => {
      if (settled) return
      const msg = ev.data
      if (msg?.type === 'progress') {
        onProgress?.(msg.pct)
      } else if (msg?.type === 'done') {
        settled = true
        cleanup()
        resolve(msg.hex)
      } else if (msg?.type === 'error') {
        settled = true
        cleanup()
        reject(new Error(msg.message || 'Could not hash file.'))
      }
    }
    worker.onerror = () => {
      if (settled) return
      settled = true
      cleanup()
      resolve(null)
    }
    worker.onmessageerror = () => {
      if (settled) return
      settled = true
      cleanup()
      resolve(null)
    }
    try {
      worker.postMessage({ file })
    } catch {
      if (settled) return
      settled = true
      cleanup()
      resolve(null)
    }
  })
}

async function sha256StreamingYielding(
  file: Blob,
  signal?: AbortSignal,
  onProgress?: (pct: number) => void,
) {
  const hasher = new Sha256()
  const total = file.size
  if (typeof file.stream === 'function') {
    let reader: ReadableStreamBYOBReader | null = null
    try {
      reader = file.stream().getReader({ mode: 'byob' })
    } catch {
      reader = null
    }
    if (reader) {
      let read = 0
      const onAbort = () => {
        reader!.cancel().catch(() => {})
      }
      signal?.addEventListener('abort', onAbort, { once: true })
      try {
        let buf = new ArrayBuffer(Math.min(Math.max(total, 1), HASH_STREAM_BUF_BYTES))
        while (true) {
          signal?.throwIfAborted()
          const { done, value } = await reader.read(new Uint8Array(buf))
          if (done) break
          signal?.throwIfAborted()
          hasher.update(value)
          read += value.byteLength
          buf = value.buffer
          if (total > 0) onProgress?.(Math.min(100, Math.round((read / total) * 100)))
          if (read < total) await sleepAbortable(0, signal)
        }
        return hasher.digestHex()
      } catch (err) {
        await reader.cancel().catch(() => {})
        throw err
      } finally {
        signal?.removeEventListener('abort', onAbort)
        reader.releaseLock()
      }
    }
  }
  for (let offset = 0; offset < total; offset += HASH_CHUNK_BYTES) {
    signal?.throwIfAborted()
    const end = Math.min(offset + HASH_CHUNK_BYTES, total)
    const buf = await file.slice(offset, end).arrayBuffer()
    signal?.throwIfAborted()
    hasher.update(new Uint8Array(buf))
    onProgress?.(Math.round((end / total) * 100))
    if (end < total) await sleepAbortable(0, signal)
  }
  return hasher.digestHex()
}

async function sha256Blob(file: Blob, signal?: AbortSignal, onProgress?: (pct: number) => void) {
  signal?.throwIfAborted()
  const total = file.size
  if (
    total <= SUBTLE_HASH_LIMIT &&
    typeof crypto !== 'undefined' &&
    crypto?.subtle &&
    typeof file.arrayBuffer === 'function'
  ) {
    const buf = await file.arrayBuffer()
    signal?.throwIfAborted()
    const digest = await crypto.subtle.digest('SHA-256', buf)
    signal?.throwIfAborted()
    onProgress?.(100)
    return bytesToHex(new Uint8Array(digest))
  }
  if (total >= WORKER_HASH_MIN_BYTES) {
    const workerHex = await hashInWorker(file, signal, onProgress)
    if (workerHex !== null) return workerHex
    signal?.throwIfAborted()
  }
  return sha256StreamingYielding(file, signal, onProgress)
}

function putPart(
  url: string,
  body: Blob,
  sameOrigin: boolean,
  signal: AbortSignal,
  onProgress: (loaded: number) => void,
  timeoutMs = partInactivityMs(),
): Promise<{ status: number; etag: string | null }> {
  return new Promise((resolve, reject) => {
    if (signal.aborted) return reject(signal.reason ?? new DOMException('Aborted', 'AbortError'))
    const xhr = new XMLHttpRequest()
    let settled = false
    let inactivityTimer: ReturnType<typeof setTimeout> | undefined
    const cleanup = () => {
      if (inactivityTimer !== undefined) {
        clearTimeout(inactivityTimer)
        inactivityTimer = undefined
      }
      signal.removeEventListener('abort', onAbort)
    }
    const fail = (err: unknown) => {
      if (settled) return
      settled = true
      cleanup()
      reject(err)
    }
    const onAbort = () => {
      if (settled) return
      settled = true
      cleanup()
      xhr.abort()
      reject(signal.reason ?? new DOMException('Aborted', 'AbortError'))
    }
    const resetTimer = () => {
      if (settled) return
      if (inactivityTimer !== undefined) clearTimeout(inactivityTimer)
      inactivityTimer = setTimeout(() => {
        if (settled) return
        settled = true
        cleanup()
        xhr.abort()
        reject(Object.assign(new Error('Upload stalled. Try again.'), { transient: true }))
      }, timeoutMs)
    }
    signal.addEventListener('abort', onAbort, { once: true })
    xhr.open('PUT', url)
    if (sameOrigin && state?.csrf) xhr.setRequestHeader('X-CSRF-Token', state.csrf)
    let lastLoaded = 0
    xhr.upload.onprogress = (e) => {
      if (e.loaded > lastLoaded) {
        lastLoaded = e.loaded
        resetTimer()
      }
      if (e.lengthComputable) onProgress(Math.min(e.loaded, body.size))
    }
    xhr.upload.onload = () => resetTimer()
    xhr.onload = () => {
      if (settled) return
      settled = true
      cleanup()
      resolve({ status: xhr.status, etag: xhr.getResponseHeader('etag') })
    }
    xhr.onerror = () => {
      fail(Object.assign(new Error('Upload interrupted. Try again.'), { transient: true }))
    }
    xhr.onabort = () => {
      fail(signal.reason ?? new DOMException('Aborted', 'AbortError'))
    }
    resetTimer()
    xhr.send(body)
  })
}

async function uploadPartWithRetry(
  p: { part_number: number; url: string; expires_at?: string },
  chunk: Blob,
  signal: AbortSignal,
  onProgress: (loaded: number) => void,
): Promise<{ etag: string | null; expiredUrl?: boolean }> {
  const sameOrigin = new URL(p.url).origin === location.origin
  for (let attempt = 0; ; attempt++) {
    signal.throwIfAborted()
    try {
      const res = await putPart(p.url, chunk, sameOrigin, signal, onProgress)
      if (res.status >= 200 && res.status < 300) return { etag: res.etag }
      if (!sameOrigin && res.status === 403) return { etag: null, expiredUrl: true }
      const transient = res.status >= 500 || res.status === 408 || res.status === 429
      if (!transient || attempt >= UPLOAD_MAX_RETRIES) throw Error('Upload interrupted. Try again.')
    } catch (err: any) {
      if (signal.aborted || err?.name === 'AbortError') throw err
      if (!err?.transient || attempt >= UPLOAD_MAX_RETRIES) throw err
    }
    onProgress(0)
    await sleepAbortable(Math.min(200 * 2 ** attempt, 2000), signal)
  }
}

async function upload(item?: { id: string }) {
  const dialog = document.createElement('dialog')
  dialog.setAttribute('aria-label', item ? 'Replace capture' : 'Upload a capture')
  dialog.innerHTML = `<form id="upload">
 <h2>${item ? 'Replace capture' : 'Upload a capture'}</h2>
 ${item ? '<p>The link stays the same. Prior versions and their comments stay available to you.</p>' : ''}
 <label>File<input required type="file" name="file"></label>
 ${item ? '' : '<label>Title<input name="title" placeholder="Use file name" maxlength="500"></label>' + visibility('private')}
 <p class="error" role="alert"></p>
 <div class="row"><button type="button" id="cancel">Cancel</button><button type="submit" class="primary">Upload</button></div></form>`
  document.body.append(dialog)
  dialog.onclose = () => dialog.remove()
  dialog.showModal()
  wireVisibility(dialog)
  action('#cancel', () => dialog.close())
  submit(
    '#upload',
    async (data, f) => {
      const { file } = data
      if (!file.size) throw Error('Choose a non-empty file.')
      if (file.size > 524288000) throw Error('This web uploader accepts files up to 500 MiB.')
      const button = $('button[type=submit]', f)
      const headers = { 'Idempotency-Key': crypto.randomUUID() }
      const task = new AbortController()
      let activeUploadId: string | null = null
      let abortedByUser = false
      let completed = false
      let deleteSent = false
      const cleanupAbortedUpload = () => {
        if (!abortedByUser || completed || deleteSent || !activeUploadId) return
        deleteSent = true
        void api('/uploads/' + activeUploadId, null, 'DELETE').catch(() => {})
      }
      const abortUpload = () => {
        abortedByUser = true
        task.abort()
        cleanupAbortedUpload()
      }
      dialog.oncancel = abortUpload
      $('#cancel', f).onclick = () => {
        abortUpload()
        dialog.close()
      }
      try {
        let result
        if (file.size < 5242880) {
          button.textContent = 'Preparing…'
          const hash = await sha256Blob(file, task.signal)
          task.signal.throwIfAborted()
          const form = new FormData(f)
          form.set('sha256', hash)
          result = await api(
            item ? '/items/' + item.id + '/versions' : '/items',
            form,
            'POST',
            headers,
            task.signal,
          )
        } else {
          let hashPct = 0
          let waitingForHash = false
          const hashPromise = sha256Blob(file, task.signal, (pct) => {
            hashPct = pct
            if (waitingForHash) button.textContent = 'Finalizing… ' + pct + '%'
          })
          hashPromise.catch(() => {})
          button.textContent = 'Uploading 0%'
          const { file: _, ...meta } = data
          let batch = await api(
            '/uploads',
            {
              ...meta,
              item_id: item?.id,
              filename: file.name,
              mime_type: file.type || 'application/octet-stream',
              size_bytes: file.size,
            },
            'POST',
            headers,
            task.signal,
          )
          activeUploadId = batch.upload_id
          if (abortedByUser) {
            cleanupAbortedUpload()
            task.signal.throwIfAborted()
          }
          const path = '/uploads/' + batch.upload_id
          const partEtags = new Map<number, string>()
          const doneParts = new Set<number>(batch.completed_parts || [])
          for (const done of batch.completed_part_etags || []) {
            if (done.etag) partEtags.set(done.part_number, done.etag)
          }
          let completedBytes = 0
          for (const n of doneParts) {
            const offset = (n - 1) * batch.part_size
            completedBytes += Math.min(batch.part_size, file.size - offset)
          }
          const inFlightBytes = new Map<number, number>()
          let maxPct = 0,
            lastLabel = ''
          const updateProgress = () => {
            let active = 0
            for (const loaded of inFlightBytes.values()) active += loaded
            const pct = Math.min(99, Math.floor(((completedBytes + active) / file.size) * 100))
            if (pct > maxPct) maxPct = pct
            const label = 'Uploading ' + maxPct + '%'
            if (label !== lastLabel) {
              lastLabel = label
              button.textContent = label
            }
          }
          updateProgress()
          let expiredRefreshes = 0
          while (batch.next_parts.length) {
            const batchAbort = new AbortController()
            const onTaskAbort = () => batchAbort.abort(task.signal.reason)
            if (task.signal.aborted) batchAbort.abort(task.signal.reason)
            else task.signal.addEventListener('abort', onTaskAbort, { once: true })
            let cursorIdx = 0
            let firstError: any
            let needsRefresh = false
            const worker = async () => {
              while (cursorIdx < batch.next_parts.length && !batchAbort.signal.aborted && !needsRefresh) {
                const p = batch.next_parts[cursorIdx++]
                if (doneParts.has(p.part_number)) continue
                // Refresh presigned S3 URLs proactively if within 2 minutes of expiry (Slow 3G safety).
                if (p.expires_at && Date.parse(p.expires_at) - Date.now() < PART_URL_REFRESH_BUFFER_MS) {
                  needsRefresh = true
                  break
                }
                const offset = (p.part_number - 1) * batch.part_size
                const chunk = file.slice(offset, offset + batch.part_size)
                try {
                  const res = await uploadPartWithRetry(p, chunk, batchAbort.signal, (loaded) => {
                    inFlightBytes.set(p.part_number, loaded)
                    updateProgress()
                  })
                  inFlightBytes.delete(p.part_number)
                  if (res.expiredUrl) {
                    if (++expiredRefreshes > 4) throw Error('Upload interrupted. Try again.')
                    needsRefresh = true
                    break
                  }
                  if (!doneParts.has(p.part_number)) {
                    doneParts.add(p.part_number)
                    completedBytes += chunk.size
                  }
                  if (res.etag) partEtags.set(p.part_number, res.etag)
                  updateProgress()
                } catch (err) {
                  inFlightBytes.delete(p.part_number)
                  if (!firstError) {
                    firstError = err
                    batchAbort.abort(err)
                  }
                  break
                }
              }
            }
            const workerCount = Math.min(UPLOAD_CONCURRENCY, batch.next_parts.length)
            try {
              await Promise.all(Array.from({ length: workerCount }, () => worker()))
            } finally {
              task.signal.removeEventListener('abort', onTaskAbort)
            }
            if (firstError) throw firstError
            task.signal.throwIfAborted()
            batch = await api(path, undefined, 'GET', {}, task.signal)
            for (const done of batch.completed_part_etags || []) {
              if (done.etag) partEtags.set(done.part_number, done.etag)
              if (!doneParts.has(done.part_number)) {
                doneParts.add(done.part_number)
                const offset = (done.part_number - 1) * batch.part_size
                completedBytes += Math.min(batch.part_size, file.size - offset)
              }
            }
          }
          task.signal.throwIfAborted()
          waitingForHash = true
          if (hashPct < 100) button.textContent = 'Finalizing… ' + hashPct + '%'
          const hash = await hashPromise
          task.signal.throwIfAborted()
          const parts = Array.from(partEtags.entries())
            .sort((a, b) => a[0] - b[0])
            .map(([part_number, etag]) => ({ part_number, etag }))
          result = await api(path + '/complete', { parts, sha256: hash }, 'POST', headers, task.signal)
          completed = true
        }
        if (item) location.replace(result.item.share_url + '?version=' + result.item.version_no)
        else location.assign(result.item.share_url)
      } finally {
        task.abort()
        cleanupAbortedUpload()
        button.textContent = 'Upload'
      }
    },
    dialog,
  )
}

async function library(prefetched?: Promise<Settled<any>>) {
  const query = params.get('q') || '',
    type = params.get('type') || ''
  main.innerHTML = `<div class="title"><h1>Captures</h1><button class="primary" id="uploadBtn">${plusIcon}Upload capture</button></div>
 <form class="search" role="search"><input type="search" name="q" aria-label="Search captures" value="${esc(query)}" placeholder="Search by title"><select name="type" aria-label="File type"><option value="">All types</option><option value="image">Images</option><option value="video">Videos</option><option value="gif">GIFs</option><option value="file">Files</option></select><button type="submit">Search</button></form>
 <div id="results" class="grid"></div><button id="more" hidden>Load more</button>`
  const typeFilter = $('form.search select')
  typeFilter.value = type
  typeFilter.onchange = () => $('form.search').requestSubmit()
  action('#uploadBtn', () => upload())
  let cursor
  let initialRequest = prefetched
  async function more() {
    const req = initialRequest
    initialRequest = undefined
    const { items, next_cursor } = req
      ? unwrap(await req)
      : await api('/items?' + librarySearch(query, type, cursor))
    if (!items.length && !cursor) {
      if (!type && !query) $('form.search').hidden = true
      $('#results').hidden = true
      main.insertAdjacentHTML(
        'beforeend',
        `<section class="empty"><h2>${type || query ? 'No matching captures' : 'Your library is ready'}</h2>
   ${type || query ? '<a href="/">Clear search</a>' : '<p>Upload your first capture here, or connect the Mac app.</p><a class="button" href="/settings">Connect your Mac</a>'}</section>`,
      )
      return
    }
    const previousTile = $('#results').lastElementChild
    const tilesHtml = items
      .map(
        (item) =>
          `<a class="tile" href="/${item.short_code}"><div class="preview">
    ${item.thumbnail ? '<img loading="lazy" src="' + esc(item.thumbnail) + '" alt="">' : '<strong>' + esc(item.status === 'ready' ? typeLabel(item.type) : item.status) + '</strong>'}</div>
    <div class="caption"><h2>${titleOf(item)}</h2><div class="row"><div class="meta"><small>${date(item.created_at)}</small><small>v${item.current_version}</small></div>${visibilityBadge(item.visibility)}</div></div></a>`,
      )
      .join('')
    $('#results').insertAdjacentHTML('beforeend', tilesHtml)
    if (document.activeElement === $('#more')) previousTile?.nextElementSibling?.focus()
    cursor = next_cursor
    $('#more').hidden = !cursor
  }
  action('#more', more)
  await more()
}

function tracking(video) {
  const endpoint = '/api/v1/share/' + code + '/events'
  if (params.get('preview') === '1') return
  const session = sessionStorage.lumado || crypto.randomUUID()
  sessionStorage.lumado = session
  let watch = 0,
    start = 0,
    pct = 0
  function send(type) {
    if (start) {
      watch += performance.now() - start
      start = video?.paused ? 0 : performance.now()
    }
    if (video?.duration) pct = Math.max(pct, Math.round((video.currentTime / video.duration) * 100))
    navigator.sendBeacon(
      endpoint,
      new Blob(
        [
          JSON.stringify({
            csrf: state.csrf,
            event_type: type,
            session_id: session,
            watch_ms: Math.round(watch),
            completion_pct: pct,
          }),
        ],
        { type: 'application/json' },
      ),
    )
  }
  send('started')
  if (video) {
    video.addEventListener('playing', () => (start = performance.now()))
    video.addEventListener('pause', () => send('heartbeat'))
    setInterval(() => {
      if (!video.paused) send('heartbeat')
    }, 15000)
  }
  addEventListener('pagehide', () => send('ended'))
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) send('ended')
  })
}

const clock = (ms) => Math.floor(ms / 60000) + ':' + String(Math.floor(ms / 1000) % 60).padStart(2, '0')
const COMMENTS_PAGE_SIZE = 50

async function comments(item, video) {
  const path = '/items/' + item.id + '/comments'
  const loadPage = async (limit = COMMENTS_PAGE_SIZE, after?: string) => {
    const qs = new URLSearchParams({ version: String(item.version_no), limit: String(limit) })
    if (after) qs.set('after', after)
    return api(path + '?' + qs)
  }
  const initial = await loadPage()
  let notes = initial.comments || []
  let nextCursor: string | null = initial.next_cursor ?? null
  let totalCount: number = initial.total ?? notes.length
  const noteById = new Map<string, any>()
  const noteDepth = new Map<string, number>()
  const can = state.user || state.anonymous_comments
  const box = $('#thread')

  function noteHtml(n, depth: number, childrenByParent?: Map<string | null, any[]>) {
    if (noteDepth.has(n.id)) return ''
    noteDepth.set(n.id, depth)
    const children = childrenByParent?.get(n.id)
    let repliesHtml = ''
    if (children) {
      const parts = []
      for (const child of children) parts.push(noteHtml(child, depth + 1, childrenByParent))
      repliesHtml = parts.join('')
    }
    return `
 <div class="note"><div class="row"><h3>${esc(n.author_name)}</h3><time>${date(n.created_at)}</time></div>
 <small class="resolution" ${n.resolved ? '' : 'hidden'}>Resolved</small>
 <div class="text" id="note-${n.id}" tabindex="-1">${esc(n.body)}</div>
 <div class="actions">${video && n.timestamp_ms !== null ? '<button class="ghost" data-seek="' + n.timestamp_ms + '">' + playIcon + clock(n.timestamp_ms) + '</button>' : ''}
 ${can ? '<button class="ghost" aria-describedby="note-' + n.id + '" data-reply="' + n.id + '">Reply</button>' : ''}
 ${item.owner ? '<button class="ghost" aria-describedby="note-' + n.id + '" data-resolve="' + n.id + '">' + (n.resolved ? 'Reopen' : 'Resolve') + '</button>' : ''}</div>
 <div class="stack ${depth < 3 ? 'replies' : ''}" data-replies-for="${n.id}">${repliesHtml}</div>
 </div>`
  }

  box.innerHTML = `<h2>Discussion</h2>
 <div class="stack" id="notes"></div>
 <button type="button" id="more-comments" class="ghost" hidden>Load more comments</button>
 <div id="refresh-notes" hidden>
 <p role="status">Comment posted. The discussion couldn’t be refreshed.</p>
 <button type="button" class="ghost">Refresh discussion</button></div>
 ${
   can
     ? `<form id="comment">
 <div id="reply" hidden><span id="reply-to"></span><button type="button" class="ghost">Cancel</button></div>
 <textarea rows="3" aria-label="Comment" name="body" placeholder="Add a comment…" required maxlength="4096"></textarea>
 ${video ? '<label class="check"><input type="checkbox" name="stamp" checked>Attach current time</label>' : ''}
 <button type="submit">Post comment</button>
 </form>`
     : '<a href="/login?return=' + code + '">Sign in to comment</a>'
 }`
  const notesEl = $('#notes')
  const moreCommentsBtn = $('#more-comments')
  let parent_id

  function updateMoreButton() {
    moreCommentsBtn.hidden = !nextCursor
    if (nextCursor) {
      const remaining = Math.max(0, totalCount - notes.length)
      moreCommentsBtn.textContent =
        remaining > 0 ? 'Load more comments (' + remaining + ' remaining)' : 'Load more comments'
    }
  }

  function renderNotes() {
    noteById.clear()
    noteDepth.clear()
    if (!notes.length) {
      notesEl.innerHTML = '<p>No comments on this version yet.</p>'
      updateMoreButton()
      return
    }
    const byParent = new Map<string | null, any[]>()
    for (const n of notes) noteById.set(n.id, n)
    for (const n of notes) {
      const key = n.parent_id && noteById.has(n.parent_id) ? n.parent_id : null
      let list = byParent.get(key)
      if (!list) {
        list = []
        byParent.set(key, list)
      }
      list.push(n)
    }
    const roots = byParent.get(null) || []
    const out = []
    for (const root of roots) out.push(noteHtml(root, 0, byParent))
    notesEl.innerHTML = out.join('')
    updateMoreButton()
  }

  function appendNote(created) {
    if (noteById.has(created.id)) return true
    const wasEmpty = !notes.length
    const parentId = created.parent_id ?? null
    if (parentId) {
      const container = notesEl.querySelector('[data-replies-for="' + CSS.escape(parentId) + '"]')
      if (!container) return false
      notes.push(created)
      noteById.set(created.id, created)
      const depth = (noteDepth.get(parentId) ?? 0) + 1
      container.insertAdjacentHTML('beforeend', noteHtml(created, depth))
      return true
    }
    notes.push(created)
    noteById.set(created.id, created)
    if (wasEmpty) notesEl.innerHTML = ''
    notesEl.insertAdjacentHTML('beforeend', noteHtml(created, 0))
    return true
  }

  action('#more-comments', async () => {
    if (!nextCursor) return
    const page = await loadPage(COMMENTS_PAGE_SIZE, nextCursor)
    const incoming = page.comments || []
    nextCursor = page.next_cursor ?? null
    if (typeof page.total === 'number') totalCount = page.total
    let needsFullRender = false
    for (const c of incoming) {
      if (noteById.has(c.id)) continue
      if (!appendNote(c)) {
        notes.push(c)
        needsFullRender = true
      }
    }
    if (needsFullRender) renderNotes()
    else updateMoreButton()
  })

  notesEl.addEventListener('click', async (e) => {
    const target = (e.target as Element | null)?.closest('button')
    if (!target || !notesEl.contains(target)) return
    if (target.dataset.seek !== undefined) {
      video.currentTime = Number(target.dataset.seek) / 1000
      video.focus()
      return
    }
    if (target.dataset.reply !== undefined) {
      const id = target.dataset.reply
      const note = noteById.get(id)
      if (!note) return
      parent_id = id
      $('#reply').hidden = false
      $('#reply span').textContent = 'Replying to ' + note.author_name
      $('#comment textarea').setAttribute('aria-describedby', 'reply-to')
      $('#comment textarea').focus()
      return
    }
    if (target.dataset.resolve !== undefined) {
      if (target.getAttribute('aria-disabled') === 'true') return
      target.setAttribute('aria-disabled', 'true')
      try {
        const note = noteById.get(target.dataset.resolve)
        if (!note) return
        await api(path + '/' + note.id, { resolved: !note.resolved }, 'PATCH')
        note.resolved = !note.resolved
        target.textContent = note.resolved ? 'Reopen' : 'Resolve'
        $('.resolution', target.closest('.note')).hidden = !note.resolved
      } catch (err) {
        notice(err.message)
      } finally {
        target.removeAttribute('aria-disabled')
      }
    }
  })

  renderNotes()
  if (!can) return
  const textarea = $('#comment textarea')
  let edits = 0
  textarea.oninput = () => edits++
  function clearReply() {
    textarea.removeAttribute('aria-describedby')
    parent_id = null
    $('#reply').hidden = true
  }
  action('#reply button', () => {
    $('[data-reply="' + parent_id + '"]', box)?.focus()
    clearReply()
  })
  const recovery = $('#refresh-notes')
  let refresh = 0
  async function refreshNotes(id, trigger) {
    // Ignore late retries if a newer comment has already started its own refresh.
    const request = ++refresh
    try {
      const updated = await loadPage(Math.min(200, Math.max(COMMENTS_PAGE_SIZE, notes.length + 1)))
      if (request !== refresh) return
      notes = updated.comments || []
      nextCursor = updated.next_cursor ?? null
      totalCount = updated.total ?? notes.length
    } catch {
      if (request !== refresh) return
      recovery.dataset.posted = id
      recovery.hidden = false
      if (trigger === $('button', recovery)) notice('Discussion is still unavailable. Try again later.')
      return
    }
    const focusPosted = document.activeElement === trigger || recovery.contains(document.activeElement)
    recovery.hidden = true
    renderNotes()
    if (focusPosted) document.getElementById('note-' + id)?.focus()
  }
  action('#refresh-notes button', (button) => refreshNotes(recovery.dataset.posted, button))
  submit('#comment', async (data, form) => {
    const sentEdits = edits,
      sentParent = parent_id
    const { id, comment: created } = await api(path, {
      body: data.body,
      parent_id: sentParent,
      version_no: item.version_no,
      timestamp_ms: data.stamp ? Math.round(video.currentTime * 1000) : null,
    })
    // The write committed. Refresh only the notes, leaving the live composer intact.
    if (edits === sentEdits && textarea.value === data.body) {
      textarea.value = ''
      if (parent_id === sentParent) clearReply()
    }
    const trigger = edits === sentEdits ? $('button[type=submit]', form) : null
    if (created && recovery.hidden && appendNote(created)) {
      totalCount++
      updateMoreButton()
      const focusPosted = document.activeElement === trigger || recovery.contains(document.activeElement)
      if (focusPosted) document.getElementById('note-' + id)?.focus()
    } else {
      await refreshNotes(id, trigger)
    }
  })
}

const localDate = (d) => new Date(+d - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16)
function manage(i) {
  const path = '/items/' + i.id
  const viewsBadge = (n: number) => n + ' view' + (n === 1 ? '' : 's')
  const initialViews = i.total_views != null ? Number(i.total_views) : null
  $('#controls').innerHTML = `<details><summary>Link settings</summary>
 <form id="access"><label>Title<input name="title" value="${titleOf(i)}" maxlength="512"></label>${visibility(i.visibility)}
 <label>Expires<input type="datetime-local" name="expires_at" value="${i.expires_at ? localDate(new Date(i.expires_at)) : ''}"></label>
 <label class="check"><input name="download_enabled" type="checkbox" ${i.download_enabled ? 'checked' : ''}>Allow download</label>
 ${i.type === 'file' ? '<small>This file has no preview. Without downloads, recipients cannot open it.</small>' : ''}
 <button type="submit">Save changes</button>
 <p class="error" role="alert"></p></form>
 <button class="danger" id="remove">Remove link</button></details>
 <details id="activity"><summary>Activity<span class="quiet summary-meta">${initialViews !== null ? viewsBadge(initialViews) : ''}</span></summary>
 <div id="activity-body" class="stack"><p class="quiet">Loading activity…</p></div></details>`
  wireVisibility($('#access'))
  submit('#access', async (data) => {
    data.expires_at = data.expires_at ? new Date(data.expires_at).toISOString() : null
    data.download_enabled = !!data.download_enabled
    await api(path, data, 'PATCH', { 'If-Match': String(i.version_lock) })
    location.reload()
  })
  action('#remove', async () => {
    if (confirm('Remove this link and take all its versions offline? The address cannot be reused.')) {
      await api(path, null, 'DELETE')
      location.assign('/')
    }
  })
  const activity = $('#activity') as HTMLDetailsElement
  const activityBody = $('#activity-body')
  const activityMeta = $('summary .summary-meta', activity)
  let analyticsLoaded = false
  let analyticsLoading = false
  async function loadAnalytics() {
    if (analyticsLoading) return
    analyticsLoading = true
    try {
      const stats = await api(path + '/analytics')
      analyticsLoaded = true
      activityMeta.textContent = viewsBadge(stats.total_views)
      activityBody.innerHTML = `<p>${stats.unique_views} unique session${stats.unique_views === 1 ? '' : 's'}</p>
 ${i.type === 'video' ? '<p>' + stats.avg_completion_pct + '% average completion</p>' : ''}
 ${stats.recent_views.map((r) => '<div class="row"><div class="meta"><small>' + date(r.created_at) + '</small><small>' + esc(r.device_type) + '</small></div><small>' + (i.type === 'video' ? clock(r.watch_ms) + ' watched' : '') + '</small></div>').join('')}`
    } catch (err) {
      activityBody.innerHTML =
        '<p class="error" role="alert"></p><button type="button" class="ghost" id="retry-activity">Try again</button>'
      $('.error', activityBody).textContent = err.message
      action('#retry-activity', loadAnalytics, activityBody)
    } finally {
      analyticsLoading = false
    }
  }
  activity.addEventListener('toggle', () => {
    if (activity.open && !analyticsLoaded) loadAnalytics()
  })
}

async function viewer(initialShare?: Promise<Settled<any>> | null, bootItem?: any) {
  let i
  const requestedVersion = Number(params.get('version'))
  if (bootItem && (!requestedVersion || bootItem.version_no === requestedVersion)) {
    i = bootItem
  } else {
    try {
      i = initialShare ? unwrap(await initialShare) : await api('/share/' + code)
    } catch (err) {
      if (err.code === 'SIGN_IN_REQUIRED') {
        location.replace('/login?return=' + code)
        return
      }
      if (err.code !== 'PASSWORD_REQUIRED') throw err
      main.innerHTML = `<section class="auth stack"><h1>Protected capture</h1><form id="unlock"><label>Enter the link password<input name="password" type="password" required></label>
     <button class="primary">Unlock</button><p class="error" role="alert"></p></form></section>`
      submit('#unlock', async (data) => {
        await api('/share/' + code + '/unlock', data)
        await viewer()
      })
      return
    }
    if (i.owner && requestedVersion && requestedVersion !== i.version_no)
      i = await api('/items/' + i.id + '?version=' + requestedVersion)
  }
  const old = i.version_no !== i.current_version,
    ready = i.status === 'ready'
  const mediaDetails = (file) =>
    [
      file.width ? file.width + ' × ' + file.height : '',
      file.duration_ms ? clock(file.duration_ms) : '',
      typeLabel(file.type),
    ]
      .filter(Boolean)
      .map((part) => '<small>' + esc(part) + '</small>')
      .join('')
  const expired = i.expires_at && Date.parse(i.expires_at) < Date.now()
  document.title = (i.title || 'Capture') + ' — Lumado'
  const versions = i.versions || []
  const prior = versions.find(
    (v) => v.version_no < i.version_no && v.processing_state === 'ready',
  )?.version_no
  const compare = i.owner && ready && prior && i.type === 'image'
  const isVideoGif = i.type === 'gif' && i.view_mime === 'video/mp4'
  const stage = !ready
    ? '<p>' +
      (i.status === 'failed'
        ? i.owner && old
          ? 'Replacement failed. Version ' +
            i.current_version +
            ' is still at your link. Choose it below or try another file.'
          : 'Processing failed. Try replacing this file.'
        : 'Preparing your capture…') +
      '</p>'
    : i.type === 'video'
      ? `<video controls playsinline preload="metadata" poster="${esc(i.poster_url)}" src="${esc(i.media_url)}" aria-label="${titleOf(i)}"></video>`
      : isVideoGif
        ? `<video autoplay loop muted playsinline class="gif" poster="${esc(i.thumb_url || '')}" src="${esc(i.media_url)}" aria-label="${titleOf(i)}"></video>`
        : i.type === 'file'
          ? '<p>' +
            (i.download_url ? 'Use Download to open this file.' : 'Download is disabled for this file.') +
            '</p>'
          : `<img tabindex="0" role="button" aria-pressed="false" aria-label="Zoom image" title="Zoom image" src="${esc(i.media_url)}" alt="${titleOf(i)}">`
  const unlocking = $('#unlock')?.contains(document.activeElement)
  main.innerHTML = `<div class="title"><div><h1 tabindex="-1">${titleOf(i)}</h1>
 <div class="meta">${expired ? '<span class="tag tag-danger">Expired</span>' : ''}${old ? '<span class="tag">' + (i.version_no > i.current_version ? 'Replacement' : 'Earlier version') + '</span>' : ''}${i.owner ? visibilityBadge(i.visibility) : '<span>Shared capture</span>'}<time>${date(i.created_at)}</time></div></div>
 <div class="actions">${i.download_url ? '<a class="button" href="' + esc(i.download_url) + '">Download</a>' : ''}
 ${i.owner ? '<button id="replace">Replace</button>' : ''}
 <button class="primary" id="copy">${old ? 'Copy current link' : 'Copy link'}</button></div></div>
 <div class="viewer"><section class="media"><div class="stage">${stage}</div>
 <div class="row"><div class="meta" id="media-details">${mediaDetails(i)}</div>
 ${compare ? '<button id="compare" class="ghost" aria-pressed="false">Compare with v' + prior + '</button>' : ''}
 ${
   i.owner && versions.length > 1
     ? '<select id="version" aria-label="Version">' +
       versions
         .map(
           ({ version_no: v, processing_state: s }) =>
             '<option value="' +
             v +
             '"' +
             (i.version_no === v ? ' selected' : '') +
             '>Version ' +
             v +
             (v === i.current_version ? ' (current)' : s === 'ready' ? '' : ' (' + s + ')') +
             '</option>',
         )
         .join('') +
       '</select>'
     : '<small>Version ' + i.version_no + '</small>'
 }
 </div></section><aside class="stack"><div id="controls" class="stack" ${i.owner ? '' : 'hidden'}></div>
 <section id="thread" class="box stack" ${ready ? '' : 'hidden'}></section></aside></div>`
  if (unlocking) $('h1', main).focus()
  action('#copy', () => copy(location.origin + '/' + code))
  action('#replace', () => upload(i))
  if ($('#version'))
    $('#version').onchange = (e) => location.assign('/' + code + '?version=' + e.target.value)
  let displayed = i
  const versionInfo = (number) => api('/items/' + i.id + '?version=' + number)
  let knownCurrent = i.current_version
  function showLinks(links) {
    if (links.current_version > knownCurrent) {
      knownCurrent = links.current_version
      notice('There is a newer version. Refresh when ready.')
      const versions = $('#version')
      if (versions) {
        for (const option of versions.options) option.text = option.text.replace(' (current)', '')
        const current = new Option('Version ' + knownCurrent + ' (current)', String(knownCurrent))
        const existing = versions.querySelector('option[value="' + knownCurrent + '"]')
        if (existing) existing.replaceWith(current)
        else versions.prepend(current)
        versions.value = String(i.version_no)
      }
    }
    $('#copy').textContent = links.version_no === knownCurrent ? 'Copy link' : 'Copy current link'
    const download = $('.title a.button')
    if (download) {
      download.hidden = !links.download_url
      if (links.download_url) download.href = links.download_url
      else download.removeAttribute('href')
    }
  }
  const image = $('.stage img')
  if (image) {
    if (compare) {
      action('#compare', async (btn) => {
        const on = btn.getAttribute('aria-pressed') === 'true'
        // A replacement can invalidate signed URLs even before the periodic renewal.
        const next = await versionInfo(on ? i.version_no : prior)
        if (next.type !== 'image' || next.status !== 'ready')
          throw Error('The previous version is not a viewable image.')
        const decoded = new Image()
        decoded.src = next.media_url
        await decoded.decode()
        displayed = next
        image.src = next.media_url
        $('#media-details').innerHTML = mediaDetails(next)
        showLinks(next)
        $('#version').hidden = !on
        btn.setAttribute('aria-pressed', String(!on))
        btn.textContent = on ? 'Compare with v' + prior : 'Back to v' + i.version_no
        $('#thread').hidden = !on
      })
    }
    image.onclick = () => image.setAttribute('aria-pressed', String($('.stage').classList.toggle('zoom')))
    image.onkeydown = (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault()
        image.click()
      }
    }
  }
  const videoEl = $('video')
  const video = i.type === 'video' ? videoEl : null
  if (i.owner) manage(i)
  if (ready) {
    await comments(i, video)
    if (!old) tracking(video)
    async function refreshLinks() {
      const current = displayed
      const latest = i.owner ? await versionInfo(current.version_no) : await api('/share/' + code)
      if (current !== displayed) return
      if (latest.version_no !== current.version_no) {
        notice('There is a newer version. Refresh when ready.')
        return
      }
      showLinks(latest)
      if (videoEl) {
        const time = videoEl.currentTime,
          playing = !videoEl.paused
        videoEl.src = latest.media_url
        videoEl.currentTime = time
        if (playing) await videoEl.play().catch(() => {})
      }
    }
    setInterval(() => refreshLinks().catch((err) => notice(err.message)), 8 * 60000)
  } else if (i.status === 'processing') setTimeout(() => viewer().catch(failed), 1600)
}

function readBoot() {
  const el = document.getElementById('lumado-boot')
  if (!el?.textContent) return null
  try {
    return JSON.parse(el.textContent)
  } catch {
    return null
  }
}

async function boot() {
  const isShare = /^[a-zA-Z0-9]{10}$/.test(code)
  const isSettings = code === 'settings'
  const isLibrary = !code
  const bootData = readBoot()
  if (bootData?.auth) {
    state = bootData.auth
    $('#nav').innerHTML = state.user
      ? '<a href="/">Library</a><a href="/settings">Settings</a>'
      : state.setup_required
        ? ''
        : '<a href="/login">Sign in</a>'
    if (isShare) return viewer(null, bootData.item ?? null)
    if (!state.user || state.setup_required || code === 'register') return login()
    if (isSettings) return settings()
    return library()
  }
  // Fallback when HTML SSR bootstrap is absent (e.g. static HTML mocks): prefetch in parallel.
  const statusReq = api('/auth/status')
  const prefetched = isShare
    ? settle(api('/share/' + code))
    : isSettings
      ? settle(api('/auth/tokens'))
      : isLibrary
        ? settle(api('/items?' + librarySearch(params.get('q') || '', params.get('type') || '')))
        : undefined
  state = await statusReq
  $('#nav').innerHTML = state.user
    ? '<a href="/">Library</a><a href="/settings">Settings</a>'
    : state.setup_required
      ? ''
      : '<a href="/login">Sign in</a>'
  if (isShare) return viewer(prefetched)
  if (!state.user || state.setup_required || code === 'register') return login()
  if (isSettings) return settings(prefetched)
  return library(isLibrary ? prefetched : undefined)
}
boot().catch(failed)
