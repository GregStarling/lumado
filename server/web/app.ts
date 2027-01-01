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
const date = (value) =>
  new Date(value).toLocaleDateString(undefined, {
    year: 'numeric',
    month: 'short',
    day: 'numeric',
  })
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
const UPLOAD_CONCURRENCY = 4
const UPLOAD_MAX_RETRIES = 3
const UPLOAD_PART_INACTIVITY_MS = 30_000
function partInactivityMs() {
  const override = (globalThis as any).__LUMADO_PART_TIMEOUT_MS
  return typeof override === 'number' && override > 0 ? override : UPLOAD_PART_INACTIVITY_MS
}
function sleepAbortable(ms: number, signal: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    if (signal.aborted) return reject(signal.reason ?? new DOMException('Aborted', 'AbortError'))
    const onAbort = () => {
      clearTimeout(timer)
      reject(signal.reason ?? new DOMException('Aborted', 'AbortError'))
    }
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', onAbort)
      resolve()
    }, ms)
    signal.addEventListener('abort', onAbort, { once: true })
  })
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
    let timer: ReturnType<typeof setTimeout> | undefined
    const cleanup = () => {
      clearTimeout(timer)
      signal.removeEventListener('abort', onAbort)
    }
    const fail = (err: Error) => {
      if (settled) return
      settled = true
      cleanup()
      reject(err)
    }
    const resetTimer = () => {
      if (settled) return
      clearTimeout(timer)
      timer = setTimeout(() => {
        if (settled) return
        settled = true
        cleanup()
        xhr.abort()
        reject(Object.assign(new Error('Upload timed out. Try again.'), { transient: true }))
      }, timeoutMs)
    }
    const onAbort = () => {
      if (settled) return
      settled = true
      cleanup()
      xhr.abort()
      reject(signal.reason ?? new DOMException('Aborted', 'AbortError'))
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
  p: { part_number: number; url: string },
  chunk: Blob,
  signal: AbortSignal,
  onProgress: (loaded: number) => void,
) {
  const sameOrigin = new URL(p.url).origin === location.origin
  for (let attempt = 0; ; attempt++) {
    signal.throwIfAborted()
    try {
      const res = await putPart(p.url, chunk, sameOrigin, signal, onProgress)
      if (res.status >= 200 && res.status < 300) return res.etag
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
  submit('#token', async ({ name }, form) => {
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
      dialog.oncancel = () => task.abort()
      $('#cancel', f).onclick = () => {
        task.abort()
        dialog.close()
      }
      try {
        button.textContent = 'Preparing…'
        const hash = Array.from(
          new Uint8Array(await crypto.subtle.digest('SHA-256', await file.arrayBuffer())),
          (n) => n.toString(16).padStart(2, '0'),
        ).join('')
        task.signal.throwIfAborted()
        let result
        if (file.size < 5242880) {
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
          while (batch.next_parts.length) {
            const batchAbort = new AbortController()
            const onTaskAbort = () => batchAbort.abort(task.signal.reason)
            if (task.signal.aborted) batchAbort.abort(task.signal.reason)
            else task.signal.addEventListener('abort', onTaskAbort, { once: true })
            let cursorIdx = 0
            let firstError: any
            const worker = async () => {
              while (cursorIdx < batch.next_parts.length && !batchAbort.signal.aborted) {
                const p = batch.next_parts[cursorIdx++]
                const offset = (p.part_number - 1) * batch.part_size
                const chunk = file.slice(offset, offset + batch.part_size)
                try {
                  const etag = await uploadPartWithRetry(p, chunk, batchAbort.signal, (loaded) => {
                    inFlightBytes.set(p.part_number, loaded)
                    updateProgress()
                  })
                  inFlightBytes.delete(p.part_number)
                  completedBytes += chunk.size
                  doneParts.add(p.part_number)
                  updateProgress()
                  if (etag) partEtags.set(p.part_number, etag)
                } catch (err) {
                  inFlightBytes.delete(p.part_number)
                  if (!firstError) firstError = err
                  batchAbort.abort(err)
                  return
                }
              }
            }
            try {
              const workers = Math.min(UPLOAD_CONCURRENCY, batch.next_parts.length)
              await Promise.all(Array.from({ length: workers }, worker))
            } finally {
              task.signal.removeEventListener('abort', onTaskAbort)
            }
            if (firstError) throw firstError
            task.signal.throwIfAborted()
            if (doneParts.size >= batch.total_parts) break
            batch = await api(path, undefined, 'GET', {}, task.signal)
          }
          task.signal.throwIfAborted()
          const parts = Array.from(partEtags.entries())
            .sort((a, b) => a[0] - b[0])
            .map(([part_number, etag]) => ({ part_number, etag }))
          button.textContent = 'Finalizing…'
          result = await api(path + '/complete', { parts, sha256: hash }, 'POST', headers, task.signal)
        }
        if (item) location.replace(result.item.share_url + '?version=' + result.item.version_no)
        else location.assign(result.item.share_url)
      } catch (err) {
        if (task.signal.aborted) return
        throw err
      } finally {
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
  let initial = prefetched
  async function more() {
    let page
    if (initial) {
      const pending = initial
      initial = undefined
      page = unwrap(await pending)
    } else {
      page = await api('/items?' + librarySearch(query, type, cursor))
    }
    const { items, next_cursor } = page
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
    const results = $('#results')
    const previousTile = results.lastElementChild
    if (items.length) {
      results.insertAdjacentHTML(
        'beforeend',
        items
          .map(
            (item) =>
              `<a class="tile" href="/${item.short_code}"><div class="preview">
    ${item.thumbnail ? '<img loading="lazy" src="' + esc(item.thumbnail) + '" alt="">' : '<strong>' + esc(item.status === 'ready' ? typeLabel(item.type) : item.status) + '</strong>'}</div>
    <div class="caption"><h2>${titleOf(item)}</h2><div class="row"><div class="meta"><small>${date(item.created_at)}</small><small>v${item.current_version}</small></div>${visibilityBadge(item.visibility)}</div></div></a>`,
          )
          .join(''),
      )
    }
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
async function comments(item, video) {
  const path = '/items/' + item.id + '/comments'
  const load = async () => (await api(path + '?version=' + item.version_no)).comments
  let notes = await load()
  const can = state.user || state.anonymous_comments
  const box = $('#thread')
  const display = (parent, depth = 0) =>
    notes
      .filter((n) => n.parent_id === parent)
      .map(
        (n) => `
 <div class="note"><div class="row"><h3>${esc(n.author_name)}</h3><time>${date(n.created_at)}</time></div>
 <small class="resolution" ${n.resolved ? '' : 'hidden'}>Resolved</small>
 <div class="text" id="note-${n.id}" tabindex="-1">${esc(n.body)}</div>
 <div class="actions">${video && n.timestamp_ms !== null ? '<button class="ghost" data-seek="' + n.timestamp_ms + '">' + playIcon + clock(n.timestamp_ms) + '</button>' : ''}
 ${can ? '<button class="ghost" aria-describedby="note-' + n.id + '" data-reply="' + n.id + '">Reply</button>' : ''}
 ${item.owner ? '<button class="ghost" aria-describedby="note-' + n.id + '" data-resolve="' + n.id + '">' + (n.resolved ? 'Reopen' : 'Resolve') + '</button>' : ''}</div>
 <div class="stack ${depth < 3 ? 'replies' : ''}">${display(n.id, depth + 1)}</div>
 </div>`,
      )
      .join('')
  box.innerHTML = `<h2>Discussion</h2>
 <div class="stack" id="notes"></div>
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
  let parent_id
  function renderNotes() {
    $('#notes').innerHTML = notes.length ? display(null) : '<p>No comments on this version yet.</p>'
    for (const el of box.querySelectorAll('button[data-seek]'))
      el.onclick = () => {
        video.currentTime = Number(el.dataset.seek) / 1000
        video.focus()
      }
    for (const el of box.querySelectorAll('button[data-reply]'))
      el.onclick = () => {
        parent_id = el.dataset.reply
        $('#reply').hidden = false
        $('#reply span').textContent = 'Replying to ' + notes.find((c) => c.id === parent_id).author_name
        $('#comment textarea').setAttribute('aria-describedby', 'reply-to')
        $('#comment textarea').focus()
      }
    for (const el of box.querySelectorAll('button[data-resolve]'))
      action(
        'button[data-resolve]',
        async () => {
          const note = notes.find((c) => c.id === el.dataset.resolve)
          await api(path + '/' + note.id, { resolved: !note.resolved }, 'PATCH')
          note.resolved = !note.resolved
          el.textContent = note.resolved ? 'Reopen' : 'Resolve'
          $('.resolution', el.closest('.note')).hidden = !note.resolved
        },
        el.parentElement,
      )
  }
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
      const updated = await load()
      if (request !== refresh) return
      notes = updated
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
    const { id } = await api(path, {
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
    await refreshNotes(id, edits === sentEdits ? $('button[type=submit]', form) : null)
  })
}

const localDate = (d) => new Date(+d - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16)
async function manage(i) {
  const path = '/items/' + i.id
  const stats = await api(path + '/analytics')
  $('#controls').innerHTML = `<details><summary>Link settings</summary>
 <form id="access"><label>Title<input name="title" value="${titleOf(i)}" maxlength="512"></label>${visibility(i.visibility)}
 <label>Expires<input type="datetime-local" name="expires_at" value="${i.expires_at ? localDate(new Date(i.expires_at)) : ''}"></label>
 <label class="check"><input name="download_enabled" type="checkbox" ${i.download_enabled ? 'checked' : ''}>Allow download</label>
 ${i.type === 'file' ? '<small>This file has no preview. Without downloads, recipients cannot open it.</small>' : ''}
 <button type="submit">Save changes</button>
 <p class="error" role="alert"></p></form>
 <button class="danger" id="remove">Remove link</button></details>
 <details><summary>Activity<span class="quiet summary-meta">${stats.total_views} view${stats.total_views === 1 ? '' : 's'}</span></summary>
 <div class="stack"><p>${stats.unique_views} unique session${stats.unique_views === 1 ? '' : 's'}</p>
 ${i.type === 'video' ? '<p>' + stats.avg_completion_pct + '% average completion</p>' : ''}
 ${stats.recent_views.map((r) => '<div class="row"><div class="meta"><small>' + date(r.created_at) + '</small><small>' + esc(r.device_type) + '</small></div><small>' + (i.type === 'video' ? clock(r.watch_ms) + ' watched' : '') + '</small></div>').join('')}</div></details>`
  wireVisibility($('#access'))
  submit('#access', async (data, f) => {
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
}
async function viewer(prefetched?: Promise<Settled<any>>) {
  let i
  try {
    i = prefetched ? unwrap(await prefetched) : await api('/share/' + code)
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
  const version = Number(params.get('version'))
  if (i.owner && version && version !== i.current_version)
    i = await api('/items/' + i.id + '?version=' + version)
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
  const video = $('video')
  const tasks: Promise<unknown>[] = []
  if (i.owner) tasks.push(manage(i))
  if (ready) tasks.push(comments(i, video))
  if (tasks.length) await Promise.all(tasks)
  if (ready) {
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
      if (video) {
        const time = video.currentTime,
          playing = !video.paused
        video.src = latest.media_url
        video.currentTime = time
        if (playing) await video.play()
      }
    }
    setInterval(() => refreshLinks().catch((err) => notice(err.message)), 8 * 60000)
  } else if (i.status === 'processing') setTimeout(() => viewer().catch(failed), 1600)
}
async function boot() {
  const isShare = /^[a-zA-Z0-9]{10}$/.test(code)
  const isLibrary = code === ''
  const isSettings = code === 'settings'
  const prefetchAbort = new AbortController()
  const statusReq = api('/auth/status')
  const prefetchedShare = isShare ? settle(api('/share/' + code)) : undefined
  const prefetchedLibrary = isLibrary
    ? settle(
        api(
          '/items?' + librarySearch(params.get('q') || '', params.get('type') || ''),
          undefined,
          'GET',
          {},
          prefetchAbort.signal,
        ),
      )
    : undefined
  const prefetchedTokens = isSettings
    ? settle(api('/auth/tokens', undefined, 'GET', {}, prefetchAbort.signal))
    : undefined
  state = await statusReq
  $('#nav').innerHTML = state.user
    ? '<a href="/">Library</a><a href="/settings">Settings</a>'
    : state.setup_required
      ? ''
      : '<a href="/login">Sign in</a>'
  if (isShare) return viewer(prefetchedShare)
  if (!state.user || state.setup_required || code === 'register') {
    prefetchAbort.abort()
    return login()
  }
  if (isSettings) return settings(prefetchedTokens)
  return library(prefetchedLibrary)
}
boot().catch(failed)
