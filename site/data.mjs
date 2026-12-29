export const siteMeta = {
  version: '1.0.2',
  repo: 'https://github.com/GregStarling/lumado',
  site: 'https://lumado.app',
  checkedDate: 'December 28, 2026',
  checkedISO: '2026-12-28',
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
    detail: 'Recapture the same area, mark it up, and compare both versions side by side.',
    url: 'https://github.com/GregStarling/lumado#editing-a-capture',
  },
  {
    id: 'cleanshot-x',
    name: 'CleanShot X',
    slug: 'cleanshot-x',
    plan: 'Basic',
    price: '$35',
    period: 'One time',
    free: 'No standalone free plan listed',
    detail: 'One year of updates and 1 GB of cloud storage. Renew updates separately.',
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
    free: 'Personal use with reminders',
    detail:
      'A license covers commercial use. Personal users can continue free after reminders start.',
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
    detail: 'Annual subscription for one user. Also bundled with Camtasia plans.',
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
    free: 'Share plan',
    detail:
      '$9.95 a month billed annually. Includes built-in screenshot redaction and link sharing.',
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
    free: 'Starter plan',
    detail: 'Unlimited video recording. Monthly billing is also available at $18 per user.',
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
    title: 'Apple silicon Macs only (macOS 15+)',
    body: 'Lumado does not run on Windows, Linux, Intel Macs, ChromeOS, or mobile devices. If your team needs cross-platform desktop apps or a Chrome extension, Snagit, Zight, or Loom cover those platforms today.',
  },
  {
    title: 'No vendor-hosted cloud links',
    body: 'Lumado has no Lumado-operated SaaS cloud. You can copy, save, and use macOS Share immediately, or connect your own S3/R2 bucket or self-hosted Docker server. If you want zero-setup hosted links out of the box, CleanShot Cloud, Zight, or Loom are simpler.',
  },
  {
    title: 'No decorative wallpaper backdrops or pixel ruler',
    body: 'Lumado focuses on clear bug reports, code reviews, and privacy. It does not include gradient background frames (CleanShot X and Shottr do), desktop-icon hiding (CleanShot X), or a pixel measurement ruler and color eyedropper (Shottr).',
  },
  {
    title: 'No cloud AI summaries or automated SOP builders',
    body: 'Lumado transcribes locally on supported macOS 26 devices and exports burned-in or SRT captions, but it does not run cloud AI to auto-write video summaries, remove filler words, or generate step-by-step SOP documents like Loom AI, Zight AI, or Snagit Step Capture.',
  },
]

