import { cpSync, mkdirSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { brand, apple, git, ic } from './icons.mjs'
import { people, frame } from './examples.mjs'
process.chdir(fileURLToPath(new URL('.', import.meta.url)))
const version = '1.0.1'
const repo = 'https://github.com/GregStarling/lumado'
const release = repo + '/releases/tag/v' + version
const dmg = repo + '/releases/download/v' + version + '/Lumado-' + version + '.dmg'
const site = 'https://lumado.app'
const save = (name, data) => writeFileSync('dist/' + name, data)
mkdirSync('dist', { recursive: true })
cpSync('assets', 'dist/assets', { recursive: true })
cpSync('../server/public/mark.svg', 'dist/assets/mark.svg')
const nav = `<a href="/#features">Features</a><a href="/compare">Compare prices</a><a href="/#help">Help</a><a href="${repo}">${git}GitHub</a>`
const header = `<header><a class="brand-link" href="/" aria-label="Lumado home">${brand}</a>
<nav aria-label="Main">${nav}</nav>
<details class="menu"><summary aria-label="Menu">${ic('menu')}</summary><nav aria-label="Mobile">${nav}</nav></details></header>`
const download = `<div class="actions"><a class="download" href="${dmg}">${apple}Download free for Mac</a><small>For Apple silicon Macs with macOS 15 or later.</small></div>`
const footer = `<footer><div class="wrap"><a class="footer-logo" href="/">${brand}</a><div><a href="${release}">Version ${version}</a><a href="${dmg}.sha256">SHA-256 checksum</a><a href="${repo}/issues">Report an issue</a><a href="/#privacy">Privacy</a></div></div></footer>`
const meta = {
  '@context': 'https://schema.org',
  '@type': 'SoftwareApplication',
  name: 'Lumado',
  url: site,
  operatingSystem: 'macOS 15 or later',
  processorRequirements: 'Apple silicon',
  applicationCategory: 'MultimediaApplication',
  softwareVersion: version,
  downloadUrl: dmg,
  offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
}
function page(path, title, desc, content) {
  const url = site + path
  return `<!doctype html><html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title}</title><meta name="description" content="${desc}">
${path === '/404' ? '<meta name="robots" content="noindex">' : '<link rel="canonical" href="' + url + '">'}
<meta name="theme-color" content="#f8fbff"><link rel="icon" type="image/svg+xml" href="/assets/mark.svg"><link rel="apple-touch-icon" href="/assets/icon.png">
<meta property="og:type" content="website"><meta property="og:site_name" content="Lumado"><meta property="og:title" content="${title}"><meta property="og:description" content="${desc}"><meta property="og:url" content="${url}">
<meta property="og:image" content="${site}/assets/social.jpg"><meta property="og:image:width" content="1200"><meta property="og:image:height" content="630"><meta property="og:image:alt" content="Lumado marks up a screenshot for a coding agent.">
<meta name="twitter:card" content="summary_large_image">
${path === '/' ? '<link rel="preload" href="/assets/lake.webp" as="image"><script type="application/ld+json">' + JSON.stringify(meta) + '</script>' : ''}
<link rel="stylesheet" href="/assets/site.css"><script src="/assets/site.js" defer></script></head>
<body><a class="skip" href="#main">Skip to content</a>${content}${footer}</body></html>`
}
const headline = `<div class="lead"><h1>Show your <span class="rotate"><span class="inner">${people.map((s, i) => `<span class="${i ? '' : 'active'}" aria-hidden="${!!i}">${s}</span>`).join('')}</span></span> what you mean.</h1><p>Take a screenshot on your Mac, point out what matters, and paste it into Codex, Claude, or any chat.</p>${download}</div>`
const features = [
  [
    'quickcapture',
    'Capture',
    'Grab the part that matters.',
    'Click Lumado in the menu bar or Dock. Choose a region, a window, or the whole screen. For a long conversation, choose Scroll and move down in overlapping steps.',
    'Quick Capture with Screenshot, Annotate, Record, GIF, Window, Full Screen and Scroll controls',
  ],
  [
    'spotlight',
    'Annotate',
    'Point to the exact detail.',
    'Draw an arrow, add a note, or use Spotlight to dim everything outside your selection. Copy the result and paste it into a chat that accepts images.',
    'The Lumado editor with a spotlight around a headline',
  ],
  [
    'privacy',
    'Redact',
    'Cover private details before you paste.',
    'Review privacy looks for email addresses, phone numbers, card numbers, and IP addresses on your Mac. Check its suggestions, then use Redact to cover anything it missed.',
    'A local privacy review suggesting an email and phone number to redact',
  ],
  [
    'comparison',
    'Compare',
    'Check the fix in the same frame.',
    'Choose Recapture to grab the same region again. Compare the two versions side by side and copy them as one image. Check both versions for private details first.',
    'A pair of labeled screenshots comparing a design before and after a change',
  ],
  [
    'recorder',
    'Record',
    'Show how to reproduce it.',
    'Record a short GIF or an MP4 when a still image misses the problem. Add system audio, your microphone, or a camera bubble when you need them.',
    'Lumado recorder with area, sound, camera and pointer options',
  ],
]
const featureSection = `<section class="wrap showcase" id="features" aria-labelledby="feature-title">
<h2 id="feature-title">A closer look at Lumado</h2>
<div class="choices" aria-label="Capture tools" role="group">${features.map(([id, name], i) => `<a href="#tool-${id}" ${i === 0 ? 'aria-current="true"' : ''}>${name}</a>`).join('')}</div>
${features.map(([id, name, title, copy, alt]) => `<article id="tool-${id}" class="feature"><div><h3>${title}</h3><p>${copy}</p></div><figure><img src="/assets/${id}.webp" alt="${alt}" loading="lazy"></figure></article>`).join('')}
</section>`
const questions = [
  [
    'install',
    'How do I install Lumado?',
    `Open <b>Lumado-${version}.dmg</b>, drag Lumado to Applications, then open it from there. Choose <b>Set up screen access</b> and enable Lumado in System Settings. If macOS asks, choose <b>Quit &amp; Reopen</b>. Microphone and camera access are optional. <a href="${release}">Release notes and checksum</a>`,
  ],
  [
    'access',
    'What if my first screenshot won’t capture?',
    `Open <b>System Settings → Privacy &amp; Security → Screen &amp; System Audio Recording</b>. If Lumado is missing, drag its tile from the setup guide to the list. Turn it on and reopen the app. You can also try the built-in sample without granting access.`,
  ],
  [
    'paste',
    'Does Lumado send screenshots to my coding agent?',
    `No. Choose <b>Copy</b> after you mark up the screenshot, then paste it into the chat yourself. You can also save a PNG and attach it where pasting isn’t supported. The service you choose handles the image you send.`,
  ],
  [
    'privacy',
    'Where are my captures stored?',
    `Your library, editable originals, and recognized text stay on your Mac by default. Redacting a copy leaves its original in the library. Share via Mac sends a copy to the app you select. Hosted links require <a href="${repo}/blob/main/docs/sharing.md">your own server or storage</a>. This site uses no analytics scripts or tracking cookies.`,
  ],
  [
    'upgrade',
    'Can I upgrade from Glint?',
    `Yes. Quit Glint before opening Lumado. They use the same library and preferences, so keep only one running at a time. If you pinned Glint to your Dock, replace its shortcut with Lumado.`,
  ],
  [
    'updates',
    'How do I get updates?',
    `Quit Lumado and replace the copy in Applications with the <a href="${repo}/releases/latest">latest signed release</a>. Your local library is stored separately. If a download fails, try the disk image listed on the release page.`,
  ],
]
const help = `<section class="wrap help" id="help"><div><h2>Getting started</h2><a href="${repo}#quick-capture">Read the guide ${ic('next')}</a></div><div>${questions.map(([id, q, a]) => `<details id="${id}"><summary>${q}</summary><p>${a}</p></details>`).join('')}</div></section>`
const home = `<main id="main"><div class="masthead">${header}<section class="hero">${headline}${frame}</section></div>${featureSection}
<section class="price-band"><div class="wrap"><div><h2>The full Mac app is free.</h2><p>No account or subscription required. Optional link hosting can cost extra.</p></div><a class="secondary" href="/compare">Compare prices ${ic('next')}</a></div></section>
${help}</main>`
save(
  'index.html',
  page(
    '/',
    'Lumado — Free screenshot tool for Mac',
    'Capture, annotate and redact screenshots on your Mac. Paste into Codex or Claude, then compare the fix side by side. Free for Apple silicon Macs.',
    home,
  ),
)

import { comparison } from './compare.mjs'
save(
  'compare.html',
  page(
    '/compare',
    'Lumado vs. CleanShot X, Shottr, Snagit, Zight and Loom',
    'Compare Mac screenshot apps side by side. Check first-year prices, free plans, screenshot redaction, recording, and sharing.',
    comparison(header, download),
  ),
)
save(
  '404.html',
  page(
    '/404',
    'Page not found — Lumado',
    'Find Lumado for Mac.',
    header +
      '<main id="main" class="wrap missing"><h1>Page not found</h1><p class="copy">The page may have moved. <a href="/">Go to Lumado for Mac</a> or <a href="/compare">compare prices</a>.</p></main>',
  ),
)
save('robots.txt', 'User-agent: *\nAllow: /\nSitemap: ' + site + '/sitemap.xml\n')
save(
  'sitemap.xml',
  '<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">' +
    ['/', '/compare'].map((path) => '<url><loc>' + site + path + '</loc></url>').join('') +
    '</urlset>',
)
