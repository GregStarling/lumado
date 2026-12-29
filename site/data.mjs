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
    freeDetail: 'All local tools are free for personal and commercial use.',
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
    freeDetail: 'CleanShot X lists no free plan.',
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
    freeDetail: 'The free version shows occasional license reminders.',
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
    freeDetail: 'Try Snagit free for 15 days.',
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
    freeDetail: 'Share includes videos up to five minutes at 720p and GIFs up to 15 seconds.',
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
    freeDetail: 'Starter allows 25 videos per person, up to five minutes each.',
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
        label: 'First year, one user',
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
        label: 'Ongoing free plan',
        values: {
          lumado: y('Full app'),
          'cleanshot-x': n(),
          shottr: y('Personal use'),
          snagit: n('15-day trial'),
          zight: y('5-min clips'),
          loom: y('25 videos'),
        },
      },
      {
        label: 'Capture offline without an account',
        values: {
          lumado: y(),
          'cleanshot-x': p('License key'),
          shottr: y(),
          snagit: n('Sign-in'),
          zight: n('Sign-in'),
          loom: n('Sign-in'),
        },
      },
      {
        label: 'Open-source code',
        values: {
          lumado: y('GPLv3 app, AGPLv3 server'),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Local storage by default',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: n('Hosted'),
          loom: n('Hosted'),
        },
      },
    ],
  },
  {
    id: 'platforms',
    title: 'Platforms',
    rows: [
      {
        label: 'Apple silicon Mac',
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
        label: 'Intel Mac',
        values: {
          lumado: n(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'Windows app',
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
        label: 'Chrome extension',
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
        label: 'iOS and Android apps',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: p('Legacy Fuse'),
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
        label: 'Region, window and display',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: p('Varies by app'),
          loom: p('Varies by app'),
        },
      },
      {
        label: 'Scrolling screenshots',
        values: {
          lumado: y('Scroll by hand'),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: y(),
          loom: n(),
        },
      },
      {
        label: 'Recapture a region and compare versions',
        values: {
          lumado: y('Labeled PNG'),
          'cleanshot-x': p('Combine images'),
          shottr: p('Overlay'),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Pin a capture on screen',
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
        label: 'Pixel ruler and color picker',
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
        label: 'Hide desktop icons',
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
    title: 'Markup and text recognition',
    rows: [
      {
        label: 'Arrows, shapes, text, highlights and steps',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y(),
          zight: p('Basic tools'),
          loom: p('Basic markup'),
        },
      },
      {
        label: 'Spotlight a selection',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: y('Spotlight & Magnify'),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Solid redaction, blur and pixelation',
        values: {
          lumado: y(),
          'cleanshot-x': p('Blur'),
          shottr: p('Erase or blur'),
          snagit: p('Blur or cover'),
          zight: p('Paid plans'),
          loom: n(),
        },
      },
      {
        label: 'Find sensitive text in screenshots',
        values: {
          lumado: y('Review matches'),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: y('Smart Redact'),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Read and search text on the device',
        values: {
          lumado: y('Recognized text'),
          'cleanshot-x': p('Read text'),
          shottr: p('Read text'),
          snagit: p('Read text'),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Backgrounds and padding',
        values: {
          lumado: n(),
          'cleanshot-x': y(),
          shottr: y(),
          snagit: p('Templates'),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Generate step-by-step guides',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: y(),
          zight: p('AI guides'),
          loom: p('AI docs'),
        },
      },
    ],
  },
  {
    id: 'recording',
    title: 'Video, GIFs and captions',
    rows: [
      {
        label: 'MP4, system audio, mic and camera',
        values: {
          lumado: y(),
          'cleanshot-x': y(),
          shottr: n(),
          snagit: y(),
          zight: p('Plan limits'),
          loom: p('Plan limits'),
        },
      },
      {
        label: 'Record a GIF',
        values: {
          lumado: y('60 seconds'),
          'cleanshot-x': y(),
          shottr: n(),
          snagit: y(),
          zight: y('15s free'),
          loom: n(),
        },
      },
      {
        label: 'Click zoom and cursor effects',
        values: {
          lumado: y(),
          'cleanshot-x': y('Smart zoom'),
          shottr: n(),
          snagit: p('Cursor'),
          zight: p('Clicks'),
          loom: p('Clicks'),
        },
      },
      {
        label: 'Trim locally and recover interrupted recordings',
        values: {
          lumado: y('Recovery varies'),
          'cleanshot-x': p('Trim'),
          shottr: n(),
          snagit: p('Trim'),
          zight: p('Trim'),
          loom: p('Cloud edit'),
        },
      },
      {
        label: 'Captions and transcription',
        values: {
          lumado: p('SRT, speech on macOS 26+'),
          'cleanshot-x': p('Cloud'),
          shottr: n(),
          snagit: n(),
          zight: p('Paid plans'),
          loom: y('Cloud'),
        },
      },
      {
        label: 'AI summaries, chapters and filler word removal',
        values: {
          lumado: n(),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: p('Paid features'),
          loom: p('Business + AI'),
        },
      },
    ],
  },
  {
    id: 'sharing',
    title: 'Sharing and team access',
    rows: [
      {
        label: 'Links hosted by the vendor',
        values: {
          lumado: n(),
          'cleanshot-x': y('1 GB on Basic'),
          shottr: y('Public links'),
          snagit: y('Screencast'),
          zight: y(),
          loom: y(),
        },
      },
      {
        label: 'Direct upload to S3 or R2',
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
        label: 'Self-hosted links with passwords, expiry and comments',
        values: {
          lumado: y('Docker'),
          'cleanshot-x': n(),
          shottr: n(),
          snagit: n(),
          zight: n(),
          loom: n(),
        },
      },
      {
        label: 'Managed seats and single sign-on',
        values: {
          lumado: n(),
          'cleanshot-x': p('Pro plan'),
          shottr: n(),
          snagit: p('Business'),
          zight: p('Scale'),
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
    title: 'Lumado vs. CleanShot X for Mac | Pricing and features',
    shortDesc: 'Mac screenshots with presentation backgrounds and hosted links.',
    summary:
      'Lumado helps you mark a bug and compare the fix for free. CleanShot X adds presentation backgrounds, hides desktop icons and hosts links for you.',
    pricingSummary:
      'Basic includes a year of updates and 1 GB of storage. Renew updates for $19 a year. Pro costs $10 per person per month billed annually.',
    lumadoWins: [
      'Capture and record offline without an account, a subscription or an update fee. The Mac app is open source.',
      'Review suggested matches for private details on your Mac. Choose which ones to cover with solid blocks.',
      'Recapture the same region after a change. Copy both versions into one labeled image.',
      'Edit SRT subtitles or burn captions into an MP4. Local transcription needs a supported Mac on macOS 26 or later and an installed language model.',
      'Upload public files to S3 or R2, or run the Lumado server for passwords, expiry dates and comments.',
    ],
    rivalWins: [
      'Share links through CleanShot Cloud. Basic includes 1 GB of storage. Pro includes unlimited storage.',
      'Frame a screenshot with a background, padding and rounded corners.',
      'Hide desktop icons during capture. CleanShot X also supports Intel Macs.',
      'Show keystrokes during recording and edit video in Studio mode. CleanShot Cloud supports 4K video. The app is also available through Setapp.',
      'Use Pro for custom domains, branding and team management.',
    ],
    faqs: [
      {
        q: 'Can I replace CleanShot X with Lumado for free?',
        a: 'Yes, if you need screenshots, scrolling capture, editable markup or MP4 and GIF recording on Apple silicon. Keep CleanShot X if you rely on its hosted links, desktop hiding or presentation backgrounds.',
      },
      {
        q: 'How do I cover sensitive text?',
        a: 'CleanShot X includes a blur tool. Lumado can suggest private details on a screenshot. Check the suggestions and use solid redaction on anything sensitive, including any details the scan missed.',
      },
      {
        q: 'How do the recording tools differ?',
        a: 'Both apps record video and GIFs. Lumado can zoom in on clicks in an MP4 and save editable SRT captions. CleanShot X can show keystrokes and includes a video editor and cloud transcription.',
      },
      {
        q: 'Which app can I use on an Intel Mac?',
        a: 'The current Lumado download needs Apple silicon. Check the <a href="https://cleanshot.com/faq">CleanShot X system requirements</a> for your macOS version.',
      },
    ],
  },
  {
    slug: 'shottr',
    name: 'Shottr',
    title: 'Lumado vs. Shottr for Mac | Pricing and features',
    shortDesc: 'Measure pixels and sample colors on a Mac.',
    summary:
      'Both apps can mark up screenshots for free at home. Lumado also records MP4s and GIFs and includes commercial use. Shottr adds a ruler and color picker.',
    pricingSummary:
      'Basic includes commercial use. The optional Friends Club license costs $30.',
    lumadoWins: [
      'Record an MP4 with a microphone, system audio, a camera bubble and click zoom. Record a silent GIF up to 60 seconds.',
      'Use the same free Mac app for personal and commercial work without license reminders.',
      'Review suggestions for email addresses, phone numbers, card numbers and IPv4 addresses. Choose the details to redact.',
      'Recapture the same region and export a labeled comparison of the two versions.',
      'Host links with passwords, expiry dates and comments on your own server.',
    ],
    rivalWins: [
      'Measure spacing with a pixel ruler or copy a color value with the eyedropper.',
      'Put a screenshot on a gradient background with shadows and rounded corners.',
      'Choose Shottr’s public upload service or your own S3-compatible storage.',
      'Capture screenshots on Intel Macs as well as Apple silicon.',
      'Use automatic scrolling capture or stitch images manually. Read a QR code from the screen.',
    ],
    faqs: [
      {
        q: 'Can Shottr record video or GIFs?',
        a: 'Shottr focuses on screenshots. For a recording, Lumado saves an MP4 with optional sound and camera, or a silent GIF up to 60 seconds.',
      },
      {
        q: 'Can I use either app for paid work?',
        a: 'Lumado is free for personal and commercial use. Shottr’s free option is for personal use. Basic costs $12 once and includes commercial use.',
      },
      {
        q: 'Which design tools does Shottr add?',
        a: 'Shottr can measure the gap between elements, copy a color value, read a QR code or put a screenshot on a gradient background. Lumado focuses on markup and comparing versions.',
      },
      {
        q: 'Can I use my own S3 or R2 storage?',
        a: 'Yes. Lumado supports S3-compatible storage, including Cloudflare R2, for public file links. <a href="https://shottr.cc/kb/upload/">Shottr supports S3 uploads</a> too. For password-protected links in Lumado, use the separate server.',
      },
    ],
  },
  {
    slug: 'snagit',
    name: 'Snagit',
    title: 'Lumado vs. Snagit for Mac | Pricing and features',
    shortDesc: 'Screenshots and step-by-step guides for Mac and Windows.',
    summary:
      'Lumado gives Mac users free capture, recording and a way to check a fix. Snagit also runs on Windows and can turn a sequence of clicks into a guide.',
    pricingSummary:
      'Individual requires a TechSmith account. Business costs $48 per user per year and supports license reassignment.',
    lumadoWins: [
      'Use all local tools without an annual fee. At the current Individual price, five years of Snagit would cost $195 before tax.',
      'Take screenshots and record offline without signing in to an account.',
      'Record a region or display using ScreenCaptureKit on your Mac. Trim a copy and keep the original.',
      'Use Spotlight to mark a detail. Recapture a region and copy a labeled before-and-after image.',
      'Inspect the open-source app and server. For links, use S3, Cloudflare R2 or a server you run.',
    ],
    rivalWins: [
      'Use Snagit on Windows and Mac. TechSmith no longer updates its Fuse mobile import app, so compatibility varies.',
      'Use Step Capture to turn a series of clicks into instructions with screenshots.',
      'Make guides with templates, stamps and simplified graphics. Continue editing video in Camtasia.',
      'Capture long pages and wide spreadsheets with scrolling capture.',
      'Manage license assignments on a Business plan. Share work through Screencast.',
    ],
    faqs: [
      {
        q: 'Can both apps find sensitive text?',
        a: 'Yes. Snagit offers Smart Redact. Lumado scans screenshots on your Mac and suggests details to cover. Check what it found, select the matches and redact anything it missed by hand.',
      },
      {
        q: 'What does a Snagit subscription include?',
        a: 'The $39 annual Individual license includes Mac and Windows capture, updates and tools for making guides. Lumado is free and open source. Hosting links yourself can cost extra.',
      },
      {
        q: 'Can I install Lumado on Windows?',
        a: 'The public download is for Apple silicon Macs running macOS 15 or later. Snagit supports Windows and Mac. <a href="https://support.techsmith.com/hc/en-us/articles/49558557200781-The-Future-of-Fuse">Mobile imports with Fuse</a> depend on compatibility.',
      },
      {
        q: 'Can I use Snagit offline without an account?',
        a: 'Individual requires a TechSmith sign-in and periodic license checks. Ask about offline activation with a <a href="https://www.techsmith.com/store/snagit/teams">Business license</a>. Lumado can capture, edit and record offline without an account.',
      },
    ],
  },
  {
    slug: 'zight',
    name: 'Zight',
    title: 'Lumado vs. Zight for Mac | Pricing and features',
    shortDesc: 'Hosted screenshots and video links with a free sharing plan.',
    summary:
      'Use Lumado to redact screenshots and keep recordings on your Mac. Zight hosts links for you and has a free plan for sharing short clips.',
    pricingSummary:
      'Create includes screenshot redaction at $9.95 a month billed yearly. Collaborate is $144 a year per person.',
    lumadoWins: [
      'Record local MP4s beyond five minutes, subject to disk space. Resolution depends on the capture area and encoder. GIFs run up to a minute.',
      'Apply solid redactions to a screenshot for free. Review suggested matches and cover anything the scan missed.',
      'Keep originals and editable marks on your Mac. You control the storage or server for optional links.',
      'Search past screenshots by text recognized on your Mac.',
      'Recapture a region after a fix and show both versions together.',
    ],
    rivalWins: [
      'Share hosted links even on the free Share plan. No storage setup is required.',
      'Use Mac, Windows, Chrome, iOS or Android.',
      'Generate transcripts, summaries and guides from recordings on eligible plans.',
      'Request a recording from a customer. Paid options include video redaction and automated guides.',
      'Use Scale for SAML single sign-on and group permissions. Contact Zight about a business associate agreement for health data.',
    ],
    faqs: [
      {
        q: 'What can I do for free with each app?',
        a: 'Lumado includes screenshot redaction, local MP4 recording and silent GIFs up to one minute. Zight Share hosts links and includes videos up to five minutes at 720p and GIFs up to 15 seconds.',
      },
      {
        q: 'Does Zight Share include screenshot redaction?',
        a: 'Zight lists blur and redaction on paid plans, starting with Create. In Lumado, you can redact screenshots for free. Check the flattened copy before you send it.',
      },
      {
        q: 'Who hosts my shared files?',
        a: 'Zight hosts shared links. With Lumado, paste a copy into another app, upload public files to your own S3 or R2 storage, or run the Lumado server for private links.',
      },
      {
        q: 'Can Lumado redact video or generate AI summaries?',
        a: 'No. Redaction works on still images. You can trim a recording and add captions. Zight offers video redaction, transcripts and summaries on eligible plans.',
      },
    ],
  },
  {
    slug: 'loom',
    name: 'Loom',
    title: 'Lumado vs. Loom for Mac | Pricing and features',
    shortDesc: 'Video messages with hosted playback and viewer reactions.',
    summary:
      'Lumado saves MP4s on your Mac and lets you mark up stills. Loom hosts video messages so teammates can reply at a specific moment without downloading a file.',
    pricingSummary:
      'Business costs $15 per month billed yearly or $18 monthly. Business + AI costs $20 a month billed yearly ($240 a year).',
    lumadoWins: [
      'Record an MP4 without a plan limit on length or number of recordings. Disk space and the selected area affect what you can capture.',
      'Capture long pages, point to a detail with Spotlight and redact selected text on stills. Recapture a region to check a change.',
      'Make a silent GIF up to 60 seconds with a choice of frame rate and width.',
      'Keep MP4 files on your Mac, trim a copy and edit captions. On supported Macs with macOS 26 or later and an installed language model, transcribe locally.',
      'Run your own server for private or password-protected links, expiry dates and timestamped comments.',
    ],
    rivalWins: [
      'Send a playback link that opens in a browser. Loom hosts and streams the video.',
      'Use Business + AI for titles, summaries, chapters, transcript editing and filler word removal. Turn a walkthrough into Jira work items.',
      'Record on Mac, Windows, Chrome, iOS or Android.',
      'Get automatic transcripts and captions in supported languages, including on Starter.',
      'Collect emoji reactions and comments. Connect to Slack or Jira. Enterprise adds single sign-on and user provisioning.',
    ],
    faqs: [
      {
        q: 'Can I replace Loom on my Mac?',
        a: 'Choose Lumado for local recordings, annotated screenshots and short GIFs. Loom is a better fit if you want hosted playback, viewer reactions and video summaries without running a server.',
      },
      {
        q: 'How do the screenshot tools differ?',
        a: 'Loom can share a screenshot by link. Lumado adds scrolling capture, Spotlight and a local privacy check. After a fix you can capture the same region and compare the two versions.',
      },
      {
        q: 'Does Lumado have a five-minute limit?',
        a: 'Loom Starter allows 25 videos per person, up to five minutes each. Lumado has no plan limit on MP4 length. You need space to store the recording. Silent GIFs stop after 60 seconds.',
      },
      {
        q: 'Can viewers comment at a specific time?',
        a: 'Yes. Loom hosts comments on its video pages. Lumado supports timestamped comments on the optional server you run. A public file link from S3 or R2 has no comment thread.',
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
