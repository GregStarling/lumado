import {
  $,
  root,
  icon,
  call,
  notice,
  button as b,
  glyph as g,
  select,
  modal,
  field,
  dialog,
  esc,
  check,
  fail,
  src,
  ask,
} from './common.mjs'
export async function aux(role) {
  root.className = role
  const data = await call('init')
  if (role === 'drop' || role === 'locate') {
    const drop = role === 'drop'
    root.innerHTML =
      '<header>' +
      icon(drop ? 'image-up' : 'scan') +
      '<strong>' +
      (drop ? 'Lumado' : 'Find Lumado') +
      '</strong><div class="grow"></div>' +
      g('close', 'Close', 'x') +
      '</header>' +
      (drop
        ? '<div class="target" role="status">Drop files here</div>'
        : '<p>Look for Lumado near the clock or in hidden icons.</p><span class="pointer"></span>')
    if (!drop) {
      const marker = $('.pointer')
      marker.style.left = data.offset + 'px'
      marker.classList.toggle('above', data.above)
    }
    $('button').onclick = () => call('close')
    window.onkeydown = (e) => {
      if (e.key === 'Escape') call('close')
    }
    if (drop) {
      let working = false
      window.ondragover = (e) => {
        e.preventDefault()
        if (!working) root.classList.add('over')
      }
      window.ondragleave = (e) => {
        if (!e.relatedTarget) root.classList.remove('over')
      }
      window.ondrop = async (e) => {
        e.preventDefault()
        root.classList.remove('over')
        if (working) return
        const target = $('.target')
        working = true
        target.textContent = 'Importing…'
        try {
          await window.lumado.drop(Array.from(e.dataTransfer.files))
        } catch (err) {
          target.textContent = err.message.split('Error: ').pop()
        } finally {
          working = false
        }
      }
    }
    return
  }
  if (role === 'pin' || role === 'preview') {
    root.innerHTML =
      '<img alt="Capture">' +
      (role === 'pin'
        ? g('close', 'Close pin', 'x', '')
        : '<div class="row between">' +
          ['edit', 'copy', 'save', 'pin', 'share', 'close']
            .map((a, i) => g(a, a, ['pencil', 'copy', 'download', 'pin', 'share-2', 'x'][i]))
            .join('') +
          '</div>')
    $('img').src = data.id ? src(data.id) : URL.createObjectURL(new Blob([data.data], { type: 'image/png' }))
    if (role === 'preview')
      $('img').ondragstart = (e) => {
        // Hand over a real PNG file, not the browser's own image drag.
        e.preventDefault()
        call('drag').catch(console.error)
      }
    root.onclick = (e) => {
      const a = e.target.closest('button')?.dataset.act || 'edit'
      if (a === 'close') call('close')
      else if (role === 'preview') call('preview', a)
    }
    window.onkeydown = (e) => {
      if (e.key === 'Escape') call('close')
    }
    return
  }
  root.innerHTML = '<canvas style="height:100vh;width:100vw;cursor:crosshair"></canvas>'
  const c = $('canvas'),
    ctx = c.getContext('2d'),
    img = new Image()
  img.src = URL.createObjectURL(new Blob([data.photo], { type: 'image/png' }))
  await img.decode()
  const w = innerWidth,
    h = innerHeight
  c.width = w
  c.height = h
  let start, box
  function render() {
    ctx.drawImage(img, 0, 0, w, h)
    ctx.fillStyle = '#05132c73'
    ctx.fillRect(0, 0, w, h)
    if (box) {
      const { x, y, width, height } = box
      ctx.save()
      ctx.beginPath()
      ctx.rect(x, y, width, height)
      ctx.clip()
      ctx.drawImage(img, 0, 0, w, h)
      ctx.restore()
      ctx.strokeStyle = 'white'
      ctx.lineWidth = 2
      ctx.strokeRect(x, y, width, height)
    }
    ctx.fillStyle = '#121d36'
    ctx.beginPath()
    ctx.roundRect(w / 2 - 205, 16, 410, 40, 10)
    ctx.fill()
    ctx.font = '15px Segoe UI, sans-serif'
    ctx.fillStyle = 'white'
    ctx.textAlign = 'center'
    ctx.fillText(
      box
        ? Math.round(((box.x + box.width) * data.pixelWidth) / w) -
            Math.round((box.x * data.pixelWidth) / w) +
            ' × ' +
            (Math.round(((box.y + box.height) * data.pixelHeight) / h) -
              Math.round((box.y * data.pixelHeight) / h)) +
            ' px  ·  Enter to capture  ·  Esc to cancel'
        : 'Drag a region, click for full screen, or press Esc',
      w / 2,
      42,
    )
  }
  const done = () =>
    call(
      'choose',
      box && box.width >= 2 && box.height >= 2
        ? { x: box.x / w, y: box.y / h, width: box.width / w, height: box.height / h }
        : { x: 0, y: 0, width: 1, height: 1 },
    )
  c.setAttribute('role', 'application')
  c.setAttribute(
    'aria-label',
    'Select an area. Arrows move, Shift resizes, Alt moves ten steps. Enter captures, Escape cancels.',
  )
  c.onpointerdown = (e) => {
    if (e.button !== 0) return
    start = { x: e.clientX, y: e.clientY }
    c.setPointerCapture(e.pointerId)
  }
  c.onpointermove = (e) => {
    if (!start) return
    const x = Math.min(w, Math.max(0, e.clientX)),
      y = Math.min(h, Math.max(0, e.clientY))
    box = {
      x: Math.min(start.x, x),
      y: Math.min(start.y, y),
      width: Math.abs(x - start.x),
      height: Math.abs(y - start.y),
    }
    render()
  }
  c.onpointerup = (e) => {
    if (!start) return
    c.onpointermove(e)
    start = null
    done()
  }
  window.oncontextmenu = (e) => {
    e.preventDefault()
    call('choose', null)
  }
  window.onkeydown = (e) => {
    if (e.key === 'Escape') call('choose', null)
    if (e.key === 'Enter') done()
    if (!e.key.startsWith('Arrow') || e.ctrlKey || e.metaKey) return
    e.preventDefault()
    box ??= { x: w / 4, y: h / 4, width: w / 2, height: h / 2 }
    const step = e.altKey ? 10 : 1
    box[e.shiftKey ? 'width' : 'x'] += ((e.key === 'ArrowRight') - (e.key === 'ArrowLeft')) * step
    box[e.shiftKey ? 'height' : 'y'] += ((e.key === 'ArrowDown') - (e.key === 'ArrowUp')) * step
    box.width = Math.min(e.shiftKey ? w - box.x : w, Math.max(3, box.width))
    box.height = Math.min(e.shiftKey ? h - box.y : h, Math.max(3, box.height))
    box.x = Math.min(w - box.width, Math.max(0, box.x))
    box.y = Math.min(h - box.height, Math.max(0, box.y))
    render()
  }
  render()
}
export async function progress(e, open, lock, home) {
  lock(true)
  await call('layout', 'control')
  root.className = 'aux'
  root.innerHTML =
    '<div class="row"><img id="strip" width="50" height="82" style="object-fit:contain" alt="Scrolling preview"><div class="stack"><strong id="state" role="status">Scroll down in overlapping steps</strong><span id="total">' +
    e.height +
    ' px</span></div></div><div class="row">' +
    b('cancel', 'Cancel') +
    b('keep', 'Keep last match') +
    b('finish', 'Finish', 'check', 'primary') +
    '</div>'
  await call('show')
  $('#strip').src = e.preview
  let ended = false,
    working = false,
    wasLost = false,
    pending = null
  const timer = setInterval(() => {
    if (!ended && !working) update('poll')
  }, 440)
  async function update(a) {
    if (ended) return
    if (working) {
      if (a !== 'poll') pending = a
      return
    }
    working = true
    if (a === 'finish') $('#state').textContent = 'Checking the last section…'
    try {
      const r = await call('scroll', a)
      if (a === 'cancel' || r?.id) {
        ended = true
        clearInterval(timer)
        lock(false)
        root.removeEventListener('click', handler)
        if (r?.id) await open(r.id)
        else await home()
        return
      }
      if (r.preview) $('#strip').src = r.preview
      $('#total').textContent = r.count + ' joined · ' + r.height + ' px'
      $('#state').textContent = {
        joined: 'Section joined',
        still: wasLost ? 'Back in place' : 'Scroll down slowly',
        lost: 'No clear overlap. Scroll back up.',
        moving: 'Still moving. Try Finish again.',
        full: 'Limit reached. Keep the last match.',
      }[r.state]
      wasLost = r.state === 'lost'
    } catch (err) {
      $('#state').textContent = 'Capture interrupted. Keep the last match.'
      clearInterval(timer)
    } finally {
      working = false
      if (pending) {
        const next = pending
        pending = null
        update(next)
      }
    }
  }
  const handler = (e) => {
    const btn = e.target.closest('button')
    if (btn) update(btn.dataset.act)
  }
  root.addEventListener('click', handler)
}
const media = (action, p = {}) => call('media', { action, ...p })
const gifControls = () =>
  '<div class="row">' +
  field('Frame rate', select('fps', { 10: '10 fps', 15: '15 fps', 20: '20 fps' }, 15)) +
  field('Max width', select('size', { 800: '800 px', 1280: '1280 px', 0: 'Original' }, 800)) +
  '</div>'
