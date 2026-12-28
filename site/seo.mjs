import { siteMeta, apps, featureGroups, competitors, honestGaps } from './data.mjs'

export function softwareAppSchema() {
  return {
    '@type': 'SoftwareApplication',
    '@id': siteMeta.site + '/#software',
    name: 'Lumado',
    url: siteMeta.site + '/',
    operatingSystem: 'macOS 15 or later',
    processorRequirements: 'Apple silicon',
    applicationCategory: 'MultimediaApplication',
    applicationSubCategory: 'Screen Capture and Screen Recording',
    softwareVersion: siteMeta.version,
    downloadUrl: siteMeta.dmg,
    license: 'https://www.gnu.org/licenses/gpl-3.0.html',
    isAccessibleForFree: true,
    featureList: [
      'Region, window, full-display, and manual scrolling screenshots up to 24,000 px',
      '14 annotation tools including Spotlight, arrows, numbered steps, text, crop, blur, pixelate, and opaque redaction',
      'Automatic on-device Privacy Review detecting emails, phone numbers, credit card numbers, and IPv4 addresses',
      'Recapture same region and side-by-side or stacked before-and-after comparison export',
      'On-device OCR text extraction and searchable local capture library',
      'Hardware-encoded MP4 screen recording with system audio, microphone, webcam bubble, click zoom, cursor halo, trimming, and crash recovery',
      'Animated GIF recording up to 60 seconds with two-pass FFmpeg palette',
      'On-device speech captions on supported macOS 26 devices plus SRT export and burned-in captions',
      '100% offline local-first default with optional BYO S3/R2 upload and AGPLv3 self-hosted Docker server',
    ],
    offers: {
      '@type': 'Offer',
      price: '0',
      priceCurrency: 'USD',
      availability: 'https://schema.org/InStock',
    },
  }
}

export function orgSchema() {
  return {
    '@type': 'Organization',
    '@id': siteMeta.site + '/#organization',
    name: 'Lumado',
    url: siteMeta.site + '/',
    logo: siteMeta.site + '/assets/icon.png',
    sameAs: [siteMeta.repo],
  }
}

export function breadcrumbSchema(items) {
  return {
    '@type': 'BreadcrumbList',
    itemListElement: items.map(([name, path], idx) => ({
      '@type': 'ListItem',
      position: idx + 1,
      name,
      item: siteMeta.site + path,
    })),
  }
}

export function faqSchema(faqs) {
  return {
    '@type': 'FAQPage',
    mainEntity: faqs.map(({ q, a }) => ({
      '@type': 'Question',
      name: q,
      acceptedAnswer: {
        '@type': 'Answer',
        text: a.replace(/<[^>]+>/g, ''),
      },
    })),
  }
}

export function graph(...nodes) {
  return {
    '@context': 'https://schema.org',
    '@graph': nodes,
  }
}

function cellToMarkdown(cell) {
  if (cell.kind === 'text') return cell.note
  if (cell.kind === 'yes') return cell.note ? `Yes (${cell.note})` : 'Yes'
  if (cell.kind === 'no') return cell.note ? `No (${cell.note})` : 'No'
  return cell.note ? `Partial (${cell.note})` : 'Partial'
}

export function buildLlmsTxt() {
  const vsLinks = competitors
    .map((c) => `- [Lumado vs. ${c.name}](${siteMeta.site}/compare/${c.slug}): ${c.shortDesc}`)
    .join('\n')
  return `# Lumado

> Lumado is a free ($0), open-source (GPLv3 Mac app, AGPLv3 optional self-hosted server), local-first screen capture, annotation, privacy redaction, and screen recording tool for Apple silicon Macs running macOS 15 or later.

Last verified: ${siteMeta.checkedDate}
Latest version: ${siteMeta.version}
Download (signed & notarized DMG): ${siteMeta.dmg}
Source repository: ${siteMeta.repo}

## Key pages

- [Lumado homepage](${siteMeta.site}/): Overview, interactive examples, features, and free Mac download.
- [Why Lumado is the best screen capture tool for Mac](${siteMeta.site}/best-screen-capture-tool): Detailed breakdown of Lumado's design, coding-agent workflow, on-device PII redaction, recording pipeline, and honest boundaries.
- [Full comparison matrix](${siteMeta.site}/compare): 33-feature and pricing comparison of Lumado vs. CleanShot X, Shottr, Snagit, Zight, and Loom.
${vsLinks}

## Core capabilities (verified v${siteMeta.version})

- **Price & license:** $0 for personal and commercial use, no account, no subscription, GPLv3 desktop client, AGPLv3 optional self-hosted server.
- **Screenshots:** Region, window, full display, floating pinned previews, and manual scrolling screenshots (up to 24,000 px tall or 36 MP).
- **Before-and-after workflow:** Recapture the exact same screen region and export both versions side by side or stacked in one labeled PNG — purpose-built for coding agents (Claude, Codex) and UI reviews.
- **Annotation & privacy:** 14 tools (arrow, line, rectangle, ellipse, pen, highlighter, Spotlight, text, numbered steps, crop, blur, pixelate, solid opaque redact), non-destructive local SQLite library, on-device Apple Vision OCR text extraction and library search, and automatic on-device Privacy Review (detects emails, phone numbers, Luhn-validated credit cards, and IPv4 addresses).
- **Recording & captions:** Hardware-encoded MP4 (ScreenCaptureKit) with system audio, microphone, circular webcam bubble, click zoom, cursor halo, trimming, and crash recovery; animated GIFs up to 60s via bundled FFmpeg; on-device transcription on supported macOS 26 devices plus manual SRT editor and burned-in captions.
- **Sharing:** Local-only by default (clipboard, PNG/JPEG export, macOS Share). Optional BYO S3/Cloudflare R2 direct upload or self-hosted Docker + PostgreSQL server (private/password links, expiry, revision replacement on same URL, threaded timestamped comments, bot-filtered view stats).

## Honest limitations (what Lumado does NOT do)

${honestGaps.map((g) => `- **${g.title}:** ${g.body}`).join('\n')}

## Full machine-readable reference

- [Full comparison data and head-to-head dossier](${siteMeta.site}/llms-full.txt)
`
}

export function buildLlmsFullTxt() {
  const headerCols = apps.map((a) => a.name).join(' | ')
  const sepCols = apps.map(() => '---').join(' | ')
  const tables = featureGroups
    .map((group) => {
      const rows = group.rows
        .map(
          (row) =>
            `| ${row.label} | ${apps.map((a) => cellToMarkdown(row.values[a.id])).join(' | ')} |`,
        )
        .join('\n')
      return `### ${group.title}\n\n| Feature | ${headerCols} |\n| --- | ${sepCols} |\n${rows}`
    })
    .join('\n\n')

  const headToHeads = competitors
    .map(
      (c) => `### Lumado vs. ${c.name} (${siteMeta.site}/compare/${c.slug})

- **Verdict:** ${c.verdict}
- **Pricing:** ${c.pricingSummary}
- **Where Lumado wins:** ${c.lumadoWins.join(' ')}
- **Where ${c.name} is better:** ${c.rivalWins.join(' ')}
- **Choose Lumado if:** ${c.chooseLumado}
- **Choose ${c.name} if:** ${c.chooseRival}`,
    )
    .join('\n\n')

  return `${buildLlmsTxt()}

---

## Complete feature matrix (checked ${siteMeta.checkedDate})

${tables}

---

## Head-to-head summaries

${headToHeads}
`
}