export const competitors = [
  {
    slug: 'cleanshot-x',
    name: 'CleanShot X',
    shortDesc: 'Polished paid Mac utility with CleanShot Cloud, decorative backgrounds, and desktop hiding.',
    title: 'Lumado vs. CleanShot X (2026) — Honest Mac Comparison',
    metaDesc:
      'Compare Lumado and CleanShot X for Mac: $0 open source vs. $35 one-time, automatic PII redaction, before-and-after comparison, Studio recording, and cloud hosting.',
    verdict:
      'Lumado is the better pick if you want a $0 open-source Mac app with on-device automatic PII redaction, built-in before-and-after recapture comparison, local captions, and self-hosted sharing. CleanShot X ($35 one-time, plus $19/year for updates after year one) is the better pick if you want zero-setup hosted cloud links, gradient wallpaper backgrounds, desktop-icon hiding, or Intel Mac support.',
    pricingSummary:
      'Lumado is $0 with no update renewals or subscriptions. CleanShot X Basic costs $35 one-time for the Mac app, one year of updates, and 1 GB of CleanShot Cloud ($19/year to renew updates); CleanShot Pro is $10/user/month billed annually for unlimited cloud storage and team controls.',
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
    chooseLumado:
      'You use an Apple silicon Mac (macOS 15+), want $0 open-source software, share screenshots with coding agents or teammates via clipboard, or need automatic PII detection and self-hosted control.',
    chooseRival:
      'You want polished marketing screenshots with gradient backgrounds, automatic desktop-icon hiding, Intel Mac support, or instant hosted links via CleanShot Cloud.',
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
    title: 'Lumado vs. Shottr (2026) — Honest Mac Comparison',
    metaDesc:
      'Compare Lumado and Shottr on macOS: $0 open source with MP4/GIF recording and automatic PII detection vs. Shottr’s pixel ruler, eyedropper, and $12 commercial license.',
    verdict:
      'Lumado is the better pick if you want both screenshots and MP4/GIF screen recording in one $0 open-source app, plus automatic PII detection, side-by-side before-and-after recapture comparison, and commercial use with no nag reminders. Shottr ($12 one-time for commercial use, free for personal use with reminders) is the better pick if you only take still screenshots and want a built-in pixel ruler, screen color eyedropper, decorative backdrops, or Intel Mac support.',
    pricingSummary:
      'Lumado is $0 for both personal and commercial use with no reminders. Shottr is free for personal use (with polite upgrade reminders after 30 days) and charges a $12 one-time Basic license for commercial use ($30 Friends Club supporter tier).',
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
    chooseLumado:
      'You want one free, open-source Mac app that handles annotated screenshots, automatic PII redaction, before-and-after comparisons, AND MP4/GIF screen recordings for personal or commercial use.',
    chooseRival:
      'You never need video or GIF recording and rely heavily on a pixel ruler, screen color picker, decorative image frames, or an Intel Mac.',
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
    title: 'Lumado vs. Snagit (2026) — Honest Comparison',
    metaDesc:
      'Compare Lumado and TechSmith Snagit: $0 offline Mac tool with automatic PII redaction vs. Snagit’s $39/year Windows + Mac suite, Step Capture, and SOP templates.',
    verdict:
      'Lumado is the better pick for Apple silicon Mac users who want a $0, fast, offline-first capture and recording tool with on-device PII redaction, before-and-after comparisons, and no annual subscription or account sign-in. TechSmith Snagit ($39/year individual, $48/year business) is the better pick if you need Windows and Mac parity, automated Step Capture guides, document templates, or managed enterprise IT licensing.',
    pricingSummary:
      'Lumado is $0 forever with no account required. Snagit moved to an annual subscription model: $39/year for Individual (requires a TechSmith account with periodic online sign-in) or $48/year for Business with IT seat management and offline activation keys.',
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
    chooseLumado:
      'You work on an Apple silicon Mac, dislike recurring subscriptions and mandatory accounts, and want fast screenshots, on-device PII redaction, before-and-after comparisons, and clean MP4/GIF recording for $0.',
    chooseRival:
      'You work across Windows and Mac, build formal customer SOPs and training manuals using Step Capture and templates, or need enterprise IT seat management.',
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
    title: 'Lumado vs. Zight (2026) — Honest Comparison',
    metaDesc:
      'Compare Lumado and Zight (formerly CloudApp): $0 local-first Mac capture with free PII redaction vs. Zight’s $119.40/yr cloud links, Chrome extension, Windows, and AI.',
    verdict:
      'Lumado is the better pick if you want a $0, local-first Apple silicon Mac app with unlimited recording length, free automatic screenshot PII redaction, on-device OCR, and before-and-after comparisons without uploading every capture to a vendor cloud. Zight (Share free with limits; Create $119.40/year) is the better pick if you want instant vendor-hosted links, a Chrome extension, Windows and mobile apps, video redaction, or AI-generated step-by-step guides.',
    pricingSummary:
      'Lumado is $0 with no recording length limits on MP4 and free on-device PII redaction. Zight’s free Share plan caps videos at 5 minutes (720p) and GIFs at ~15 seconds and gates screenshot redaction behind paid plans. Zight Create is $9.95/month billed annually ($119.40/year); Collaborate is $144/year per user.',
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
    chooseLumado:
      'You are on an Apple silicon Mac, want unlimited local recording and free PII redaction without a $119.40/year SaaS subscription, and prefer keeping captures off third-party clouds or hosting them yourself.',
    chooseRival:
      'You want instant cloud links with zero server setup, work across Windows/Mac/Chrome/mobile, or need AI video summaries, video redaction, Request Links, and HIPAA/SSO enterprise features.',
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
    title: 'Lumado vs. Loom (2026) — Honest Comparison',
    metaDesc:
      'Compare Lumado and Loom: $0 local-first Mac screenshots + unlimited MP4/GIF recording vs. Loom’s $180/yr cloud video links, Windows/Chrome support, and Loom AI.',
    verdict:
      'Lumado is the better pick if you want a $0 Apple silicon Mac app for both serious annotated screenshots (scrolling capture, Spotlight, OCR, automatic PII redaction, before-and-after comparison) and unlimited local MP4/GIF screen recordings with no 25-video or 5-minute ceiling. Loom (Starter free up to 25 videos / 5 min; Business $180/year; Business + AI $240/year) is the better pick if your primary workflow is async team video messaging with instant cloud streaming, Windows/Chrome/mobile apps, and AI summaries or text-based video editing.',
    pricingSummary:
      'Lumado is $0 with unlimited local MP4 videos and no duration caps. Loom’s free Starter plan limits creators to 25 videos, 5 minutes per recording, and 720p; Loom Business costs $15/user/month billed annually ($180/year, or $18/month monthly), and Business + AI costs $20/user/month annually ($240/year).',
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
    chooseLumado:
      'You are on an Apple silicon Mac and need great screenshots, automatic PII redaction, GIFs, and unlimited local MP4 screen recordings without paying $180/year or sending private screens to a third-party cloud.',
    chooseRival:
      'You record frequent async team updates across Mac, Windows, or Chrome and want instant hosted streaming links, emoji reactions, 50-language cloud captions, and AI filler-word removal or text-based editing.',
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
    q: 'What is the best free screen capture tool for Mac in 2026?',
    a: 'For Apple silicon Macs running macOS 15 or later, Lumado is the most complete completely free option: it includes annotated screenshots, scrolling capture, Spotlight, on-device OCR, automatic PII redaction, before-and-after recapture comparison, and unlimited local MP4 plus GIF recording with no account or subscription. Shottr is also free for personal use (still screenshots only, $12 for commercial use).',
  },
  {
    q: 'Which Mac screenshot app has automatic PII redaction for free?',
    a: 'Lumado includes on-device Privacy Review at $0. It uses Apple Vision OCR locally on your Mac to flag email addresses, phone numbers, Luhn-valid credit card numbers, and IPv4 addresses, then covers your selected matches with solid opaque blocks. Snagit offers Smart Redact on its $39/year plan and Zight offers redaction on paid plans starting at $119.40/year.',
  },
  {
    q: 'Does Lumado work on Windows or Intel Macs?',
    a: 'No. Lumado 1.0.2 runs exclusively on Apple silicon Macs with macOS 15 (Sequoia) or later. If you need Windows support, consider Snagit, Zight, or Loom. If you need an Intel Mac app, CleanShot X and Shottr both support Intel Macs.',
  },
  {
    q: 'Why does Lumado not include instant hosted cloud links?',
    a: 'Lumado is local-first and open source with zero SaaS hosting costs or subscriptions. Captures stay on your Mac until you copy, save, or share via macOS. When you do want shareable web links, you can point Lumado at your own S3 or Cloudflare R2 bucket or run the AGPLv3 self-hosted Docker server.',
  },
  {
    q: 'Which screenshot tool is best for working with coding agents like Claude and Codex?',
    a: 'Lumado is designed specifically for that loop: grab a region or scrolling page, point to the UI bug with Spotlight or an arrow, run automatic Privacy Review to block personal data, copy-paste straight into your chat, and then use Recapture + Compare to inspect the fix side by side in the exact same frame.',
  },
]

