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
        ? Math.round(box.width * data.scale) +
            ' × ' +
            Math.round(box.height * data.scale) +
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
    if (!e.key.startsWith('Arrow')) return
    box ??= { x: w / 4, y: h / 4, width: w / 2, height: h / 2 }
    const step = e.altKey ? 10 : 1
    box[e.shiftKey ? 'width' : 'x'] += ((e.key === 'ArrowRight') - (e.key === 'ArrowLeft')) * step
    box[e.shiftKey ? 'height' : 'y'] += ((e.key === 'ArrowDown') - (e.key === 'ArrowUp')) * step
    box.width = Math.min(w, Math.max(3, box.width))
    box.height = Math.min(h, Math.max(3, box.height))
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
    '<strong id="state">Scroll down in overlapping steps</strong><span id="total">' +
    e.height +
    ' px</span><div class="row">' +
    b('cancel', 'Cancel') +
    b('keep', 'Keep last match') +
    b('finish', 'Finish', 'check', 'primary') +
    '</div>'
  await call('show')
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
  field('Max width', select('size', { 800: '800 px', 1280: '1280 px', 0: 'Original' }, 1280)) +
  '</div>'
const formats = () => ({ fps: +$('#fps').value, size: +$('#size').value })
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
        const out = await media(op, { id: key })
        if (op === 'finish') {
          dialog.close()
          await open(out.id)
          if (out.warnings.length) notice('Partial recovery. Original parts retained.')
        }
        if (op === 'discard') await movie('recover', null, open)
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
          const text = await media(a, { id })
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
      const next = await media(action, {
        id,
        ...(trim ? { start: +$('#start').value, end: +$('#end').value } : caps ? { lines } : formats()),
      })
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
export async function record(gif, open, lock, home, event) {
  if (!event) {
    const displays = await call('record', { action: 'displays' })
    const switchNames = {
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
        field(
          'Display',
          select(
            'display',
            Object.fromEntries(displays.map((d) => [d.id, d.name + ' · ' + d.width + ' × ' + d.height])),
            displays[0]?.id,
          ),
        ) +
        (gif ? gifControls() + '<small>Silent, up to 60 seconds of active recording.</small>' : '') +
        Object.entries(switchNames)
          .map(([id, title]) => check(id, title, id === 'cursor'))
          .join('') +
        '<small>Only the selected area is recorded. Keep notifications and private content outside it. Camera and microphone access are optional.</small></div>',
      b('area', 'Select area', 'scan') + b('display', 'Record display', 'video', 'primary'),
      async (a) => {
        const options = { display: $('#display').value, gif, ...(gif ? formats() : {}) }
        for (const id of Object.keys(switchNames)) options[id] = $('#' + id).checked
        dialog.close()
        await call('record', { action: a, options })
      },
    )
    return
  }
  const { region: r, options: o } = event
  lock(true)
  await call('layout', 'control')
  root.className = 'aux'
  root.innerHTML =
    '<strong id="clock">Setting up…</strong><video id="cam" playsinline autoplay muted hidden></video><div class="row">' +
    b('pause', 'Pause', 'pause') +
    b('stop', 'Stop', 'square', 'primary') +
    b('cancel', 'Cancel') +
    '</div>'
  await call('show')
  const clock = $('#clock'),
    cam = $('#cam'),
    pauseBtn = $('[data-act="pause"]')
  let take,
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
    changed = false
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
  function trackFailure() {
    if (playing) failTake(Error('An input disconnected.'))
  }
  async function startPart() {
    const audio = []
    if (o.camera) {
      const stream = takeStream(await navigator.mediaDevices.getUserMedia({ video: true }))
      cam.hidden = false
      cam.srcObject = stream
      await cam.play()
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
      mix = context.createMediaStreamDestination()
      for (const s of audio) context.createMediaStreamSource(s).connect(mix)
    }
    await frame()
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
    playing = true
    pauseBtn.textContent = 'Pause'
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
  }
  async function endPart() {
    if (playing) elapsed += performance.now() - started
    playing = false
    clearTimeout(tick)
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
  async function finish(cancel, reason) {
    if (stopping) return
    stopping = true
    disable(true)
    root.removeEventListener('click', handler)
    clock.textContent = 'Finishing…'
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
      if (take) output = await media(cancel ? 'discard' : 'finish', { id: take })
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
      if (reason) {
        const help =
          part === 0
            ? 'Check device access or turn off the unavailable input and try again.'
            : 'Open More → Recover recordings to check for saved parts.'
        modal(
          part === 0 ? 'Couldn’t start recording' : 'Recording interrupted',
          '<p>' + esc(reason.message || String(reason)) + '</p><p>' + help + '</p>',
          b('dismiss', 'Back to Quick Capture', 'check', 'primary'),
        )
      }
    }
  }
  function failTake(e) {
    if (stopping) return
    for (const s of streams) for (const t of s.getTracks()) t.stop()
    finish(false, e)
  }
  async function handler(e) {
    const a = e.target.closest('button')?.dataset.act
    if (!a || changed) return
    changed = true
    disable(true)
    try {
      if (a === 'pause') {
        if (playing) {
          await endPart()
          pauseBtn.textContent = 'Resume'
          clock.textContent = 'Paused'
        } else await startPart()
      } else if (a === 'stop' || (a === 'cancel' && window.confirm('Discard this recording?')))
        await finish(a === 'cancel')
    } catch (e) {
      failTake(e)
    } finally {
      changed = false
      if (!stopping) disable(false)
    }
  }
  root.addEventListener('click', handler)
  disable(true)
  try {
    take = await media('start', { options: { ...o, paired: Boolean(effect) } })
    await startPart()
    disable(false)
  } catch (e) {
    failTake(e)
  }
}
