import { ic } from './icons.mjs'

// All images come from the Mac release's isolated sample library.
const examples = [
  ['coding agents', 'editor', 'Make the arrow part of the link, too.',
    'Lumado editor with a red rectangle around the Browse collection link and arrow'],
  ['teammates', 'versions', 'Which cover reads better at this size?',
    'Two covers, Early light and Quiet hours, side by side in Compare'],
  ['clients', 'comparison', 'Here’s the new cover beside the original.',
    'A comparison exported from Lumado with the original and revised covers labeled'],
  ['friends', 'preview', 'This is the link to the collection I mentioned.',
    'Floating screenshot preview with the link to Browse collection marked in red'],
  ['designers', 'spotlight', 'Could we give this headline a little more room?',
    'Spotlight keeps the Quiet hours headline bright and dims the rest of the design'],
  ['coworkers', 'stacked', 'I switched the cover from orange to teal.',
    'Two versions stacked in Lumado with the orange cover above the teal one'],
]

export const people = examples.map(([person]) => person)

const scenes = examples.map(([, image, note, alt], i) => `
  <figure class="example${i === 0 ? ' active' : ''}" aria-hidden="${i !== 0}">
    <div class="sample">
      <img src="/assets/${image}.webp" alt="${alt}" ${i === 0 ? 'fetchpriority="high"' : 'fetchpriority="low"'}>
    </div>
    <figcaption>“${note}”</figcaption>
  </figure>`).join('')

export const frame = `<div class="frame" role="group" aria-label="Examples of annotated screenshots">
  <div class="stage">${scenes}</div>
  <div class="controls" hidden>
    <button id="prev" aria-label="Previous example">${ic('next')}</button>
    <button id="toggle" aria-label="Pause examples"><svg aria-hidden="true" viewBox="0 0 24 24"><path d="M8 5V19M16 5V19" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round"/></svg></button>
    <button id="next" aria-label="Next example">${ic('next')}</button>
  </div>
</div>`
