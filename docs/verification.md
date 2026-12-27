# Glint 1.0 beta verification

The local Mac application and both self-hosted deployment modes built and ran with synthetic data on December 27, 2026. The live-device and distribution checks below remain open. No external accounts or real credentials were used.

## Results

| Check | Observed |
| --- | --- |
| Clean native build | A fresh copy of the source compiled the FFmpeg helper, Swift client and Sparkle support. The two independently built FFmpeg helpers had identical SHA-256 digests. |
| Packaged app | After extracting the ZIP, codesign verified the ad hoc signature, and lipo reported arm64 and x86_64 for Glint, Sparkle and FFmpeg. The extracted arm64 app rendered empty, edited, compact dark and comparison windows offscreen. |
| Desktop | 31 XCTest cases passed. The combined run included isolated pointer events, a private pasteboard, OCR, the recording helper, restart tests, S3 and the live local Glint API. No device input was captured. |
| Server | Node reported 16 passes, zero failures and zero skips. Seven scenarios ran against each storage driver, plus two enclosing tests. Each backend used a clean PostgreSQL 17 database. |
| Docker | Built the image, created fresh admin accounts and uploaded synthetic PNGs through two separate Compose projects. Both returned rendered images from their media origins. The S3 server used a disposable RustFS bucket. |
| Browser | Chromium completed setup, token creation, uploads, failed and successful replacements, version comparison, comments, access controls and timestamped playback at desktop and phone widths. A separate walkthrough also exercised invite signup, token revocation and link removal. |
| Independent review | The reviewer repeated the repaired stale preview, filter alpha, OCR, expired thumbnail, long GIF and failed replacement scenarios successfully. A dedicated Swift fixture covers interrupted finalization. |

## Regressions worth keeping

- The original opaque PNG test passed when filters still retained opaque source pixels over a transparent pattern. The rendered result now replaces pixels with copy blending. An alpha-stripe test checks the exported PNG.
- A stale preview used to retain the pre-edit capture. Tests now select another capture, request the old preview, compare exported bytes to the edited version and attempt the same operation after deletion.
- Reopening an unindexed capture after early quit now resumes OCR. A completed empty OCR result is tracked separately.
- A corrupt replacement had displaced a working public screenshot. The server now publishes successfully processed versions atomically. The desktop waits for the submitted version and keeps its staged copy if processing fails. A valid first image, failed second image, duplicate retry and successful third image kept the URL and version-specific comments intact.
- A 300-frame GIF had exceeded a limit applied to all frames together. The repaired worker distinguishes per-frame and total pixel counts. It still rejects animations above one billion cumulative pixels. A 60-second 1280×720 GIF at 20 fps exceeds that budget.
- A completed object with an interrupted database commit returned no remaining parts or ETags. The client now retries completion with its checksum. The original interruption test stopped only after the first part. The additional test simulates the precise response after storage commits.
- Owner thumbnail access for expired items, singular view counts and the compact dark stroke picker were also corrected.

## Measurements

These are local observations on an Apple silicon Mac running macOS 26.5.2, Xcode 26.6. Timings vary with the machine and input.

| Synthetic workload | Result |
| --- | --- |
| 2560 × 1440 frame through local PNG, SQLite, thumbnail and preview callback | 131 ms median of five warm runs |
| 3840 × 2160 render with nine marks | 17.5 ms median of five warm runs |
| Encoding that rendered image as PNG | 218 ms median of five warm runs |
| Two 7.5-second 1080p segments with dual AAC tracks | 0.776 s median to combine and export, three runs |
| Five seconds of 1080p converted to an 800-pixel GIF | 1.377 s median, 75 frames, three runs |
| 52 MiB transfer interrupted after part one and resumed | 1.12 s to direct S3, 1.17 s through the disk-backed Glint server, one run each |
| Docker PNG upload through processed media retrieval | 702 ms disk, 994 ms S3, one run each |
| Four offscreen renders in the extracted universal app | 2.38 s elapsed and 314 MiB peak resident memory, including image creation and window snapshots |

The preview benchmark begins with an existing frame. It excludes OS capture latency and on-screen presentation. The memory run does not measure idle use. The upload figures are loopback results. The 15-second synthetic recording's video and audio durations differed by 10 ms. This does not establish live lip sync.

## Before a public v1

1. On an isolated Mac desktop with benign content, launch the packaged app, test initial permission denial, grant and revocation, and verify menu shortcuts, drag-out, clipboard, status item drop, login startup across a reboot and Keychain persistence. Verify current and minimum supported macOS versions, plus a real Intel Mac.
2. Check display, window and region capture on mixed Retina and non-Retina displays. Verify floating preview placement, recapture alignment, display disconnect and cancel. Check VoiceOver, full keyboard access, contrast and reduced motion with a person using the app.
3. Record with system sound, microphone and camera simultaneously. Pause twice, switch audio devices, detach a display and exercise crash recovery. Check acceptable A/V alignment, CPU and dropped frames in a long take. Measure idle memory and end-to-end latency on hardware.
4. Verify the chosen production storage provider and HTTPS configuration with a dedicated approved account. Test cancellation, network loss, restore and backup in the intended deployment environment. No public service was contacted for these tests.
5. Configure a signed appcast only when a release feed and public update key exist. The build script accepts GLINT_UPDATE_FEED and GLINT_UPDATE_PUBLIC_KEY. Arrange Developer ID signing for the nested executables and app, notarization, stapling and a real update round trip before distributing. Preserve the matching source, licenses and notices. The beta uses ad hoc signing and no configured feed.

## Reproduction

Use the build and test instructions in README.md. Run the packaged app in fixture mode with an existing empty output directory to render the four native windows without opening a capture session.

```sh
dir=$(mktemp -d)
.build/Glint.app/Contents/MacOS/Glint --render-fixtures "$dir"
codesign --verify --deep --strict .build/Glint.app
lipo -archs .build/Glint.app/Contents/MacOS/Glint
lipo -archs .build/Glint.app/Contents/Helpers/ffmpeg
```
