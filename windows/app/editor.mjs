import {
  $,
  root,
  fileSummary,
  button as b,
  glyph as g,
  select,
  call,
  notice,
  esc,
  src,
  png,
  image,
  ask,
  dialog,
  modal,
  check,
  fail,
} from './common.mjs'
import { tools, rect, measure, hit, moved, render, compare, cropOf } from './art.mjs'
const artIcons = [
  'mouse-pointer',
  'move-up-right',
  'slash',
  'square',
  'circle',
  'pencil',
  'highlighter',
  'scan-eye',
  'type',
  'circle-dot',
  'square-minus',
  'droplet',
  'grid-2x2',
  'crop',
]
const buttons = Object.keys(tools)
  .map((t, i) => g(t, t[0].toUpperCase() + t.slice(1) + ' (' + tools[t].toUpperCase() + ')', artIcons[i]))
  .join('')
export async function studio(id, api, firstTool, current) {
  let item = await call('item', id),
    history = (await call('list')).filter((v) => v.group === item.group && v.type === item.type),
    versions = history.filter((v) => v.type === 'png' && v.version < item.version)
  const still = item.type === 'png',
    video = item.type === 'mp4'
  let original = still ? await image(id) : null
  let marks = item.marks,
    undo = [],
    redo = [],
    sel = -1,
    tool = firstTool || 'select',
    color = '#ff486f',
    width = 5,
    zoom = 0,
    other = null,
    stacked = false,
    drag = null,
    preview = null
  if (!current()) return
  const v = 'v' + item.version
  root.className = 'studio'
  root.innerHTML =
    '<header>' +
    g('quick', 'Quick capture', 'chevron-left') +
    g('library', 'Library', 'library') +
    '<input class="grow" id="title" aria-label="Title" value="' +
    esc(item.title) +
    '">' +
    (history.length > 1
      ? select(
          'revisionPicker',
          Object.fromEntries(history.map((x) => [x.id, 'v' + x.version])),
          item.id,
          'Current version',
        )
      : '<small>' + v + '</small>') +
    '<div class="grow"></div>' +
    (item.region ? b('recapture', 'Recapture', 'refresh-cw') : '') +
    (still && versions.length ? b('compare', 'Compare', 'columns-2') : '') +
    g('more', 'More', 'ellipsis') +
    g('save', 'Save as', 'download') +
    b('share', 'Share', 'share-2') +
    b('copy', 'Copy', 'copy', 'primary') +
    '</header>' +
    (still
      ? '<div class="bar" id="toolbar">' +
        buttons +
        '<span class="sep"></span><input type="color" id="color" aria-label="Color" value="' +
        color +
        '">' +
        select(
          'width',
          Object.fromEntries([1, 2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 24, 32].map((n) => [n, n + ' px'])),
          width,
          'Stroke width',
        ) +
        g('undo', 'Undo', 'undo-2') +
        g('redo', 'Redo', 'redo-2') +
        '</div>'
      : '') +
    '<div class="bar" hidden id="comparebar">' +
    (versions.length
      ? select(
          'other',
          Object.fromEntries(
            versions.map((v) => [v.id, 'v' + v.version + ' · ' + new Date(v.created).toLocaleString()]),
          ),
          versions[0].id,
          'Compare with',
        )
      : '') +
    b('side', 'Side by side', 'columns-2') +
    b('stack', 'Stacked', 'rows-2') +
    '<small>Check both versions for private details.</small></div>' +
    '<section id="surface">' +
    (still
      ? '<canvas tabindex="0" aria-label="Markup canvas"></canvas>'
      : video
        ? '<video src="' + src(id) + '" controls></video>'
        : item.type === 'file'
          ? fileSummary(item)
          : '<img alt="Animation" src="' + src(id) + '">') +
    '</section>' +
    '<footer>' +
    (still
      ? b('privacy', 'Review privacy', 'shield-check') +
        b('textCopy', 'Recognized text', 'scan-text', 'flat') +
        '<span id="dims" class="muted"></span><div class="grow"></div>' +
        b('only', 'Copy ' + v + ' only', 'copy', 'flat') +
        g('minus', 'Zoom out', 'zoom-out') +
        b('fit', 'Fit') +
        g('plus', 'Zoom in', 'zoom-in')
      : video
        ? b('trim', 'Trim video', 'clapperboard') +
          b('captions', 'Captions', 'file-text') +
          b('convert', 'Export GIF', 'video')
        : item.type === 'file'
          ? 'Local file'
          : 'Animated GIF') +
    '</footer>'
  const picker = $('#revisionPicker')
  if (picker)
    picker.onchange = async () => {
      const wanted = picker.value
      picker.value = id
      picker.disabled = true
      try {
        await api.open(wanted)
      } catch (err) {
        fail(err)
      } finally {
        picker.disabled = false
      }
    }
  $('#title').onchange = async (e) => {
    try {
      item = await call('update', { id, title: e.target.value })
    } catch (e) {
      $('#title').value = item.title
      fail(e)
    }
  }
  const c = $('#surface canvas')
  function flattened() {
    return render(original, marks)
  }
  function output() {
    if (!other) return flattened()
    const a = render(other.img, other.item.marks),
      b = flattened()
    return compare(a, b, ['Before · v' + other.item.version, 'After · ' + v], stacked)
  }
  function fit() {
    if (!c || !c.isConnected) return
    const surface = $('#surface')
    const scale =
      zoom || Math.min((surface.clientWidth - 46) / c.width, (surface.clientHeight - 46) / c.height, 1)
    c.style.width = Math.max(1, c.width * scale) + 'px'
    c.style.height = Math.max(1, c.height * scale) + 'px'
    $('[data-act="fit"]').textContent = zoom ? Math.round(scale * 100) + '%' : 'Fit'
  }
  function paint(temp = marks) {
    if (!still || !c.isConnected) return
    const result = other ? output() : render(original, temp, sel)
    c.width = result.width
    c.height = result.height
    c.getContext('2d').drawImage(result, 0, 0)
    fit()
    $('#dims').textContent = c.width + ' × ' + c.height
  }
  function sync() {
    if (!still || !c.isConnected) return
    for (let t of Object.keys(tools)) $('[data-act="' + t + '"]').setAttribute('aria-pressed', t === tool)
    $('#color').value = marks[sel]?.color || color
    $('#width').value = marks[sel]?.width || width
    $('[data-act="undo"]').disabled = !undo.length
    $('[data-act="redo"]').disabled = !redo.length
    $('[data-act="privacy"]').textContent = item.ocr
      ? 'Review privacy' + (item.ocr.boxes.length ? ' · ' + item.ocr.boxes.length : '')
      : 'Scanning…'
    c.classList.toggle('select', tool === 'select' || !!other)
    $('#toolbar').hidden = !!other
    $('#comparebar').hidden = !other
    for (const name of ['privacy', 'textCopy']) $('[data-act="' + name + '"]').hidden = !!other
    $('[data-act="only"]').hidden = !other
    for (const name of ['copy', 'share', 'save'])
      $('[data-act="' + name + '"]').setAttribute(
        'aria-label',
        { copy: 'Copy', save: 'Save', share: 'Share' }[name] + (other ? ' both' : ''),
      )
    $('[data-act="copy"]').textContent = other ? 'Copy both' : 'Copy'
    $('[data-act="share"]').textContent = other ? 'Share both' : 'Share'
    if (versions.length) {
      const btn = $('[data-act="compare"]')
      btn.textContent = other ? 'Done' : 'Compare'
      btn.title = btn.textContent
      btn.setAttribute('aria-label', btn.textContent)
    }
    $('[data-act="side"]').classList.toggle('active', !stacked)
    $('[data-act="stack"]').classList.toggle('active', stacked)
  }
  let timer
  function scan() {
    clearTimeout(timer)
    const pending = marks
    timer = setTimeout(async () => {
      try {
        if (pending === marks) await call('scan', { id, data: await png(flattened()), marks: pending })
      } catch (e) {
        fail(e)
      }
    }, 250)
  }
  function save() {
    item.ocr = undefined
    sync()
    paint()
    const saved = call('update', { id, marks }).catch(fail)
    scan()
    return saved
  }
  function edit(next, selected = -1) {
    undo.push(marks)
    if (undo.length > 100) undo.shift()
    redo = []
    marks = next
    sel = selected
    return save()
  }
  function replace(mark) {
    return edit(
      marks.map((m, i) => (i === sel ? mark : m)),
      sel,
    )
  }
  const area = () => cropOf(original, marks)
  function point(e) {
    const r = c.getBoundingClientRect(),
      a = area()
    return {
      x: Math.round(a.x + Math.min(1, Math.max(0, (e.clientX - r.x) / r.width)) * a.w),
      y: Math.round(a.y + Math.min(1, Math.max(0, (e.clientY - r.y) / r.height)) * a.h),
    }
  }
  function selectTool(name) {
    tool = name
    sel = -1
    sync()
    paint()
  }
  async function compareWith() {
    const key = $('#other').value
    other = { item: await call('item', key), img: await image(key) }
    try {
      zoom = 0
      paint()
      sync()
    } catch (e) {
      other = null
      sync()
      paint()
      throw e
    }
  }
  if (still) {
    if (versions.length) $('#other').onchange = () => compareWith().catch(fail)
    for (const key of ['width', 'color'])
      $('#' + key).onchange = (e) => {
        const val = key === 'width' ? +e.target.value : e.target.value
        if (sel >= 0) replace({ ...marks[sel], [key]: val })
        else if (key === 'width') width = val
        else color = val
      }
    c.onpointerdown = (e) => {
      if (other || e.button !== 0) return
      const p = point(e)
      c.setPointerCapture(e.pointerId)
      const tol = (9 * c.width) / c.getBoundingClientRect().width
      if (tool === 'select') {
        const box = sel < 0 ? null : measure(marks[sel]),
          resize = box && Math.abs(p.x - box.x - box.w) <= tol && Math.abs(p.y - box.y) <= tol
        if (!resize) sel = marks.findLastIndex((m) => m.tool !== 'crop' && hit(m, p.x, p.y, tol * 0.5))
        drag = sel < 0 ? null : { ...p, resize }
        sync()
        paint()
        return
      }
      drag = { ...p, points: [p], tool }
      preview = null
    }
    c.onpointermove = (e) => {
      if (!drag || other) return
      const p = point(e),
        dx = p.x - drag.x,
        dy = p.y - drag.y
      if (!drag.tool) {
        preview = moved(marks[sel], dx, dy, drag.resize)
        paint(marks.map((m, i) => (i === sel ? preview : m)))
        return
      }
      if (['text', 'step'].includes(tool)) return
      preview = { x: drag.x, y: drag.y, w: dx, h: dy, width, color, tool }
      if (tool === 'pen') {
        drag.points.push(p)
        preview.points = drag.points
      }
      paint([...marks, tool === 'crop' ? { ...preview, tool: 'rectangle' } : preview])
    }
    c.onpointercancel = () => {
      preview = drag = null
      paint()
    }
    c.onpointerup = async (e) => {
      if (!drag) return
      c.onpointermove(e)
      const start = drag
      drag = null
      let m = preview
      preview = null
      if (!start.tool) {
        if (m && (point(e).x !== start.x || point(e).y !== start.y)) await replace(m)
        return
      }
      if (tool === 'step' || tool === 'text') {
        const step = tool === 'step',
          text = step ? String(1 + marks.filter((m) => m.tool === 'step').length) : await ask('Add text')
        if (!text) return
        const h = width * 3 + 26,
          w = step ? h : Math.max(46, h * 0.49 * text.length)
        m = { tool, text, x: start.x - (step ? w / 2 : 0), y: start.y - h / 2, w, h, color, width }
      }
      if (
        !m ||
        (['line', 'arrow', 'pen'].includes(tool)
          ? Math.hypot(m.w, m.h) < 2 && m.tool !== 'pen'
          : Math.min(Math.abs(m.w), Math.abs(m.h)) < 2)
      ) {
        paint()
        return
      }
      await edit([...marks, m])
    }
    c.ondblclick = async () => {
      if (marks[sel]?.tool === 'text') {
        const text = await ask('Edit text', marks[sel].text)
        if (text) await replace({ ...marks[sel], text })
      }
    }
    sync()
    paint()
    if (!item.ocr && marks.length) scan()
  }
  window.onresize = fit
  async function privacy() {
    item = await call('item', id)
    if (!item.ocr) return notice('Scanning locally. Try again in a moment.')
    const { boxes, error } = item.ocr
    if (error) {
      modal('Scan unavailable', 'Use manual Redact or try scanning again.', b('retry', 'Retry'), () => {
        dialog.close()
        scan()
      })
      return
    }
    const img = flattened(),
      ctx = img.getContext('2d'),
      a = area()
    ctx.strokeStyle = '#ff3058'
    ctx.fillStyle = '#c11940'
    ctx.lineWidth = 4
    ctx.font = 'bold 24px Arial'
    boxes.forEach((m, i) => {
      ctx.strokeRect(m.x, m.y, m.w, m.h)
      ctx.fillText(i + 1, Math.max(0, m.x - 31), m.y + m.h)
    })
    modal(
      'Review privacy',
      '<img id="review" alt="Suggested redactions"><p>Check each area. Local scans can miss private details. Earlier versions stay unchanged.</p><div class="stack">' +
        (boxes.map((m, i) => check('suggest' + i, i + 1 + '. ' + m.kind, true)).join('') ||
          'No suggestions. Check manually before sharing.') +
        '</div>',
      b('dismiss', 'Close') + (boxes.length ? b('apply', 'Redact selected', 'shield', 'primary') : ''),
      async () => {
        const crop = area()
        const changes = boxes
          .filter((_, i) => $('#suggest' + i).checked)
          .map((m) => ({
            ...m,
            x: m.x + crop.x,
            y: m.y + crop.y,
            width: 4,
            color: '#000000',
            tool: 'redact',
          }))
        if (changes.length) await edit([...marks, ...changes])
        dialog.close()
      },
    )
    $('#review').src = img.toDataURL()
  }
  async function act(name) {
    if (still && Object.hasOwn(tools, name) && !other) {
      selectTool(name)
      return
    }
    if (['undo', 'redo'].includes(name) && !other) {
      let a = name === 'undo' ? undo : redo,
        b = name === 'undo' ? redo : undo
      if (a.length) {
        b.push(marks)
        marks = a.pop()
        sel = -1
        await save()
      }
      return
    }
    switch (name) {
      case 'compare':
        if (!other) return compareWith()
        other = null
        zoom = 0
        sync()
        paint()
        return
      case 'stack':
      case 'side':
        stacked = name === 'stack'
        paint()
        sync()
        return
      case 'minus':
      case 'plus':
      case 'fit':
        zoom =
          name === 'fit'
            ? 0
            : Math.max(0.03, Math.min(8, (zoom || c.clientWidth / c.width) * (name === 'plus' ? 1.25 : 0.8)))
        fit()
        return
      case 'copy':
      case 'only':
        if (still) await call('copy', await png(name === 'only' ? flattened() : output()))
        else await call('fileCopy', id)
        return notice('Copied')
      case 'pin':
        return call('pin', await png(output()))
      case 'restoreCrop':
        return edit(marks.filter((m) => m.tool !== 'crop'))
      case 'jpg': {
        const out = output()
        modal(
          'JPEG quality',
          '<img alt="JPEG preview" id="jpgpreview"><label>Quality <output id="percent"></output><input id="quality" type="range" min="10" max="100" value="94"></label>',
          b('export', 'Save JPEG', 'download', 'primary'),
          async () => {
            const data = await png(out, 'image/jpeg', +$('#quality').value / 100)
            if (await call('save', { data, type: 'jpg', name: item.title + ' ' + v })) dialog.close()
          },
        )
        const q = $('#quality')
        q.oninput = () => {
          $('#percent').textContent = q.value + '%'
          $('#jpgpreview').src = out.toDataURL('image/jpeg', +q.value / 100)
        }
        q.oninput()
        return
      }
      case 'save': {
        const type = item.type
        const ok = await call('save', {
          type,
          name: item.title + (other ? ' comparison' : ' ' + v),
          ...(still ? { data: await png(output(), type === 'jpg' ? 'image/jpeg' : 'image/png') } : { id }),
        })
        if (ok) notice('Saved')
        return
      }
      case 'share':
        return api.share({ item, data: still ? await png(output()) : null, combined: !!other, act })
      case 'privacy':
        return privacy()
      case 'textCopy': {
        const content = (await call('item', id)).ocr?.text
        modal(
          'Recognized text',
          '<p>Recognized locally from this version. Check for sensitive information before copying.</p><textarea readonly rows="10">' +
            esc(content) +
            '</textarea>',
          b('dismiss', 'Close') + (content ? b('copyText', 'Copy recognized text') : ''),
          async () => {
            await call('text', content)
            dialog.close()
          },
        )
        return
      }
      case 'more':
        modal(
          'Version ' + item.version,
          '<div class="stack">' +
            (still
              ? b('pin', 'Pin on top', 'pin') +
                b('jpg', 'Save JPEG', 'download') +
                b('revision', 'Add image revision', 'plus') +
                (marks.some((m) => m.tool === 'crop')
                  ? b('restoreCrop', 'Restore uncropped area', 'crop')
                  : '')
              : '') +
            b('delete', 'Delete this version', 'trash-2', 'danger') +
            '</div>',
          '',
          (a) => {
            dialog.close()
            setTimeout(() => act(a).catch(fail), 20)
          },
        )
        return
      case 'delete':
        if (
          await ask(
            'Delete ' + v + '?',
            null,
            'Remove this local version and its original. Existing links, queued copies and exports are separate.',
          )
        ) {
          await call('remove', id)
          await api.home(true)
        }
        return
      case 'revision': {
        const next = await call('import', { revision: id })
        if (next) await api.open(next, undefined, false, true)
        return
      }
      case 'recapture':
        return call('capture', { mode: 'recapture', id })
      case 'captions':
      case 'trim':
      case 'convert':
        return api.movie(name, id)
      default:
        return api.route(name)
    }
  }
  function key(e) {
    if (!still || other) return
    if (e.ctrlKey || e.metaKey) {
      if (['z', 'y'].includes(e.key.toLowerCase())) {
        e.preventDefault()
        act(e.key.toLowerCase() === 'y' || e.shiftKey ? 'redo' : 'undo')
      }
      return
    }
    const t = Object.keys(tools).find((t) => tools[t] === e.key.toLowerCase())
    if (t) return selectTool(t)
    if (e.key === 'Escape') {
      preview = drag = null
      selectTool('select')
      return
    }
    if (['[', ']'].includes(e.key) && marks.length) {
      tool = 'select'
      sel = (sel + (e.key === '[' ? -1 : 1) + marks.length) % marks.length
      sync()
      paint()
      return
    }
    if (sel < 0) return
    if (e.key === 'Delete' || e.key === 'Backspace') return edit(marks.filter((_, i) => i !== sel))
    if (e.key.startsWith('Arrow')) {
      e.preventDefault()
      const step = e.altKey ? 10 : 1
      replace(
        moved(
          marks[sel],
          step * ((e.key === 'ArrowRight') - (e.key === 'ArrowLeft')),
          step * ((e.key === 'ArrowDown') - (e.key === 'ArrowUp')),
          e.shiftKey,
        ),
      )
    }
  }
  return {
    id,
    act,
    key,
    indexed: async () => {
      item = await call('item', id)
      sync()
    },
  }
}
