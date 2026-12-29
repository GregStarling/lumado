export const siteMeta = {
  version: '1.0.2',
  repo: 'https://github.com/GregStarling/lumado',
  site: 'https://lumado.app',
  checkedDate: 'December 29, 2026',
  checkedISO: '2026-12-29',
}

siteMeta.release = siteMeta.repo + '/releases/tag/v' + siteMeta.version
siteMeta.dmg =
  siteMeta.repo + '/releases/download/v' + siteMeta.version + '/Lumado-' + siteMeta.version + '.dmg'

// Cell helper: kind is 'yes' | 'no' | 'partial' | 'text'
const y = (note = '') => ({ kind: 'yes', note })
const n = (note = '') => ({ kind: 'no', note })
const p = (note = '') => ({ kind: 'partial', note })
const t = (text) => ({ kind: 'text', note: text })

export const apps = [
  {
    id: 'lumado',
    name: 'Lumado',
    plan: 'Full Mac app',
    price: '$0',
    period: 'No subscription',
    free: 'All local tools',
    detail: 'Capture, mark up and record locally. Bring your own hosting for links.',
    url: siteMeta.release,
    featureUrl: siteMeta.repo + '/tree/v' + siteMeta.version,
  },
  {
    id: 'cleanshot-x',
    name: 'CleanShot X',
    slug: 'cleanshot-x',
    plan: 'Basic',
    price: '$35',
    period: 'One time',
    free: 'No free plan listed',
    detail: '1 GB of cloud storage. Updates cost $19 a year after year one if you renew.',
    url: 'https://cleanshot.com/pricing',
    featureUrl: 'https://cleanshot.com/features',
  },
  {
    id: 'shottr',
    name: 'Shottr',
    slug: 'shottr',
    mobile: 'Free for personal use',
    plan: 'Basic',
    price: '$12',
    period: 'One time',
    free: 'Free for personal use with reminders',
    detail:
      'Basic covers commercial use and removes reminders.',
    url: 'https://shottr.cc/purchase.html',
    featureUrl: 'https://shottr.cc/',
  },
  {
    id: 'snagit',
    name: 'Snagit',
    slug: 'snagit',
    mobile: 'Free trial',
    plan: 'Individual',
    price: '$39',
    period: 'Per year',
    free: '15-day free trial',
    freeUrl: 'https://support.techsmith.com/hc/en-us/articles/360021040791-Snagit-Enter-My-Software-Key',
    detail: 'Sign in to activate. Also bundled with Camtasia plans.',
    url: 'https://www.techsmith.com/store/snagit',
    featureUrl: 'https://www.techsmith.com/snagit/',
  },
  {
    id: 'zight',
    name: 'Zight',
    slug: 'zight',
    mobile: 'Share is free',
    plan: 'Create',
    price: '$119.40',
    period: 'Per year',
    free: 'Share is free',
    detail:
      '$9.95 a month billed yearly. Includes screenshot redaction.',
    url: 'https://zight.com/pricing',
    featureUrl: 'https://zight.com/',
  },
  {
    id: 'loom',
    name: 'Loom',
    slug: 'loom',
    mobile: 'Starter is free',
    plan: 'Business',
    price: '$180',
    period: 'Per year',
    free: 'Starter is free',
    detail: '$15 a month billed yearly or $18 on monthly billing.',
    url: 'https://www.loom.com/pricing',
    featureUrl: 'https://www.loom.com/',
  },
]

