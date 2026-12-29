const menu = document.querySelector('.menu')
document.addEventListener('click', (e) => {
  if (!menu.contains(e.target) || e.target.closest('a')) menu.open = false
})
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && menu.open) {
    menu.open = false
    menu.querySelector('summary').focus()
  }
})
const examples = document.querySelector('.frame')
if (examples) {
  examples.querySelector('.controls').hidden = false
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
      })
    schedule()
  }
  function play(enabled) {
    running = enabled
    button.setAttribute('aria-label', enabled ? 'Pause examples' : 'Play examples')
    button.querySelector('path').setAttribute('d', enabled ? 'M8 5V19M16 5V19' : 'M7 5L18 12 7 19Z')
    schedule()
  }
  button.onclick = () => play(!running)
  document.querySelector('#next').onclick = () => {
    play(false)
    show(1)
  }
  document.querySelector('#prev').onclick = () => {
    play(false)
    show(-1)
  }
  document.addEventListener('visibilitychange', schedule)
  reduce.addEventListener('change', () => play(!reduce.matches))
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
