const marks = {
  arrow: 'M4 20L20 4M7 4H20V17',
  dot: 'M12 4a8 8 0 1 0 .01 0',
  box: 'M3 4h18v16H3z',
  slant: 'M4 20 20 4',
  pointer: 'M5 3l15 11-7 1-4 6Z',
  clip: 'M9 6V4c0-2 6-2 6 0v2H9ZM8 5H5v16h14V5h-3M9 11h6M9 15h4',
  copy: 'M8 8h12v13H8zM5 16H3V3h13v2',
  redact: 'M4 5h16v14H4zM6 8h12v8H6z',
  text: 'M5 7V4H19v3M12 4v16M8 20h8',
  crop: 'M6 2v16h16M2 6h16v16',
  undo: 'M8 5 3 10l5 5M3 10h12a5 5 0 0 1 0 10h-4',
  redo: 'M16 5l5 5-5 5m5-5H9a5 5 0 0 0 0 10h4',
  next: 'M4 12h16m-6-6 6 6-6 6',
  menu: 'M3 8h18M3 16h18',
  share: 'M4 10v11h16V10M12 15V2L8 6m4-4 4 4',
  check: 'M5 13l4.5 4.5L19 7.5',
  cross: 'M7 7l10 10M17 7L7 17',
  partial: 'M5 12h14',
}
export function ic(k) {
  return (
    '<svg aria-hidden="true" viewBox="0 0 24 24" fill="' +
    (['pointer', 'redact'].includes(k) ? 'currentColor' : 'none') +
    '" stroke="currentColor" stroke-width="' +
    (['check', 'cross', 'partial'].includes(k) ? '2.4' : '1.75') +
    '" stroke-linecap="round" stroke-linejoin="round"><path d="' +
    marks[k] +
    '"/></svg>'
  )
}
export const git =
  '<svg aria-hidden="true" viewBox="0 0 24 24" fill="currentColor"><path d="M12 .65A11.64 11.64 0 0 0 8.32 23.34c.58.1.79-.25.79-.56v-2.16c-3.23.7-3.9-1.38-3.9-1.38-.53-1.36-1.29-1.72-1.29-1.72-1.06-.73.08-.71.08-.71 1.17.08 1.78 1.2 1.78 1.2 1.03 1.77 2.71 1.26 3.37.96.11-.75.41-1.26.74-1.56-2.58-.29-5.3-1.29-5.3-5.74 0-1.27.46-2.31 1.2-3.12-.12-.3-.52-1.48.12-3.08 0 0 .98-.31 3.2 1.19a11.12 11.12 0 0 1 5.8 0c2.22-1.5 3.2-1.19 3.2-1.19.64 1.6.24 2.78.12 3.08.74.81 1.19 1.85 1.19 3.12 0 4.46-2.73 5.45-5.32 5.74.42.36.79 1.06.79 2.14v3.23c0 .31.21.67.8.56A11.63 11.63 0 0 0 12 .65"/></svg>'
export const apple =
  '<svg aria-hidden="true" viewBox="0 0 24 24" fill="currentColor"><path d="M17.05 12.54c-.03-2.83 2.32-4.21 2.43-4.28-1.33-1.94-3.39-2.2-4.13-2.22-1.74-.19-3.42 1.04-4.31 1.04-.91 0-2.26-1.03-3.74-1C5.4 6.11 3.6 7.21 2.63 8.94c-2.01 3.48-.51 8.6 1.42 11.42.96 1.38 2.09 2.93 3.56 2.87 1.43-.05 1.97-.91 3.69-.91 1.7 0 2.19.91 3.68.88 1.53-.02 2.49-1.38 3.42-2.77 1.11-1.56 1.55-3.14 1.56-3.22-.03-.01-2.88-1.1-2.91-4.67ZM14.22 4.2C15 3.23 15.54 1.92 15.39.59c-1.14.05-2.56.79-3.38 1.74-.73.84-1.38 2.19-1.21 3.47 1.28.1 2.61-.64 3.42-1.6Z"/></svg>'
export const brand =
  '<span class="brand"><img src="/assets/mark.svg" width="38" height="38" alt="">Lumado</span>'
export const toolbar =
  '<div class="bar">' +
  ['pointer', 'arrow', 'slant', 'box', 'dot', 'text', 'redact', 'crop', 'undo', 'redo']
    .map((k) => '<i class="' + k + '">' + ic(k) + '</i>')
    .join('') +
  '<i class="ink"></i></div>'
