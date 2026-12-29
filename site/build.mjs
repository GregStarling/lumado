import { createHash } from 'node:crypto'
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { brand, apple, git, ic } from './icons.mjs'
import { capture, captureURL } from './screenshots/images.mjs'
import { people, frame } from './examples.mjs'
import { siteMeta, apps, competitors, compareFaqs, bestToolFaqs } from './data.mjs'
import { comparison, headToHead } from './compare.mjs'
import { bestToolPage } from './best.mjs'
import {
  softwareAppSchema,
  orgSchema,
  breadcrumbSchema,
  faqSchema,
  graph,
  buildLlmsTxt,
  buildLlmsFullTxt,
} from './seo.mjs'

process.chdir(fileURLToPath(new URL('.', import.meta.url)))
const { version, repo, release, dmg, site, checkedISO } = siteMeta

const save = (name, data) => {
  const target = 'dist/' + name
  mkdirSync(dirname(target), { recursive: true })
  writeFileSync(target, data)
}

mkdirSync('dist', { recursive: true })
// This folder is generated. Retire old release images when building in place.
rmSync('dist/assets', { recursive: true, force: true })
cpSync('assets', 'dist/assets', { recursive: true })
cpSync('../docs/bird.png', 'dist/assets/bird.png')

// A release can change styles, scripts or the link image even when the filename stays the same.
function assetURL(name) {
  const digest = createHash('sha256')
    .update(readFileSync('assets/' + name))
    .digest('hex')
  return `/assets/${name}?v=${digest.slice(0, 12)}`
}
const preview = site + assetURL('social.jpg')
const styles = assetURL('site.css')
const script = assetURL('site.js')

function header(path = '/') {
  const current = (href) => {
    if (path === href) return ' aria-current="page"'
    if (path.startsWith(href + '/')) return ' aria-current="location"'
    return ''
  }
  const nav = `<a href="/#features">Features</a><a href="/best-screen-capture-tool"${current('/best-screen-capture-tool')}>Why Lumado</a><a href="/compare"${current('/compare')}>Compare</a><a href="/#help">Help</a><a href="${repo}">${git}GitHub</a>`
  return `<header><a class="brand-link" href="/" aria-label="Lumado home">${brand}</a>
<nav aria-label="Main">${nav}</nav>
<details class="menu"><summary aria-label="Menu">${ic('menu')}${ic('cross')}</summary><nav aria-label="Mobile">${nav}</nav></details></header>`
}

const download = `<div class="actions"><a class="download" href="${dmg}">${apple}Download free for Mac</a><small>Apple silicon with macOS 15 or later</small></div>`

const footer = `<footer><div class="wrap"><a class="footer-logo" href="/">${brand}</a><div><a href="/best-screen-capture-tool">Why Lumado</a><a href="/compare">Compare</a><a href="${release}">Version ${version}</a><a href="${dmg}.sha256">SHA-256 checksum</a><a href="${repo}/issues">Report an issue</a><a href="/#privacy">Privacy</a></div></div></footer>`

