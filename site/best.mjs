import { ic } from './icons.mjs'
import { apps, competitors, honestGaps, bestToolFaqs, siteMeta } from './data.mjs'

const pillars = [
  {
    id: 'coding-loop',
    title: 'Check the fix in the same spot',
    body:
      'Circle the button covering the price. After the fix, choose <b>Recapture</b> on the same display. <b>Compare</b> puts both versions side by side or stacked. Choose <b>Copy both</b> to paste one labeled PNG into a review.',
    img: '/assets/comparison.webp',
    alt: 'Lumado’s PNG export shows a button covering a booking total before the fix and the full price after it',
  },
  {
    id: 'privacy-review',
    title: 'Check for private details',
    body:
      'Run <b>Review privacy</b> on a screenshot. Lumado looks for email addresses, phone numbers, card numbers and IPv4 addresses on your Mac. Check the suggestions, select what to cover and apply <b>Redact</b>. Look for anything it missed before you share. Your original stays in the library.',
    img: '/assets/privacy.webp',
    alt: 'Lumado local privacy review flagging an email address and phone number for opaque redaction',
  },
  {
    id: 'spotlight-markup',
    title: 'Point to the detail that matters',
    body:
      'Draw a box with <b>Spotlight</b> to dim everything around a button or line of text. Add an arrow or number the steps in a walkthrough. You can move or undo your marks later. For sensitive text, use solid redaction.',
    img: '/assets/spotlight.webp',
    alt: 'Lumado annotation editor highlighting a section with Spotlight',
  },
  {
    id: 'native-recording',
    title: 'Show the steps in a recording',
    body:
      'Record an MP4 with optional microphone, system audio and camera. A cursor halo and click zoom help people follow the pointer. Trim a copy or add captions. For a shorter example, record a silent GIF up to 60 seconds.',
    img: '/assets/recorder.webp',
    alt: 'Lumado screen recorder panel with area, audio, camera bubble, and click-zoom options',
  },
  {
    id: 'scrolling-library',
    title: 'Find a line in a long conversation',
    body:
      'Choose <b>Scroll</b> and scroll by hand, leaving part of the previous view on screen. Lumado stitches the overlapping images together. Later, search the library for a word it recognized in the screenshot. Text recognition runs on your Mac.',
    img: '/assets/quickcapture.webp',
    alt: 'Lumado Quick Capture panel with screenshot, annotate, record, GIF, scroll, and search controls',
  },
]

const specs = [
  ['Price and license', 'Free for personal and commercial use. The Mac app uses GPLv3 and the optional server uses AGPLv3.'],
  ['System requirements', 'Apple silicon and macOS 15 or later. Built with SwiftUI and AppKit.'],
  ['Account and analytics', 'Capture, edit and search offline without an account or subscription. The app collects no analytics.'],
  ['Capture modes', 'Select a region, window or display. Pin a capture above other windows. Scrolling stops at 24,000 pixels tall or 36 megapixels, whichever comes first.'],
  ['Markup and privacy', '14 editor tools, including Select, Crop, Spotlight and Redact. Privacy suggestions need your review. Blur and pixelation can leave details readable.'],
  ['Video and GIF', 'MP4 recording depends on available disk space. Lumado can try to recover an interrupted recording. Import or export SRT captions. On-device transcription requires a supported Mac running macOS 26 or later and a language model. GIFs are silent and limited to 60 seconds.'],
  ['Optional link sharing', 'Use your own S3 or Cloudflare R2 storage for public links. Run the Lumado server with Docker and PostgreSQL for passwords, expiry dates, replacement uploads and timestamped comments.'],
]

export function bestToolPage(header, download) {
  return `${header}<main class="wrap comparison pillar" id="main">
<nav class="crumb" aria-label="Breadcrumb"><ol><li><a href="/">Home</a></li><li aria-current="page">Why Lumado</li></ol></nav>

<div class="compare-title">
  <div>
    <h1>Why <em>Lumado</em>?</h1>
    <p class="copy">Show a teammate what broke, then capture the same spot to check the fix. Lumado keeps the originals and your edits on your Mac. It’s free and open source.</p>
  </div>
  ${download}
</div>

<section class="pillar-list" aria-labelledby="reasons-title">
  <h2 id="reasons-title">Five ways to use Lumado</h2>
  ${pillars
    .map(
      (p) => `<article class="pillar-row" id="${p.id}">
    <div class="pillar-text">
      <h3>${p.title}</h3>
      <p>${p.body}</p>
    </div>
    <figure><img src="${p.img}" alt="${p.alt}" loading="lazy"></figure>
  </article>`,
    )
    .join('')}
</section>

<section class="specs-section" id="specs" aria-labelledby="specs-title">
  <div class="section-head">
    <div>
      <h2 id="specs-title">Lumado at a glance</h2>
      <p class="copy">Mac version ${siteMeta.version}. Read the source on <a href="${siteMeta.repo}">GitHub</a>.</p>
    </div>
    <a class="secondary" href="/compare">Compare six apps ${ic('next')}</a>
  </div>
  <table class="matrix spec-table">
    <caption class="sr">Technical specifications and capabilities of Lumado for Mac</caption>
    <thead><tr><th scope="col">Area</th><th scope="col">Lumado v${siteMeta.version}</th></tr></thead>
    <tbody>
      ${specs.map(([k, v]) => `<tr><th scope="row">${k}</th><td>${v}</td></tr>`).join('')}
    </tbody>
  </table>
</section>

<section class="gaps" id="honest-fit" aria-labelledby="fit-title">
  <div>
    <h2 id="fit-title">When another tool is a better fit</h2>
    <p class="copy">Your hardware and the way you share captures may narrow the choice.</p>
  </div>
  <div class="gap-grid">
    ${honestGaps.map((g) => `<article><h3>${g.title}</h3><p>${g.body}</p></article>`).join('')}
  </div>
</section>

<section class="more-vs" aria-labelledby="compare-links-title">
  <div class="section-head">
    <div>
      <h2 id="compare-links-title">Compare with another app</h2>
      <p class="copy">Check first-year prices, free options and differences in how each app works.</p>
    </div>
    <a class="secondary" href="/compare">Compare all 6 apps ${ic('next')}</a>
  </div>
  <div class="vs-list">
    ${competitors
      .map((c) => {
        const app = apps.find((a) => a.id === c.slug)
        return `<a class="vs-row" href="/compare/${c.slug}">
      <span class="vs-main">
        <strong>Lumado vs. ${c.name}</strong>
        <span class="vs-desc">${c.shortDesc}</span>
      </span>
      <span class="vs-price">$0 vs. ${app.price}<small>${app.period}</small></span>
      <span class="vs-go" aria-hidden="true">${ic('next')}</span>
    </a>`
      })
      .join('')}
  </div>
</section>

<section class="help compare-faq" id="faq" aria-labelledby="pillar-faq-title">
  <div>
    <h2 id="pillar-faq-title">Common questions</h2>
    <p class="copy">Cost, privacy and alternatives for Mac.</p>
  </div>
  <div>
    ${bestToolFaqs
      .map(
        (f, i) =>
          `<details${i === 0 ? ' open' : ''}><summary>${f.q}</summary><p>${f.a}</p></details>`,
      )
      .join('')}
  </div>
</section>
</main>`
}
