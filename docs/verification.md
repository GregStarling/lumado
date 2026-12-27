# Glint 1.0 RC 1 verification

**Local testing is ready. Public distribution is pending.** The universal app is ad hoc signed and has no live updater feed. The source includes the self-hosted server. No changes were pushed, no public server was deployed and no external accounts were used.

Tests ran on December 27, 2026 on an Apple silicon Mac with macOS 26.5.2 and Xcode 26.6. The measurements below describe this machine under the recorded workloads. They are not service guarantees.

## What needs a Mac user

From the checkout, run `open .build/Glint.app` after building. Open [the offline Mac check](mac-check.html) in a browser on a clean desktop. It includes two sample states for recapture and a 45-second pulse with a matching click. It makes no network requests and never records anything. Only Glint handles capture. Keep the recordings private.

| Remaining check | What has passed | What remains |
| --- | --- | --- |
| C-1 Capture workflows | Real window capture of a Glint-owned panel, recapture and previous-version preservation, mouse and keyboard selection, exact Retina crops, registered shortcut callback, private drop and paste inputs. | Confirm the window chooser, full display and region pixels on an ordinary desktop, preview actions, physical shortcuts, menu bar drop and clipboard. Try a second display if available. |
| C-5 macOS integration | Denied access simulation with repeated requests, actual disposable Keychain add/read/change/remove, local signed update discovery and archive check. | Check Glint’s own permission prompt, denial, approval and revocation. Enable login startup and check it at the next normal restart. Public distribution separately requires an authorized signing and update setup. |
| C-6 Live recording | ScreenCaptureKit wrote real H.264 video from an animated test window. Synthetic dual-audio cues, two pause boundaries, recovery, trimming and GIF finish/cancel checks passed. | Record about 15 seconds with System and Microphone enabled, pause twice and check playback. Include the optional camera bubble to confirm camera placement and lip sync. |

The isolated display experiment used an explicit allowlist containing only a test window. All three attempts failed the expected pixel check, even though the image dimensions were correct. The production display path uses a different filter that would include the user's desktop. It was deliberately left for a controlled live check. This is an unresolved result, neither a pass nor proof that ordinary display capture is broken.

## Results

| Check | Observed |
| --- | --- |
| Native | 43 XCTest cases passed with zero failures in the combined run. This includes actual localhost transfers to a public test bucket and the disposable Glint API. |
| Packaged app | Built, zipped and extracted Glint. Deep strict signature verification succeeded. Glint, Sparkle and FFmpeg all contained arm64 and x86_64. The extracted app produced empty, edited, dark compact and comparison renders. Only arm64 was run. |
| Accessibility and first use | A separate process used macOS Accessibility to inspect the hidden packaged app, activate Try a sample, compare versions and return to the editor. Independent first-use review covered the four Mac renders and an empty server setup through upload, replacement, discussion, access controls and deletion. No human VoiceOver study was performed. |
| Server | 16 Node passes and no skips. Seven scenarios ran against each of PostgreSQL plus local disk and PostgreSQL plus RustFS, along with two enclosing tests. Browser coverage ran separately. |
| Web | Headless Chromium exercised setup, token creation, invitations, uploads, failed and successful replacements, comments, access controls and timestamped playback. Sixty axe scans covered 15 states at two widths in light and dark. Keyboard focus, contrast, reflow, a failed refresh and expiring comparison links passed. |
| Update | Sparkle rejected unsigned and wrong-bundle feeds. It selected the correctly signed update, the downloaded ZIP passed signature and byte count checks, and the extracted replacement passed codesign. A second feed probe found it current. The native installer did not run. |
| Earlier build evidence | The beta run built the media helper twice from pinned inputs with identical digests and exercised actual Docker Compose installation with disk and S3. The RC reused that helper and repeated the integrated server tests against both backends. Docker installation was not repeated for the RC. |

## Measurements

| Workload | RC 1 result |
| --- | --- |
| Real 1920 × 1080 own-window capture via ScreenCaptureKit, five warm samples | 49.3 ms median through frame capture, 84.0 ms through the preview callback. The cold run took 204.0 and 235.4 ms respectively. |
| 2560 × 1440 synthetic frame, PNG, database and thumbnail through preview callback | 90.8 ms warm median |
| 3840 × 2160 render with nine annotations, plus separate PNG encoding | 12.2 ms render and 157.8 ms encode, five warm runs |
| Empty packaged library at idle | 45.5 to 45.9 MiB resident at 6, 9, 12 and 14 seconds. The 3-second reading was 66.5 MiB. The isolated app loads the workspace and local controllers without the menu bar, global shortcuts, updater or personal history. |
| Three live five-second window recordings joined in Glint | 447 H.264 frames over 15.139 s at 1920 × 1080, 29.53 fps average. Largest presentation gap 68.3 ms. Decoded color changes were confirmed in each segment. Audio, cursor and camera were off. |
| Three synthetic five-second segments with dual audio | 15.04 s output. Maximum timing error 4.369 ms across 12 decoded cues, down from 686.44 ms before repair. |
| Interrupted 52 MiB transfer resumed to a verified link | 427 ms direct to S3 and 499 ms via Glint, one loopback run each |
| Two concurrent idempotent 108 × 72 PNG submissions | 323 ms disk and 349 ms S3 through processing, including polling |

