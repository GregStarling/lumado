const menu = document.querySelector('.menu')
document.addEventListener('click', (e) => {
  if (!menu.contains(e.target) || e.target.closest('a')) menu.open = false
})
document.addEventListener('focusin', (event) => {
  if (!menu.contains(event.target)) menu.open = false
})
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && menu.open) {
    menu.open = false
    menu.querySelector('summary').focus()
  }
})
const examples = document.querySelector('.frame')
if (examples) {
  const controls = examples.querySelector('.controls')
  controls.hidden = false
  const words = [...document.querySelectorAll('.inner span')],
    scenes = [...document.querySelectorAll('.example')]
  const reduce = matchMedia('(prefers-reduced-motion:reduce)'),
    button = document.querySelector('#toggle')
  let index = 0,
    running = !reduce.matches,
    timer
  function schedule() {
    clearTimeout(timer)
    if (running && !document.hidden) timer = setTimeout(() => show(1), index ? 5100 : 7400)
  }
  function show(step) {
    if (document.querySelector('.inner .leaving'))
      document.querySelector('.inner .leaving').classList.remove('leaving')
    index = (index + step + words.length) % words.length
    for (const list of [words, scenes])
      list.forEach((el, n) => {
        el.classList.toggle('leaving', el.classList.contains('active') && index !== n)
        el.classList.toggle('active', index === n)
        el.setAttribute('aria-hidden', String(index !== n))
        el.inert = index !== n
      })
    controls.querySelector('.step').textContent = `${index + 1} / ${scenes.length}`
    schedule()
  }
  function stepBy(amount) {
    play(false)
    show(amount)
    const caption = scenes[index].querySelector('figcaption').textContent
    controls.querySelector('[role="status"]').textContent =
      `Example ${index + 1} of ${scenes.length} for ${words[index].textContent}. ${caption}`
  }
  function play(enabled) {
    running = enabled
    button.setAttribute('aria-label', enabled ? 'Pause examples' : 'Play examples')
    button.querySelector('path').setAttribute('d', enabled ? 'M8 5V19M16 5V19' : 'M7 5L18 12 7 19Z')
    schedule()
  }
  examples.addEventListener('focusin', (event) => {
    if (event.target.closest('.open-capture')) play(false)
  })
  button.onclick = () => play(!running)
  controls.querySelector('#next').onclick = () => stepBy(1)
  controls.querySelector('#prev').onclick = () => stepBy(-1)
  controls.addEventListener('keydown', (event) => {
    if (event.altKey || event.ctrlKey || event.metaKey) return
    if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
      event.preventDefault()
      stepBy(event.key === 'ArrowLeft' ? -1 : 1)
    }
  })
  document.addEventListener('visibilitychange', schedule)
  reduce.addEventListener('change', () => {
    if (reduce.matches) play(false)
  })
  play(running)
  const links = [...document.querySelectorAll('.choices a')]
  const panels = links.map((link) => document.getElementById(link.hash.slice(1)))
  function selectTool(i) {
    links.forEach((link, n) => {
      if (n === i) link.setAttribute('aria-current', 'true')
      else link.removeAttribute('aria-current')
      panels[n].hidden = n !== i
    })
  }
  links.forEach((link, i) =>
    link.addEventListener('click', (event) => {
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
      event.preventDefault()
      history.replaceState(null, '', link.hash)
      selectTool(i)
    }),
  )
  function followHash() {
    const i = links.findIndex((link) => link.hash === location.hash)
    selectTool(Math.max(0, i))
    if (i >= 0) document.getElementById('features').scrollIntoView()
    const target = document.getElementById(location.hash.slice(1))
    if (target?.matches('.help details')) target.open = true
  }
  window.addEventListener('hashchange', followHash)
  followHash()
}

// An overflow container stops a sticky header from following the page on narrow screens.
const comparison = document.querySelector('.matrix-scroll')
if (comparison) {
  const tableHead = comparison.querySelector('thead')
  const narrow = matchMedia('(max-width: 1040px)')
  function pinApps() {
    if (!narrow.matches) {
      tableHead.style.translate = ''
      return
    }
    const { top, height } = comparison.getBoundingClientRect()
    const offset = Math.max(0, Math.min(-top, height - tableHead.offsetHeight))
    tableHead.style.translate = `0 ${Math.round(offset)}px`
  }
  window.addEventListener('resize', pinApps)
  window.addEventListener('scroll', pinApps, { passive: true })
  pinApps()
}

const captures = document.querySelectorAll('.open-capture')
if (captures.length && typeof HTMLDialogElement !== 'undefined') {
  const viewer = document.createElement('dialog')
  viewer.className = 'viewer'
  viewer.setAttribute('aria-labelledby', 'capture-title')
  viewer.innerHTML = `<div class="viewer-bar">
    <button type="button">Zoom in</button>
    <form method="dialog"><button>Close</button></form>
  </div><div class="pan" role="region" aria-label="Screenshot"></div><p id="capture-title"></p>`
  document.body.append(viewer)
  const pan = viewer.querySelector('.pan')
  const zoom = viewer.querySelector('button')
  const caption = viewer.querySelector('#capture-title')
  function pointInImage(event, image) {
    const rect = image.getBoundingClientRect()
    if (!event.detail) return [0.5, 0.5]
    return [(event.clientX - rect.left) / rect.width, (event.clientY - rect.top) / rect.height]
  }
  function setZoom(large, x = 0.5, y = 0.5) {
    pan.classList.toggle('large', large)
    zoom.textContent = large ? 'Fit image' : 'Zoom in'
    pan.tabIndex = large ? 0 : -1
    pan.scrollLeft = pan.scrollWidth * x - pan.clientWidth / 2
    pan.scrollTop = pan.scrollHeight * y - pan.clientHeight / 2
  }
  zoom.onclick = () => setZoom(!pan.classList.contains('large'))
  pan.onclick = (event) => {
    if (event.target === pan) viewer.close()
    else setZoom(!pan.classList.contains('large'), ...pointInImage(event, event.target))
  }
  // The close event can arrive after the next screenshot has already opened.
  viewer.addEventListener('close', () => {
    if (!viewer.open) pan.replaceChildren()
  })
  for (const link of captures) {
    link.setAttribute('aria-haspopup', 'dialog')
    link.addEventListener('click', (event) => {
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
      event.preventDefault()
      link.focus({ preventScroll: true })
      const source = link.querySelector('img')
      caption.textContent = (
        link.closest('figure').querySelector('figcaption') ||
        link.closest('article').querySelector('h3')
      ).textContent
      const image = new Image(source.naturalWidth, source.naturalHeight)
      image.src = source.src
      image.alt = source.alt
      pan.replaceChildren(image)
      viewer.showModal()
      // A tap on a wide screenshot on a phone identifies the detail to enlarge.
      // Keyboard users and readers of narrower dialogs start with the entire image.
      const zoomAtTap =
        event.detail > 0 &&
        source.clientWidth > innerWidth * 0.78 &&
        source.clientWidth > source.clientHeight * 1.5
      setZoom(zoomAtTap, ...pointInImage(event, source))
    })
  }
}
