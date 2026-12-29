// Capture a static link preview from the built homepage and its real Mac example.
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'
const require = createRequire(new URL('../../server/package.json', import.meta.url))
const { chromium } = require('playwright')
const browser = await chromium.launch({ executablePath: process.env.LUMADO_CHROMIUM })
try {
  const page = await browser.newPage({
    viewport: { width: 1200, height: 630 },
    reducedMotion: 'reduce',
  })
  await page.route('**/*', (route) => {
    const { hostname, pathname } = new URL(route.request().url())
    if (hostname !== 'lumado.test') return route.abort()
    return route.fulfill({ path: fileURLToPath(new URL('../dist' + pathname, import.meta.url)) })
  })
  await page.goto('https://lumado.test/index.html')
  await page.addStyleTag({
    content: `
      body { --width: 91%; }
      .masthead { height: 630px; display: grid; align-items: center; border: 0; }
      header, .actions, .controls, .hero + *, footer { display: none; }
      .lead .brand { margin: 0 0 38px -5px; font-size: 32px; }
      .lead .brand img { width: 63px; height: 63px; }
      .hero { padding: 0; }
      .hero h1 { font-size: 57px; }
      .lead p { font-size: 24px; margin: 32px 0 0; }
      .example figcaption { margin-right: 0; font-size: 22px; }
    `,
  })
  await page.evaluate(async () => {
    document.querySelector('.lead').prepend(document.querySelector('header .brand'))
    document.querySelector('.lead p').textContent = 'Free screenshots and recording for Mac.'
    await document.fonts.ready
    await Promise.all(
      [...document.querySelectorAll('.lead img, .example.active img')].map((img) => img.decode()),
    )
  })
  await page.screenshot({
    path: fileURLToPath(new URL('../assets/social.jpg', import.meta.url)),
    quality: 94,
  })
} finally {
  await browser.close()
}
