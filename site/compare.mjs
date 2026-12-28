import { ic } from './icons.mjs'
import { apps, featureGroups, honestGaps, competitors, compareFaqs, siteMeta } from './data.mjs'

function renderStatus(cell) {
  if (cell.kind === 'text') return `<strong class="st-text">${cell.note}</strong>`
  if (cell.kind === 'yes') {
    return `<span class="st st-yes">${ic('check')}<span class="sr">Yes${cell.note ? ', ' : ''}</span>${cell.note ? `<small>${cell.note}</small>` : ''}</span>`
  }
  if (cell.kind === 'no') {
    return `<span class="st st-no">${ic('cross')}<span class="sr">No${cell.note ? ', ' : ''}</span>${cell.note ? `<small>${cell.note}</small>` : ''}</span>`
  }
  return `<span class="st st-partial">${ic('partial')}<span class="sr">Partial: </span><small>${cell.note}</small></span>`
}

function priceGrid() {
  const heading = (p) =>
    p.slug
      ? `<a href="/compare/${p.slug}">${p.name}</a><small>${p.plan}</small>`
      : `<a href="/best-screen-capture-tool">${p.name}</a><small>${p.plan}</small>`
  const price = (p) => `<strong>${p.price}</strong><small>${p.period}</small>`
  const free = (p) => (p.freeUrl ? `<a href="${p.freeUrl}">${p.free}</a>` : p.free)
  const cells = (tag, value) => apps.map((p) => `<${tag}>${value(p)}</${tag}>`).join('')
  return `<table class="grid"><caption class="sr">First-year prices for one user in US dollars, before taxes</caption>
<thead><tr><th scope="col">App and plan</th>${cells('th', heading)}</tr></thead>
<tbody><tr class="cost"><th scope="row">First year</th>${cells('td', price)}</tr>
<tr><th scope="row">Free option</th>${cells('td', free)}</tr>
<tr><th scope="row">What to know</th>${cells('td', (p) => p.detail)}</tr>
<tr class="source-row"><th scope="row">Deep dive</th>${cells('td', (p) =>
    p.slug
      ? `<a class="vs-inline" href="/compare/${p.slug}" aria-label="Compare Lumado vs. ${p.name}">vs. ${p.name} ${ic('next')}</a>`
      : `<a class="vs-inline" href="/best-screen-capture-tool">Why Lumado ${ic('next')}</a>`,
  )}</tr></tbody>
</table>
<div class="mobile-prices"><h2>First-year price</h2>${apps
    .map(
      (p) =>
        `<details><summary><span>${p.name}<small>${p.plan}</small>${p.mobile ? '<small class="mobile-note">' + p.mobile + '</small>' : ''}</span><span>${price(p)}</span></summary><p>${p.detail}</p><p>Free option <b>${free(p)}</b></p><div class="mobile-links">${p.slug ? `<a class="source" href="/compare/${p.slug}">Compare Lumado vs. ${p.name}</a>` : `<a class="source" href="/best-screen-capture-tool">Why Lumado</a>`}<a class="source" href="${p.url}">Official ${p.name} pricing</a></div></details>`,
    )
    .join('')}</div>`
}

