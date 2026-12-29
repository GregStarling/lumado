import { comparisonLinks, faqSection } from './compare.mjs'
import { capture } from './screenshots/images.mjs'
import { ic } from './icons.mjs'
import { honestGaps, bestToolFaqs, siteMeta } from './data.mjs'

const pillars = [
  {
    id: 'coding-loop',
    title: 'Check the fix in the same spot',
    body: 'Circle the button covering the price. After the fix, choose <b>Recapture</b> on the same display. <b>Compare</b> puts both versions side by side or stacked. Choose <b>Copy both</b> to paste one labeled PNG into a review.',
    img: 'comparison',
    alt: 'Lumado’s PNG export shows a button covering a booking total before the fix and the full price after it',
  },
  {
    id: 'privacy-review',
    title: 'Check for private details',
    body: 'Lumado scans screenshots on your Mac for possible email addresses, phone numbers, card numbers and IPv4 addresses. Open <b>Review privacy</b> to select the matches to redact. Check for anything it missed before you share. Your original stays in the library.',
    img: 'privacy',
    alt: 'Lumado local privacy review flagging an email address and phone number for opaque redaction',
  },
  {
    id: 'spotlight-markup',
    title: 'Point to the detail that matters',
    body: 'Draw a box with <b>Spotlight</b> to dim everything around a button or line of text. Add an arrow or number the steps in a walkthrough. You can move or undo your marks later. For sensitive text, use solid redaction.',
    img: 'spotlight',
    alt: 'Lumado annotation editor highlighting a section with Spotlight',
  },
  {
    id: 'native-recording',
    title: 'Show the steps in a recording',
    body: 'Record an MP4 with optional microphone, system audio and camera. A cursor halo and click zoom help people follow the pointer. Trim a copy or add captions. For a shorter example, record a silent GIF up to 60 seconds.',
    img: 'recorder',
    alt: 'Lumado screen recorder panel with area, audio, camera bubble, and click-zoom options',
  },
  {
    id: 'scrolling-library',
    title: 'Find a line in a long conversation',
    body: 'Choose <b>Scroll</b> and select the page. With Accessibility access, Lumado scrolls to the bottom and joins the views into one screenshot. Choose <b>Done</b> to stop early or press <b>Esc</b> to cancel. You can also scroll by hand. Later, search the library for a word it recognized in the screenshot. Text recognition runs on your Mac.',
    img: 'quickcapture',
    alt: 'Lumado Quick Capture panel with screenshot, annotate, record, GIF, scroll, and search controls',
  },
]

const specs = [
  [
    'Price and license',
    'Free for personal and commercial use. The Mac app uses GPLv3 and the optional server uses AGPLv3.',
  ],
  ['System requirements', 'Apple silicon and macOS 15 or later. Built with SwiftUI and AppKit.'],
  [
    'Account and analytics',
    'Capture, edit and search offline without an account or subscription. The Mac app collects no analytics.',
  ],
  [
    'Capture modes',
    'Capture a region, a window or a display. Pin the image above other windows. The scrolling limit is 24,000 pixels tall or 36 megapixels, whichever comes first.',
  ],
  [
    'Markup and privacy',
    '14 editor tools, including Select, Crop, Spotlight and Redact. Privacy suggestions need your review. Blur and pixelation can leave details readable.',
  ],
  [
    'Video and GIF',
    `Record an MP4 as disk space allows or a silent GIF up to 60 seconds. Lumado can <a href="${siteMeta.repo}/blob/v${siteMeta.version}/docs/recording.md">try to recover interrupted recordings</a>. Import or export SRT captions. Local transcription needs a supported Mac on macOS 26 or later and an installed model for the current language.`,
  ],
  [
    'Optional link sharing',
    `Create public file links with your own S3 or Cloudflare R2 storage. <a href="${siteMeta.repo}/blob/v${siteMeta.version}/docs/sharing.md">Run the Lumado server</a> with Docker and PostgreSQL for private links, passwords, expiry dates, replacement uploads and timestamped comments.`,
  ],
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
    <figure>${capture(p.img, p.alt)}</figure>
  </article>`,
    )
    .join('')}
</section>

<section class="specs-section" id="specs" aria-labelledby="specs-title">
  <div class="section-head">
    <div>
      <h2 id="specs-title">Lumado at a glance</h2>
      <p class="copy">Read the <a href="${siteMeta.repo}/tree/v${siteMeta.version}">source for Lumado ${siteMeta.version}</a> on GitHub.</p>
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
      <p class="copy">Compare Lumado at $0 with the first-year prices and free options below.</p>
    </div>
    <a class="secondary" href="/compare">Compare all 6 apps ${ic('next')}</a>
  </div>
  ${comparisonLinks()}
</section>

${faqSection('Common questions', bestToolFaqs, 'Cost, privacy and alternatives for Mac.')}
</main>`
}
