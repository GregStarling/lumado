# Lumado for Mac

Take a screenshot, mark the part that matters, and paste it into a chat with your coding agent or teammates. Recapture the same area and compare the fix side by side. Lumado works offline without an account.

**[Download Lumado 1.0.2 for Mac](https://github.com/GregStarling/lumado/releases/download/v1.0.2/Lumado-1.0.2.dmg)**

Free for Apple silicon Macs with macOS 15 or later. The signed and notarized installer includes an offline guide. Optional sharing through your own server or storage provider may incur hosting costs.

[Website](https://lumado.app/) &nbsp; [Compare prices](https://lumado.app/compare) &nbsp; [Release notes and checksum](https://github.com/GregStarling/lumado/releases/tag/v1.0.2)

Quit any running copy of Lumado. Open the disk image, drag **Lumado** into **Applications** and open it from there. Choose **Set up screen access** to capture your screen, or try the sample in an empty library without granting permission. The **Lumado Guide** folder on the disk image includes an offline walkthrough, sample pages and source code.

**Check for updates.** In packaged builds from this checkout, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**. When a signed update is available, choose **Update**. Lumado downloads and verifies the update, installs it and reopens automatically. Finish any capture or export first. Choose **Not Now** to keep working.

**Moving from the published 1.0.2 build or earlier?** Install the first release with the updater manually. Download [the latest signed disk image](https://github.com/GregStarling/lumado/releases/latest), quit Lumado and replace the app in Applications. Your local library is stored separately. If the update feed is unavailable, **View Release** opens the manual download when GitHub lists a newer Mac version. See the [verification report](docs/verification.md) for test coverage and open checks.

## Upgrading from 1.0.1 or Glint

Quit both apps before replacing Lumado in Applications. On first launch, Lumado copies your earlier captures, edits, versions, search text, links, and recoverable recordings into its library. It also imports shortcuts, screenshot behavior, and sharing settings. If you’ve already used a newer local build, its captures and settings take priority.

The original library stays in `~/Library/Application Support/Glint` as a backup. New captures go to `~/Library/Application Support/Lumado`. The import runs once. If it can’t finish, keep both folders, check available space and file access, then reopen Lumado to retry.

Check screen access and **Open at login** after upgrading. If you use hosted sharing, reconnect in **Sharing**. Tokens and storage keys stay in the old Keychain entry. Check your destination and choose **Retry** in **Uploads** to resume a paused transfer.

## Quick Capture

Open **Lumado** from Applications or the Dock. While Lumado is running, click the camera bird in the menu bar to get the same controls beside your work. If the icon is hard to find, open Quick Capture from the Dock and choose **More (…) → Find Lumado in Menu Bar**. The panel opens beneath the icon. To import a file, release it when the bird highlights or drop it into Quick Capture. To keep Lumado on the Dock after you quit, right-click its icon and choose **Options → Keep in Dock**.

- **Screenshot** freezes the screen. Drag over part of it or click once to take that whole display. Right-click or press Escape to cancel. The floating preview lets you edit, copy, save, pin or share.
- **Annotate** uses the same selection and opens the editor with the arrow ready. This skips the usual after-capture action.
- **Record** and **GIF** show settings in Quick Capture. Switch between them without leaving the window. Use the back arrow, Escape or the red close button to return to recent captures. When selecting a recording area, Escape returns to settings.
- **5s Timer** gives you five seconds to open a menu or reveal a tooltip. Cancel from the countdown bar or let the screen freeze, then drag over a region or click for the entire display.
- **Window** offers a window chooser. **Full Screen** captures the display under the pointer immediately. **More (…) → Paste image or file** or ⌘V imports from the clipboard.
- Search or open a recent capture, copy it, or share it. The link icon copies an existing shared link. Choose **Open library** for the full history and editor. Drop files on the panel or use **Import file**.

For a larger target, drop images or videos on Lumado’s Dock icon, even when the app is closed. Finder’s **Open With → Lumado** also works for PNG, JPEG, HEIC, TIFF, WebP, GIF, MP4 and MOV files. Lumado imports a local copy and leaves the original in place.

### Scrolling screenshots

1. Open **Scroll** in Quick Capture or **Scrolling screenshot** in the library. **Scrolling Screenshot** is also in the Capture and Dock menus.
2. Drag around the scrolling content on one display. Keep the center inside the page and leave out the toolbar, scrollbar, sticky headers and animated sidebars.
3. In builds from this checkout, Lumado scrolls automatically and opens one editable PNG when the page stops moving. The first time, choose **Auto-scroll** to allow Lumado in **System Settings → Privacy & Security → Accessibility**, return to the page and choose **Auto-scroll** again. You can always scroll by hand. The published 1.0.2 build uses manual scrolling and **Finish**.
4. Choose **Done** to stop early and keep the screenshot, or press **Esc** to discard it. **Pause** lets you scroll by hand. Choose **Auto-scroll** to resume.

If nothing moves, scroll down by less than half a window at a time. If the panel loses the overlap, slowly scroll back up until it finds a match. During a warning, **Done** keeps only the last verified result. Captures are limited to 24,000 pixels in height or 36 megapixels, whichever comes first.

Open [the offline sample page](docs/scroll-check.html) in a browser to check all six section numbers. All contact details on it are fictional.

### Set up access

1. Click **Set up screen access** at the bottom of Quick Capture. You can also use **Settings → Screen Recording → Set up…**. Lumado opens the [Screen & System Audio Recording pane](https://support.apple.com/guide/mac-help/mchld6aa7d23/mac) and keeps a small guide in front.
2. If Lumado is listed in the top section, turn it on. Otherwise drag the Lumado tile from the guide into that list. You can also use **+** and choose the installed Lumado app. Approve the change and choose **Quit & Reopen** if macOS asks. A local ad hoc rebuild or move can require approval again. If Lumado is already switched on and still reports missing access after reopening, remove the old Lumado entry with **−** and drag this copy back into the list.
3. **Microphone** and **Camera** are optional. Select **Request** beside either device to bring up its own macOS prompt without starting a recording. After a decision, use **Settings…** to review it. Close the guide with **Done**. The Quick Capture gear also contains **Open at login**.

### Spotlight

Open an image or choose **Annotate**. Select **Spotlight** in the toolbar under the image. Drag around what you want people to see. The selected area stays bright, with a pink outline, and the rest darkens. Draw more boxes to keep several areas bright. Choose a different border color or stroke width before drawing. The separate highlighter still adds a translucent color over a selection.

Use **Select** to move a box or resize it from its top-right handle. While the box is selected, change the color or pixel width in the toolbar to restyle just that box. Drawing defaults stay the same. Undo and redo work like other annotations. Lumado keeps the boxes editable locally and includes the effect when you copy, save or share. The dimmed area remains readable. Use **Redact** for sensitive information.

## Build and open

Use an Apple silicon Mac with full Xcode selected, the macOS 26 or later SDK, developer command line tools, Git and internet access for the first build. The 1.0.0 download was universal. Subsequent builds target Apple silicon only. From the checkout run

```sh
./scripts/build-app.sh
open -R .build/Lumado.app
```

The second command reveals the app in Finder. Move it to Applications before opening it for everyday use. Quit any earlier copy first.

The script downloads checksum-pinned Sparkle, FFmpeg, x264 and pkgconf sources or binaries as appropriate. It compiles the media helper, builds the app for Apple silicon only, applies an ad hoc signature, verifies the bundle, renders synthetic sample windows and creates `.build/Lumado.zip`. Keep the checkout in a directory without spaces for the native dependency build. For a quick development build use `swift build`. Run the packaged app for permissions, recording and login item checks. An unbundled development build can show the latest public release but lacks an installed version to compare.

### Editing a capture

1. Click a recent image in Quick Capture. With an empty library, **Try a sample** creates two local versions without requesting device access. Choose **Compare** beside the title. Select the earlier version, then choose **Side by side** or **Stacked**. **Copy both** (⌘C), **Save both** and **Share both** include both versions in one labeled image. Review both first. Redacting v2 leaves v1 unchanged. To copy just your edits, choose **Copy v2 only** below the comparison. The button follows the current version number.
2. Choose an arrow and drag to draw. Use the solid rectangle for opaque redaction. Blur and pixelation are visual effects. The original stays in the local library so that you can edit again.
3. Click **Copy** to paste the flattened result into another app. Select **… → Save as…** for a PNG, or choose JPEG export, recognized text or **Add image revision**.
4. For a capture with a saved region, choose **Recapture** beside its title to capture the same portion of that display. Each recapture starts without previous annotations. Review sensitive content before sharing.

### Review details before sharing

Lumado scans each image locally for possible email addresses, phone numbers, card numbers and IPv4 addresses. Open **Review privacy** or the suggestion count below the canvas. Each numbered box can be toggled. **Redact selected** adds solid blocks as one undoable edit. Use manual **Redact** for anything missed. Check the before and after versions separately.

OCR can miss details or suggest the wrong area. Spotlight, blur and pixelation are visual effects. The original, including its sensitive content, remains in your local library until you delete the version. Earlier exports and links are independent.

### Optional shortcuts

Closing the windows leaves Lumado running in the Dock and menu bar. Right-click the Dock icon for capture actions or choose **Quit Lumado** from the app menu to exit.

| Default shortcut | Action |
| --- | --- |
| ⌥⇧⌘1 | Select a region on one connected display |
| ⌥⇧⌘2 | Choose a window |
| ⌥⇧⌘3 | Capture the display under the pointer |
| ⌥⇧⌘R | Recording controls |
| ⌥⇧⌘G | Library |
| ⌘O / ⌘V / ⌘F | Import, paste or search in Lumado |

With the screenshot or recording area picker open, press an arrow key to start with a centered region. Arrows move the region, Shift and arrows resize it, and Option changes the step to ten points. Return confirms and Escape cancels. On the markup canvas use the left and right bracket keys to select annotations. Move them with arrows, or Option and arrows for ten pixels.

Hold the pointer over a markup tool to see its shortcut. Select a mark to move it, drag its top-right handle to resize, double-click text to edit it or press Delete to remove it. Use the zoom controls for detail. In Settings, change shortcut keys or disable individual shortcuts, choose the post-capture action and manage login startup.

## Choose where captures live

- **Local only** is the default. Data lives under `~/Library/Application Support/Lumado/`, including original images, thumbnails, recognized text, editable annotations and unfinished recordings. **Delete this version** removes its local files and library record. No automatic retention limit is applied.
- **[Your object storage](docs/sharing.md)** uses S3-compatible storage. These are public file links. The bucket operator controls deletion. Use a dedicated media origin.
- **[Self-hosted server](server/README.md)** adds private and password links, expiry, replacement versions, discussion and basic view statistics. The initial desktop and web publishing preference is private. Change permissions deliberately. A replacement publishes only after processing succeeds. Previous comments stay with the version they refer to.

Choose **Share** to inspect an export, **Share via Mac** for compatible macOS services, or **Create link** to upload to your configured destination. Previously queued uploads resume while the configured destination is active. Local deletion, canceling a queued upload and removing a remote link are separate actions. See [recording and recovery](docs/recording.md) and [sharing and retries](docs/sharing.md).

## Check the build

Run `swift test` for desktop tests. A full Homebrew FFmpeg is used to generate synthetic video fixtures. Build the bundled helper first to exercise it. Server checks require Node 22.16+, npm, FFmpeg, ffprobe and a Playwright browser. From the checkout run

```sh
(cd server && npm ci && npx playwright install chromium)
./scripts/check.sh
```

On a Mac, run <code>(cd server && npm run build && node test/team-mac.mjs)</code> for an isolated invitation-to-viewer test. The default run uses local disk and disposable PostgreSQL. With a local RustFS executable you can also run `(cd server && LUMADO_RUSTFS=/absolute/path/to/rustfs npm run integrated)` to create disposable S3 and API fixtures automatically. Run `python3 scripts/check-updater.py --install` after packaging to exercise the Sparkle installer on a disposable test host. To exercise S3 and the desktop loopback client, follow the fixture setup in [server verification](server/README.md#verification) and [desktop verification](docs/sharing.md#verification). Supply all four LUMADO_TEST variables together when using the combined script. Use only local test credentials. Set LUMADO_CHROMIUM to a compatible local headless Chromium executable to reuse an existing browser.

See [verification and release checks](docs/verification.md), [signed update testing](docs/update-verification.md) and the [original system specification](SPEC.md).

## Licensing

The macOS client is [GPLv3](COPYING.GPLv3). The server and web client are [AGPLv3](COPYING.AGPLv3). Sparkle's license is in the built app. Retain the exact matching FFmpeg and x264 source archives, checksums, build scripts and notices for any distribution.
