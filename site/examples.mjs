import { capture } from './screenshots/images.mjs'
import { ic } from './icons.mjs'

// Each fictional page was opened and marked up in the Mac editor for this release.
const examples = [
  [
    'coding agents',
    'booking',
    'Show the full price next to the button.',
    'The Book now button covers part of the price. A red oval marks the overlap in Lumado.',
  ],
  [
    'teammates',
    'chart',
    'Why did bookings dip on Thursday?',
    'Thursday’s shorter bar is circled on a weekly bookings chart.',
  ],
  [
    'clients',
    'fixed',
    'The full price is visible now.',
    'The second version of the booking summary shows the entire price beside Book now.',
  ],
  [
    'friends',
    'meet',
    'Let’s meet here by the water.',
    'A circle marks a spot on the left bank of a mountain lake.',
  ],
  [
    'designers',
    'trail',
    'Move this closer to the title.',
    'An arrow points to the View trail map button under the title.',
  ],
  [
    'coworkers',
    'receipt',
    'Here’s the receipt for our trip.',
    'A solid redaction covers the account field on a sample receipt.',
  ],
]

export const people = examples.map(([person]) => person)

const scenes = examples
  .map(
    ([, image, note, alt], i) => `
  <figure class="example${i === 0 ? ' active' : ''}" aria-hidden="${i !== 0}"${i ? ' inert' : ''}>
    <div class="sample">
      ${capture(image, alt, i === 0 ? 'fetchpriority="high"' : 'fetchpriority="low"')}
    </div>
    <figcaption>“${note}”</figcaption>
  </figure>`,
  )
  .join('')

export const frame = `<div class="frame" role="group" aria-label="Examples of annotated screenshots">
  <div class="stage">${scenes}</div>
  <div class="controls" hidden>
    <span class="step" aria-hidden="true">1 / ${examples.length}</span>
    <span class="sr" role="status"></span>
    <button id="prev" aria-label="Previous example">${ic('next')}</button>
    <button id="toggle" aria-label="Pause examples"><svg aria-hidden="true" viewBox="0 0 24 24"><path d="M8 5V19M16 5V19" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round"/></svg></button>
    <button id="next" aria-label="Next example">${ic('next')}</button>
  </div>
</div>`