function fullFeatureMatrix() {
  const headerCells = apps
    .map((p) =>
      p.slug
        ? `<th scope="col"><a href="/compare/${p.slug}">${p.name}</a><small>${p.price}</small></th>`
        : `<th scope="col"><a href="/best-screen-capture-tool">${p.name}</a><small>${p.price}</small></th>`,
    )
    .join('')

  const sections = featureGroups
    .map((group) => {
      const rows = group.rows
        .map(
          (row) =>
            `<tr><th scope="row">${row.label}</th>${apps
              .map((app) => `<td>${renderStatus(row.values[app.id])}</td>`)
              .join('')}</tr>`,
        )
        .join('')
      return `<tbody><tr class="group-row"><th colspan="7" scope="colgroup">${group.title}</th></tr>${rows}</tbody>`
    })
    .join('')

  return `<section class="matrix-section" id="features" aria-labelledby="matrix-title">
<div class="section-head">
  <div>
    <h2 id="matrix-title">Feature-by-feature comparison</h2>
    <p class="copy">Every checkmark is verified against shipped docs and official vendor pages. Where a competitor does something Lumado does not, we call it out plainly.</p>
  </div>
  <div class="legend" aria-label="Table key">
    <span class="st st-yes">${ic('check')}<span>Included</span></span>
    <span class="st st-partial">${ic('partial')}<span>Partial or paid add-on</span></span>
    <span class="st st-no">${ic('cross')}<span>Not included</span></span>
  </div>
</div>
<div class="matrix-scroll" role="region" aria-label="Full feature comparison matrix" tabindex="0">
<table class="matrix">
<caption class="sr">Detailed feature comparison of Lumado, CleanShot X, Shottr, Snagit, Zight, and Loom</caption>
<thead><tr><th scope="col">Feature</th>${headerCells}</tr></thead>
${sections}
</table>
</div>
<p class="notes">Checked ${siteMeta.checkedDate}. Sources: <a href="${siteMeta.repo}">Lumado v${siteMeta.version}</a>, ${competitors
    .map((c) => {
      const app = apps.find((a) => a.id === c.slug)
      return `<a href="${app.url}">${c.name}</a>`
    })
    .join(', ')}.</p>
</section>`
}

function headToHeadHub() {
  return `<section class="vs-hub" id="head-to-head" aria-labelledby="hub-title">
<div class="section-head">
  <div>
    <h2 id="hub-title">Head-to-head comparisons</h2>
    <p class="copy">Pick the app you use or are evaluating to see exact feature differences, pricing over time, and where each tool wins.</p>
  </div>
  <a class="secondary" href="/best-screen-capture-tool">Why Lumado ${ic('next')}</a>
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
</section>`
}

function honestGapsSection() {
  return `<section class="gaps" id="limitations" aria-labelledby="gaps-title">
<div>
  <h2 id="gaps-title">What Lumado does not do</h2>
  <p class="copy">No single screen capture app wins every workflow. Here are the concrete places where a competitor is the better choice.</p>
</div>
<div class="gap-grid">
${honestGaps
  .map((g) => `<article><h3>${g.title}</h3><p>${g.body}</p></article>`)
  .join('')}
</div>
</section>`
}

function faqSection(title, faqs, id = 'faq') {
  return `<section class="help compare-faq" id="${id}" aria-labelledby="${id}-title">
<div>
  <h2 id="${id}-title">${title}</h2>
  <p class="copy">Direct answers verified against Lumado v${siteMeta.version} and vendor pricing on ${siteMeta.checkedDate}.</p>
</div>
<div>
${faqs
  .map(
    (f, i) =>
      `<details${i === 0 ? ' open' : ''}><summary>${f.q}</summary><p>${f.a}</p></details>`,
  )
  .join('')}
</div>
</section>`
}

