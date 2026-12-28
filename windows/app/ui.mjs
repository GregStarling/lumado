import {
  $,
  root,
  brand,
  button as b,
  glyph as g,
  icon,
  select,
  call,
  notice,
  esc,
  src,
  image,
  png,
  modal,
  dialog,
  check,
  ask,
  field,
  fail,
} from './common.mjs'
import { sample, render } from './art.mjs'
import { studio } from './editor.mjs'
import { aux, record, progress, movie } from './controls.mjs'
import { share, destinations, uploads } from './sharing.mjs'
let links = [],
  editor,
  mode = '',
  list = [],
  prefs,
  busy = false,
  opening = 0
window.addEventListener('unhandledrejection', (e) => {
  e.preventDefault()
  fail(e.reason)
})
window.addEventListener('error', (e) => fail(e.error || e.message))
const role = new URLSearchParams(location.search).get('role')
const methods = () => ({ home, open, route, share, movie: (a, id) => movie(a, id, open) })
async function open(id, tool, sharing = false, comparing = false) {
  if (!id) return
  dialog.close()
  const request = ++opening
  const current = () => opening === request
  root.inert = true
  try {
    const next = await studio(id, methods(), tool, current)
    if (!current()) return
    editor = next
    mode = 'edit'
    await call('layout', 'studio')
    if (!current()) return
  } finally {
    if (current()) root.inert = false
  }
  if (sharing) await editor.act('share')
  if (comparing) await editor.act('compare')
}
// Use the same flattened image as Copy. Until it is ready, the row
// shows a shield. Never substitute the unedited original for a marked item.
const thumbs = new Map()
let drawing = Promise.resolve()
const visible = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) {
    if (!isIntersecting) continue
    visible.unobserve(target)
    drawing = drawing
      .then(async () => {
        if (!target.isConnected) return
        const id = target.dataset.thumbnail
        let url = thumbs.get(id)
        if (!url) {
          const marks = await call('marks', id)
          if (!marks.length || !target.isConnected) return
          const flat = render(await image(id), marks)
          if (!target.isConnected) return
          const c = document.createElement('canvas')
          const scale = Math.min(128 / flat.width, 92 / flat.height)
          c.width = Math.max(1, Math.round(flat.width * scale))
          c.height = Math.max(1, Math.round(flat.height * scale))
          c.getContext('2d').drawImage(flat, 0, 0, c.width, c.height)
          url = c.toDataURL()
          if (thumbs.size >= 80) thumbs.delete(thumbs.keys().next().value)
          thumbs.set(id, url)
        }
        const preview = new Image()
        preview.alt = ''
        preview.src = url
        target.replaceWith(preview)
      })
      .catch(() => {}) // A missing image keeps the privacy placeholder.
  }
})
async function resumeEdits() {
  for (const id of await call('pendingEdits')) {
    try {
      const marks = await call('marks', id)
      if (marks.length) await call('scan', { id, marks, data: await png(render(await image(id), marks)) })
    } catch {
      // A version may have been removed while waiting for the OCR worker.
      // Leave it pending rather than scanning the original.
    }
  }
}
async function home(full = false) {
  const request = ++opening
  root.inert = false
  thumbs.clear()
  editor = null
  window.onresize = null
  mode = full ? 'library' : 'quick'
  await call('layout', mode)
  list = await call('list')
  const queue = await call('sharing', { action: 'list' })
  const pending = await call('media', { action: 'recover' })
  if (request !== opening) return
  links = queue.jobs.filter((j) => j.url && j.destination === queue.settings.id)
  root.className = full ? 'pad' : 'quick'
  root.innerHTML =
    '<header>' +
    brand +
    (full ? '<h2> / Library</h2>' : '') +
    '<div class="grow"></div>' +
    g('uploads', 'Uploads', 'upload') +
    g('settings', 'Settings', 'settings') +
    g('menu', 'More options', 'ellipsis') +
    '</header>' +
    (full
      ? '<div class="row pad">' +
        b('quick', 'Quick Capture', 'scan', 'primary') +
        b('screenshot', 'Screenshot') +
        b('scroll', 'Scroll') +
        b('record', 'Record') +
        b('paste', 'Paste') +
        '</div>'
      : '<div class="tiles">' +
        b('screenshot', 'Screenshot', 'scan', 'primary') +
        b('annotate', 'Annotate', 'pen-line') +
        b('record', 'Record', 'video') +
        b('gif', 'GIF', 'clapperboard') +
        '</div>' +
        '<div class="subtiles">' +
        b('window', 'Window', 'panel-top', 'flat') +
        b('display', 'Full screen', 'monitor', 'flat') +
        b('scroll', 'Scroll', 'arrow-down-to-line', 'flat') +
        b('paste', 'Paste', 'clipboard-paste', 'flat') +
        '</div>') +
    (pending.length ? b('recover', 'Recover recordings (' + pending.length + ')', 'history') : '') +
    '<label class="find">' +
    icon('search') +
    '<input placeholder="Search captures or recognized text" type="search" id="find" aria-label="Search captures"></label><div class="row between" style="margin:10px 0 4px"><h3>' +
    (full ? 'All versions' : 'Recent captures') +
    '</h3>' +
    (full
      ? '<small id="count">' + list.length + ' saved locally</small>'
      : b('library', 'Open library', null, 'flat link')) +
    '</div><section class="list"></section>' +
    '<footer>' +
    b('import', 'Import file', 'image-up', 'flat') +
    '<div class="grow"></div><small>or drop files here</small></footer>'
  $('#find').oninput = rows
  rows()
}
function rows() {
  if (!$('#find')) return
  const q = $('#find').value.toLowerCase()
  if ($('#count')) $('#count').textContent = list.length + ' saved locally'
  const matches = list.filter((v) => (v.title + ' ' + v.text).toLowerCase().includes(q))
  visible.disconnect()
  $('.list').innerHTML =
    matches
      .map((v) => {
        const label = esc(v.title),
          date = new Date(v.created).toLocaleString([], {
            month: 'short',
            day: 'numeric',
            hour: 'numeric',
            minute: '2-digit',
          })
        return (
          '<div class="item">' +
          (v.type === 'png' && !v.marked
            ? '<img loading="lazy" alt="" src="' + src(v.id) + '">'
            : v.type === 'png'
              ? '<div class="thumb" data-thumbnail="' + v.id + '">' + icon('shield') + '</div>'
              : '<div class="thumb">' + icon(v.type === 'file' ? 'file-text' : 'video') + '</div>') +
          '<button class="grow open flat" data-act="edit:' +
          v.id +
          '"><b>' +
          label +
          '</b><small>' +
          date +
          ' · ' +
          esc((v.extension || v.type).toUpperCase()) +
          ' · v' +
          v.version +
          '</small></button>' +
          (links.some((j) => j.group === v.group) ? g('link:' + v.id, 'Copy existing link', 'link') : '') +
          g('copy:' + v.id, 'Copy ' + label, 'copy') +
          g('share:' + v.id, 'Share ' + label, 'share-2') +
          g('recent:' + v.id, 'More actions for ' + label + ' v' + v.version, 'ellipsis') +
          '</div>'
        )
      })
      .join('') ||
    (q
      ? '<p class="muted pad">No matching captures.</p>'
      : '<div class="empty"><div class="demo">' +
        icon('scan') +
        '</div><h2>Your first screenshot</h2><p class="muted">Capture your screen or compare two sample shots.<br>Everything stays on this PC until you share.</p>' +
        b('sample', 'Try a sample', 'columns-2', 'link') +
        '</div>')
  document.querySelectorAll('[data-thumbnail]').forEach((el) => visible.observe(el))
}
const permissionLabel = (name, status) =>
  name +
  ({
    granted: ' · Allowed',
    denied: ' · Denied',
    restricted: ' · Restricted',
    'not-determined': ' · Ask when needed',
  }[status] || '')
