const fs = require('fs'),
  sharp = require('sharp')
const names =
  'scan scan-line focus pen-line video clapperboard panel-top monitor clipboard-paste arrow-down-to-line folder-open library history settings more-horizontal image-up pin copy share-2 download trash-2 mouse-pointer move-up-right slash square circle pencil highlighter scan-eye type circle-dot square-minus droplet grid-2x2 crop undo-2 redo-2 scan-text zoom-in zoom-out expand columns-2 rows-2 check x shield-check shield ellipsis camera link plus search chevron-left file-image chevron-down refresh-cw text-cursor pause play square mic volume-2 circle-help minimize-2 upload arrow-left arrow-right corner-down-left file-text circle-plus clock-3 wand-sparkles menu'.split(
    ' ',
  )
let output = {}
for (const n of names) {
  const p = 'node_modules/lucide-static/icons/' + n + '.svg'
  if (!fs.existsSync(p)) throw Error(n)
  output[n] = fs
    .readFileSync(p, 'utf8')
    .replace(/^[\s\S]*?<svg/, '<svg')
    .replace(/width="24" height="24"/, '')
}
fs.mkdirSync('app/gen', { recursive: true })
fs.writeFileSync('app/gen/icons.mjs', 'export default ' + JSON.stringify(output))
sharp('../server/public/mark.svg', { density: 600 }).resize(256, 256).png().toFile('app/gen/icon.png')
