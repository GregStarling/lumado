import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { siteMeta } from '../data.mjs'

const manifest = JSON.parse(readFileSync(new URL('release.json', import.meta.url)))
if (manifest.version !== siteMeta.version) {
  throw new Error(`Render screenshots for Lumado ${siteMeta.version} before building the website.`)
}

for (const [name, info] of Object.entries(manifest.captures)) {
  const file = readFileSync(new URL(`../assets/${name}.webp`, import.meta.url))
  if (createHash('sha256').update(file).digest('hex') !== info.sha256) {
    throw new Error(`${name}.webp differs from the release render. Run site/screenshots/render.sh.`)
  }
}

export function captureURL(name) {
  const info = manifest.captures[name]
  if (!info) throw new Error(`Missing release capture for ${name}.`)
  return `/assets/${name}.webp?v=${info.sha256.slice(0, 12)}`
}

export function capture(name, alt, loading = 'loading="lazy"') {
  const url = captureURL(name)
  const { width, height } = manifest.captures[name]
  return `<a class="open-capture" href="${url}"><span class="sr">Enlarge screenshot. </span><img src="${url}" width="${width}" height="${height}" alt="${alt}" ${loading}></a>`
}
