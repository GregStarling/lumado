import { captureURL } from './screenshots/images.mjs'
import { siteMeta, apps, featureGroups, competitors, honestGaps } from './data.mjs'

const capabilities = [
  'Capture a region, window or display. Pin a screenshot above other windows.',
  'Capture a long page with auto-scroll or scroll by hand. Done stops early and Esc cancels. The limit is 24,000 pixels tall or 36 megapixels, whichever comes first.',
  'Use 14 editor tools including Select, Crop, Spotlight, numbered steps and solid redaction. The original stays in your library.',
  'Search screenshots by text recognized on your Mac. Review suggested matches for emails, phone numbers, card numbers and IPv4 addresses. Check for missed details and choose what to redact.',
  'Recapture a saved region on the same display. Copy both versions side by side or stacked in one labeled PNG. Review each version separately.',
  'Paste the edited image yourself into Codex, Claude or a team chat. Lumado has no direct connection to your coding agent.',
  'Record local MP4s with optional microphone, system audio, camera, cursor halo and click zoom. Trim a copy. Recovery of interrupted recordings depends on the saved segments.',
  'Record a silent GIF up to 60 seconds. MP4 recording depends on available disk space.',
  'Type captions, import or export SRT subtitles, or save an MP4 with captions. Local transcription needs a supported Mac on macOS 26 or later and an installed model for the current language.',
  'Copy or export locally, or use Share via Mac. Public file links need your own S3 or R2 storage. The optional self-hosted server supports private links, passwords, expiry, replacements and timestamped comments. Hosting may cost extra.',
]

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
    featureList: capabilities,
    screenshot: ['booking', 'spotlight', 'privacy', 'compare', 'recorder'].map(
      (name) => siteMeta.site + captureURL(name),
    ),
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
        text: a.replace(/<[^>]+>/g, '').replaceAll('&amp;', '&'),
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
  if (cell.kind === 'no') return cell.note ? `No (${cell.note})` : 'No or unlisted'
  return cell.note ? `Partial or paid (${cell.note})` : 'Partial or paid'
}

export function buildLlmsTxt() {
  const vsLinks = competitors
    .map((c) => `- [Lumado vs. ${c.name}](${siteMeta.site}/compare/${c.slug}) — ${c.shortDesc}`)
    .join('\n')
  return `# Lumado for Mac

> Capture and annotate screenshots or record your screen. Lumado ${siteMeta.version} is free for personal and commercial use on Apple silicon Macs running macOS 15 or later.

The Mac app is open source under GPLv3. The optional server uses AGPLv3.
Capture, edit and search offline without an account. Your library stays on your Mac by default.

## Install and update

- [Mac disk image](${siteMeta.dmg})
- [Version ${siteMeta.version} release notes](${siteMeta.release})
- [Mac source and setup guide](${siteMeta.repo}/tree/v${siteMeta.version})

In Lumado 1.0.3 or later, choose Check for Updates in the Lumado menu. On an earlier version, quit the app and install the new Mac disk image manually.
On first launch, Lumado imports the earlier 1.0.1 or Glint library and keeps the original. Check permissions and reconnect hosted sharing if you use it.

## Pages and comparisons

- [Lumado](${siteMeta.site}/) — Examples, features, download and help.
- [Why Lumado?](${siteMeta.site}/best-screen-capture-tool) — Compare a fix, review sensitive details and check Mac requirements.
- [Compare six Mac capture apps](${siteMeta.site}/compare) — First-year prices, free options and features.
${vsLinks}

## Lumado ${siteMeta.version} features

${capabilities.map((item) => '- ' + item).join('\n')}

## When to choose another app

${honestGaps.map((g) => `- **${g.title}** — ${g.body}`).join('\n')}

[Full comparison tables and sources](${siteMeta.site}/llms-full.txt)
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

- ${c.summary}
- ${c.pricingSummary}
- **Lumado** — ${c.lumadoWins.join(' ')}
- **${c.name}** — ${c.rivalWins.join(' ')}`,
    )
    .join('\n\n')

  return `${buildLlmsTxt()}

---

## Compare features

First-year prices for one person in US dollars before tax, checked ${siteMeta.checkedDate}.
A feature marked "No or unlisted" is unavailable or missing from the published feature list.

${apps.map((app) => `- [${app.name} ${app.plan}](${app.url}) — ${app.price} (${app.period.toLowerCase()}). ${app.free}. [Features](${app.featureUrl})`).join('\n')}

${tables}

---

## Head-to-head summaries

${headToHeads}
`
}