export function comparison(header, download) {
  return `${header}<main class="wrap comparison" id="main">
<nav class="crumb" aria-label="Breadcrumb"><ol><li><a href="/">Home</a></li><li aria-current="page">Compare</li></ol></nav>
<div class="compare-title">
  <div>
    <h1>Compare Mac screen capture tools</h1>
    <p class="copy">Side-by-side pricing and 33 verified features across Lumado, CleanShot X, Shottr, Snagit, Zight, and Loom — including where competitors beat Lumado.</p>
  </div>
  ${download}
</div>
<section class="verdict" aria-labelledby="verdict-title">
  <h2 id="verdict-title">The short answer</h2>
  <p>Lumado is a $0 open-source Mac app built for fast annotated screenshots, automatic on-device PII redaction, before-and-after recapture comparisons, and local MP4/GIF recording with no account or subscription. Choose CleanShot X or Shottr for decorative backgrounds, Intel Macs, or a pixel ruler; choose Snagit, Zight, or Loom for Windows, Chrome extensions, instant vendor-hosted cloud links, or cloud AI video workflows.</p>
</section>
${priceGrid()}
<p class="notes">Checked ${siteMeta.checkedDate}. First-year prices in US dollars for one user, before tax. Subscriptions use annual billing; one-time prices cover the initial purchase only.</p>
${fullFeatureMatrix()}
${headToHeadHub()}
${honestGapsSection()}
<section class="choices-guide" aria-labelledby="free-title">
  <div><h2 id="free-title">What can you do for free?</h2><p class="copy">Start with the capture you need to send.</p></div>
  <div>
    <article><h3>Point out a bug to a coding agent</h3><p>Lumado can capture a scrolling page, draw attention to a broken button, and cover an email address with a solid block. Copy the edited screenshot, paste it into your chat, then <a href="/#tool-comparison">compare the fix</a> with the original. No account required.</p></article>
    <article><h3>Share a link with a teammate</h3><p><a href="https://zight.com/pricing">Zight Share</a> includes hosted links, scrolling screenshots, and annotation for free. Its built-in screenshot redaction requires a paid plan. Lumado includes redaction at no charge. For links, you supply your own server or storage, which may cost extra. <a href="/compare/zight">Read Lumado vs. Zight</a>.</p></article>
    <article><h3>Walk someone through a problem</h3><p><a href="https://www.loom.com/pricing">Loom Starter</a> includes up to 25 videos per person and five minutes per recording. Lumado saves unlimited MP4s and 60-second GIFs locally. <a href="/compare/loom">Read Lumado vs. Loom</a>, or use built-in <a href="https://support.apple.com/guide/mac-help/take-a-screenshot-mh26782/mac">macOS Screenshot</a> for basic clips.</p></article>
    <article><h3>Capture a long page</h3><p>Choose <a href="/#tool-quickcapture">Scroll in Lumado</a> and scroll down in overlapping steps. <a href="/compare/cleanshot-x">CleanShot X</a>, <a href="/compare/shottr">Shottr</a>, and <a href="/compare/snagit">Snagit</a> also offer scrolling capture and markup.</p></article>
  </div>
</section>
${faqSection('Comparison questions', compareFaqs)}
</main>`
}

