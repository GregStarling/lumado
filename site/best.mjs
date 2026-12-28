import { ic } from './icons.mjs'
import { apps, competitors, honestGaps, bestToolFaqs, siteMeta } from './data.mjs'

const pillars = [
  {
    id: 'coding-loop',
    title: 'Built for the capture, annotate, recapture, and verify loop',
    body: 'Most screen capture apps stop after you take one screenshot. Real product work is a loop: you spot a UI bug, show your coding agent or teammate what is wrong, wait for the fix, and check whether the fix actually worked. Lumado remembers the exact region you captured so you can click Recapture, compare Before (v1) and After (v2) side by side or stacked in one labeled PNG, and paste both straight into Claude, Codex, Slack, or a pull request.',
    img: '/assets/comparison.webp',
    alt: 'Lumado comparing a screenshot before and after a UI fix side by side',
  },
  {
    id: 'privacy-review',
    title: 'Automatic on-device privacy review before anything leaves your Mac',
    body: 'Pasting screenshots into AI chats, issue trackers, or team channels makes accidental data leaks easy. Lumado scans every capture locally on your Mac with Apple Vision OCR to spot email addresses, phone numbers, Luhn-validated card numbers, and IPv4 addresses—even across tall scrolling captures. Toggle suggestions and apply solid opaque redaction blocks in one undoable step, while keeping your original editable in the local library.',
    img: '/assets/privacy.webp',
    alt: 'Lumado local privacy review flagging an email address and phone number for opaque redaction',
  },
  {
    id: 'spotlight-markup',
    title: 'Focused markup that points straight to the detail',
    body: 'Fourteen native annotation tools—arrows, shapes, text, numbered steps, highlighter, blur, pixelate, solid redact, crop, and Spotlight—run at full Retina clarity in normalized coordinates. Spotlight dims everything outside one or more bright callout boxes so reviewers see the exact button, chart bar, or log line in half a second without reading a paragraph of explanation.',
    img: '/assets/spotlight.webp',
    alt: 'Lumado annotation editor highlighting a section with Spotlight',
  },
  {
    id: 'native-recording',
    title: 'Hardware-accelerated MP4, animated GIFs, click zoom, and local captions',
    body: 'When a still image misses the reproduction steps, Lumado records directly through macOS ScreenCaptureKit with system audio, microphone, a circular webcam bubble, cursor halo, and zoom on clicks. Animated GIFs use a bundled two-pass FFmpeg palette up to 60 seconds. Interrupted recordings recover cleanly from segmented takes, trimming keeps the original intact, and supported macOS 26 Macs can transcribe and burn in captions without uploading audio to the cloud.',
    img: '/assets/recorder.webp',
    alt: 'Lumado screen recorder panel with area, audio, camera bubble, and click-zoom options',
  },
  {
    id: 'scrolling-library',
    title: 'Scrolling screenshots and a searchable local OCR library',
    body: 'Capture long chat threads, docs, or dashboards in manual overlapping steps up to 24,000 pixels tall (or 36 megapixels) with overlap verification. Every image in your local SQLite library is indexed with on-device OCR so you can search past captures by any word visible inside the screenshot—offline, without syncing your screen history to a vendor server.',
    img: '/assets/quickcapture.webp',
    alt: 'Lumado Quick Capture panel with screenshot, annotate, record, GIF, scroll, and search controls',
  },
]

const specs = [
  ['Price and license', '$0 for personal and commercial use. GPLv3 Mac app; AGPLv3 optional server.'],
  ['System requirements', 'Apple silicon Mac running macOS 15 (Sequoia) or later. Native Swift (AppKit + SwiftUI).'],
  ['Account and telemetry', 'No account, no subscription, no analytics scripts, works 100% offline by default.'],
  ['Capture modes', 'Region (frozen screen + arrow-key nudging), window, full display, pinned floating preview, manual scrolling up to 24,000 px / 36 MP.'],
  ['Markup and privacy', '14 annotation tools including Spotlight, numbered steps, blur, pixelate, solid opaque redact, and automatic on-device PII scan.'],
  ['Video and GIF', 'ScreenCaptureKit H.264/AAC MP4 (unlimited length, click zoom, cursor halo, trim, crash recovery), 60s two-pass GIF, local macOS 26+ captions / SRT.'],
  ['Optional link sharing', 'Direct BYO S3 / Cloudflare R2 upload, or self-hosted Docker + PostgreSQL server with private/password links, expiry, revision replacement, and timestamped comments.'],
]

export function bestToolPage(header, download) {
  return `${header}<main class="wrap comparison pillar" id="main">
<nav class="crumb" aria-label="Breadcrumb"><ol><li><a href="/">Home</a></li><li aria-current="page">Why Lumado</li></ol></nav>

<div class="compare-title">
  <div>
    <h1>Why Lumado is the best screen capture tool for Mac</h1>
    <p class="copy">A native Apple silicon screenshot, annotation, privacy redaction, and screen recording app that costs $0, stays offline by default, and solves the real before-and-after review workflow.</p>
  </div>
  ${download}
</div>

<section class="verdict" aria-labelledby="pillar-summary">
  <h2 id="pillar-summary">The short answer</h2>
  <p>Lumado combines what normally takes two or three paid Mac apps—annotated scrolling screenshots, automatic on-device PII redaction, searchable OCR history, before-and-after side-by-side recapture comparisons, and hardware-accelerated MP4/GIF recording with click zoom—into one $0 open-source native app. It requires no account, no subscription, and never uploads your screen to a third-party cloud unless you explicitly configure your own storage or self-hosted server.</p>
</section>

<section class="pillar-list" aria-labelledby="reasons-title">
  <h2 id="reasons-title">Five reasons Lumado stands apart</h2>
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
      <p class="copy">Verified against Lumado v${siteMeta.version} (${siteMeta.checkedDate}). Full source code is public on <a href="${siteMeta.repo}">GitHub</a>.</p>
    </div>
    <a class="secondary" href="/compare">Full 6-app matrix ${ic('next')}</a>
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
    <p class="copy">Being the best tool for Apple silicon Mac workflows does not mean being the right tool for every setup. We are upfront about our boundaries.</p>
  </div>
  <div class="gap-grid">
    ${honestGaps.map((g) => `<article><h3>${g.title}</h3><p>${g.body}</p></article>`).join('')}
  </div>
</section>

<section class="more-vs" aria-labelledby="compare-links-title">
  <div class="section-head">
    <div>
      <h2 id="compare-links-title">See how Lumado compares head to head</h2>
      <p class="copy">Inspect every checkmark, price, and trade-off against the five most popular alternatives.</p>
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
    <p class="copy">Straight answers on pricing, privacy, and how Lumado compares to built-in and paid tools.</p>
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