export const bestToolFaqs = [
  {
    q: 'Why is Lumado free if competitors charge $35 to $180?',
    a: 'Lumado is an open-source, local-first Mac app (GPLv3) with no vendor-hosted cloud servers to bill you for. Running everything natively on Apple silicon eliminates cloud storage, transcoding, and SaaS account overhead, keeping the full app $0 for personal and commercial use.',
  },
  {
    q: 'What makes Lumado better than macOS’s built-in Screenshot tool?',
    a: 'macOS Screenshot (⌘⇧5) handles basic captures and simple recordings, but Lumado adds scrolling screenshots up to 24,000 px tall, 14 non-destructive markup tools including Spotlight and numbered steps, automatic on-device PII detection with opaque redaction, searchable OCR history, before-and-after recapture comparisons, animated GIF recording, click-zoom effects, and optional S3 or self-hosted link sharing.',
  },
  {
    q: 'Does Lumado upload my screenshots or use analytics?',
    a: 'No. By default Lumado operates 100% offline with zero accounts, zero analytics, and zero telemetry. All OCR text recognition, Privacy Review scanning, video encoding, and local captions run on your Mac. Files leave your Mac only when you explicitly copy, save, use macOS Share, or upload to your own S3 bucket or self-hosted server.',
  },
  {
    q: 'When should I choose a different screen capture tool instead of Lumado?',
    a: 'Choose Snagit, Zight, or Loom if you need Windows, a Chrome extension, or mobile apps. Choose CleanShot X or Shottr if you need an Intel Mac build, gradient wallpaper frames, or a pixel ruler/eyedropper. Choose CleanShot Cloud, Zight, or Loom if you want zero-setup vendor-hosted links or cloud AI video summaries.',
  },
]
