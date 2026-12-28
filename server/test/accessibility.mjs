import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import axe from 'axe-core'
import { chromium } from 'playwright'
import sharp from 'sharp'
import { fixture } from './fixture.mjs'

const demo = await fixture()
let browser
try {
  browser = await chromium.launch({ executablePath: process.env.LUMADO_CHROMIUM })
  const page = await browser.newPage({ userAgent: 'LumadoAccessibilityTest/1.0' })
  page.setDefaultTimeout(5000)
  await page.addInitScript({ content: axe.source })
  const desktop = { width: 1290, height: 890 },
    phone = { width: 320, height: 670 }
  let scans = 0
  const errors = []
  page.on('pageerror', (error) => errors.push(error.message))
  const press = (key) => page.keyboard.press(key)
  const button = (name) => page.getByRole('button', { name, exact: true })
  const link = (name) => page.getByRole('link', { name, exact: true })
  const label = (name) => page.getByLabel(name)
  const shown = (text) => page.getByText(text, { exact: true }).first().waitFor()
  const hasFocus = (el) => el.evaluate((node) => node === document.activeElement)
  async function checkFocus(el) {
    assert.equal(await hasFocus(el), true, 'Expected focus on ' + el)
    assert.equal(
      await el.evaluate(
        (node) => node.matches(':focus-visible') && getComputedStyle(node).outlineStyle !== 'none',
      ),
      true,
      'Missing focus indicator on ' + el,
    )
  }
  async function tabTo(el, reverse = false) {
    await el.waitFor()
    for (let i = 0; i < 18; i++) {
      if (await hasFocus(el)) {
        await checkFocus(el)
        return
      }
      await press(reverse ? 'Shift+Tab' : 'Tab')
    }
    assert.fail('Could not reach ' + el + ' with Tab')
  }
  async function activate(el) {
    await tabTo(el)
    await press('Enter')
  }
  async function type(el, value) {
    await tabTo(el)
    await page.keyboard.type(value)
  }
  async function scan(name) {
    for (const viewport of [desktop, phone]) {
      await page.setViewportSize(viewport)
      for (const colorScheme of ['light', 'dark']) {
        await page.emulateMedia({ colorScheme })
        const issues = await page.evaluate(async () => {
          const { violations } = await window.axe.run(document)
          const results = violations.map(({ id, nodes }) => [
            id,
            nodes.map(({ target, failureSummary }) => [target, failureSummary]),
          ])
          // The default axe text contrast check doesn't cover form field outlines.
          const { Color, getContrast } = window.axe.commons.color
          for (const field of document.querySelectorAll('input:not([type=checkbox]), select, textarea')) {
            if (!field.getClientRects().length) continue
            const style = getComputedStyle(field)
            const background = new Color().parseString(style.backgroundColor)
            const border = new Color().parseString(style.borderTopColor)
            const ratio = getContrast(background, border)
            if (!(ratio >= 3)) results.push(['field border contrast', field.name, ratio])
          }
          return results
        })
        const outside = await page.evaluate(() =>
          [document.documentElement, ...document.querySelectorAll('dialog[open]')].some(
            (el) => el.scrollWidth > el.clientWidth,
          ),
        )
        const context = [name, viewport.width, colorScheme].join(' ')
        assert.equal(outside, false, 'Overflow in ' + context)
        assert.deepEqual(issues, [], context + ': ' + JSON.stringify(issues))
        scans++
      }
    }
  }
  await page.goto(demo.origin)
  await shown('Set up Lumado')
  await scan('First run')
  await type(label('Display name'), 'Fixture User')
  await type(label('Email'), 'keyboard@example.com')
  await type(label('Password'), randomUUID())
  await activate(button('Create administrator'))
  await shown('Your library is ready')
  await scan('Empty library')
  await activate(link('Connect your Mac'))
  await shown('Invite someone')
  await scan('Settings')
  await type(label('Device name'), 'Fixture Mac')
  await activate(button('Create access token'))
  await shown('Save this token now. It is shown only once.')
  await checkFocus(button('Copy access token'))
  await activate(button('Create invitation link'))
  await shown('Invitation link')
  await checkFocus(button('Copy invitation link'))
  await scan('Settings with a temporary token and invitation')
  await activate(link('Library'))
  await shown('Your library is ready')
  const upload = button('Upload capture')
  const file = page.getByLabel('File', { exact: true })
  await activate(upload)
  await page.getByRole('dialog').waitFor()
  await checkFocus(file)
  await scan('Upload')
  await press('Escape')
  await page.getByRole('dialog').waitFor({ state: 'detached' })
  await checkFocus(upload)
  await activate(upload)
  await checkFocus(file)
  const choose = page.waitForEvent('filechooser')
  await press('Enter')
  const chooser = await choose
  await chooser.setFiles({
    name: 'fixture.png',
    mimeType: 'image/png',
    buffer: await sharp({ create: { width: 1600, height: 960, channels: 3, background: '#006c61' } })
      .png()
      .toBuffer(),
  })
  await type(label('Title'), 'Sample image')
  await tabTo(label('Who can view'))
  // Native select typeahead chooses the first 'Anyone…' option.
  await press('a')
  assert.equal(await label('Who can view').inputValue(), 'password')
  const password = randomUUID()
  await type(page.getByLabel('Password', { exact: true }), password)
  await scan('Upload with password')
  await activate(button('Upload'))
  await shown('No comments on this version yet.')
  await page.waitForFunction(() => document.querySelector('.stage img')?.naturalWidth === 1600)
  const url = page.url()
  await scan('Viewer')
  const zoom = button('Zoom image')
  await activate(zoom)
  assert.equal(await zoom.getAttribute('aria-pressed'), 'true')
  await scan('Zoom')
  await press('Space')
  assert.equal(await zoom.getAttribute('aria-pressed'), 'false')
  await activate(page.getByText('Link settings', { exact: true }))
  await button('Save changes').waitFor()
  await scan('Link settings')
  await press('Enter')
  const comment = label('Comment')
  await type(comment, 'First note')
  await activate(button('Post comment'))
  await shown('Reply')
  await checkFocus(page.getByText('First note', { exact: true }))
  await activate(button('Reply'))
  await checkFocus(comment)
  await scan('Reply')
  await tabTo(button('Cancel'), true)
  await press('Enter')
  await checkFocus(button('Reply'))
  await activate(button('Reply'))
  await type(comment, 'Thanks')
  await activate(button('Post comment'))
  await shown('Thanks')
  await checkFocus(page.getByText('Thanks', { exact: true }))
  const resolve = button('Resolve').first()
  await activate(resolve)
  await shown('Resolved')
  await checkFocus(button('Reopen'))
  await scan('Discussion')
  await type(comment, 'Keep my draft')
  await tabTo(button('Reopen'), true)
  await press('Enter')
  await page.locator('.resolution:visible').waitFor({ state: 'hidden' })
  await checkFocus(resolve)
  assert.equal(await comment.inputValue(), 'Keep my draft')
  await activate(link('Library'))
  await shown('Sample image')
  await scan('Library')
  await activate(link('Settings'))
  await activate(button('Sign out'))
  await shown('Welcome back')
  await scan('Sign in')
  await page.goto(url)
  await shown('Protected capture')
  await scan('Password gate')
  await type(label('Enter the link password'), password)
  await activate(button('Unlock'))
  await shown('Sign in to comment')
  await checkFocus(page.getByRole('heading', { name: 'Sample image' }))
  await scan('Guest viewer')
  await activate(zoom)
  assert.equal(await zoom.getAttribute('aria-pressed'), 'true')
  await tabTo(link('Sign in to comment'))
  assert.deepEqual(errors, [])
  console.log(
    'Verified keyboard workflow, focus, reflow and ' +
      scans +
      ' axe scans at desktop and phone widths in light and dark modes.',
  )
} finally {
  await browser?.close()
  await demo.close()
}