The initial isolated window run gave 27.0 ms warm capture and 42.9 ms to the callback. The table reports the slower combined run. Timings exclude on-screen presentation, and localhost upload rates do not predict real internet performance. The idle test uses RSS, not a peak allocation count. Recording has not undergone a long-duration thermal or battery test.

## Failures turned into checks

- A second audio stream starting 250 ms late used to shift earlier on each resume. Resampling each input according to packet times before mixing kept all 12 flash and tone pairs within one frame. Tests also verified that normal GIF completion, palette cancellation and cancellation while writing leave no helper process. Five repeats of all three exits passed.
- Recovery skips audio-only clips and truncated video even when the index remains readable. A silent segment next to one with audio previously produced a successful silent export. Seven incompatible combinations now fail while keeping the original bytes. Working silent and mixed recordings still export.
- A pointer move after keyboard selection changed the captured area without changing the announced dimensions. That selection now stays fixed until a fresh mouse press. A separate sequence of 60 Retina moves produced 27 oversized crops before the fix and zero after. Editor and capture now share the same pixel conversion. Fractional boundaries still expand outwards.
- Compare previously displayed the earlier image with the newer dimensions and download link. The browser now checks different image sizes and downloads in both directions, including a concurrent replacement and URL expiry. The selected revision and discussion return together.
- A posted comment followed by a failed discussion refresh looked like a failed write. The new test confirms only one post, a read-only refresh retry and preservation of the next draft, reply and focus. A failed write keeps the original draft.
- A populated library skipped a heading level. Dialogs, comment actions and token creation could leave focus on the document body. The accessibility walkthrough checks each of these cases, including password unlock.
- A stale pre-RC bundle could have launched normally during an accessibility check. The script now requires an isolated-fixture capability and bounds its wait. The actual beta was refused before launch. The packaged RC was accepted.
- The earlier beta regressions remain covered by tests for stale previews, transparent filter pixels, restart of unfinished OCR, expired thumbnails, long GIFs, failed replacements and upload resumption after object storage succeeds.

Independent review used a throwaway source copy and synthetic inputs. Repeated denied requests passed before and after the review. The keyboard and media tests initially missed pointer movement, rounding and inconsistent tracks. The browser walkthrough initially missed failed comment refreshes and expiring comparison links. New cases exercise those precise failures. A fresh reviewer repeated the repaired cases successfully.

## Reproduction

Follow the build and server setup in README.md. Run the first command below for the default tests. The additional commands use explicit local fixtures. Run these only on a Mac where the host already has the relevant access. The Mac integration tests use an ephemeral, uniquely named Keychain account and briefly register a test shortcut. The window test refuses to request permission and targets only an owned window. Use the disposable server and bucket variables described in docs/sharing.md for the full loopback suite.

```sh
./scripts/check.sh
GLINT_TEST_MAC=1 ./scripts/check.sh
swift scripts/check-accessibility.swift
python3 scripts/check-updater.py
codesign --verify --deep --strict .build/Glint.app
dir=$(mktemp -d)
.build/Glint.app/Contents/MacOS/Glint --render-fixtures "$dir"
.build/Glint.app/Contents/MacOS/Glint --measure-idle &
pid=$!
for seconds in 3 3 3 3 2; do sleep "$seconds"; ps -p "$pid" -o rss=,etime=; done
wait "$pid"
```

The unresolved allowlist experiment is a separate diagnostic. Run `swift test -Xswiftc -DGLINT_LIVE_WINDOW -Xswiftc -DGLINT_DISPLAY_DIAGNOSTIC --filter LiveWindowTests.testIsolatedDisplayMarker` to reproduce it. It draws a small synthetic marker briefly. No full desktop or ambient sound is included.

## Distribution and other limits

For distribution, arrange Developer ID signing, notarization, stapling and a controlled installation and relaunch with [a signed appcast](update-verification.md). The build script signs ad hoc by default. Keep the matching dependency sources, notices and licenses. Test a real Intel Mac and the minimum supported OS before promising support for them. An actual hosted deployment and internet storage provider have not been exercised.

The owner can resolve or reopen discussion. Published comments cannot be edited or individually deleted. Invitations expire but cannot be revoked early. Removing a remote link takes all its revisions offline together. Test accounts and disposable storage suffice for local checks.
