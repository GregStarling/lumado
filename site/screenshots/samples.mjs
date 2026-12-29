// Fictional *inputs* for the real Mac editor. The app supplies its own controls and markup.
import { createRequire } from 'node:module'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
const require = createRequire(new URL('../../server/package.json', import.meta.url))
const { chromium } = require('playwright')
const lake = readFileSync(new URL('./lake.webp', import.meta.url)).toString('base64')
const styles = `<style>
*{box-sizing:border-box}
body{margin:0;font:32px system-ui;color:#102e2b;letter-spacing:-.025em;background:#faf9f5}
main{width:820px;height:444px;position:relative}
.photo{background:linear-gradient(35deg,#032421c9,transparent 70%),url(data:image/webp;base64,${lake}) center 49%/cover;color:white}
.cover{height:303px;display:flex;align-items:start;justify-content:end;flex-direction:column;padding:40px 44px}
h1{font:normal 86px/1 Georgia;letter-spacing:-.05em;margin:0 0 14px}
footer{display:flex;align-items:center;height:141px;padding:0 44px;justify-content:space-between}
strong{font-size:48px;position:absolute;right:188px;letter-spacing:-.04em}
.fixed strong{right:303px}
b{display:block;background:#114d42;color:white;border-radius:17px;padding:18px 35px;z-index:1;font-weight:600}
.trail{display:flex;flex-direction:column;align-items:start;justify-content:center;padding-left:58px}
.trail b{background:#fff;color:#123d33;margin-top:22px}
.meet{background-image:url(data:image/webp;base64,${lake});background-position:50% 69%}
.series{display:flex;justify-content:space-around;height:306px;align-items:end;text-align:center;margin:18px 28px 0}
i{background:#2361d3;width:60px;display:block;margin-bottom:8px}
h2{font-size:46px;margin:0;color:#11233b;padding:30px 0 0 48px}
.bill{padding:36px 55px}
.bill div{display:flex;justify-content:space-between;padding:24px 0;border-top:2px solid #c0cfc9}
.bill h1{font-size:65px}
</style>`
const booking = `<div class="cover photo"><h1>Casa Lago</h1>Dolomites, Italy</div>
<footer>Stay total<strong>$684.00</strong><b>Book now</b></footer>`
const samples = {
  booking,
  fixed: booking,
  chart:
    '<h2>Weekly bookings</h2><div class="series">' +
    [164, 216, 158, 90, 240, 196, 230]
      .map((n, i) => `<div><i style="height:${n}px"></i>${'MTWTFSS'[i]}</div>`)
      .join('') +
    '</div>',
  'photo meet': '',
  'photo trail': '<h1>Lago di Braies</h1><b>View trail map</b>',
  receipt: `<div class="bill"><h1>Casa Lago</h1><div>Invoice #4821<span>Paid</span></div>
    <div>Account<span>Sample account</span></div><div>Total<span>$684.00</span></div></div>`,
}
const browser = await chromium.launch({ executablePath: process.env.LUMADO_CHROMIUM })
try {
  const page = await browser.newPage({
    viewport: { width: 820, height: 444 },
    deviceScaleFactor: 2,
  })
  for (const [classes, content] of Object.entries(samples)) {
    await page.setContent(
      `<!doctype html><meta charset="utf-8">${styles}<main class="${classes}">${content}</main>`,
    )
    await page.screenshot({
      path: join(process.env.SAMPLE_ROOT, 'inputs', classes.split(' ').pop() + '.png'),
    })
  }
} finally {
  await browser.close()
}