export function headToHead(comp, header, download) {
  const rivalApp = apps.find((a) => a.id === comp.slug)
  const lumadoApp = apps[0]
  const others = competitors.filter((c) => c.slug !== comp.slug)

  const tableSections = featureGroups
    .map((group) => {
      const rows = group.rows
        .map(
          (row) =>
            `<tr><th scope="row">${row.label}</th><td>${renderStatus(row.values.lumado)}</td><td>${renderStatus(row.values[comp.slug])}</td></tr>`,
        )
        .join('')
      return `<tbody><tr class="group-row"><th colspan="3" scope="colgroup">${group.title}</th></tr>${rows}</tbody>`
    })
    .join('')

  return `${header}<main class="wrap comparison h2h" id="main">
<nav class="crumb" aria-label="Breadcrumb"><ol><li><a href="/">Home</a></li><li><a href="/compare">Compare</a></li><li aria-current="page">Lumado vs. ${comp.name}</li></ol></nav>
<div class="compare-title">
  <div>
    <h1>Lumado vs. ${comp.name}</h1>
    <p class="copy">${comp.pricingSummary}</p>
  </div>
  ${download}
</div>

<section class="verdict" aria-labelledby="h2h-verdict">
  <h2 id="h2h-verdict">Bottom line</h2>
  <p>${comp.verdict}</p>
</section>

<section class="snap-cards" aria-label="Pricing overview">
  <div class="snap-card snap-lumado">
    <h3>Lumado</h3>
    <div class="snap-price"><strong>${lumadoApp.price}</strong><span>${lumadoApp.period}</span></div>
    <p>${lumadoApp.detail}</p>
    <p class="snap-meta">Free tier: <b>${lumadoApp.free}</b></p>
  </div>
  <div class="snap-card">
    <h3>${comp.name}</h3>
    <div class="snap-price"><strong>${rivalApp.price}</strong><span>${rivalApp.period} (${rivalApp.plan})</span></div>
    <p>${rivalApp.detail}</p>
    <p class="snap-meta">Free tier: <b>${rivalApp.free}</b></p>
    <a class="source" href="${rivalApp.url}">Official ${comp.name} pricing ${ic('next')}</a>
  </div>
</section>

<section class="matrix-section" aria-labelledby="h2h-table-title">
  <div class="section-head">
    <div>
      <h2 id="h2h-table-title">Feature comparison: Lumado vs. ${comp.name}</h2>
      <p class="copy">Checked ${siteMeta.checkedDate} against Lumado v${siteMeta.version} and official ${comp.name} documentation.</p>
    </div>
    <div class="legend" aria-label="Table key">
      <span class="st st-yes">${ic('check')}<span>Included</span></span>
      <span class="st st-partial">${ic('partial')}<span>Partial or paid</span></span>
      <span class="st st-no">${ic('cross')}<span>Not included</span></span>
    </div>
  </div>
  <table class="matrix h2h-matrix">
    <caption class="sr">Feature-by-feature comparison of Lumado and ${comp.name}</caption>
    <thead>
      <tr>
        <th scope="col">Feature</th>
        <th scope="col">Lumado<small>${lumadoApp.price}</small></th>
        <th scope="col">${comp.name}<small>${rivalApp.price}</small></th>
      </tr>
    </thead>
    ${tableSections}
  </table>
</section>

<section class="split-pros" aria-labelledby="pros-title">
  <h2 id="pros-title" class="sr">Strengths of each app</h2>
  <div class="pro-col pro-lumado">
    <h3>Where Lumado wins</h3>
    <ul>${comp.lumadoWins.map((item) => `<li>${item}</li>`).join('')}</ul>
  </div>
  <div class="pro-col pro-rival">
    <h3>Where ${comp.name} is better</h3>
    <ul>${comp.rivalWins.map((item) => `<li>${item}</li>`).join('')}</ul>
  </div>
</section>

<section class="decision-band" aria-labelledby="decide-title">
  <h2 id="decide-title">Which one should you pick?</h2>
  <div class="decision-grid">
    <article><h3>Choose Lumado if</h3><p>${comp.chooseLumado}</p></article>
    <article><h3>Choose ${comp.name} if</h3><p>${comp.chooseRival}</p></article>
  </div>
</section>

${faqSection(`Lumado vs. ${comp.name} questions`, comp.faqs)}

<section class="more-vs" aria-labelledby="more-vs-title">
  <div class="section-head">
    <div>
      <h2 id="more-vs-title">More head-to-head comparisons</h2>
      <p class="copy">Explore how Lumado stacks up against every major screen capture tool, or return to the <a href="/compare">full 6-app matrix</a>.</p>
    </div>
    <a class="secondary" href="/best-screen-capture-tool">Why Lumado ${ic('next')}</a>
  </div>
  <div class="vs-list">
    ${others
      .map((o) => {
        const app = apps.find((a) => a.id === o.slug)
        return `<a class="vs-row" href="/compare/${o.slug}">
      <span class="vs-main">
        <strong>Lumado vs. ${o.name}</strong>
        <span class="vs-desc">${o.shortDesc}</span>
      </span>
      <span class="vs-price">$0 vs. ${app.price}<small>${app.period}</small></span>
      <span class="vs-go" aria-hidden="true">${ic('next')}</span>
    </a>`
      })
      .join('')}
  </div>
</section>
</main>`
}
