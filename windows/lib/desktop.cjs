const appID = 'app.lumado.windows'
function associateShortcut(shell, shortcut, program) {
  const existing = shell.readShortcutLink(shortcut)
  if (existing.target.toLowerCase() !== program.toLowerCase()) return false
  return (
    existing.appUserModelId === appID ||
    shell.writeShortcutLink(shortcut, 'update', { target: program, appUserModelId: appID })
  )
}
// Explorer passes only these fixed tasks to new and running instances.
const tasks = {
  screenshot: 'Screenshot',
  annotate: 'Annotate',
  scroll: 'Scrolling screenshot',
  window: 'Window',
  display: 'Full screen',
  record: 'Record screen',
  gif: 'Record GIF',
  library: 'Library',
  dropTarget: 'Show file drop target',
}
function jumpList(program) {
  return Object.entries(tasks).map(([key, title]) => ({
    program,
    arguments: '--lumado-task=' + key,
    title,
    iconPath: program,
    iconIndex: 0,
    description: 'Lumado · ' + title,
  }))
}
function taskFrom(args) {
  const arg = args.find((a) => a.startsWith('--lumado-task='))
  const key = arg?.slice('--lumado-task='.length)
  return Object.hasOwn(tasks, key) ? key : 'quick'
}
function trayActions(phase) {
  if (phase === 'countdown') return { controls: 'Show countdown', cancelCountdown: 'Cancel countdown' }
  if (phase === 'recording' || phase === 'paused')
    return {
      controls: 'Show controls',
      pause: phase === 'paused' ? 'Resume recording' : 'Pause recording',
      stop: 'Stop recording',
    }
  if (phase === 'finishing' || phase === 'starting') return { controls: 'Show controls' }
  return {
    quick: 'Quick Capture',
    ...tasks,
    import: 'Import file…',
    paste: 'Paste',
    uploads: 'Uploads',
    settings: 'Settings',
  }
}
// Bounds and work areas are both in device-independent pixels. When the icon
// is hidden in overflow, use the corner of the active work area instead.
function dropBounds(work, icon) {
  const width = Math.min(314, work.width),
    height = Math.min(138, work.height)
  const x = icon ? icon.x + (icon.width - width) / 2 : work.x + work.width - width - 12
  const y = icon && icon.y < work.y + work.height / 2 ? work.y + 12 : work.y + work.height - height - 12
  return {
    x: Math.round(Math.min(work.x + work.width - width, Math.max(work.x, x))),
    y: Math.max(work.y, y),
    width,
    height,
  }
}
module.exports = { associateShortcut, appID, jumpList, taskFrom, trayActions, dropBounds }

// Keep recording controls off the selection when a spare corner or a second
// screen is available. Never hide the stop button on a small work area.
function controlBounds(displays, region) {
  const d = displays.find((d) => String(d.id) === region?.id)
  if (!d) return null
  const area = {
    x: d.bounds.x + ((region.x - region.originX) * d.bounds.width) / region.displayWidth,
    y: d.bounds.y + ((region.y - region.originY) * d.bounds.height) / region.displayHeight,
    width: (region.width * d.bounds.width) / region.displayWidth,
    height: (region.height * d.bounds.height) / region.displayHeight,
  }
  let best,
    score = Infinity
  for (const screen of [d, ...displays.filter((s) => s !== d)]) {
    const w = screen.workArea,
      width = Math.min(482, w.width),
      height = Math.min(224, w.height)
    for (const x of [Math.max(w.x, w.x + w.width - width - 12), w.x + Math.min(12, w.width - width)])
      for (const y of [Math.max(w.y, w.y + w.height - height - 12), w.y + Math.min(12, w.height - height)]) {
        const overlap =
          Math.max(0, Math.min(x + width, area.x + area.width) - Math.max(x, area.x)) *
          Math.max(0, Math.min(y + height, area.y + area.height) - Math.max(y, area.y))
        if (overlap < score) {
          score = overlap
          best = { x, y, width, height }
        }
      }
  }
  return best
}
module.exports.controlBounds = controlBounds
