import {
  $,
  button as b,
  glyph as g,
  check,
  call,
  notice,
  esc,
  field,
  input,
  modal,
  fileSummary,
  dialog,
  src,
  select,
} from './common.mjs'
const run = (action, p = {}) => call('sharing', { action, ...p })
const list = () => run('list')
const title = (c) =>
  c.mode === 'local'
    ? 'Local only'
    : (c.bucket ? c.bucket + ' · ' : '') +
      c.endpoint +
      ' · ' +
      (c.visibility === 'private' ? 'Only me' : 'Public')
export async function destinations() {
  const { settings: s, saved } = await list()
  const text = (label, key, placeholder = '', secret = false) =>
    field(
      label,
      '<input autocomplete="off" placeholder="' +
        esc(placeholder) +
        '" type="' +
        (secret ? 'password' : 'text') +
        '" id="' +
        key +
        '" value="' +
        esc(s[key] || '') +
        '">',
    )
  modal(
    'Sharing destinations',
    '<p>' +
      esc(title(s)) +
      '</p><p>Switching to Local only pauses pending transfers. Forgetting a connection removes its saved credentials.</p>' +
      saved
        .map(
          (c) =>
            '<div class="row"><small class="grow" style="overflow-wrap:anywhere">' +
            esc(c.name) +
            '</small>' +
            b('restore:' + c.id, 'Use') +
            b('forget:' + c.id, 'Forget') +
            '</div>',
        )
        .join('') +
      '<hr><div class="stack">' +
      field(
        'Destination',
        select(
          'destination',
          { local: 'Local only', server: 'Lumado server', s3: 'S3-compatible storage' },
          s.mode,
        ),
      ) +
      '<div class="stack" id="remote">' +
      text('HTTPS server, invitation or S3 endpoint', 'endpoint', 'https://…') +
      '<div id="team" class="stack">' +
      field(
        'Access for new links',
        select('visibility', { private: 'Only me', public: 'Public' }, s.visibility),
      ) +
      text('Personal token', 'secret', 'Leave empty to reuse saved token', true) +
      '<details><summary>Join or sign in instead</summary><p>Check the host before entering credentials. The app saves a device token. Your password is used during setup only.</p>' +
      text('Email', 'email') +
      text('Display name for an invitation', 'name') +
      text('Password', 'password', '', true) +
      '</details></div>' +
      '<div id="storage" class="stack"><strong>Anyone with a file link can access it.</strong>' +
      text('Signing region', 'region') +
      text('Bucket', 'bucket') +
      text('Prefix', 'prefix') +
      text('Public base URL, before prefix', 'publicBase') +
      text('Access key', 'accessKey') +
      text('Secret key', 'keySecret', 'Leave empty to reuse saved key', true) +
      check('acl', 'Send public-read ACL', s.acl) +
      '</div></div></div>',
    b('dismiss', 'Cancel') + b('set', 'Save destination', null, 'primary'),
    async (act) => {
      const [op, id] = act.split(':')
      if (id) {
        await run(op, { id })
        return destinations()
      }
      const mode = $('#destination').value
      const form = { mode }
      if (mode !== 'local') {
        form.endpoint = $('#endpoint').value.trim()
        const names =
          mode === 's3'
            ? ['region', 'bucket', 'prefix', 'accessKey', 'publicBase']
            : ['visibility', 'email', 'name', 'password']
        for (const name of names) form[name] = $('#' + name).value
        form.secret = $(mode === 's3' ? '#keySecret' : '#secret').value
        form.acl = $('#acl').checked
        if (
          form.email &&
          !confirm('Connect to ' + new URL(form.endpoint).origin + ' with these credentials?')
        )
          return
      }
      await run('set', form)
      dialog.close()
      notice('Destination saved')
    },
  )
  $('#destination').onchange = () => {
    const mode = $('#destination').value
    $('#remote').hidden = mode === 'local'
    $('#team').hidden = mode !== 'server'
    $('#storage').hidden = mode !== 's3'
  }
  $('#destination').onchange()
}
export async function uploads(refresh = false) {
  const { jobs, settings } = await list()
  if (refresh && (!dialog.open || !$('#jobs'))) return
  modal(
    'Uploads',
    '<div id="jobs"><p>' +
      esc(title(settings)) +
      '</p><small>Cancel removes a pending local copy. Forget leaves a published link online.</small><hr>' +
      (jobs
        .map(
          (j) =>
            '<div><b>' +
            esc(j.title) +
            '</b><p>' +
            esc(!j.url && j.destination !== settings.id ? 'Paused · restore the destination' : j.status) +
            (j.progress && !j.url ? ' · ' + j.progress + '%' : '') +
            '</p><div class="row">' +
            (j.url ? b('copy:' + j.id, 'Copy link', 'link') : b('retry:' + j.id, 'Retry')) +
            b('cancel:' + j.id, j.url ? 'Forget' : 'Cancel') +
            '</div></div><hr>',
        )
        .join('') || '<p>Nothing shared yet.</p>') +
      '</div>',
    b('settings', 'Destinations') + b('dismiss', 'Done'),
    async (act) => {
      const [a, id] = act.split(':')
      if (a === 'settings') return destinations()
      if (a === 'copy') {
        await call('text', jobs.find((j) => j.id === id).url)
        dialog.close()
        return notice('Link copied')
      }
      await run(a, { id })
      return uploads(true)
    },
  )
}
export async function share({ item, data, combined, act }) {
  const { settings: s, jobs } = await list()
  const previous =
    !combined && s.mode === 'server'
      ? jobs.find((j) => j.url && j.item && j.group === item.group && j.destination === s.id)
      : null
  const url = data ? URL.createObjectURL(new Blob([data], { type: 'image/png' })) : src(item.id)
  modal(
    'Share ' + (combined ? 'comparison' : 'v' + item.version),
    (item.type === 'mp4'
      ? '<video controls src="' + url + '"></video>'
      : item.type === 'file'
        ? fileSummary(item)
        : '<img alt="Outgoing file" src="' + url + '">') +
      '<p>' +
      (combined
        ? 'Both versions will be included. Review each for private details.'
        : data
          ? 'Only this flattened image will be sent.'
          : 'The entire file, including any metadata, will be sent.') +
      '</p><div class="row">' +
      b('copy', 'Copy', 'copy') +
      b('save', 'Save as', 'download') +
      b('system', 'Share via Windows', 'share-2') +
      '</div><hr><h3>' +
      esc(title(s)) +
      '</h3>' +
      (previous
        ? '<p>Updating a link keeps its existing access rules.</p>' + b('link', 'Copy existing link', 'link')
        : ''),
    b('settings', 'Destinations') +
      (previous ? b('update', 'Update link') : '') +
      (s.mode === 'local' ? '' : b('new', 'Create link', 'share-2', 'primary')),
    async (name) => {
      if (name === 'settings') return destinations()
      if (name === 'link') {
        await call('text', previous.url)
        dialog.close()
        return notice('Link copied')
      }
      if (name === 'system') {
        if (data && navigator.share && navigator.canShare) {
          const files = [new File([data], 'Lumado.png', { type: 'image/png' })]
          if (navigator.canShare({ files })) {
            await navigator.share({ files })
            dialog.close()
            return
          }
        }
        if (
          await call('save', {
            type: item.type,
            name: item.title,
            reveal: true,
            ...(data ? { data } : { id: item.id }),
          })
        ) {
          dialog.close()
          notice('Choose Share for the saved file in Explorer.')
        }
        return
      }
      if (name === 'copy' || name === 'save') {
        dialog.close()
        return act(name)
      }
      if (
        !confirm(
          (name === 'update'
            ? 'Replace the shared version at ' + previous.url
            : 'Create a ' + s.visibility + ' link using ' + s.endpoint) + '?',
        )
      )
        return
      await run('enqueue', {
        id: item.id,
        data,
        destination: s.id,
        combined,
        previous: name === 'update' ? previous.id : null,
      })
      return uploads()
    },
  )
  dialog.addEventListener(
    'close',
    () => {
      if (data) URL.revokeObjectURL(url)
    },
    { once: true },
  )
}