const formats = () => ({ fps: +$('#fps').value, size: +$('#size').value })
// Scope cancellation to this particular dialog. A close event from a previous
// modal must never stop a newly started conversion.
async function convertInDialog(action, params) {
  const job = crypto.randomUUID()
  const panel = $('dialog .error')
  const active = () => dialog.open && panel.isConnected
  const cancel = () => {
    if (!active()) media('cancel', { job }).catch(fail)
  }
  const buttons = [...dialog.querySelectorAll('button:not([data-act="dismiss"])')].filter((b) => !b.disabled)
  buttons.forEach((b) => (b.disabled = true))
  dialog.addEventListener('close', cancel)
  try {
    const result = await media(action, { ...params, job })
    if (active()) return result
  } catch (e) {
    if (active()) throw e
  } finally {
    dialog.removeEventListener('close', cancel)
    buttons.forEach((b) => (b.disabled = false))
  }
}
export async function movie(action, id, open) {
  if (action === 'recover') {
    const jobs = await media('recover')
    modal(
      'Recover recordings',
      jobs.length
        ? jobs
            .map(
              (j) =>
                '<h3>' +
                new Date(j.time).toLocaleString() +
                '</h3><div class="choices">' +
                b('finish:' + j.id, 'Recover') +
                b('folder:' + j.id, 'Open folder') +
                b('discard:' + j.id, 'Discard', 'trash-2', 'danger') +
                '</div><hr>',
            )
            .join('')
        : 'No unfinished recordings.',
      '',
      async (name) => {
        const [op, key] = name.split(':')
        if (op === 'discard' && !window.confirm('Permanently discard these recording parts?')) return
        const out = op === 'finish' ? await convertInDialog(op, { id: key }) : await media(op, { id: key })
        if (op === 'finish' && out) {
          dialog.close()
          await open(out.id)
          if (out.warnings.length) notice('Partial recovery. Original parts retained.')
        }
        if (op === 'discard') {
          const remaining = await media('recover')
          const reminder = root.querySelector('[data-act="recover"]')
          if (reminder) {
            if (!remaining.length) reminder.remove()
            else reminder.innerHTML = icon('history') + 'Recover recordings (' + remaining.length + ')'
          }
          await movie('recover', null, open)
        }
      },
    )
    return
  }
  const trim = action === 'trim',
    caps = action === 'captions'
  modal(
    trim ? 'Trim video' : caps ? 'Captions' : 'Save a GIF',
    '<video controls src="' +
      src(id) +
      '"></video><div class="stack">' +
      (trim
        ? ['start', 'end']
            .map(
              (a) =>
                '<label>' +
                a +
                ' · <span id="' +
                a +
                'time"></span> seconds<input style="width:100%" type="range" id="' +
                a +
                '" min="0" step=".01"></label>',
            )
            .join('')
        : caps
          ? '<p>Use seconds and text, one line at a time. Check the timing before saving.</p><textarea rows="6" placeholder="0.25 2.80 Open the library." id="lines"></textarea><div class="choices">' +
            b('transcribe', 'Transcribe on this PC') +
            b('selectSrt', 'Open SRT') +
            b('srt', 'Save SRT') +
            '</div>'
          : '<p>Up to 60 seconds. Trim a longer video first.</p>' + gifControls()) +
      '</div>',
    b('dismiss', 'Cancel') + b('save', 'Save new copy', 'download', 'primary'),
    async (a) => {
      const lines = $('#lines')?.value
      if (a === 'srt')
        return call('save', { data: new TextEncoder().encode(await media('srt', { lines })), type: 'srt' })
      if (a === 'selectSrt' || a === 'transcribe') {
        try {
          const field = $('#lines')
          const text = await convertInDialog(a, { id })
          if (!field.isConnected || !dialog.open) return
          if (text) $('#lines').value = text
          else if (a === 'transcribe') notice('No speech recognized. Try manual lines or import SRT.')
        } catch (e) {
          notice(
            a === 'transcribe'
              ? 'Windows speech recognition is unavailable. Use manual timing or import SRT.'
              : e.message,
          )
        }
        return
      }
      $('dialog .error').textContent = 'Making a separate copy…'
      const next = await convertInDialog(action, {
        id,
        ...(trim ? { start: +$('#start').value, end: +$('#end').value } : caps ? { lines } : formats()),
      })
      if (!next) return
      dialog.close()
      await open(next)
    },
  )
  const v = $('dialog video')
  if (trim)
    v.onloadedmetadata = () => {
      for (const a of ['start', 'end']) {
        const range = $('#' + a)
        range.max = v.duration
        range.value = a === 'start' ? 0 : v.duration
        const label = $('#' + a + 'time')
        label.textContent = range.value
        range.oninput = () => {
          v.currentTime = +range.value
          label.textContent = range.value
        }
      }
    }
  dialog.addEventListener('close', () => v.pause(), { once: true })
}
export async function record(gif, open, lock, home, event, draft = {}) {
  if (!event) {
    const displays = await call('record', { action: 'displays' })
    const pending = await media('recover')
    const switchNames = {
      countdown: '3-second countdown',
      cursor: 'Show cursor',
      rings: 'Click rings',
      camera: 'Camera bubble',
      ...(gif
        ? {}
        : {
            system: 'System sound',
            mic: 'Microphone',
            halo: 'Cursor halo',
            zoom: 'Zoom on clicks',
            captions: 'Review captions after recording',
          }),
    }
    modal(
      gif ? 'Record a GIF' : 'Record your screen',
      '<div class="stack">' +
        (pending.length ? b('recover', 'Recover recordings (' + pending.length + ')', 'history') : '') +
        field(
          'Format',
          select('format', { video: 'Video', gif: 'Animated GIF' }, gif ? 'gif' : 'video', 'Format'),
        ) +
        field(
          'Display',
          select(
            'display',
            Object.fromEntries(displays.map((d) => [d.id, d.name + ' · ' + d.width + ' × ' + d.height])),
            draft.display ?? displays[0]?.id,
          ),
        ) +
        (gif ? gifControls() + '<small>Silent, up to 60 seconds of active recording.</small>' : '') +
        Object.entries(switchNames)
          .map(([id, title]) => check(id, title, draft[id] ?? ['cursor', 'countdown', 'rings'].includes(id)))
          .join('') +
        '<small>Only the selected area is recorded. Keep notifications and private content outside it. Camera and microphone access are optional.</small></div>',
      b('area', 'Select area', 'scan') + b('display', 'Record display', 'video', 'primary'),
      async (a) => {
        if (a === 'recover') return movie('recover', null, open)
        const options = { display: $('#display').value, gif, ...(gif ? formats() : {}) }
        for (const id of Object.keys(switchNames)) options[id] = $('#' + id).checked
        dialog.close()
        await call('record', { action: a, options })
      },
    )
    if (gif && draft.size !== undefined) {
      $('#size').value = String(draft.size)
      $('#fps').value = String(draft.fps)
    }
    if (!gif) {
      const enable = () => {
        const captions = $('#captions')
        captions.disabled = !$('#system').checked && !$('#mic').checked
        if (captions.disabled) captions.checked = false
      }
      $('#system').onchange = $('#mic').onchange = enable
      enable()
    }
    $('#format').onchange = async (e) => {
      const next = { ...draft, display: $('#display').value, ...(gif ? formats() : {}) }
      for (const id of Object.keys(switchNames)) next[id] = $('#' + id).checked
      await record(e.target.value === 'gif', open, lock, home, undefined, next)
    }
    return
  }
  const { region: r, options: o } = event
  lock(true)
  await call('layout', 'control')
  root.className = 'aux'
  root.innerHTML =
    '<strong id="clock" role="status">Setting up…</strong><video id="cam" playsinline autoplay muted hidden></video><div class="row">' +
    b('pause', 'Pause', 'pause') +
    b('stop', 'Stop', 'square', 'primary') +
    b('cancel', 'Cancel') +
    '</div>'
  await call('show')
  const clock = $('#clock'),
    cam = $('#cam'),
    pauseBtn = $('[data-act="pause"]')
  let cancelWait,
    take,
    started,
    elapsed = 0,
    part = 0,
    playing = false,
    streams = [],
    writers = [],
    saved = Promise.resolve(),
    context,
    tick,
    renderTask,
    previousDown = false,
    click,
    stopping = false,
    error,
    changed = false,
    stopRequested = false,
    preparing = false,
    canceledExport = false
  const scale = Math.min(1, 3840 / Math.max(r.width, r.height)),
    w = Math.floor((r.width * scale) / 2) * 2,
    h = Math.floor((r.height * scale) / 2) * 2
  function layer(rows = 1) {
    const c = document.createElement('canvas')
    c.width = w
    c.height = h * rows
    return c
  }
  const original = layer(),
    effect = !gif && (o.zoom || o.halo) ? layer(2) : null
  // Keep both views on one clock. A single encoder writes the clean frame
  // above the presentation frame. Recovery splits them at the same boundary.
  const fps = gif ? o.fps : effect && navigator.hardwareConcurrency <= 4 && w * h >= 1280 * 720 ? 12 : 30
  const takeStream = (s) => {
    if (stopping) {
      for (const track of s.getTracks()) track.stop()
      throw Error('Setup canceled')
    }
    streams.push(s)
    return s
  }
  async function frame() {
    const { bytes, mouse } = await call('record', { action: 'frame' })
    const image = await createImageBitmap(new Blob([bytes], { type: 'image/jpeg' }))
    const ctx = original.getContext('2d')
    ctx.drawImage(image, 0, 0, w, h)
    image.close()
    const now = performance.now(),
      x = mouse?.x * scale,
      y = mouse?.y * scale
    if (mouse?.down && !previousDown) click = { x, y, time: now }
    previousDown = mouse?.down
    const age = click ? (now - click.time) / 900 : 2
    if (o.rings && age < 0.65) {
      ctx.beginPath()
      ctx.arc(click.x, click.y, 12 + age * 52, 0, Math.PI * 2)
      ctx.strokeStyle = 'rgba(250,64,70,' + (1 - age) + ')'
      ctx.lineWidth = 5
      ctx.stroke()
    }
    if (o.camera && cam.readyState >= 2) {
      const d = Math.round(Math.min(w, h) * 0.23),
        m = Math.min(cam.videoWidth, cam.videoHeight)
      ctx.save()
      ctx.beginPath()
      ctx.arc(w - d * 0.65, h - d * 0.65, d / 2, 0, Math.PI * 2)
      ctx.clip()
      ctx.drawImage(
        cam,
        (cam.videoWidth - m) / 2,
        (cam.videoHeight - m) / 2,
        m,
        m,
        w - d * 1.15,
        h - d * 1.15,
        d,
        d,
      )
      ctx.restore()
    }
    if (effect) {
      const e = effect.getContext('2d')
      e.drawImage(original, 0, 0)
      e.save()
      e.beginPath()
      e.rect(0, h, w, h)
      e.clip()
      e.translate(0, h)
      if (o.zoom && age < 1) {
        const z = 1 + 0.44 * Math.sin(age * Math.PI)
        e.translate(click.x * (1 - z), click.y * (1 - z))
        e.scale(z, z)
      }
      e.drawImage(original, 0, 0)
      if (o.halo && mouse) {
        e.fillStyle = '#ffe92085'
        e.beginPath()
        e.arc(x, y, 27, 0, Math.PI * 2)
        e.fill()
      }
      e.restore()
    }
  }
  function setPaused(paused) {
    const title = paused ? 'Resume' : 'Pause'
    pauseBtn.innerHTML = icon(paused ? 'play' : 'pause') + title
    pauseBtn.title = title
    pauseBtn.setAttribute('aria-label', title)
  }
  function trackFailure() {
    if (playing) failTake(Error('An input disconnected.'))
  }
  async function startPart() {
    preparing = true
    root.querySelector('[data-act="cancel"]').disabled = false
    await call('recorderStatus', 'starting')
    if (stopping) return
    const audio = []
    if (o.camera) {
      const stream = takeStream(await navigator.mediaDevices.getUserMedia({ video: true }))
      cam.hidden = false
      cam.srcObject = stream
      await cam.play()
      if (stopping) return
    }
    if (o.system) {
      const s = takeStream(await navigator.mediaDevices.getDisplayMedia({ video: true, audio: true }))
      if (!s.getAudioTracks().length) throw Error('System sound is unavailable.')
      // GDI already captures the selected area. Only keep the loopback track.
      for (const video of s.getVideoTracks()) {
        s.removeTrack(video)
        video.stop()
      }
      audio.push(s)
    }
    if (o.mic) audio.push(takeStream(await navigator.mediaDevices.getUserMedia({ audio: true })))
    let mix
    if (audio.length) {
      context = new AudioContext({ sampleRate: 48000 })
      await context.resume()
      if (stopping) return
      mix = context.createMediaStreamDestination()
      for (const s of audio) context.createMediaStreamSource(s).connect(mix)
    }
    await frame()
    if (stopping) return
    for (const s of streams) for (const t of s.getTracks()) t.onended = trackFailure
    const index = part
    const stream = takeStream((effect || original).captureStream(fps))
    if (mix) stream.addTrack(mix.stream.getAudioTracks()[0])
    const writer = new MediaRecorder(stream, {
      mimeType: 'video/webm;codecs=vp8' + (mix ? ',opus' : ''),
      videoBitsPerSecond: effect ? 20000000 : 10000000,
    })
    writer.ondataavailable = (e) => {
      if (e.data.size)
        saved = saved
          .then(async () =>
            media('chunk', {
              id: take,
              part: index,
              bytes: await e.data.arrayBuffer(),
            }),
          )
          .catch((e) => {
            error = e
          })
    }
    writer.onerror = () => failTake(Error('Recording failed.'))
    writer.start(1000)
    part++
    writers.push(writer)
    started = performance.now()
    preparing = false
    playing = true
    setPaused(false)
    async function next() {
      if (!playing) return
      const t = performance.now(),
        seconds = (elapsed + t - started) / 1000
      if (error) return failTake(error)
      if (gif && seconds >= 60) return finish(false)
      clock.textContent =
        '● ' + Math.floor(seconds / 60) + ':' + String(Math.floor(seconds) % 60).padStart(2, '0')
      try {
        renderTask = frame()
        await renderTask
      } catch (e) {
        return failTake(e)
      }
      if (playing) tick = setTimeout(next, Math.max(0, 1000 / fps - (performance.now() - t)))
    }
    next()
    await call('recorderStatus', 'recording')
  }
  async function endPart() {
    if (playing) elapsed += performance.now() - started
    playing = false
    clearTimeout(tick)
    await renderTask?.catch(() => {})
    await Promise.all(
      writers.splice(0).map(
        (w) =>
          new Promise((resolve) => {
            if (w.state === 'inactive') return resolve()
            w.onstop = resolve
            w.stop()
          }),
      ),
    )
    for (const s of streams.splice(0)) for (const t of s.getTracks()) t.stop()
    if (context) {
      await context.close()
      context = null
    }
    cam.srcObject = null
    cam.hidden = true
    await saved
  }
  function disable(v) {
    root.querySelectorAll('button').forEach((el) => (el.disabled = v))
  }
  async function finish(cancel, reason, keep = false) {
    if (stopping) return
    stopping = true
    disable(true)
    root.removeEventListener('click', handler)
    root.removeEventListener('recorder-command', fromTray)
    clock.textContent = 'Finishing…'
    if (take) await call('recorderStatus', 'finishing')
    let output
    try {
      await endPart()
      if (error) throw error
      if (reason) {
        // Device setup failed before the first writer existed. Never remove a
        // started part, even if an input failed immediately or during resume.
        if (take && part === 0) await media('discard', { id: take })
        throw reason
      }
      if (take && !keep) {
        if (cancel) await media('discard', { id: take })
        else {
          const button = root.querySelector('[data-act="cancel"]')
          button.textContent = 'Cancel export'
          button.title = 'Cancel export and keep recording parts'
          button.setAttribute('aria-label', 'Cancel export')
          button.disabled = false
          button.onclick = () => {
            canceledExport = true
            button.disabled = true
            media('cancel', { job: take }).catch(fail)
          }
          output = await media('finish', { id: take, job: take })
        }
      }
    } catch (e) {
      reason = e
    } finally {
      await call('record', { action: 'end' })
      lock(false)
    }
    if (output?.id) {
      await open(output.id)
      if (output.warnings.length) notice('Partial recovery. Original parts retained.')
      if (o.captions) await movie('captions', output.id, open)
    } else {
      // Use the existing router. Reloading the renderer can strand the controls
      // during a cancelled capture or an input error.
      await home()
      if (keep || canceledExport) notice('Recording parts kept. Choose Recover recordings to finish later.')
      else if (reason) {
        const help =
          part === 0
            ? 'Check device access or turn off the unavailable input and try again.'
            : 'Open More → Recover recordings to check for saved parts.'
        modal(
          part === 0 ? 'Couldn’t start recording' : 'Recording interrupted',
          '<p>' + esc(reason.message || String(reason)) + '</p><p>' + help + '</p>',
          (o.camera ? b('camera', 'Camera settings', 'camera') : '') +
            (o.mic ? b('mic', 'Microphone settings', 'mic') : '') +
            b('dismiss', 'Back to Quick Capture', 'check', 'primary'),
          (action) => call('open', action),
        )
      }
    }
  }
  function failTake(e) {
    if (stopping) return
    for (const s of streams) for (const t of s.getTracks()) t.stop()
    finish(false, e)
  }
  const fromTray = (event) => handle(event.detail)
  const handler = (e) => handle(e.target.closest('button')?.dataset.act)
  async function handle(a) {
    if (a === 'stop' && changed && !stopping) {
      stopRequested = true
      return
    }
    if (a === 'cancel' && preparing) {
      // A pending OS device request may resolve after we leave this view.
      // takeStream immediately releases any late stream. Keep earlier parts.
      return finish(true, undefined, part > 0)
    }
    if (a === 'cancel' && cancelWait) {
      cancelWait()
      return
    }
    if (!a || changed || stopping) return
    changed = true
    disable(true)
    try {
      if (a === 'pause') {
        if (playing) {
          await endPart()
          setPaused(true)
          clock.textContent = 'Paused'
          await call('recorderStatus', 'paused')
        } else await startPart()
      } else if (a === 'stop' || (a === 'cancel' && window.confirm('Discard this recording?')))
        await finish(a === 'cancel')
    } catch (e) {
      failTake(e)
    } finally {
      changed = false
      if (!stopping && stopRequested) await finish(false)
      else if (!stopping) disable(false)
    }
  }
  root.addEventListener('recorder-command', fromTray)
  root.addEventListener('click', handler)
  disable(true)
  try {
    if (o.countdown) {
      // Don't acquire devices or create a recovery folder until the user can
      // see the countdown and has had a chance to cancel.
      const escape = (e) => {
        if (e.key === 'Escape') cancelWait?.()
      }
      window.addEventListener('keydown', escape)
      const completed = new Promise((resolve) => {
        let left = 3
        clock.textContent = 'Starting in ' + left
        const timer = setInterval(() => {
          if (--left) clock.textContent = 'Starting in ' + left
          else {
            clearInterval(timer)
            resolve(true)
          }
        }, 1000)
        cancelWait = () => {
          clearInterval(timer)
          resolve(false)
        }
      })
      root.querySelector('[data-act="cancel"]').disabled = false
      await call('recorderStatus', 'countdown')
      const proceed = await completed
      cancelWait = null
      window.removeEventListener('keydown', escape)
      disable(true)
      if (!proceed) return finish(true)
      clock.textContent = 'Setting up…'
    }
    take = await media('start', { options: { ...o, paired: Boolean(effect) } })
    await startPart()
    if (!stopping) disable(false)
  } catch (e) {
    failTake(e)
  }
}
