import { chromium } from 'playwright'
import { fixture } from './fixture.mjs'
import { randomUUID } from 'node:crypto'
import { mkdir } from 'node:fs/promises'
import { execFileSync } from 'node:child_process'
import { join } from 'node:path'
import sharp from 'sharp'
import assert from 'node:assert/strict'
const demo = await fixture({ s3: !!process.env.LUMADO_TEST_S3 })
let browser
const errors = []
try {
  browser = await chromium.launch({
    executablePath: process.env.LUMADO_CHROMIUM,
    headless: true,
  })
  const desktop = { width: 1290, height: 890 },
    phone = { width: 390, height: 850 }
  const page = await browser.newPage({
    viewport: desktop,
    colorScheme: 'light',
  })
  page.setDefaultTimeout(8000)
  page.on('pageerror', (err) => {
    errors.push(err.message)
    console.error(err.message)
  })
  page.on('console', (msg) => {
    if (msg.type() === 'error' && !msg.text().includes('401')) console.log('Console', msg.text())
  })
  const click = (name) => page.getByRole('button', { name, exact: true }).click()
  const fill = (label, v) => page.getByLabel(label).fill(v)
  const text = (t) => page.getByText(t, { exact: true }).first().waitFor()
  async function inspect(name) {
    if (process.env.LUMADO_RENDER) {
      await mkdir(process.env.LUMADO_RENDER, { recursive: true })
      await page.screenshot({
        path: join(process.env.LUMADO_RENDER, name + '.png'),
        fullPage: true,
      })
    }
    assert.equal(
      await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
      true,
      'Overflow in ' + name,
    )
    console.log('Verified ' + name)
  }
  await page.goto(demo.origin)
  await text('Set up Lumado')
  await inspect('setup')
  const pass = randomUUID()
  await fill('Display name', 'Harper Mills')
  await fill('Email', 'team@example.com')
  await fill('Password', pass)
  await click('Create administrator')
  await text('Your library is ready')
  await inspect('library-empty')
  await page.getByRole('link', { name: 'Connect your Mac' }).click()
  await fill('Device name', 'Studio Mac')
  await click('Create access token')
  await text('Save this token now. It is shown only once.')
  await click('Create invitation link')
  await text('Invitation link')
  await inspect('settings')
  await page.getByRole('link', { name: 'Library' }).click()
  await text('Your library is ready')
  await click('Upload capture')
  const scene =
    '<svg width="900" height="560" xmlns="http://www.w3.org/2000/svg"><rect width="900" height="560" fill="#101e2d"/><rect x="35" y="35" width="830" height="490" rx="18" fill="#f5ece2"/><g font-family="sans-serif" fill="#193338"><text x="83" y="110" font-size="25">Harbor · Coastal trails</text><text x="83" y="193" font-size="47" font-weight="bold">Morning by the coast</text></g><circle cx="550" cy="303" r="80" fill="#f8b56c"/><path d="M35 380L235 248L520 425L760 275L865 340V525H35Z" fill="#31796e"/><path d="M35 400L255 455L380 376L706 430L865 368V525H35Z" fill="#1b4844"/><path d="M570 121L492 206M492 206L533 197M492 206L502 170" fill="none" stroke="#cb5a36" stroke-width="8" stroke-linecap="round"/></svg>'
  const image = {
    name: 'coast.png',
    mimeType: 'image/png',
    buffer: await sharp(Buffer.from(scene)).png().toBuffer(),
  }
  await page.locator('input[type=file]').setInputFiles(image)
  await fill('Title', 'Hiking guide · revised mobile layout')
  await page.selectOption('select[name=visibility]', 'public')
  await click('Upload')
  await text('No comments on this version yet.')
  await page.waitForFunction(() => document.querySelector('.stage img')?.naturalWidth === 900)
  await fill('Comment', 'The route is much easier to find. Can we keep the label visible on smaller screens?')
  await click('Post comment')
  await text('Reply')
  await inspect('viewer')
  const url = page.url()
  await page.setViewportSize(phone)
  await inspect('viewer-mobile')
  await page.emulateMedia({ colorScheme: 'dark' })
  await inspect('viewer-dark')
  await page.setViewportSize(desktop)
  const second = {
    ...image,
    buffer: await sharp(image.buffer).resize(450).grayscale().png().toBuffer(),
  }
  await click('Replace')
  await page.locator('input[type=file]').setInputFiles(second)
  await click('Upload')
  await text('No comments on this version yet.')
  assert.equal(new URL(page.url()).pathname, new URL(url).pathname)
  const latest = await page.locator('.stage img').getAttribute('src')
  const download = page.getByRole('link', { name: 'Download', exact: true })
  const latestDownload = await download.getAttribute('href')
  await text('450 × 280')
  await click('Compare with v1')
  await text('Back to v2')
  await text('Copy current link')
  assert.notEqual(await page.locator('.stage img').getAttribute('src'), latest)
  assert.match(await download.getAttribute('href'), /\/1\/download/)
  assert.equal(await page.locator('#media-details').innerText(), '900 × 560\nImage')
  await click('Back to v2')
  await text('Compare with v1')
  await text('Copy link')
  async function verifyRenewedURL(actual, expected) {
    assert.equal(new URL(actual).origin, new URL(expected).origin)
    assert.equal(new URL(actual).pathname, new URL(expected).pathname)
    const response = await page.request.get(actual)
    assert.equal(response.status(), 200)
    assert.equal((await sharp(await response.body()).metadata()).width, 450)
  }
  await verifyRenewedURL(await download.getAttribute('href'), latestDownload)
  await text('450 × 280')
  await verifyRenewedURL(await page.locator('.stage img').getAttribute('src'), latest)
  await click('Replace')
  await page.locator('input[type=file]').setInputFiles({ ...image, buffer: image.buffer.subarray(0, 52) })
  await click('Upload')
  await text('Replacement failed. Version 2 is still at your link. Choose it below or try another file.')
  await page.selectOption('#version', '1')
  await text('Reply')
  await page.getByText('Link settings').click()
  await page.selectOption('select[name=visibility]', 'password')
  await page.locator('#passrow input').fill(pass)
  await click('Save changes')
  await page.waitForLoadState()
  await page.waitForFunction(() =>
    document.querySelector('.title .meta')?.innerText.toLowerCase().includes('password'),
  )
  // Exercise the non-crawler branch in this disposable test deployment.
  const guest = await browser.newPage({
    viewport: phone,
    userAgent: 'LumadoViewerTest/1.0',
  })
  await guest.goto(url)
  await guest.getByText('Protected capture').waitFor({ timeout: 5000 })
  await guest.getByLabel('Enter the link password').fill(pass)
  await guest.getByText('Unlock', { exact: true }).click()
  await guest.getByText('Sign in to comment').waitFor({ timeout: 5000 })
  await guest.waitForFunction(() => !!sessionStorage.lumado)
  await guest.close()
  const stats = await page.evaluate(async () => {
    const item = await (await fetch('/api/v1/share' + location.pathname)).json()
    return (await fetch('/api/v1/items/' + item.id + '/analytics')).json()
  })
  assert.equal(stats.unique_views, 1)
  assert.equal(stats.total_views, 1)
  await page.reload()
  await page.locator('summary', { hasText: 'Activity' }).filter({ hasText: '1 view' }).click()
  await text('1 unique session')
  await page.getByRole('link', { name: 'Library' }).click()
  await page.waitForFunction(() => {
    const thumbnail = document.querySelector('.tile img')
    return thumbnail?.naturalWidth > 0 && thumbnail.clientWidth > 0 && thumbnail.clientHeight > 0
  })
  await inspect('library')
  await page.selectOption('select[name=type]', 'video')
  await text('No matching captures')
  assert.equal(new URL(page.url()).searchParams.get('type'), 'video')
  await page.getByRole('link', { name: 'Clear search' }).click()
  await page.locator('.tile').first().waitFor()
  const clip = join(demo.root, 'walkthrough.mp4')
  execFileSync('ffmpeg', [
    '-v',
    'error',
    '-f',
    'lavfi',
    '-i',
    'testsrc2=d=3:s=300x180:r=24',
    '-threads',
    '2',
    '-c:v',
    'libx264',
    clip,
  ])
  await click('Upload capture')
  await page.locator('input[type=file]').setInputFiles(clip)
  await click('Upload')
  await page.waitForFunction(() => document.querySelector('video')?.duration > 2)
  await page.locator('video').evaluate((v) => (v.currentTime = 1.2))
  await fill('Comment', 'Start here')
  await click('Post comment')
  await text('Start here')
  await page.locator('video').evaluate((v) => (v.currentTime = 0))
  await page.locator('[data-seek]').click()
  assert.ok(await page.locator('video').evaluate((v) => v.currentTime > 1))
  await inspect('video')
  assert.deepEqual(errors, [])
  console.log('Browser round trip passed')
} finally {
  await browser?.close()
  await demo.close()
}
