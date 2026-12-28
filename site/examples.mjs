import { brand, ic, toolbar } from './icons.mjs'
export const people = ['coding agents', 'teammates', 'clients', 'friends', 'designers', 'coworkers']
const demo = [
  [
    'Booking summary',
    'Move the button so it doesn’t cover the total.',
    'Stay total',
    '$684.00',
    'Book now',
  ],
  ['Weekly bookings', 'Can we look into the dip on Thursday?', 'This week', 'Bookings', ''],
  [
    'New booking flow',
    'The total is now visible beside the button.',
    'Total',
    '$684.00',
    'Book now',
  ],
  ['Trail guide', 'Let’s meet here by the water.', 'On the lake', '', ''],
  ['Trail guide', 'Can we make this button easier to see?', 'Lago di Braies', 'View trail map', ''],
  ['Travel receipt', 'Here’s the receipt for our offsite.', 'Invoice #4821', 'Paid', ''],
]
const charts = [...'MTWTFSS'].map((day) => '<div><i></i>' + day + '</div>').join('')
const arrow =
  '<svg class="arrowdraw" viewBox="0 0 125 71" fill="none"><path d="M121 5Q105 56 8 48M33 23L6 48 33 66" stroke="#ff5328" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/></svg>'
const ring =
  '<svg class="ring" viewBox="0 0 201 79" fill="none"><path d="M151 9C86 -6 3 12 5 44S82 79 137 71 199 52 196 35 163 5 89 9" stroke="#fa4b1f" stroke-width="6" stroke-linecap="round"/></svg>'
const descriptions = [
  'An orange circle marks a booking button covering part of the total.',
  'Thursday’s dip in a weekly bookings chart is circled.',
  'The updated booking button now sits clear of the price.',
  'A circle marks a meeting spot by the lake.',
  'An arrow points to a trail map button.',
  'The account number on a receipt is covered by a solid black bar.',
]
const product = demo
  .map(([title, note, l, n, b], k) => {
    const booking =
      '<div class="scenic"><b>Casa Lago</b><small>Dolomites, Italy</small></div><div class="amount"><span>' +
      l +
      '</span><strong>' +
      n +
      '</strong><em>' +
      b +
      '</em>' +
      ring +
      '</div>'
    const previews = [
      booking,
      '<div class="dashboard"><div><b>Bookings</b><span>This week</span></div><section class="graph">' +
        charts +
        '</section>' +
        ring +
        '</div>',
      booking,
      '<div class="photo-map">' + ring + arrow + '</div>',
      '<div class="guide"><b>' + l + '</b><em>' + n + '</em>' + arrow + '</div>',
      '<div class="bill"><b>Casa Lago</b><span>Paid</span><div>Invoice #4821</div>Account <i></i><div>Total <strong>$684.00</strong></div></div>',
    ]
    return (
      '<div class="example e' +
      k +
      (k == 0 ? ' active' : '') +
      '" aria-hidden="' +
      (k != 0) +
      '"><div class="capture" role="img" aria-label="' +
      descriptions[k] +
      '"><div class="caphead">' +
      brand +
      '<span>' +
      title +
      '</span>' +
      ic('copy') +
      ic('share') +
      '</div><div class="snap">' +
      previews[k] +
      '</div>' +
      toolbar +
      '</div><div class="message">' +
      ic('clip') +
      '<p>' +
      note +
      '</p></div></div>'
    )
  })
  .join('')
const controls =
  '<div class="controls" hidden><button id="prev" aria-label="Previous example">' +
  ic('next') +
  '</button><button id="toggle" aria-label="Pause examples"><svg viewBox="0 0 24 24"><path d="M8 5V19M16 5V19" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round"/></svg></button><button id="next" aria-label="Next example">' +
  ic('next') +
  '</button></div>'
export const frame =
  '<div class="frame" role="group" aria-label="Examples of annotated screenshots"><div class="stage">' +
  product +
  '</div>' +
  controls +
  '</div>'