function escapeAttr(str) {
  return str.replace(/&/g, '&amp;').replace(/"/g, '&quot;')
}

function page(path, title, desc, content, opts = {}) {
  const url = site + path
  const ogType = opts.ogType || 'website'
  const ogAlt =
    opts.ogAlt || 'In the Lumado Mac editor, a red oval marks the button covering a booking price.'
  const ldJson = opts.schema
    ? `<script type="application/ld+json">${JSON.stringify(opts.schema)}</script>`
    : ''
  const preload =
    path === '/' ? `<link rel="preload" href="${captureURL('booking')}" as="image">` : ''
  const safeTitle = escapeAttr(title)
  const safeDesc = escapeAttr(desc)

  return `<!doctype html><html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title}</title><meta name="description" content="${safeDesc}">
${path === '/404' ? '<meta name="robots" content="noindex">' : '<link rel="canonical" href="' + url + '">'}
<meta name="theme-color" content="#fcfcfa"><link rel="icon" type="image/png" href="/assets/icon.png"><link rel="apple-touch-icon" href="/assets/icon.png">
<meta property="og:type" content="${ogType}"><meta property="og:site_name" content="Lumado"><meta property="og:title" content="${safeTitle}"><meta property="og:description" content="${safeDesc}"><meta property="og:url" content="${url}">
<meta property="og:image" content="${preview}"><meta property="og:image:width" content="1200"><meta property="og:image:height" content="630"><meta property="og:image:alt" content="${escapeAttr(ogAlt)}">
<meta name="twitter:card" content="summary_large_image"><meta name="twitter:title" content="${safeTitle}"><meta name="twitter:description" content="${safeDesc}"><meta name="twitter:image" content="${preview}"><meta name="twitter:image:alt" content="${escapeAttr(ogAlt)}">
${preload}${ldJson}
<link rel="stylesheet" href="${styles}"><script src="${script}" defer></script></head>
<body><a class="skip" href="#main">Skip to content</a>${content}${footer}</body></html>`
}

const headline = `<div class="lead"><h1>Show your <span class="rotate"><span class="inner">${people.map((s, i) => `<span class="${i ? '' : 'active'}" aria-hidden="${!!i}">${s}</span>`).join('')}</span></span> what you mean.</h1><p>Mark up a screenshot. Paste it into Codex, Claude, or your team chat.</p>${download}</div>`

const features = [
  [
    'quickcapture',
    'Capture',
    'Capture an open menu',
    'Open Lumado from the menu bar or Dock. Choose <b>5s Timer</b>, then open the menu you want to show. When the screen freezes, drag around the menu. Use <b>Scroll</b> for a long page.',
    'Quick Capture with Screenshot, Annotate, Record, GIF, Window, Full Screen and Scroll controls',
  ],
  [
    'spotlight',
    'Annotate',
    'Highlight one detail',
    'Choose <b>Spotlight</b> and drag around a headline or button. The rest of the image dims. Add an arrow or a note, then choose <b>Copy</b> and paste the image into your chat.',
    'The Lumado editor with a spotlight around a headline',
  ],
  [
    'privacy',
    'Redact',
    'Hide private details',
    'Open <b>Review privacy</b>. Check the suggested emails, phone numbers, card numbers and IPv4 addresses. Select the matches to redact. Use <b>Redact</b> by hand for anything the scan missed.',
    'A local privacy review suggesting an email and phone number to redact',
  ],
  [
    'comparison',
    'Compare',
    'Check the fix',
    'Choose <b>Recapture</b> to grab the same region again. <b>Compare</b> shows both versions side by side or stacked. Review each for private details before you choose <b>Copy both</b>.',
    'The Lumado Compare view shows the booking total hidden by a button in the first version and fully visible in the second',
  ],
  [
    'recorder',
    'Record',
    'Record the steps',
    'Choose <b>Record</b> for an MP4. Include system audio, your microphone or a camera bubble, and zoom in on clicks. Choose <b>GIF</b> for a silent clip up to 60 seconds.',
    'Lumado recorder with area, sound, camera and pointer options',
  ],
]

const featureSection = `<section class="wrap showcase" id="features" aria-labelledby="feature-title">
<h2 id="feature-title">How Lumado works</h2>
<div class="choices" aria-label="Capture tools" role="group">${features.map(([id, name], i) => `<a href="#tool-${id}" ${i === 0 ? 'aria-current="true"' : ''}>${name}</a>`).join('')}</div>
${features.map(([id, name, title, copy, alt]) => `<article id="tool-${id}" class="feature"><div><h3>${title}</h3><p>${copy}</p></div><figure>${capture(id === 'comparison' ? 'compare' : id, alt)}</figure></article>`).join('')}
</section>`

const questions = [
  [
    'install',
    'How do I install Lumado?',
    `Open <b>Lumado-${version}.dmg</b>, drag Lumado to Applications, then open it from there. Choose <b>Set up screen access</b> and enable Lumado in System Settings. If macOS asks, choose <b>Quit &amp; Reopen</b>. Microphone and camera access are optional. <a href="${release}">Release notes and checksum</a>`,
  ],
  [
    'access',
    'Why can’t I take a screenshot?',
    `In System Settings, open <b>Privacy &amp; Security</b>, then <b>Screen &amp; System Audio Recording</b>. Turn on Lumado and reopen it. If it’s missing, drag its tile from the setup guide into the list. In an empty library, <b>Try a sample</b> works without screen access.`,
  ],
  [
    'paste',
    'Does Lumado send images to my coding agent?',
    `No. Choose <b>Copy</b> and paste the edited image into your chat, or save a PNG and attach it yourself. Once you send it, the chat service handles that copy.`,
  ],
  [
    'privacy',
    'Where does Lumado save my captures?',
    `Your Mac stores originals, edits and recognized text by default. <b>Redact</b> covers details in new exports. The original, earlier exports and shared links stay unchanged. <b>Share via Mac</b> sends a copy to the app you choose. Links use <a href="${repo}/blob/v${version}/docs/sharing.md">your server or storage</a>. S3 and R2 links are public. This site uses no analytics scripts or tracking cookies.`,
  ],
  [
    'updates',
    'How do I get updates?',
    `In Lumado 1.0.3 or later, choose <b>Lumado → Check for Updates…</b>. Choose <b>Update</b> to install a signed update and reopen the app. For 1.0.2 or earlier, quit Lumado and Glint, open the <a href="${dmg}">Mac disk image</a> and replace Lumado in Applications. See the <a href="${release}">${version} release notes and checksum</a>. On first launch, Lumado imports your 1.0.1 or Glint library and keeps the original. Check screen access and Open at login. Reconnect hosted sharing if you use it. <a href="${repo}/blob/v${version}/README.md#upgrading-from-101-or-glint">Read the upgrade guide</a>.`,
  ],
]

const help = `<section class="wrap help" id="help"><div><h2>Getting started</h2><a href="${repo}/blob/v${version}/README.md#quick-capture">Read the Mac guide ${ic('next')}</a></div><div>${questions.map(([id, q, a]) => `<details id="${id}"><summary>${q}</summary><p>${a}</p></details>`).join('')}</div></section>`

const home = `<main id="main"><div class="masthead">${header()}<section class="hero">${headline}${frame}</section></div>${featureSection}
<section class="price-band"><div class="wrap"><div><h2>Free for personal and commercial use</h2><p>The <a href="/best-screen-capture-tool">full Mac app</a> works offline without an account. Optional hosting may cost extra.</p></div><a class="secondary" href="/compare">Compare six apps ${ic('next')}</a></div></section>
${help}</main>`

const homeSchema = graph(
  orgSchema(),
  {
    '@type': 'WebSite',
    '@id': site + '/#website',
    url: site + '/',
    name: 'Lumado',
    publisher: { '@id': site + '/#organization' },
  },
  softwareAppSchema(),
  faqSchema(questions.map(([, q, a]) => ({ q, a }))),
)

save(
  'index.html',
  page(
    '/',
    'Lumado — Free screenshot and screen recording tool for Mac',
    'Mark up a screenshot, review suggested redactions and paste it into Codex or Claude. Compare a fix side by side or record your screen. Free for Apple silicon Macs.',
    home,
    { schema: homeSchema },
  ),
)

const compareSchema = graph(
  orgSchema(),
  softwareAppSchema(),
  {
    '@type': 'WebPage',
    '@id': site + '/compare#webpage',
    url: site + '/compare',
    name: 'Compare Mac Screen Capture Tools: Lumado vs. CleanShot X, Shottr, Snagit, Zight and Loom',
    dateModified: checkedISO,
    mainEntity: {
      '@type': 'ItemList',
      name: 'Mac Screen Capture and Recording Tools Compared',
      itemListElement: apps.map((a, idx) => ({
        '@type': 'ListItem',
        position: idx + 1,
        name: a.name,
        url: a.slug ? site + '/compare/' + a.slug : site + '/best-screen-capture-tool',
      })),
    },
  },
  breadcrumbSchema([
    ['Home', '/'],
    ['Compare', '/compare'],
  ]),
  faqSchema(compareFaqs),
)

save(
  'compare.html',
  page(
    '/compare',
    'Compare Mac Screen Capture Tools — Lumado vs. CleanShot X, Shottr, Snagit, Zight & Loom',
    'Compare the first-year cost, free plans, capture tools and sharing options of Lumado, CleanShot X, Shottr, Snagit, Zight and Loom for Mac.',
    comparison(header('/compare'), download),
    { schema: compareSchema },
  ),
)

for (const comp of competitors) {
  const path = '/compare/' + comp.slug
  const h2hSchema = graph(
    orgSchema(),
    softwareAppSchema(),
    {
      '@type': 'WebPage',
      '@id': site + path + '#webpage',
      url: site + path,
      name: comp.title,
      description: comp.summary,
      dateModified: checkedISO,
      about: [{ '@id': site + '/#software' }, { '@type': 'SoftwareApplication', name: comp.name }],
    },
    breadcrumbSchema([
      ['Home', '/'],
      ['Compare', '/compare'],
      ['Lumado vs. ' + comp.name, path],
    ]),
    faqSchema(comp.faqs),
  )

  save(
    'compare/' + comp.slug + '.html',
    page(path, comp.title, comp.summary, headToHead(comp, header(path), download), {
      schema: h2hSchema,
    }),
  )
}

const bestPath = '/best-screen-capture-tool'
const bestSchema = graph(
  orgSchema(),
  softwareAppSchema(),
  {
    '@type': 'Article',
    '@id': site + bestPath + '#article',
    headline: 'Why Lumado?',
    description:
      'See how to compare a fix, review private details and record a walkthrough with Lumado. Check Mac requirements, limits and when to choose another app.',
    datePublished: '2026-12-28',
    dateModified: checkedISO,
    author: { '@id': site + '/#organization' },
    publisher: { '@id': site + '/#organization' },
    mainEntityOfPage: site + bestPath,
    image: preview,
    about: { '@id': site + '/#software' },
  },
  breadcrumbSchema([
    ['Home', '/'],
    ['Why Lumado', bestPath],
  ]),
  faqSchema(bestToolFaqs),
)

save(
  'best-screen-capture-tool.html',
  page(
    bestPath,
    'Why Lumado? Screenshots and screen recording for Mac',
    'See how to compare a fix, review private details and record a walkthrough with Lumado. Check Mac requirements, limits and when to choose another app.',
    bestToolPage(header(bestPath), download),
    { ogType: 'article', schema: bestSchema },
  ),
)

save(
  '404.html',
  page(
    '/404',
    'Page not found — Lumado',
    'Return to Lumado for Mac, get help or compare screenshot apps.',
    `${header()}<main id="main" class="wrap missing">
  <div>
    <p class="error-code">404</p>
    <h1>Page not found</h1>
    <p class="copy">Go back to <a href="/">Lumado for Mac</a> or get <a href="/#help">help installing the app</a>.</p>
    <p class="copy">You can also <a href="/best-screen-capture-tool">see what Lumado does</a> or <a href="/compare">compare capture apps</a>.</p>
  </div>
  ${download}
</main>`,
  ),
)

const sitemapPaths = [
  '/',
  '/best-screen-capture-tool',
  '/compare',
  ...competitors.map((c) => '/compare/' + c.slug),
]

save(
  'robots.txt',
  'User-agent: *\nAllow: /\n\nSitemap: ' +
    site +
    '/sitemap.xml\n# LLM-friendly documentation: ' +
    site +
    '/llms.txt\n',
)

save(
  'sitemap.xml',
  '<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">' +
    sitemapPaths
      .map((path) => `<url><loc>${site}${path}</loc><lastmod>${checkedISO}</lastmod></url>`)
      .join('') +
    '</urlset>',
)

save('llms.txt', buildLlmsTxt())
save('llms-full.txt', buildLlmsFullTxt())