export const featureGroups = [
  {
    id: 'pricing',
    title: 'Pricing, license and privacy',
    rows: [
      {
        label: 'First-year price (1 user)',
        values: {
          lumado: t('$0'),
          'cleanshot-x': t('$35 one-time'),
          shottr: t('$12 one-time'),
          snagit: t('$39/yr'),
          zight: t('$119.40/yr'),
          loom: t('$180/yr'),
        },
      },
      {
        label: 'Free to use with no time limit',
        values: {
          lumado: y('Full app'),
          'cleanshot-x': n(),
          shottr: y('Personal use'),
          snagit: n('15-day trial'),
          zight: y('5-min cap'),
          loom: y('25 videos'),
        },
      },
      {
        label: 'Works offline without an account',
        values: {
          lumado: y(),
          'cleanshot-x': y('License key'),
          shottr: y(),
          snagit: n('Sign-in req.'),
          zight: n('Account req.'),
          loom: n('Account req.'),
        },
      },
      {
        label: 'Open-source code',
        values: {
          lumado: y('GPLv3 / AGPLv3'),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Local-only storage by default',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: n('Cloud first'),
          loom: n('Cloud only'),
        },
      },
    ],
  },
  {
    id: 'platforms',
    title: 'Platforms and ecosystem',
    rows: [
      {
        label: 'macOS (Apple silicon)',
        values: {
          lumado: y('macOS 15+'),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'macOS (Intel Macs)',
        values: {
          lumado: n('Apple silicon only'),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'Windows desktop app',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: y(),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'Chrome browser extension',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'Mobile apps (iOS and Android)',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: p('Fuse import'),
          zight: y(),
          loom: y(),
        },
      },
    ],
  },
  {
    id: 'capture',
    title: 'Screenshot capture',
    rows: [
      {
        label: 'Region, window and full display',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'Scrolling screenshots',
        values: {
          lumado: y('Manual stitch'),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: n(),
        },
      },
      {
        label: 'Recapture same area + side-by-side compare',
        values: {
          lumado: y('Built-in'),
          'cleanshot-x': p('Recapture only'),
          shottr: n(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Pin screenshots on screen',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Pixel ruler and color eyedropper',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: y(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Auto-hide desktop icons on capture',
        values: {
          lumado: n(),
          'cleanshot-x': y(),
          shottr: n(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
    ],
  },
  {
    id: 'annotation',
    title: 'Annotation, redaction and OCR',
    rows: [
      {
        label: 'Arrows, shapes, text, highlight and numbered steps',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: p('Basic markup'),
        },
      },
      {
        label: 'Spotlight (dim outside selection)',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y('Spotlight & Magnify'),
          zight: y(),
          loom: n(),
        },
      },
      {
        label: 'Solid opaque redact, blur and pixelate',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: n(),
        },
      },
      {
        label: 'Automatic PII detection (emails, phones, cards, IPs)',
        values: {
          lumado: y('On-device'),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: y('Smart Redact'),
          zight: p('Paid plan'),
          loom: n(),
        },
      },
      {
        label: 'On-device OCR text extraction and search',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Decorative gradient backgrounds and padding',
        values: {
          lumado: n(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Auto-generated step-by-step SOP templates',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: y(),
          zight: y('AI guides'),
          loom: y('AI docs'),
        },
      },
    ],
  },
  {
    id: 'recording',
    title: 'Screen recording, GIFs and captions',
    rows: [
      {
        label: 'MP4 recording (system audio, mic, webcam bubble)',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: n(),
          snagit: y(),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'Animated GIF recording',
        values: {
          lumado: y('Up to 60s'),
          'cleanshot-x': y(),
          shottr: n(),
          snagit: y(),
          zight: y('15s on free'),
          loom: n(),
        },
      },
      {
        label: 'Zoom on clicks and cursor highlight',
        values: {
          lumado: y(),
          'cleanshot-x': y('Studio mode'),
          shottr: n(),
          snagit: p('Cursor only'),
          zight: p('Clicks only'),
          loom: p('Clicks only'),
        },
      },
      {
        label: 'Local video trim and crash recovery',
        values: {
          lumado: y(),
          'cleanshot-x': y('Trim'),
          shottr: n(),
          snagit: y(),
          zight: y(),
          loom: p('Cloud edit'),
        },
      },
      {
        label: 'Speech captions and transcription',
        values: {
          lumado: y('Local macOS 26+ / SRT'),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: y('Cloud AI'),
          loom: y('Cloud AI'),
        },
      },
      {
        label: 'AI video summaries, chapters and filler removal',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: p('Paid plan'),
          loom: p('Business + AI'),
        },
      },
    ],
  },
  {
    id: 'sharing',
    title: 'Sharing, hosting and team admin',
    rows: [
      {
        label: 'Zero-setup vendor-hosted share links',
        values: {
          lumado: n(),
          'cleanshot-x': y('1 GB on Basic'),
          shottr: y('Shottr Cloud'),
          snagit: y('Screencast'),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'BYO S3 or Cloudflare R2 direct upload',
        values: {
          lumado: y(),
          'cleanshot-x': n(),
          shottr: y(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Self-hosted server (Docker, passwords, expiry, comments)',
        values: {
          lumado: y('AGPLv3'),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Managed enterprise SSO (SAML/OIDC) and team seats',
        values: {
          lumado: n(),
          'cleanshot-x': p('Pro plan'),
          shottr: n(),
          snagit: p('Business'),
          zight: p('Scale plan'),
          loom: p('Enterprise'),
        },
      },
    ],
  },
]

export const honestGaps = [
  {
    title: 'Windows and older Macs',
    body: 'The current Lumado download requires Apple silicon and macOS 15 or later. For a team using both Windows and Mac, consider Snagit. For an Intel Mac, check Shottr or CleanShot X.',
  },
  {
    title: 'Hosted links without setup',
    body: 'Lumado can copy a capture or send it through Share via Mac. To create links, connect your own storage or server. CleanShot Cloud, Zight and Loom host the files for you.',
  },
  {
    title: 'Design and measurement tools',
    body: 'CleanShot X can hide desktop icons and add a background to a screenshot. Shottr also offers backgrounds, a pixel ruler and a color picker. Lumado has none of these tools.',
  },
  {
    title: 'Automatic guides and summaries',
    body: 'Lumado supports captions and numbered marks. For automatic step-by-step guides, look at Snagit Step Capture. For video summaries or filler word removal, check which AI features your Loom or Zight plan includes.',
  },
]

export const competitors = [
  {
    slug: 'cleanshot-x',
    name: 'CleanShot X',
    shortDesc: 'Polished paid Mac utility with CleanShot Cloud, decorative backgrounds, and desktop hiding.',
    title: 'Lumado vs. CleanShot X for Mac | Pricing and features',
    shortDesc: 'Mac screenshots with presentation backgrounds and hosted links.',
    summary:
      'Lumado helps you mark a bug and compare the fix for free. CleanShot X adds presentation backgrounds, hides desktop icons and hosts links for you.',
    pricingSummary:
      'Basic includes a year of updates and 1 GB of storage. Renew updates for $19 a year. Pro costs $10 per person per month billed annually.',
    lumadoWins: [
      'Free ($0) and open source (GPLv3 Mac app, AGPLv3 self-hosted server) with no annual update renewal fee.',
      'Automatic on-device Privacy Review scans screenshots for emails, phone numbers, card numbers, and IPv4 addresses and redacts them with solid opaque blocks in one step.',
      'Built-in Recapture + Side-by-Side (or Stacked) Before & After export lets you verify a UI fix in one labeled image — ideal for coding agents and design reviews.',
      'On-device captions on supported macOS 26 Macs plus an SRT subtitle editor and burned-in MP4 captions.',
      'Own your hosting with direct BYO S3 / Cloudflare R2 uploads or a self-hosted Docker server with passwords, expiry, and timestamped comments.',
    ],
    rivalWins: [
      'CleanShot Cloud gives you instant hosted share links right out of the box (1 GB on Basic, unlimited on Pro) without running a server or configuring S3.',
      'Background Tool wraps screenshots in gradient wallpapers, rounded corners, and padding for social posts and changelogs.',
      'Automatically hides messy desktop icons during capture and supports Intel Macs as well as Apple silicon.',
      'Mature Studio Mode video editor with keypress visualization and 4K recording polish, plus Setapp availability.',
      'CleanShot Pro adds custom domains, branding, and centralized team access management.',
    ],
    faqs: [
      {
        q: 'Is Lumado a free alternative to CleanShot X?',
        a: 'Yes, for Apple silicon Macs running macOS 15 or later. Lumado covers region, window, full-screen, and scrolling screenshots, Spotlight, OCR, MP4 and GIF recording with click zoom, and adds automatic PII detection plus side-by-side recapture comparisons at $0. It does not include CleanShot Cloud, decorative backgrounds, or desktop-icon hiding.',
      },
      {
        q: 'Does CleanShot X have automatic PII redaction like Lumado?',
        a: 'CleanShot X includes manual blur, pixelate, and redact tools, but it does not automatically scan screenshots for email addresses, phone numbers, credit card numbers, and IP addresses the way Lumado’s on-device Privacy Review does.',
      },
      {
        q: 'Which is better for recording screen videos on Mac?',
        a: 'Both record MP4 and animated GIFs with system audio, microphone, webcam bubble, and click-zoom effects. CleanShot X offers keypress overlays and mature Studio editing plus instant cloud links; Lumado adds crash-resilient segmented recording, local on-device captions (macOS 26+) or SRT burn-in, and costs $0.',
      },
      {
        q: 'Does Lumado work on Intel Macs like CleanShot X?',
        a: 'No. Lumado 1.0.2 targets Apple silicon Macs on macOS 15 or later only. CleanShot X supports both Intel and Apple silicon Macs.',
      },
    ],
  },
  {
    slug: 'shottr',
    name: 'Shottr',
    shortDesc: 'Ultra-fast Mac screenshot and pixel-measurement tool — no video or GIF recording.',
    title: 'Lumado vs. Shottr for Mac | Pricing and features',
    shortDesc: 'Measure pixels and sample colors on a Mac.',
    summary:
      'Both apps can mark up screenshots for free at home. Lumado also records MP4s and GIFs and includes commercial use. Shottr adds a ruler and color picker.',
    pricingSummary:
      'Basic includes commercial use. The optional Friends Club license costs $30.',
    lumadoWins: [
      'Full MP4 screen recording (system audio, mic, circular camera bubble, click zoom, cursor halo, trimming, and crash recovery) and animated GIF recording — Shottr is stills only.',
      'Free for both personal and commercial work with zero license nag dialogs and open-source GPLv3 / AGPLv3 code.',
      'Automatic on-device Privacy Review finds emails, phone numbers, Luhn-valid card numbers, and IPv4 addresses for one-click solid redaction.',
      'Built-in Recapture + Before/After side-by-side comparison export makes verifying UI fixes fast.',
      'Optional self-hosted Docker server adds password-protected links, expiry, revision replacement on the same URL, and threaded comments.',
    ],
    rivalWins: [
      'Dedicated pixel measurement ruler and live screen color eyedropper (press Tab to copy color codes) — ideal for UI designers and front-end pixel auditing.',
      'Decorative window backgrounds with rounded corners and gradient padding.',
      'Includes optional Shottr Cloud hosting alongside BYO S3/R2.',
      'Runs on both Intel and Apple silicon Macs with an ultra-small memory footprint.',
      'Automatic scrolling capture option in addition to manual stitching, plus built-in QR code reading.',
    ],
    faqs: [
      {
        q: 'Can Shottr record screen videos or GIFs?',
        a: 'No. Shottr is strictly a still-image screenshot and annotation utility. Lumado records hardware-encoded MP4 video with system audio, mic, webcam bubble, and click zoom, plus animated GIFs up to 60 seconds.',
      },
      {
        q: 'Is Lumado free for commercial use unlike Shottr?',
        a: 'Yes. Lumado is released under GPLv3 (Mac app) and AGPLv3 (optional server) and is $0 for both personal and commercial use. Shottr requires a $12 one-time Basic license for commercial use.',
      },
      {
        q: 'What does Shottr do that Lumado does not?',
        a: 'Shottr includes a pixel ruler for measuring screen distances, a color eyedropper, decorative gradient backgrounds, QR code reading, Shottr Cloud upload, and Intel Mac support. Lumado intentionally omits those.',
      },
      {
        q: 'Do both Lumado and Shottr support BYO S3 or Cloudflare R2?',
        a: 'Yes. Both apps can upload captures directly to your own S3-compatible bucket or Cloudflare R2. Lumado also offers an open-source self-hosted server if you want private links, passwords, expiry, and comments.',
      },
    ],
  },
  {
    slug: 'snagit',
    name: 'Snagit',
    shortDesc: 'Cross-platform Mac and Windows documentation suite with SOP templates ($39/yr).',
    title: 'Lumado vs. Snagit for Mac | Pricing and features',
    shortDesc: 'Screenshots and step-by-step guides for Mac and Windows.',
    summary:
      'Lumado gives Mac users free capture, recording and a way to check a fix. Snagit also runs on Windows and can turn a sequence of clicks into a guide.',
    pricingSummary:
      'Individual requires a TechSmith account. Business costs $48 per user per year and supports license reassignment.',
    lumadoWins: [
      'Costs $0 instead of a recurring $39–$48/year subscription — saving $195 over five years per user.',
      'Works 100% offline with zero account creation or 90-day online license re-validation.',
      'Native Apple silicon Swift app built directly on ScreenCaptureKit — fast to launch from the menu bar or Dock.',
      'Built-in Recapture + Side-by-Side Before & After comparison export and Spotlight callout tool.',
      'Open-source code (GPLv3 / AGPLv3) with BYO S3/R2 and self-hosted server options for private links and timestamped comments.',
    ],
    rivalWins: [
      'Full cross-platform support on both Windows and macOS (including Intel Macs), plus TechSmith Fuse mobile imports.',
      'Step Capture automatically turns multi-click workflows into formatted step-by-step documentation guides.',
      'Rich template library, Simplify UI graphics tool, stamps, and deep Camtasia ecosystem integration.',
      'Automatic scrolling capture across long pages and wide spreadsheets.',
      'Enterprise Business licensing with transferable software keys, SSO/IT deployment, and Screencast hosting.',
    ],
    faqs: [
      {
        q: 'Do both Lumado and Snagit offer automatic redaction of sensitive info?',
        a: 'Yes. Snagit includes Smart Redact on its paid subscription ($39/year), and Lumado includes on-device Privacy Review at $0. Lumado scans images locally with Apple Vision for emails, phone numbers, credit card numbers, and IPv4 addresses and covers them with solid opaque blocks.',
      },
      {
        q: 'Why does Snagit cost $39/year when Lumado is free?',
        a: 'TechSmith is a commercial vendor funding cross-platform Windows and macOS engineering, Step Capture SOP templates, Screencast hosting, and enterprise support. Lumado is an open-source, Mac-only, local-first tool with zero maintainer SaaS hosting costs.',
      },
      {
        q: 'Does Lumado work on Windows like Snagit?',
        a: 'No. Lumado is exclusively for Apple silicon Macs running macOS 15 or later. If you need Windows support, Snagit is a strong cross-platform option.',
      },
      {
        q: 'Can I use Snagit completely offline without an account?',
        a: 'Snagit’s $39/year Individual subscription requires signing in to a TechSmith account and periodic online verification. Offline activation requires a Business license. Lumado works completely offline without any account by default.',
      },
    ],
  },
  {
    slug: 'zight',
    name: 'Zight',
    shortDesc: 'Cloud-first Mac, Windows, and Chrome visual sharing with paid AI and redaction ($119.40/yr).',
    title: 'Lumado vs. Zight for Mac | Pricing and features',
    shortDesc: 'Hosted screenshots and video links with a free sharing plan.',
    summary:
      'Use Lumado to redact screenshots and keep recordings on your Mac. Zight hosts links for you and has a free plan for sharing short clips.',
    pricingSummary:
      'Create includes screenshot redaction at $9.95 a month billed yearly. Collaborate is $144 a year per person.',
    lumadoWins: [
      'Free ($0) with no 5-minute video cap, no 720p ceiling, and no $119.40/year subscription.',
      'Automatic on-device screenshot Privacy Review and solid opaque redaction are included free — Zight gates built-in redaction behind paid tiers.',
      'Local-first by default: captures never leave your Mac unless you paste, save, or configure your own S3/R2 bucket or self-hosted Docker server.',
      'On-device OCR text extraction and searchable local capture history.',
      'Built-in Recapture + Side-by-Side Before & After comparison export for code reviews, QA, and coding agents.',
    ],
    rivalWins: [
      'Zero-setup hosted share links generated instantly on capture — even on the free Share plan.',
      'Works across macOS, Windows, Chrome (extension), iOS, and Android.',
      'Zight AI automatically creates transcripts, summaries, and step-by-step SOP guides from recordings.',
      'Includes video redaction (Protect), client Request Links (let customers send you recordings without an account), and automated Playbooks.',
      'Enterprise Scale tier offers SAML SSO, centralized team workspaces, and HIPAA compliance with a signed BAA.',
    ],
    faqs: [
      {
        q: 'Is Lumado a good free alternative to Zight?',
        a: 'Yes if you use an Apple silicon Mac and primarily paste screenshots into chats or want to own your sharing storage. Lumado gives you unlimited MP4 recording, 60-second GIFs, scrolling capture, OCR, and free automatic PII redaction at $0. Choose Zight instead if you need zero-setup vendor cloud links, Windows, or a Chrome extension.',
      },
      {
        q: 'Does Zight’s free plan include screenshot redaction?',
        a: 'No. Zight Share includes hosted links, scrolling screenshots, and basic markup for free, but built-in redaction requires a paid plan starting at $119.40/year (Create, billed annually). Lumado includes both manual opaque redaction and automatic on-device PII detection for free.',
      },
      {
        q: 'How does sharing work in Lumado compared to Zight?',
        a: 'Zight uploads captures directly to Zight’s cloud and puts a link on your clipboard automatically. Lumado stays local-only by default so you decide what leaves your Mac; if you want links, you connect your own S3/R2 bucket or self-host the open-source Lumado Docker server.',
      },
      {
        q: 'Does Lumado have video redaction or AI summaries like Zight?',
        a: 'No. Lumado redacts static screenshots (manually or via on-device Privacy Review) and generates on-device video captions on macOS 26+ (or manual SRT), but it does not redact moving objects in video or generate cloud AI summaries and SOP guides like Zight.',
      },
    ],
  },
  {
    slug: 'loom',
    name: 'Loom',
    shortDesc: 'Cloud async video messaging platform with AI transcripts, chapters, and filler removal ($180/yr).',
    title: 'Lumado vs. Loom for Mac | Pricing and features',
    shortDesc: 'Video messages with hosted playback and viewer reactions.',
    summary:
      'Lumado saves MP4s on your Mac and lets you mark up stills. Loom hosts video messages so teammates can reply at a specific moment without downloading a file.',
    pricingSummary:
      'Business costs $15 per month billed yearly or $18 monthly. Business + AI costs $20 a month billed yearly ($240 a year).',
    lumadoWins: [
      'Saves $180–$240/year per user — unlimited MP4 length and full native display resolution locally at $0.',
      'Built as a full screenshot and markup studio: scrolling screenshots, Spotlight, numbered steps, on-device OCR, solid opaque redaction, automatic PII detection, and before-and-after recapture comparison.',
      'Native animated GIF recording (up to 60 seconds with two-pass palette quality) and local click-zoom presentation effects.',
      'Local-first privacy: recordings stay as standard MP4 files on your Mac (with crash recovery) instead of uploading straight to a SaaS cloud.',
      'Optional self-hosted Lumado server gives your team private links, password gates, expiry, and timestamped video comments on your own infrastructure.',
    ],
    rivalWins: [
      'Instant cloud streaming links the moment you stop recording — viewers watch in any browser without downloading files or self-hosting a server.',
      'Loom AI (Business + AI) automatically writes titles, summaries, and chapters, strips "ums" and silences, edits video by editing transcript text, and creates Jira tasks/docs.',
      'Full cross-platform support: macOS, Windows, Chrome extension, iOS, and Android.',
      'Automatic cloud speech transcription in 50+ languages right out of the box (even on Starter).',
      'Built-in viewer engagement (emoji reactions, CTAs, Atlassian/Slack/Jira integrations) and Enterprise SSO/SCIM.',
    ],
    faqs: [
      {
        q: 'Can Lumado replace Loom on Mac?',
        a: 'For local MP4 recordings, bug-repro walkthroughs, webcam bubbles, click zoom, and annotated screenshots, yes — and without Loom’s 5-minute / 25-video free cap or $180/year fee. If you rely on Loom’s zero-setup cloud streaming links, Chrome extension, Windows support, or Loom AI summaries and filler-word removal, Loom remains stronger.',
      },
      {
        q: 'How do screenshots in Lumado compare to Loom screenshots?',
        a: 'Loom’s screenshot tool offers basic area/screen capture and simple shapes, with no scrolling capture, no OCR, and no dedicated PII redaction tool. Lumado is built screenshot-first with scrolling capture, Spotlight, 14 markup tools, on-device OCR, automatic PII detection, and before-and-after side-by-side comparison.',
      },
      {
        q: 'Does Lumado have a 5-minute recording limit like Loom Starter?',
        a: 'No. Lumado records MP4 video locally with no duration limit or video count limit (only animated GIF exports are capped at 60 seconds to keep file sizes practical).',
      },
      {
        q: 'Can I share Lumado videos as web links with timestamped comments like Loom?',
        a: 'Yes, if you deploy the open-source self-hosted Lumado server (Docker + PostgreSQL). It provides short links, password/expiry controls, threaded video-timestamp comments, and bot-filtered view stats. Unlike Loom, Lumado does not run a hosted SaaS service for you.',
      },
    ],
  },
]

export const compareFaqs = [
  {
    q: 'Which Mac capture apps can I use for free?',
    a: 'Lumado includes screenshots, markup, MP4 recording and GIFs for personal and commercial use. Shottr is free for personal screenshots with occasional reminders. Zight Share and Loom Starter include hosted links with plan limits.',
  },
  {
    q: 'Can I redact a screenshot for free?',
    a: 'Yes. Lumado can suggest email addresses, phone numbers, card numbers and IPv4 addresses to cover. You choose which ones to redact. Check for anything it missed before you share. Snagit and Zight also offer redaction on paid plans.',
  },
  {
    q: 'Does Lumado work on Windows or Intel Macs?',
    a: 'The public download requires an Apple silicon Mac with macOS 15 or later. Snagit, Zight and Loom have Windows options. Check CleanShot X or Shottr if your Mac has an Intel processor.',
  },
  {
    q: 'Where does Lumado host shared links?',
    a: 'You choose the host. Your S3 or Cloudflare R2 storage gives you public file links. For private links, passwords and expiry dates, run the Lumado server. Hosting may cost extra.',
  },
  {
    q: 'How do I show a bug to Claude or Codex?',
    a: 'Capture the region in Lumado and point to the bug with an arrow. Review private details, copy the edited screenshot and paste it into your chat. After a change, use Recapture on that display and Compare to inspect both versions.',
  },
]

export const bestToolFaqs = [
  {
    q: 'Why is Lumado free?',
    a: 'Lumado is open source. You can use every local tool for personal or commercial work without paying for a plan. If you set up link sharing, your storage or server provider may charge you.',
  },
  {
    q: 'What does Lumado add to the Mac Screenshot app?',
    a: 'For a quick capture or recording, try Shift–Command–5. Lumado adds scrolling capture, editable marks, privacy suggestions and search across screenshots. You can also compare two versions, record GIFs and host links yourself.',
  },
  {
    q: 'Does Lumado upload my screenshots or collect analytics?',
    a: 'Lumado keeps captures on your Mac by default and collects no analytics. You choose what to copy, export or share. Creating a link uploads a copy to the storage or server you configured.',
  },
  {
    q: 'When would I choose another app?',
    a: 'Consider Snagit if your team also uses Windows, Shottr for measuring pixels, or CleanShot X for presentation backgrounds. CleanShot Cloud, Zight and Loom offer hosted links if you prefer to skip server setup.',
  },
]
