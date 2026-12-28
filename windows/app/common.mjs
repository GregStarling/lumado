import icons from './gen/icons.mjs'
export const $ = (s) => document.querySelector(s),
  root = $('#root'),
  dialog = $('dialog'),
  call = window.lumado.call
export const esc = (s) => String(s ?? '').replace(/[&"'<>]/g, (c) => '&#' + c.charCodeAt(0) + ';')
export const src = (id) => 'lumado://original/' + id
export const icon = (name) => icons[name] || ''
export const button = (action, label, n, cls = '', hint = '') =>
  '<button type="button" data-act="' +
  action +
  '" class="' +
  cls +
  '" title="' +
  esc(hint || label) +
  '" aria-label="' +
  esc(hint || label) +
  '">' +
  icon(n) +
  esc(label) +
  '</button>'
export const glyph = (action, title, n, cls = 'flat') => button(action, '', n, cls, title)
export const brand = '<div class="brand"><img alt="" src="gen/icon.png">Lumado</div>'
export const checked = (v) => (v ? ' checked' : '')
export const check = (id, label, v = false) =>
  '<label class="row"><input id="' + id + '" type="checkbox"' + checked(v) + '>' + label + '</label>'
export const select = (id, values, current, label) =>
  '<select aria-label="' +
  esc(label || id) +
  '" id="' +
  id +
  '">' +
  Object.entries(values)
    .map(
      ([key, v]) =>
        '<option value="' +
        esc(key) +
        '" ' +
        (String(current) === key ? 'selected' : '') +
        '>' +
        esc(v) +
        '</option>',
    )
    .join('') +
  '</select>'
export const field = (name, input) => '<label class="field">' + esc(name) + input + '</label>'
export const input = (id, value = '', type = 'text') =>
  '<input id="' + id + '" type="' + type + '" value="' + esc(value) + '">'
export const png = async (c, mime = 'image/png', quality = 0.94) => {
  const blob = await new Promise((resolve) => c.toBlob(resolve, mime, quality))
  if (!blob) throw Error('Image too large')
  return blob.arrayBuffer()
}
export async function image(id) {
  let i = new Image()
  const url = URL.createObjectURL(new Blob([await call('image', id)], { type: 'image/png' }))
  try {
    i.src = url
    await i.decode()
    return i
  } finally {
    URL.revokeObjectURL(url)
  }
}
let timer
export function notice(msg) {
  if (dialog.open && $('.error')) {
    $('.error').textContent = msg
    return
  }
  let n = $('#notice')
  n.textContent = msg
  n.hidden = false
  clearTimeout(timer)
  timer = setTimeout(() => (n.hidden = true), 4500)
}
export function fail(e) {
  console.error(e)
  notice((e.message || String(e)).replace(/^Error invoking remote method 'studio': Error: /, ''))
}
export function modal(title, body, actions = '', fn = () => {}) {
  dialog.innerHTML =
    '<header class="between"><h2>' +
    esc(title) +
    '</h2>' +
    glyph('dismiss', 'Close', 'x') +
    '</header>' +
    body +
    '<p role="alert" class="error"></p>' +
    (actions ? '<footer>' + actions + '</footer>' : '')
  if (!dialog.open) dialog.showModal()
  dialog.onclick = async (e) => {
    const b = e.target.closest('button')
    if (!b) return
    e.stopPropagation()
    if (b.dataset.act === 'dismiss') {
      dialog.close()
      return
    }
    b.disabled = true
    try {
      await fn(b.dataset.act, b)
    } catch (e) {
      fail(e)
    } finally {
      b.disabled = false
    }
  }
}
export function ask(title, value = '', description = '') {
  return new Promise((resolve) => {
    const close = () => resolve(null)
    modal(
      title,
      '<p>' +
        esc(description) +
        '</p>' +
        (value === null
          ? ''
          : '<input style="width:100%" id="answer" aria-label="' +
            esc(title) +
            '" value="' +
            esc(value) +
            '">'),
      button('dismiss', 'Cancel') + button('ok', value === null ? 'Confirm' : 'Apply', null, 'primary'),
      () => {
        const result = value === null ? true : $('#answer').value.trim()
        dialog.removeEventListener('close', close)
        dialog.close()
        resolve(result)
      },
    )
    dialog.addEventListener('close', close, { once: true })
    if (value !== null) {
      $('#answer').select()
      $('#answer').onkeydown = (e) => {
        if (e.key === 'Enter') $('dialog [data-act="ok"]').click()
      }
    }
  })
}

export function fileSummary(item) {
  const size =
    item.size >= 1048576
      ? (item.size / 1048576).toFixed(1) + ' MB'
      : item.size >= 1024
        ? (item.size / 1024).toFixed(1) + ' KB'
        : item.size + ' bytes'
  return (
    '<div class="attachment">' +
    icon('file-text') +
    '<strong>' +
    esc(item.title) +
    '.' +
    esc(item.extension) +
    '</strong><small>' +
    esc(size) +
    '</small><p>Copy, save or share this file. Lumado keeps its contents private until you share it.</p></div>'
  )
}
