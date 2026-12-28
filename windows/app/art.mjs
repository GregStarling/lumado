export const tools = {
  select: 'v',
  arrow: 'a',
  line: 'l',
  rectangle: 'r',
  ellipse: 'e',
  pen: 'p',
  highlight: 'h',
  spotlight: 'f',
  text: 't',
  step: 's',
  redact: 'x',
  blur: 'b',
  pixelate: 'i',
  crop: 'c',
}
export function canvas(w, h) {
  let c = document.createElement('canvas')
  c.width = w
  c.height = h
  return c
}
export const rect = (m) => ({
  x: Math.min(m.x, m.x + m.w),
  y: Math.min(m.y, m.y + m.h),
  w: Math.abs(m.w),
  h: Math.abs(m.h),
})
export const cropOf = (src, marks) =>
  rect(marks.findLast((m) => m.tool === 'crop') || { x: 0, y: 0, w: src.width, h: src.height })
export function measure(m) {
  if (m.tool === 'pen') {
    let x = Math.min(...m.points.map((p) => p.x)),
      y = Math.min(...m.points.map((p) => p.y))
    return {
      x,
      y,
      w: Math.max(...m.points.map((p) => p.x)) - x,
      h: Math.max(...m.points.map((p) => p.y)) - y,
    }
  }
  return rect(m)
}
export function hit(m, x, y, margin = 5) {
  const b = measure(m)
  return x >= b.x - margin && x <= b.x + b.w + margin && y >= b.y - margin && y <= b.y + b.h + margin
}
export function moved(m, dx, dy, resize = false) {
  const a = { ...m }
  if (!resize) {
    a.x += dx
    a.y += dy
    if (a.points) a.points = a.points.map((p) => ({ x: p.x + dx, y: p.y + dy }))
    return a
  }
  const b = measure(m),
    sx = Math.max(3, b.w + dx) / Math.max(1, b.w),
    sy = Math.max(3, b.h - dy) / Math.max(1, b.h)
  const transform = (p) => ({ x: b.x + (p.x - b.x) * sx, y: b.y + b.h + (p.y - b.y - b.h) * sy })
  Object.assign(a, transform(a))
  a.w *= sx
  a.h *= sy
  if (a.points) a.points = a.points.map(transform)
  return a
}
function draw(c, m) {
  let { x, y, w, h } = rect(m),
    { tool: t, color, width } = m
  c.save()
  c.lineWidth = width
  c.lineCap = 'round'
  c.lineJoin = 'round'
  c.fillStyle = c.strokeStyle = color
  c.beginPath()
  if (t === 'rectangle' || t === 'spotlight') c.strokeRect(x, y, w, h)
  if (t === 'ellipse') {
    c.ellipse(x + w / 2, y + h / 2, w / 2, h / 2, 0, 0, 2 * Math.PI)
    c.stroke()
  }
  if (t === 'highlight') {
    c.globalAlpha = 0.36
    c.fillRect(x, y, w, h)
  }
  if (t === 'redact') {
    c.fillStyle = 'black'
    c.fillRect(
      Math.floor(x),
      Math.floor(y),
      Math.ceil(x + w) - Math.floor(x),
      Math.ceil(y + h) - Math.floor(y),
    )
  }
  if (t === 'pen') {
    for (const p of m.points) c.lineTo(p.x, p.y)
    c.stroke()
  }
  if (t === 'line' || t === 'arrow') {
    const a = m.x + m.w,
      b = m.y + m.h,
      r = Math.atan2(m.h, m.w)
    c.moveTo(m.x, m.y)
    c.lineTo(a, b)
    if (t === 'arrow')
      for (let d of [-0.52, 0.52]) {
        c.moveTo(a, b)
        c.lineTo(a - (width * 4 + 6) * Math.cos(r + d), b - (width * 4 + 6) * Math.sin(r + d))
      }
    c.stroke()
  }
  if (t === 'text' || t === 'step') {
    if (t === 'step') {
      c.ellipse(x + w / 2, y + h / 2, w / 2, h / 2, 0, 0, Math.PI * 2)
      c.fill()
      c.fillStyle = 'white'
    }
    c.textAlign = 'center'
    c.textBaseline = 'middle'
    c.font = 'bold ' + Math.max(8, h * (t === 'text' ? 0.84 : 0.64)) + 'px "Segoe UI", sans-serif'
    c.fillText(m.text, x + w / 2, y + h / 2, w)
  }
  c.restore()
}
export function render(src, marks, selection = -1) {
  const area = cropOf(src, marks),
    out = canvas(Math.max(1, Math.round(area.w)), Math.max(1, Math.round(area.h))),
    c = out.getContext('2d')
  c.fillStyle = '#fff'
  c.fillRect(0, 0, out.width, out.height)
  c.translate(-area.x, -area.y)
  c.drawImage(src, 0, 0)
  const opaque = marks.filter((m) => m.tool === 'redact')
  for (const m of opaque) draw(c, m)
  for (const m of marks.filter((m) => ['blur', 'pixelate'].includes(m.tool))) {
    const { x, y, w, h } = rect(m)
    if (!w || !h) continue
    const s = m.tool === 'blur' ? 1 : Math.min(1, 1 / (m.width + 7)),
      buf = canvas(Math.max(1, w * s), Math.max(1, h * s))
    buf.getContext('2d').drawImage(out, x - area.x, y - area.y, w, h, 0, 0, buf.width, buf.height)
    c.save()
    c.beginPath()
    c.rect(x, y, w, h)
    c.clip()
    c.imageSmoothingEnabled = false
    if (m.tool === 'blur') c.filter = 'blur(' + (m.width + 5) + 'px)'
    c.fillStyle = '#aaa'
    c.fillRect(x, y, w, h)
    c.drawImage(buf, x, y, w, h)
    c.restore()
  }
  const spots = marks.filter((m) => m.tool === 'spotlight')
  if (spots.length) {
    const shade = canvas(out.width, out.height),
      s = shade.getContext('2d')
    s.fillStyle = 'rgba(0,0,0,.44)'
    s.fillRect(0, 0, out.width, out.height)
    for (const a of spots) {
      const { x, y, w, h } = rect(a)
      s.clearRect(x - area.x, y - area.y, w, h)
    }
    c.drawImage(shade, area.x, area.y)
  }
  marks.forEach((m) => draw(c, m))
  opaque.forEach((m) => draw(c, m))
  if (marks[selection]) {
    const { x, y, w, h } = measure(marks[selection])
    c.strokeStyle = '#2465ff'
    c.lineWidth = 2
    c.setLineDash([6, 4])
    c.strokeRect(x, y, w, h)
    c.fillStyle = '#2465ff'
    c.fillRect(x + w - 6, y - 6, 12, 12)
  }
  return out
}
export function compare(left, right, labels, stacked) {
  const w = stacked ? Math.max(left.width, right.width) : left.width + right.width + 12,
    h = stacked ? left.height + right.height + 112 : Math.max(left.height, right.height) + 50
  if (w > 32000 || h > 32000 || w * h > 80000000)
    throw Error('These images are too large to combine. Crop a version first.')
  const out = canvas(w, h),
    c = out.getContext('2d')
  c.fillStyle = '#edf2fa'
  c.fillRect(0, 0, w, h)
  c.fillStyle = '#132038'
  c.font = 'bold 20px sans-serif'
  ;[left, right].forEach((img, i) => {
    let x = i && !stacked ? left.width + 12 : 0,
      y = i && stacked ? left.height + 62 : 0
    c.fillText(labels[i], 14 + x, 33 + y)
    c.drawImage(img, x, y + 50)
  })
  return out
}
export function sample(version) {
  const el = canvas(1024, 560),
    c = el.getContext('2d')
  c.fillStyle = '#eff4ff'
  c.fillRect(0, 0, 1024, 560)
  c.fillStyle = 'white'
  c.beginPath()
  c.roundRect(74, 64, 876, 432, 25)
  c.fill()
  c.fillStyle = '#172238'
  c.font = 'bold 21px Arial'
  c.fillText('NORTHLINE   /   TRIPS', 128, 140)
  c.font = 'bold 49px Arial'
  c.fillText('Dolomites weekend', 128, 224)
  c.font = '27px Arial'
  c.fillText('alex@example.com', 128, 286)
  c.fillText('(202) 555-0142', 540, 286)
  c.fillStyle = '#cbd7ee'
  c.fillRect(128, 332, 762, 2)
  c.fillStyle = '#172238'
  c.font = '27px Arial'
  c.fillText('Trip total', 128, 410)
  c.font = 'bold 36px Arial'
  c.fillText('$684.00', version === 1 ? 610 : 485, 414)
  c.fillStyle = '#214bea'
  c.beginPath()
  c.roundRect(686, 363, 204, 78, 14)
  c.fill()
  c.fillStyle = '#fff'
  c.font = 'bold 26px Arial'
  c.fillText('Book now', 723, 412)
  return el
}
