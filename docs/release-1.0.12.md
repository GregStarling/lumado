# Lumado 1.0.12 for Mac

[Download Lumado 1.0.12](https://github.com/GregStarling/lumado/releases/download/v1.0.12/Lumado-1.0.12.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.12

- **Instant launch, search, and capture:** Normalized SQLite library metadata with FTS5 trigram search makes cold launch up to 43–94× faster, library loads up to 50× faster with 28× less memory, and full-text search across 5,000–20,000 captures sub-millisecond. Taking a screenshot and copying it to the clipboard now completes off the main thread without stalling the UI, and batch-importing dozens of 5K PNGs uses APFS clones with near-zero memory overhead.
- **Smoother canvas, region picker, and scrolling capture:** Live canvas dragging, arrow-key nudging, color-picker styling, and Compare mode now render smoothly at 5K Retina without redundant OCR or memory leaks. RegionPicker hover and drag are 15–65× faster with zero post-dismiss memory retention, detached crops drop pinned/scroll memory by over 100×, and scrolling capture stitching is 6–8× faster.
- **Hardware-speed PNG, GIF, video trim, and native captions:** Parallel SIMD PNG encoding is up to 12.8× faster than ImageIO, GIF export is 15.4× faster and 18% smaller, Smart-Cut 4K video trimming is 18–69× faster with zero pre-cut frame bleed, single-take recordings stream-copy AAC audio 14× faster, and captions now default to lossless native MP4 (`tx3g`) soft subtitles (211× faster) with an optional "Burn captions into video" toggle.
- **Faster streaming uploads & self-hosted server/web upgrades:** Mac uploads now use a multi-lane queue with adaptive 2→4× concurrent streaming multipart transfers (eliminating head-of-line blocking and buffering RAM). The optional self-hosted server and web viewer add PostgreSQL `LISTEN/NOTIFY` workers (zero idle DB polling), zero-copy S3 assembly, selective H.264/AAC remux, looping MP4 playback for animated GIFs (keeping the original GIF for download), paginated comments, SSR viewer bootstrap, and off-main-thread Web Worker hashing.

## Install or upgrade

If you have Lumado 1.0.3 or later, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.12.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.12/Lumado-1.0.12.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.12.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
