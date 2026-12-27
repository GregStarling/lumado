# Glint for Mac

Capture a region, mark it up and come back to it after a fix. Glint keeps previous versions, finds text in screenshots on your Mac and lets you update a shared link when you're ready. You can work offline without an account.

**1.0 release candidate 1 · macOS 15 or newer.** This local build uses an ad hoc signature. The [verification report](docs/verification.md) covers the tested features and remaining checks. Use the [offline Mac check](docs/mac-check.html) in a browser to verify permissions, the full display workflow, live audio and login startup. No public release has been published.

## Build and open

Use a Mac with full Xcode selected, the macOS 15 or later SDK, developer command line tools, Git and internet access for the first build. This branch was built on Apple silicon. From the checkout run

```sh
./scripts/build-app.sh
open .build/Glint.app
```

The script downloads checksum-pinned Sparkle, FFmpeg, x264 and pkgconf sources or binaries as appropriate. It compiles the media helper, builds the app for Apple silicon and Intel, applies an ad hoc signature, verifies the bundle, renders synthetic sample windows and creates `.build/Glint.zip`. Keep the checkout in a directory without spaces for the native dependency build. For a quick development build use `swift build`. Run the packaged app for permissions, recording and login item checks. A development build without a prepared Sparkle framework omits the updater.

### First minute

1. Open the library. Choose **Try a sample** to see two local versions without granting device access. Click the split rectangle beside the title to compare them. Or drag in your own image.
2. Choose an arrow, drag to draw, then use **⌘Z** to undo. Use the solid rectangle for opaque redaction. Blur and pixelation are visual effects. The original stays in the local library so that you can edit again.
3. Click **Copy** to paste the flattened result into another app. Use **⌘S** to save it. Choose **…** for JPEG export, recognized text or **Add image revision**.
4. When ready, select **Capture**. macOS may ask for screen recording permission. To change it later, open Glint Settings from the menu bar. The microphone and camera are optional.
5. Select a region. Drag the floating preview into another app, or click it to edit. Open that version in history and click the viewfinder next to its title to recapture the same portion of that display. Each recapture starts without previous annotations. Review sensitive content before sharing.

Glint lives in the menu bar. Closing the library leaves shortcuts active. Select **Quit Glint** in the menu to exit.

| Default shortcut | Action |
| --- | --- |
| ⌥⇧⌘1 | Select a region on one connected display |
| ⌥⇧⌘2 | Choose a window |
| ⌥⇧⌘3 | Capture the display under the pointer |
| ⌥⇧⌘R | Recording controls |
| ⌥⇧⌘G | Library |
| ⌘O / ⌘V / ⌘F | Import, paste or search in Glint |

With the screenshot or recording area picker open, press an arrow key to start with a centered region. Arrows move the region, Shift and arrows resize it, and Option changes the step to ten points. Return confirms and Escape cancels. On the markup canvas use the left and right bracket keys to select annotations. Move them with arrows, or Option and arrows for ten pixels.

Hold the pointer over a markup tool to see its shortcut. Select a mark to move it, drag its top-right handle to resize, double-click text to edit it or press Delete to remove it. Use the zoom controls for detail. In Settings, change shortcut keys or disable individual shortcuts, choose the post-capture action and manage login startup.

## Choose where captures live

- **Local only** is the default. Data lives under `~/Library/Application Support/Glint/`, including original images, thumbnails, recognized text, editable annotations and unfinished recordings. **Delete this version** removes its local files and library record. No automatic retention limit is applied.
- **[Your object storage](docs/sharing.md)** uses S3-compatible storage. These are public file links. The bucket operator controls deletion. Use a dedicated media origin.
- **[Self-hosted server](server/README.md)** adds private and password links, expiry, replacement versions, discussion and basic view statistics. The initial desktop and web publishing preference is private. Change permissions deliberately. A replacement publishes only after processing succeeds. Previous comments stay with the version they refer to.

Only a chosen Share action uploads content from the Mac. Previously queued uploads resume while the configured destination is active. Local deletion, canceling a queued upload and removing a remote link are separate actions. See [recording and recovery](docs/recording.md) and [sharing and retries](docs/sharing.md).

## Check the build

Run `swift test` for desktop tests. A full Homebrew FFmpeg is used to generate synthetic video fixtures. Build the bundled helper first to exercise it. Server checks require Node 22.16+, npm, FFmpeg, ffprobe and a Playwright browser. From the checkout run

```sh
(cd server && npm ci && npx playwright install chromium)
./scripts/check.sh
```

The default run uses local disk and disposable PostgreSQL. To exercise S3 and the desktop loopback client, follow the fixture setup in [server verification](server/README.md#verification) and [desktop verification](docs/sharing.md#verification). Supply all four GLINT_TEST variables together when using the combined script. Use only local test credentials. Set GLINT_CHROMIUM to a compatible local headless Chromium executable to reuse an existing browser.

See [verification and release checks](docs/verification.md), [signed update testing](docs/update-verification.md) and the [original system specification](SPEC.md).

## Licensing

The macOS client is [GPLv3](COPYING.GPLv3). The server and web client are [AGPLv3](COPYING.AGPLv3). Sparkle's license is in the built app. Retain the exact matching FFmpeg and x264 source archives, checksums, build scripts and notices for any distribution.
