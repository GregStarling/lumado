// User-initiated availability checks. Never follow asset URLs or run a downloaded file.
const build = require('../package.json').version.replace('-win.', '.')
const endpoint = 'https://api.github.com/repos/GregStarling/lumado/releases?per_page=100'
const releasePage = 'https://github.com/GregStarling/lumado/releases/tag/'
function compare(a, b) {
  const numbers = b.split('.').map(Number)
  for (const [index, part] of a.split('.').entries()) {
    const delta = Number(part) - numbers[index]
    if (delta) return delta
  }
  return 0
}
function latestWindows(releases) {
  let latest = null
  for (const r of releases) {
    if (r?.draft !== false || r.prerelease !== false || !Array.isArray(r.assets)) continue
    const match = /^windows-v(\d{1,5}\.\d{1,5}\.\d{1,5}\.\d{1,5})$/.exec(r.tag_name)
    if (!match) continue
    const version = match[1]
    const name = 'Lumado-Windows-x64-' + version + '.exe'
    const complete = [name, name + '.sha256'].every((filename) =>
      r.assets.some((a) => a.name === filename && a.state === 'uploaded' && a.size > 0),
    )
    if (complete && (!latest || compare(version, latest) > 0)) latest = version
  }
  return latest
}
async function check(request = fetch) {
  try {
    const response = await request(endpoint, {
      redirect: 'error',
      credentials: 'omit',
      headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'Lumado-Windows' },
      signal: AbortSignal.timeout(10000),
    })
    if (!response.ok) throw Error()
    const page = await response.json()
    if (!Array.isArray(page)) throw Error()
    const latest = latestWindows(page)
    return { latest, newer: Boolean(latest && compare(latest, build) > 0) }
  } catch {
    throw Error('Couldn’t check Windows releases. Try again later.')
  }
}
module.exports = { build, check, releasePage }
