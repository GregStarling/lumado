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
  busy = false
window.addEventListener('unhandledrejection', (e) => {
  e.preventDefault()
  fail(e.reason)
})
window.addEventListener('error', (e) => fail(e.error || e.message))
const role = new URLSearchParams(location.search).get('role')
if (role) await aux(role)
else await main()
const methods = () => ({ home, open, route, share, movie: (a, id) => movie(a, id, open) })
async function open(id, tool, sharing = false, comparing = false) {
  if (!id) return
  dialog.close()
  mode = 'edit'
  await call('layout', 'studio')
  editor = await studio(id, methods(), tool)
  if (sharing) await editor.act('share')
  if (comparing) await editor.act('compare')
}
async function home(full = false) {
  editor = null
  window.onresize = null
  mode = full ? 'library' : 'quick'
  await call('layout', mode)
  list = await call('list')
  const queue = await call('sharing', { action: 'list' })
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
    '<label class="find">' +
    icon('search') +
    '<input placeholder="Search captures or recognized text" type="search" id="find" aria-label="Search captures"></label><div class="row between" style="margin:10px 0 4px"><h3>' +
    (full ? 'All versions' : 'Recent captures') +
    '</h3>' +
    (full
      ? '<small>' + list.length + ' saved locally</small>'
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
  const matches = list.filter((v) => (v.title + ' ' + v.text).toLowerCase().includes(q))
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
            : '<div class="thumb">' + icon(v.type === 'png' ? 'shield' : 'video') + '</div>') +
          '<button class="grow open flat" data-act="edit:' +
          v.id +
          '"><b>' +
          label +
          '</b><small>' +
          date +
          ' · ' +
          v.type.toUpperCase() +
          ' · v' +
          v.version +
          '</small></button>' +
          (links.some((j) => j.group === v.group) ? g('link:' + v.id, 'Copy existing link', 'link') : '') +
          g('copy:' + v.id, 'Copy ' + label, 'copy') +
          g('share:' + v.id, 'Share ' + label, 'share-2') +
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
      b('camera', 'Camera') +
      b('mic', 'Microphone') +
      b('tray', 'Taskbar') +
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
      '</div></div>',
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
      } else if (a === 'destinations') await destinations()
      else await call('open', a === 'directory' ? 'library' : a)
    },
  )
}
async function route(action) {
  const [a, id] = action.split(':')
  if (id) {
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
    case 'versions':
      return a === 'quit' ? call('quit') : call('open', a)
    case 'menu':
      modal(
        'Lumado',
        '<div class="stack">' +
          b('sample', 'Try a sample', 'columns-2') +
          b('recover', 'Recover recordings', 'history') +
          b('destinations', 'Sharing destinations', 'link') +
          b('guide', 'Offline guide', 'circle-help') +
          b('versions', 'Releases on GitHub', 'upload') +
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
    if (dialog.open || busy || e.target.closest('input,textarea,select')) return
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
    if (!busy && !dialog.open) await open(await window.lumado.drop(e.dataTransfer.files))
  }
  prefs = await call('ready')
  await home()
}