const updatePanel = () =>
  '<div class="stack"><small>Lumado for Windows · ' +
  esc(prefs.build) +
  '</small>' +
  b('updates', 'Check for Windows updates', 'refresh-cw') +
  '<small id="releaseStatus" role="status">Checks GitHub on request. Install updates manually.</small></div>'
async function checkUpdates(action) {
  if (action === 'release') return call('release')
  const status = $('#releaseStatus')
  status.textContent = 'Checking Windows releases…'
  status.parentNode.querySelector('[data-act="release"]')?.remove()
  try {
    const result = await call('updates')
    if (!status.isConnected || !dialog.open) return
    status.textContent = result.newer
      ? 'Windows ' + result.latest + ' is available.'
      : result.latest
        ? 'No newer Windows release found.'
        : 'No public Windows release found.'
    if (result.newer)
      status.insertAdjacentHTML('afterend', b('release', 'View Windows release on GitHub', 'arrow-right'))
  } catch {
    status.textContent = 'Couldn’t check Windows releases. Try again later.'
  }
}
async function settings() {
  prefs = await call('prefs')
  const keys = {
    '': 'Off',
    ...Object.fromEntries([...'1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ'].map((c) => [c, c])),
  }
  modal(
    'Settings',
    '<div class="stack">' +
      field(
        'After a screenshot',
        select(
          'after',
          { preview: 'Floating preview', editor: 'Open editor', copy: 'Copy to clipboard' },
          prefs.after,
        ),
      ) +
      check('launch', 'Open at sign-in', prefs.launch) +
      '<h3>Access on this PC</h3><p class="muted">Allow camera and microphone access for desktop apps in Windows Settings only if you use them. Protected windows may appear blank.</p><div class="choices">' +
      b('camera', permissionLabel('Camera', prefs.access.camera)) +
      b('mic', permissionLabel('Microphone', prefs.access.microphone)) +
      b('tray', 'Taskbar') +
      b('startup', 'Startup apps') +
      '</div>' +
      '<details><summary>Keyboard shortcuts · Ctrl + Alt + Shift</summary>' +
      Object.entries(prefs.keys)
        .map(
          ([k, v]) => '<label class="row between">' + esc(k) + ' ' + select('key-' + k, keys, v) + '</label>',
        )
        .join('') +
      '</details>' +
      '<p class="error">' +
      esc(prefs.keyErrors.length ? 'Shortcut unavailable: ' + prefs.keyErrors.join(', ') : '') +
      '</p><h3>Local library</h3><p>Originals, editable marks and recognized text are kept on this PC. Delete a version to remove its local files.</p><div class="choices">' +
      b('directory', 'Open folder', 'folder-open') +
      b('destinations', 'Sharing destinations', 'share-2') +
      '</div>' +
      updatePanel() +
      '</div>',
    b('dismiss', 'Cancel') + b('apply', 'Save settings', null, 'primary'),
    async (a) => {
      if (a === 'apply') {
        const combos = Object.fromEntries(Object.keys(prefs.keys).map((k) => [k, $('#key-' + k).value]))
        const used = Object.values(combos).filter(Boolean)
        if (new Set(used).size !== used.length) throw Error('Choose a different key for each action.')
        prefs = await call('settings', {
          after: $('#after').value,
          launch: $('#launch').checked,
          keys: combos,
        })
        if (prefs.keyErrors.length) throw Error('Unavailable shortcut: ' + prefs.keyErrors.join(', '))
        dialog.close()
      } else if (a === 'updates' || a === 'release') await checkUpdates(a)
      else if (a === 'destinations') await destinations()
      else await call('open', a === 'directory' ? 'library' : a)
    },
  )
}
async function route(action) {
  const [a, id] = action.split(':')
  if (id) {
    if (a === 'recent') {
      const v = list.find((item) => item.id === id)
      if (!v) return
      modal(
        v.title + ' · v' + v.version,
        '<div class="stack">' +
          b('open', v.type === 'png' ? 'Edit' : 'Open', 'pencil') +
          b('save', 'Save as…', 'download') +
          b('share', 'Share…', 'share-2') +
          (v.region ? b('again', 'Recapture region', 'refresh-cw') : '') +
          (v.text ? b('text', 'Copy recognized text', 'scan-text') : '') +
          b('remove', 'Delete this version', 'trash-2', 'danger') +
          '</div>',
        '',
        async (action) => {
          if (action === 'remove') {
            if (
              await ask(
                'Delete ' + v.title + ' · v' + v.version + '?',
                null,
                'Remove this version and its original from this PC. Shared links, queued copies and exports are separate.',
              )
            ) {
              await call('remove', id)
              await home(mode === 'library')
            }
            return
          }
          dialog.close()
          if (action === 'open' || action === 'share') return open(id, undefined, action === 'share')
          if (action === 'again') return call('capture', { mode: 'recapture', id })
          const item = await call('item', id)
          if (action === 'text') {
            if (!item.ocr?.text) throw Error('Text is still being recognized.')
            await call('text', item.ocr.text)
            return notice('Text copied')
          }
          if (action === 'save') {
            const data =
              item.type === 'png' ? { data: await png(render(await image(id), item.marks)) } : { id }
            if (await call('save', { ...data, type: item.type, name: item.title + ' v' + item.version }))
              notice('Saved')
          }
        },
      )
      return
    }
    if (a === 'link') {
      const capture = list.find((v) => v.id === id)
      await call('text', links.find((j) => j.group === capture.group).url)
      return notice('Link copied')
    }
    if (a === 'copy') {
      const item = await call('item', id)
      if (item.type === 'png') await call('copy', await png(render(await image(id), item.marks)))
      else await call('fileCopy', id)
      return notice('Copied')
    }
    return open(id, undefined, a === 'share')
  }
  if (['screenshot', 'annotate', 'scroll', 'window', 'display'].includes(a))
    return call('capture', { mode: a })
  switch (a) {
    case 'quick':
    case 'library':
      return home(a === 'library')
    case 'sample':
      return open(
        await call('sample', { before: await png(sample(1)), after: await png(sample(2)) }),
        'arrow',
      )
    case 'import':
    case 'paste':
      return open(await call(a))
    case 'settings':
      return settings()
    case 'dropTarget':
      return call('dropTarget')
    case 'findTray': {
      const found = await call('findTray')
      if (!found)
        modal(
          'Find Lumado in the taskbar',
          '<p>Open the hidden icons next to the clock and look for Lumado. You can move it to the taskbar in Windows Settings.</p>',
          b('tray', 'Open taskbar settings', 'settings', 'primary'),
          () => call('open', 'tray'),
        )
      return
    }
    case 'record':
    case 'gif':
      return record(a === 'gif', open, lock, home)
    case 'recover':
      return movie('recover', null, open)
    case 'destinations':
      return destinations()
    case 'uploads':
      return uploads()
    case 'quit':
    case 'guide':
      return a === 'quit' ? call('quit') : call('open', a)
    case 'versions':
      modal('Windows updates', updatePanel(), b('dismiss', 'Done'), checkUpdates)
      return checkUpdates('updates')
    case 'menu':
      modal(
        'Lumado',
        '<div class="stack">' +
          b('sample', 'Try a sample', 'columns-2') +
          b('dropTarget', 'Show file drop target', 'image-up') +
          b('findTray', 'Find Lumado in the taskbar', 'scan') +
          b('recover', 'Recover recordings', 'history') +
          b('destinations', 'Sharing destinations', 'link') +
          b('guide', 'Offline guide', 'circle-help') +
          b('versions', 'Check for Windows updates', 'refresh-cw') +
          b('quit', 'Quit Lumado') +
          '</div>',
        '',
        (name) => {
          dialog.close()
          return route(name)
        },
      )
      return
  }
}
function lock(v) {
  busy = v
  if (v) {
    opening++
    root.inert = false
    editor = null
    window.onresize = null
  }
}
async function main() {
  window.lumado.on(async (e) => {
    if (e.action === 'copiedLink') {
      notice('Link copied')
      return
    }
    if (e.action === 'error') {
      notice(e.message)
      return
    }
    if (e.action === 'libraryChanged') {
      if ($('#find')) {
        list = await call('list')
        rows()
      }
      return
    }
    if (e.action === 'indexed') {
      if (e.id === editor?.id) await editor.indexed()
      else if ($('#find')) {
        list = await call('list')
        rows()
      }
      return
    }
    if (e.action === 'queue') {
      if (dialog.open && $('#jobs')) await uploads(true)
      if ($('#find')) {
        const queue = await call('sharing', { action: 'list' })
        links = queue.jobs.filter((j) => j.url && j.destination === queue.settings.id)
        rows()
      }
      return
    }
    if (e.action === 'recorder-command') {
      if (busy && $('#clock')) {
        const button = { pause: 'pause', stop: 'stop', cancelCountdown: 'cancel' }[e.command]
        if (button) root.dispatchEvent(new CustomEvent('recorder-command', { detail: button }))
      }
      return
    }
    if (e.action === 'busy') {
      notice('Finish or cancel the capture first.')
      return
    }
    if (e.action === 'control') return progress(e, open, lock, home)
    if (e.action === 'start-recording') return record(e.gif, open, lock, home, e)
    if (e.action === 'windows') {
      modal(
        'Choose a window',
        '<div class="stack">' +
          e.windows
            .map(
              (w, i) =>
                '<button class="row" data-act="' +
                i +
                '"><img alt="" width="85" src="' +
                w.preview +
                '"><span class="grow">' +
                esc(w.title) +
                '</span></button>',
            )
            .join('') +
          '</div>',
        '',
        (i) => {
          dialog.close()
          return call('capture', { mode: 'window', window: e.windows[i].id })
        },
      )
      return
    }
    if (busy) return
    dialog.close()
    if (e.action === 'edit') return open(e.id, e.tool, e.share)
    return route(e.action)
  })
  root.onclick = (e) => {
    const btn = e.target.closest('[data-act]')
    if (!btn || busy) return
    ;(editor ? editor.act(btn.dataset.act) : route(btn.dataset.act)).catch(fail)
  }
  window.onkeydown = (e) => {
    if (dialog.open || busy || root.inert || e.target.closest('input,textarea,select')) return
    if (e.ctrlKey || e.metaKey) {
      const a = { o: 'import', v: 'paste', s: 'save', c: 'copy', f: 'find' }[e.key.toLowerCase()]
      if (a) {
        e.preventDefault()
        if (a === 'find') return home(true).then(() => $('#find').focus())
        if (editor && ['save', 'copy'].includes(a)) editor.act(a).catch(fail)
        else route(a).catch(fail)
        return
      }
    }
    editor?.key(e)
  }
  window.ondragover = (e) => {
    e.preventDefault()
    if (!dialog.open && !busy) document.body.classList.add('dragging')
  }
  window.ondragleave = (e) => {
    if (!e.relatedTarget) document.body.classList.remove('dragging')
  }
  window.ondrop = async (e) => {
    e.preventDefault()
    document.body.classList.remove('dragging')
    if (!busy && !dialog.open && e.dataTransfer.files.length)
      await open(await window.lumado.drop(Array.from(e.dataTransfer.files)))
  }
  await home()
  prefs = await call('ready')
  resumeEdits().catch(fail)
}

if (role) await aux(role)
else await main()
