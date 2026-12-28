const plans = [
  {
    name: 'Lumado',
    plan: 'Full Mac app',
    price: '$0',
    period: 'No subscription',
    free: 'All local tools',
    detail: 'Recapture the same area, mark it up, and compare both versions side by side.',
    url: 'https://github.com/GregStarling/lumado#editing-a-capture',
  },
  {
    name: 'CleanShot X',
    plan: 'Basic',
    price: '$35',
    period: 'One time',
    free: 'No standalone free plan listed',
    detail: 'One year of updates and 1 GB of cloud storage. Renew updates separately.',
    url: 'https://cleanshot.com/pricing',
  },
  {
    name: 'Shottr',
    mobile: 'Free for personal use',
    plan: 'Basic',
    price: '$12',
    period: 'One time',
    free: 'Personal use with reminders',
    detail:
      'A license covers commercial use. Personal users can continue free after reminders start.',
    url: 'https://shottr.cc/purchase.html',
  },
  {
    name: 'Snagit',
    mobile: 'Free trial',
    plan: 'Individual',
    price: '$39',
    period: 'Per year',
    free: 'Free trial',
    detail: 'Annual subscription for one user. Also bundled with Camtasia plans.',
    url: 'https://www.techsmith.com/store/snagit',
  },
  {
    name: 'Zight',
    mobile: 'Share is free',
    plan: 'Create',
    price: '$119.40',
    period: 'Per year',
    free: 'Share plan',
    detail:
      '$9.95 a month billed annually. Includes built-in screenshot redaction and link sharing.',
    url: 'https://zight.com/pricing',
  },
  {
    name: 'Loom',
    mobile: 'Starter is free',
    plan: 'Business',
    price: '$180',
    period: 'Per year',
    free: 'Starter plan',
    detail: 'Unlimited video recording. Monthly billing is also available at $18 per user.',
    url: 'https://www.loom.com/pricing',
  },
]
function priceGrid() {
  const heading = (p) =>
    `<a href="${p.url}" aria-label="${p.name} plan details">${p.name}</a><small>${p.plan}</small>`
  const price = (p) => `<strong>${p.price}</strong><small>${p.period}</small>`
  const free = (p) =>
    p.name === 'Snagit'
      ? `<a href="https://support.techsmith.com/hc/en-us/articles/360021040791-Snagit-Enter-My-Software-Key">${p.free}</a>`
      : p.free
  const cells = (tag, value) => plans.map((p) => `<${tag}>${value(p)}</${tag}>`).join('')
  return `<table class="grid"><caption class="sr">Prices for one user in US dollars, before taxes</caption>
 <thead><tr><th scope="col">App and plan</th>${cells('th', heading)}</tr></thead>
 <tbody><tr class="cost"><th scope="row">First year</th>${cells('td', price)}</tr>
 <tr><th scope="row">Free option</th>${cells('td', free)}</tr><tr><th scope="row">What to know</th>${cells('td', (p) => p.detail)}</tr></tbody>
 </table>
 <div class="mobile-prices"><h2>First year</h2>${plans.map((p) => `<details><summary><span>${p.name}<small>${p.plan}</small>${p.mobile ? '<small class="mobile-note">' + p.mobile + '</small>' : ''}</span><span>${price(p)}</span></summary><p>${p.detail}</p><p>Free option <b>${free(p)}</b></p><a class="source" href="${p.url}">See ${p.name} details</a></details>`).join('')}</div>`
}
export function comparison(header, download) {
  return `${header}<main class="wrap comparison" id="main">
 <div class="compare-title"><div><h1>Compare screenshot tools</h1><p class="copy">First-year prices in US dollars for one user, before tax.</p></div>${download}</div>
 ${priceGrid()}
 <p class="notes">Checked December 28, 2026. Subscriptions use annual billing for one user. One-time prices include the initial purchase only.</p>
 <section class="choices-guide">
 <div><h2>What can you do for free?</h2><p class="copy">Start with the screenshot you need to send.</p></div>
 <div>
 <article><h3>Point out a bug to a coding agent</h3><p>Lumado can capture a scrolling page, draw attention to a broken button, and cover an email address with a solid block. Copy the edited screenshot, paste it into your chat, then <a href="/#tool-comparison">compare the fix</a> with the original. No account required.</p></article>
 <article><h3>Share a link with a teammate</h3><p><a href="https://zight.com/pricing">Zight Share</a> includes hosted links, scrolling screenshots, and annotation for free. Its built-in screenshot redaction requires a paid plan. Lumado includes redaction at no charge. For links, you supply your own server or storage, which may cost extra.</p></article>
 <article><h3>Walk someone through a problem</h3><p><a href="https://www.loom.com/pricing">Loom Starter</a> includes up to 25 videos per person and five minutes per recording. Lumado saves MP4s and GIFs locally. If you just need a quick recording, <a href="https://support.apple.com/guide/mac-help/take-a-screenshot-mh26782/mac">macOS Screenshot</a> is already on your Mac.</p></article>
 <article><h3>Capture a long page</h3><p>Choose <a href="/#tool-quickcapture">Scroll in Lumado</a> and scroll down in overlapping steps. <a href="https://cleanshot.com/features">CleanShot X</a>, <a href="https://shottr.cc/">Shottr</a>, and <a href="https://www.techsmith.com/snagit/">Snagit</a> also offer scrolling capture and markup.</p></article>
 </div></section>
 </main>`
}
