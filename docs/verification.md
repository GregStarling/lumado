# Lumado for Mac verification

## Lumado 1.0.2, build 16

Quick Capture shows video and GIF settings inline. The five-second timer waits before freezing the screen. The Apple silicon app uses `app.lumado.desktop` and `~/Library/Application Support/Lumado/lumado.sqlite`. Installation is manual.

### Upgrade from the public installer

The public 1.0.1 disk image has SHA-256 `014442b864890d14f122a98c33a5684895296d4be61a97bdd9467e5d811a6de1`. Its signed application uses `app.glint.desktop`. The local build 15 rebuild described below already had the new identifier, so it cannot represent a public upgrade.

The public app’s isolated fixture generated four original images, thumbnails, searchable metadata, a version pair and an editable Spotlight mark. The import test opened those originals byte for byte, rendered the edits and compared the earlier folder before and after import. To replay it, point `LUMADO_101_FIXTURE` at an isolated copy of the sample directory containing `glint.sqlite` from the 1.0.1 fixture. Run `swift test --filter LibraryMigrationTests`. The real-installer test skips without that input.

Separate tests covered merging with an existing Lumado library, interrupted recordings, committed SQLite WAL rows, shortcut and window preferences, upload history, paused transfers, repeat launches, a missing original, symbolic links, empty or corrupt databases and concurrent launches. A failed import leaves the active library untouched. Old credentials stay in Keychain. Users with hosted sharing reconnect and explicitly retry pending uploads.

### Candidate checks

- The integrated local run passed 102 Swift tests and 18 server tests using disposable PostgreSQL, disk and RustFS. The browser workflow, 60 web accessibility scans, failure recovery and two separate Mac invitation tests passed. The signed package passed the Mac accessibility walkthrough. Its seven executables are arm64. The offline guide passed at 320, 960 and 1,140 pixels.
- A test-owned window supplied six 1,920 × 1,080 screenshots and a 15-second silent video across three segments. Two five-frame scrolling tests produced editable 1,280 × 2,400 images. Synthetic tests checked GIF recovery, pause and resume, trimming, audio timing, countdown cancellation and permission rechecks.
- The separate display diagnostic passed with an explicit allowlist. A single small included panel originally appeared at the output origin. A display-sized transparent test panel now places the marker inside the expected 192 × 192 crop of a 3,024 × 1,964 frame. Only the test panel was included.
- The disposable updater installed, relaunched and retained its sample library, edits and settings. It uses test identities and a loopback feed. Automatic updates remain disabled in the distributed app.

### Hands-on checks

On a test Mac, install over the public build and check the library, edited versions, shortcuts, login after restart and permission recovery. Choose **5s Timer**, open a menu in another app and check that the menu appears without the countdown. Try a region, a whole display, a separate window and cancellation. Record a camera bubble with microphone and system sound through pause and resume. Check playback and sync. These hardware and interactive checks are separate from the isolated tests above.

## Lumado 1.0.1, build 15 · local rebuild

The Lumado Mac app targets Apple silicon and macOS 15 or later using Lumado-native identifiers (`app.lumado.desktop`, `~/Library/Application Support/Lumado/lumado.sqlite`, `LumadoCapture`, `app.lumado.sharing`, `x-amz-meta-lumado-id`, and `lumado` server/database names). The Mac icon, application, web viewer and offline guide use the same mark. Build 14 and earlier evidence predates the rename. Historical app labels below use the current name for clarity.

The local build passed 84 Swift tests with disposable services, 18 server tests, the web viewer workflow, 60 accessibility scans, browser failure recovery and the separate two-test Mac invitation workflow. The isolated Mac accessibility walkthrough and offline guide checks passed. All seven packaged executables were arm64 only. A disposable Sparkle test preserved its test library, edited pixels and preferences. It used a test bundle identity and did not upgrade an installed copy of the previous release.

The original installation, live screen access, microphone and camera permissions, login after restart, transfers from real accounts, another Mac, multiple displays and live audio synchronization have not been reverified on this build. The Mac application uses manual downloads.

## Version 1.0.0 · build 14

The stable build uses build 13’s app code. After removing signatures from temporary copies, both universal Lumado executables matched byte for byte. The FFmpeg helpers in the two pre-distribution packages also matched. Build 14 passed the isolated Mac accessibility walkthrough before signing.

The [scrolling check](scroll-check.html) and [Mac checks](mac-check.html) cover interactive testing. Earlier hands-on observations apply to the builds named below. Open checks include ordinary Finder drags at different speeds, a second display, live microphone and camera sync through pauses, permission denial and recovery, launch after login, and a fresh installation on another Mac. Packaging for Intel does not establish a native Intel test.

See the [private beta record](private-beta.md) for earlier installers.

## RC5 build 13 · redesign checks

Run `swift scripts/check-accessibility.swift` after building, or pass an absolute path to the candidate app. The walkthrough launches an isolated child, verifies the empty and populated states separately, switches between Edit and Compare and opens the pair preview and privacy review. It checks labels without writing to your clipboard.

The delivery tests use a private pasteboard. With an unredacted original and an edited second version, verify that the pair includes both images and the single-version action returns only the edited image in either layout. Check that the direct-storage warning describes public access and the unsupported controls. Also inspect the compact view for truncation and a persistent reminder while a notice is visible.

## RC5 build 12 · opening files

Lumado accepts PNG, JPEG, HEIC, TIFF, WebP, GIF, MP4 and MOV files through its Dock icon and Finder’s Open With menu. The file type declaration ranks Lumado as an alternate viewer. It follows [Apple’s document type definitions](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/CoreFoundationKeys.html). Files arriving during launch are queued until the library and editor are ready. Files without a local file URL are ignored by that entry point.

- A disposable native app received a file between the will-finish and did-finish launch callbacks. Build 11's file-open handler assumed the library already existed. An isolated copy of the patched delegate, with a temporary library and a counter instead of the editor, received a real Launch Services open before initialization and a second one while running. Two independent saved files matched the synthetic input. This did not exercise a physical drop or the user’s library.
- Run the FileOpenTests and MenuBarTests for cold and running deliveries, batches, exact counts, hover cancellation and immediate delivery. Run scripts/check-scroll-routing.sh to check Scroll and a simulated permission and display cycle. It denies capture, restores access, revokes it, disconnects the target display, then reconnects it in a different order. It checks that recapture stays on the requested display, makes v2 and never substitutes another screen. Actual system privacy prompts and second-display hardware remain open.
- The menu bar handler is unchanged. With one synthetic PNG and two native processes, four fast drags ended at the center of an instrumented build 11 receiver and five at the center of a plain AppKit receiver. Neither got an entry or drop callback on these trials. One off-target run was excluded. Both received all four controls that started over each button. Movement and duration differed. Total moving session times of 19.96–32.82 ms are not equivalent to time over a Finder target.
- A separate private-pasteboard check sent each of the two original Finder test images through the build 11 import handler twice, once immediately after entry and once directly. All four stored files matched the sources byte for byte. The missed Skydive release has no callback trace. The automated misses preceded Lumado’s handler in this experiment. A universal minimum hold, a Finder defect and the cause of the original missed release remain unproven. Importing on hover would also import canceled drags.

### Build 12 installed follow-up · December 27

The private app and disk image came from local commit `654b0d02c961e9d2d8e897a0613138aa83760248`. Apple accepted both. Their stapled tickets and Gatekeeper checks passed. The installed bundle matched all 102 files and links. The offline guide, source, checksums, detached copy, 18 rendered fixtures and isolated accessibility walkthrough passed. The verified build 11 rollback and five earlier apps remain local. No distribution to testers or publication.

- **Actual installed file-open test.** Launch Services opened the stopped app with a synthetic 2,240 × 1,300 PNG. One synthetic Dock test capture appeared. The source stayed unchanged and all 2,912,000 raw RGBA pixels matched. The saved PNG differed in its EXIF, color profile and resolution metadata. After separate sRGB conversions, 60,569 pixels differed by at most one level out of 255. The local catalog check covered prior PNGs and preferences. The private recording was excluded. A Dock gesture, a human Finder drag and a physical second display remain unverified.
- **Formats.** The installed app was registered for eight declared types and the default apps stayed the same. An isolated file-open test saved eight samples and retained the sources. An additional subsampled YCbCr PackBits TIFF failed in ImageIO, NSImage and Lumado. The failure left no record, and a subsequent RGB TIFF succeeded. Compatibility with every TIFF variant is unproven.
- **System audio only.** An isolated build 12 recording test used a ScreenCaptureKit filter limited to a synthetic app. The production segment writer and installed FFmpeg helper recorded and joined three approximately five-second parts. All 431 frames and 15 audio and visual cues survived. Audio minus visual time ranged from −17.750 to +16.376 ms after joining. The maximum change from the original parts was 1.104 ms. A separate 80 ms delay control shifted all 15 by about 79.33 ms. This test bypassed the Lumado UI and used neither camera nor microphone. The real hardware sync report remains inconclusive.
- **Automation.** The combined run passed 86 Mac and 18 service tests, browser workflows and 60 accessibility scans. Two team connection tests, five focused open and menu tests, and two routing tests passed separately. A signed loopback Sparkle test updated and relaunched an isolated test host. The private build uses manual installation. No production updater was tested. After packaging, one existing drop test gained two assertions on return values and six relevant tests passed again. No app code changed after packaging.

## RC5 build 11 · menu bar

The installed build 10 item was enabled, with its 24-point accessibility frame at x 683–707. The camera cutout spanned x 663–848. An earlier observation put the same button just to the left. In an isolated native probe the old placement overlapped the cutout and the window was occluded. The new placement was visible at x 1175–1199 in two fresh runs. Simulated positions for the earlier and current autosave names took precedence. AppKit’s app-local preferred-position convention is undocumented and the actual location depends on macOS and available space.

- Use **Find Lumado in Menu Bar** under the Lumado menu or Quick Capture’s More menu. When possible this opens Quick Capture beneath the viewfinder. You can also drop files on the Dock-launched panel.
- Run `swift test --filter MenuBarTests` to check cutout geometry, empty or unsupported drops, move-only sources, file URLs, PNG data, failed imports and persistence. The earlier drop handler returned success even if nothing had been imported.
- On a logged-in test Mac, `swift test -Xswiftc -DLUMADO_MENU_TEST --filter MenuBarTests` adds the real status item and exercises the popover, hover feedback and import with a test dragging sender and private pasteboard. A PNG produced one readable library record. The source was unchanged. An automated gesture reached the old destination but ended at a different screen location. A successful physical Finder drop remains unverified.
- Build 10 observations are historical. These checks do not establish physical device sync, login and permission recovery, additional displays or another Mac.

### Skydive-driven Finder drops on installed build 11 · December 27

The tester reported these three Finder attempts. Skydive controlled the pointer. Times are approximate intervals from arriving over Lumado’s menu icon to release. The accidental drop on the ChatGPT icon is excluded.

| File dragged from Finder | Time over Lumado | Tester observation |
| --- | --- | --- |
| `…-RC5-build9-Skydive-redacted.png` | About 23 ms | No new item appeared in Recent captures. |
| `…-RC5-build10-Finish-timing.png` | About 1 second | The image imported and opened. |
| Same build 10 PNG | About 150 ms, no deliberate hold | The image opened again. The library count rose from 23 to 24. |

**Separate read-only check.** The tester did not compare pixels. A later catalog check found 24 records, including two distinct PNG originals with titles ending in `RC5-build10-Finish-timing`. Each matched the source byte for byte and in all 9,402,120 decoded RGBA pixels (1,599 × 5,880). No PNG record had the exact build 9 filename stem as its title. These checks cannot independently establish the gesture timing, earlier count, or what appeared onscreen.

**C-7 remains partial.** An ordinary human-driven Finder drag and a second display remain unverified. The quickest trial used a different file. These observations establish neither a minimum hold time nor a cause for the missed drop. Live A/V sync, permission recovery, startup after restart and a fresh installation on another Mac remain unverified.

## RC5 build 10 · native follow-up, December 27

The build 10 app and DMG were built at `aea2dd6c722a`. This record supplements the package. No new publication or distribution.

- **C-7 partial.** The tester confirmed region, preview and editor, Escape without a capture, window capture of unobscured Chrome, full display without the editor, Dock Annotate with correct arrow placement, and a configured global Display shortcut. Undo removed the second Spotlight. Recapture A to B made v2. Compare showed the first box on v1 with apparent alignment. On a separate still, Select, pink to blue, 4 to 10 px, width undo/redo and Copy into Preview’s New from Clipboard worked. Finder reported an empty clipboard before the test. A 10 px blue box is saved. The menu-bar viewfinder was hard to find. A later accessibility query located one enabled Lumado item just left of the camera cutout. Visibility during the test, a drop onto it and use on a second display remain unverified.
- **Native Finish result.** The tester reported finishing about 220 ms after scrolling and seeing “Checking the last section…”. The exported 1,599 × 5,880 fictional test page matches the library original byte for byte. OCR confirmed sections 01–06, six markers, rows 101–106 and the complete footer in order. A reference built independently from ten earlier Chrome-only captures at measured offsets aligned at x +1, y 0. All 52 detail bands and 13 background transitions agreed. From row 12 on, the maximum channel difference was 23/255, with no visible missing or repeated content. All eight injected one-row skips or repeats were detected. One gray row and 11 faintly shaded top rows occupy blank header space. The last eight reference rows omitted are solid padding. The final text has 110 px below it. The operator’s timing, seam positions and changes within identical blank regions cannot be verified from the PNG.
- **A/B stationary mark.** Both 2,057 × 604 originals align at the label, timer, indicator and button text. V1 has one Spotlight and v2 no marks. The mint circle and dot at (1,753, 284) come from the test page’s `#lamp`. Neither original nor the two build 10 renders contains the dark cores of the sampled Skydive shapes. No separate arrow was identified. A different graphic or live editor overlay cannot be ruled out. The extra exclusions are specific to Scroll.
- **C-8 inconclusive.** Full display with System, Mic and Camera enabled showed a live bubble, audible speech and two working pause/resume joins. A possible voice offset near the first join could not be judged reliably due to ambient TV and playback conditions. No failure or pass inferred. The private recording was not accessed. A separate test with the build 10 encoder and installed helper joined three synthetic five-second segments with a single system-audio track. All 12 decoded cues measured +0.325 ms. An intentional +80 ms offset in the middle part measured +80.325 ms only there. This verifies a file join, not live input or device sync.
- **C-9 partial.** The tester reported existing screen access and Open at login enabled. Mic and camera were granted during testing. No denial and restoration or post-restart startup test. Leave working access intact. **C-10 untested.** No second Mac available.

## RC5 build 10 · earlier automated and packaging checks

- **Pointer finding closed for the build 9 native workflow below.** The original and export remain intact. The live animation timing in that historical run is unknown.
- **Click-ring replay passed.** In a test-only copy, only the pointer owner ID in the capture filter was changed to the identifier of a disposable helper. The helper used the observed full-display layer 106, initially hidden, then drew the previously isolated Skydive click graphic. A separate test panel kept its own circle. Under the same display timestamps the unfiltered control showed the overlay in 5 of 28 samples. All 125 upper-arc pixels above the tested opacity threshold changed, all 1,682 differences were confined to the recorded shape, and all 28 filtered 720 × 354 regions matched the clean control byte for byte. This was a ScreenCaptureKit stream diagnostic, separate from the app’s still-frame timer. A real-helper attempt recorded no click and no positive control. It is inconclusive.
- **Finish waits for a fresh frame.** Requesting Finish during an in-flight read used to save 400 px instead of 560 px. The timing test now reads twice and saves 560 px. An interrupted read now offers explicit recovery. Cancel discards the result. In comparison mode the visible Edit button now announces “Edit current version” and switches back after use.
- **Regression checks.** Run `./scripts/check-scroll-routing.sh` on a logged-in Mac. It adds a synthetic ScreenCaptureKit catalog to a temporary package, briefly shows a test picker and checks selection, timer and Finish without sampling the desktop. It rejects losing the ring layer, passing an empty exceptions list, dropping Scroll mode on either path and omitting hidden helpers. It checks filter inputs separately from the compositor replay above.
- **Build 10 automated controller.** On a standalone run through the production picker, sample timer and Finish, all 11 Chrome frames joined. The 1,596 × 5,888 PNG saved to a temporary library matched the Chrome-only reference exactly. There was no live overlay in those controls. An earlier canceled attempt coincided with another synthetic picker test and was discarded. Run these UI checks separately.
- **Local suite.** 82 Mac tests, 18 server tests covering both storage modes, 2 team connection tests, browser workflows and 60 accessibility scans passed. A controlled 1,920 × 1,080 window recording produced 446 frames over 15.097 seconds with two pauses and no audio. A separate synthetic presentation decoded to 150 H.264 frames and 5 seconds of AAC. Neither establishes physical device sync. The isolated Sparkle probe installed a disposable update and reopened the saved sample. This beta uses manual updates.
- **At packaging time** the installed workflow, hardware checks, denial and recovery, startup and second Mac were pending. See the native follow-up above for current results. Do not change working permissions solely to exercise denial. No public release or distribution to testers was performed.

## RC5 build 9 · native Scroll with Skydive

- On December 27, 2026, the tester reported that the installed app grew from 1,568 to 6,242 px, showed eight joined sections with no warning, and suggested one Email and one Phone. Both were applied. The right-hand page view was narrower than the earlier build 8 test. The capture count and click timing are operator observations.
- The 816 × 6,242 flattened PNG had the title, sections 01–06, markers A–F, rows 101–106 and footer in order. A clean 2× Chrome render of the local page at 444 CSS pixels aligned at one offset of (4, 4). All 60 horizontal detail bands and 13 left-edge background transitions matched the uncropped library original. No seam defect or embedded pointer was detected. Individual frames and seam locations were unavailable.
- The largest RGB channel difference from the reference was 8 in the header and 22 anywhere. A 48-level difference check detected both old marks against build 8’s reference and no such pixels in build 9. The original and flattened file match on all 5,063,572 pixels outside the two marks. The remaining 29,900 pixels are solid opaque black. Minimum text padding was 10 px for the email and 9 px for the phone. This checks only those sample lines. The editable original retains the text.
- **Historical click timing is unknown.** The tester clicked near the title after the first capture and waited about a second before scrolling. The ring could fall between reads, or a stationary sample could leave the first image unchanged. Proving capture-time exclusion requires time-aligned evidence of the visible ring and filtered sample.
- The earlier automated 1,596 × 5,888 Chrome controller run used a temporary library and separate window references. Its pixel-exact result is independent of the native check above. Native export SHA-256 `2ced2d080fd89b309df71f213fa4541cf18bf1c1f9ec7eb4976484c40fb67e54`.

## RC5 build 8 · scrolling regression

- A live build 7 selection joined one movement at 1,967 px, rejected the next movement and saved only a partial image. Two drawn pointers were visible in that partial. The rejected frames were unavailable. A controlled replay reproduced the failure with a screen-fixed pointer. All 45 pointer replays failed on build 7 and joined at the expected offsets after the correction. The 15 unobstructed controls passed both ways.
- A separate Chrome process loaded the local test page. ScreenCaptureKit targeted that single window by PID, title and window ID. In ten pairs of frames the upper-right quarter matched pixel for pixel. All differences across the page viewport were within the 50 × 50 pixel test pointer region. The earlier code rejected movement two. The corrected matcher joined all nine movements at the measured offsets and produced a 1,596 × 5,888 image. One final pointer remained.
- Replaying the frames through ScrollSession and a temporary library returned markers A through F and rows 101 through 106 once, in order. The privacy scan found Email and Phone. The exported pixels covering both text bounds were black and opaque. The opt-in native window tests exercise capture in a controlled panel, including a drawn overlay, timed reads and the final sample.
- **Native Chrome test passed for scrolling and sample redactions on December 27, 2026.** The tester reported an unobstructed page, 11 joined frames, a 5,877 px result at the footer and no overlap warning. Privacy review found one Email and one Phone. The tester applied both. Independent OCR on the 1,596 × 5,877 flattened PNG found sections 01–06, markers A–F and rows 101–106 once each in order, with the title and footer. The footer quotes the title. The 11 extra rows in the controlled window reference were plain footer background.
- Comparing the live export with its editable original showed exactly 28,081 changed pixels. The two rectangles were solid opaque black. The 311 × 47 email block covered all 291 × 32 text pixels with at least 6 px of margin. The 264 × 51 phone block covered the 238 × 32 text bounds with at least 9 px of margin. No other pixel changed. The editable original remains unredacted.
- **Open capture-quality issue.** A small arrow overlaps “One” and a larger ringed pointer appears below “screenshot.” Both were present before export. Build 8 suppresses the system cursor and can avoid some overlays in overlaps, but it cannot reconstruct a hidden first-frame area without another clean sample. The source of the pointers was not established.
- This evidence covers one test page and two sample redactions. Frame count and warning status came from the tester. The live frames were unavailable for independent inspection. Obstructed desktop selections, other pages and other Macs remain unverified.

**Development archive.** The universal app is ad hoc signed and has no live updater feed. The source includes the self-hosted server. No changes were pushed, no public server was deployed and no external accounts were used.

Tests ran on December 27, 2026 on an Apple silicon Mac with macOS 26.5.2 and Xcode 26.6. The measurements below describe this machine under the recorded workloads. They are not service guarantees.

## RC 4 · build 6

RC 4 is available for local testing. The Mac used for verification retained its working RC 3 installation. Changing the ad hoc signature can trigger a new macOS permission decision. Test the candidate on a separate test account or Mac when checking real permission changes.

| Area | Observed on the candidate |
| --- | --- |
| Quick Capture and editing | Entering search text in the native field hid unmatched samples, found “studio” and restored Recent captures after clearing. A selected Spotlight changed color and width, survived undo, redo, copy, export, share and reopen, and kept drawing defaults intact. |
| Files | With a missing MP4 or text original, Lumado preserved the private test pasteboard, cleared the prior copy message and never called the share action. Restoring the file made both actions work again. |
| Mac access | Simulated revocation, repeated denial and recovery passed. After a failed Settings link, manual recovery cleared only the relevant instructions. The drag source supplied a real app file URL. The tests did not change system permissions. |
| Packaging | All 101 files and links in the local ZIP matched the packaged RC 4 app. The ZIP passed deep, strict code signature checks. Lumado, FFmpeg and Sparkle each included both architectures. A fresh build from pinned inputs reproduced the unsigned FFmpeg helper byte for byte. The main executable differed between build directories. |
| First use | The packaged accessibility walkthrough opened the sample, compared revisions and returned to Spotlight. An independent review covered 11 rendered states including the dimmed editor and setup guide in light and dark. Multiple long names can look alike in Quick Capture. The library uses Region and Display for the corresponding capture modes and puts GIF under Record. |
| Server installation | The original image lacked the license required by SPEC §10.10. The corrected runtime image contained an exact copy of COPYING.AGPLv3. Compose started with PostgreSQL 17 using local disk and then RustFS 1.1.0. A synthetic image came back through the same link with the same SHA-256 after stopping and starting the app and database in each configuration. |
| Upgrade | Both Sparkle probes passed. The installer replaced and reopened a disposable host, preserved its local library, sample edit, pixels and preference, then reported it current. The two test versions used the same schema. See [update verification](update-verification.md) for the real distribution test. |

**Combined checks.** The final run passed 54 Mac tests and 18 Node tests with zero skips. Chromium passed setup through playback, keyboard navigation, discussion and comparison recovery, and 60 axe scans. Twelve repeated runs of the launcher tests also passed, including a simulated transient error during worker shutdown.

**Measurements.** The final run recorded a 22.9 ms warm median for an owned 1920 × 1080 window and 38.6 ms through preview. Three segments joined to 439 frames over 15.10 seconds. The maximum frame gap was 243 ms, within the 500 ms test limit. A separate window rerun returned 445 frames over 15.10 seconds and a 68 ms maximum gap. These tests exclude live devices and desktop contents. Synthetic dual audio timing was within 4.37 ms across 12 cues. The 1440p preview callback took 182.3 ms. The 4K fixture with ten marks took 51.4 ms to draw and 225.2 ms to encode as PNG, both warm medians. The packaged isolated process occupied 60.9 MiB at 9, 12 and 14 seconds. Interrupted 52 MiB transfers finished in 1.55 s direct and 2.07 s through the API, both on loopback. These are single-machine observations.

**Release checks still open.** Verify physical region, window and display capture on the candidate, repeat the real microphone, system sound and camera check, and verify permission denial and recovery on a test Mac. With Open at login enabled, quit Lumado before a normal restart. After signing in, check the menu bar before opening it. Test the notarized image on a second Mac. Verify the signed updater before enabling a live feed. The historical results below document what was exercised on earlier builds.

## RC 3 Spotlight and permission setup

- Tested Spotlight with one box, two overlapping boxes, a redaction, a crop, a too-small drag, moving and resizing. Inside pixels stayed bright, the outside dimmed once and the redacted area stayed black. The test reads sRGB bytes directly to avoid a second color conversion. Undo, redo, removal, private pasteboard copy, file export, simulated sharing and loading the saved edit all passed. The original file stayed separate.
- The drag test located the tile in the rendered setup panel, checked which view receives the mouse on the icon and read the Lumado file URL from a private pasteboard. Simulated permissions covered first request, denial, authorization, restrictions, the settings links and a failed settings launch. No camera, microphone or desktop capture was started.
- The default run passed 45 Mac tests, 8 server tests and the browser checks including 60 accessibility scans. Nine focused tests passed again after updating the guidance and saving panel placement. The isolated accessibility check includes the setup controls and selects Spotlight from the toolbar. The earlier sample message now clears on selection. The signed local update check passed. All 101 files and symlinks in the extracted archive matched the installed app, which passed strict signature verification. The executable, Sparkle and the media helper contain both arm64 and x86_64. The extracted app rendered eleven sample views.
- The new Mac build uses a local ad hoc signature. An existing screen permission switch appeared on even though preflight returned false after relaunch. This can require re-adding Lumado. The actual drop into the protected list and subsequent permission approvals require a user. This run did not test a restart, Intel hardware, S3, a distribution installer or live recording.

## RC 2 Quick Capture

- The installed app opened Quick Capture on launch. The Dock kept the app after quit, relaunched it from Applications and brought Quick Capture back after the last window closed. The other Dock pins stayed in order. Right-clicking the running app showed eight Lumado commands.
- The menu bar popover exposed Screenshot, Annotate, Record, GIF, Window, Full Screen, Paste, Open library and Settings. Selecting Record from the popover dismissed it and opened video setup. The Dock window opened both video and GIF setup with the correct controls. No recording was started during these checks.
- The default suite passed 41 Mac tests and 8 server tests with PostgreSQL and disk, the Chromium round trip, 60 accessibility scans and the viewer recovery checks. Tests used synthetic images for click versus drag, the region-only shortcut, cancel and opening the editor directly. A synthetic login event tested the launch decision. The optional live Mac, S3 and desktop loopback integrations were not repeated for this change.
- The packaged accessibility walkthrough and signed local Sparkle probe passed. All 101 files and links in the extracted ZIP matched the installed bundle. The extracted app passed strict signature verification and rendered all seven sample views, including Quick Capture empty, populated and in dark mode. Both architectures are present in Lumado, Sparkle and the media helper. Only Apple silicon was exercised.

## Live Mac checks

Open Lumado from the Dock or Applications and use [the offline Mac check](mac-check.html) on a clean desktop. This page supplies sample artwork and a timed sound cue. Only Lumado needs access to the screen and recording devices.

| Workflow | Confirmed on RC 1 | What to check on the installed build |
| --- | --- | --- |
| Capture | The user verified region, window and display shortcuts and library results. | Approve Screen Recording for this local build. Click Screenshot and drag over the sample, then try click for full display and Annotate. |
| macOS | The user confirmed Open at login was enabled. Repeated denial was tested in simulation. | Open at login showed as enabled on this Mac during RC 3 testing. Confirm startup at a normal login. Real permission denial and revocation are still unverified. |
| Recording | The user verified recording and playback with both sound sources, camera and two pauses. | The new copy reported microphone and camera access would be requested when needed. Live recording was not repeated. The measured sync figures below use synthetic cues. |

An earlier display test restricted to an explicit window allowlist failed its pixel check in three attempts. Ordinary display capture with the production filter was later confirmed by the user. The updated diagnostic passed on build 16, as described above. No personal media was inspected.

## RC 1 results

| Check | Observed |
| --- | --- |
| Native | 43 XCTest cases passed with zero failures in the combined run. This includes actual localhost transfers to a public test bucket and the disposable Lumado API. |
| Packaged app | Built, zipped and extracted Lumado. Deep strict signature verification succeeded. Lumado, Sparkle and FFmpeg all contained arm64 and x86_64. The extracted app produced empty, edited, dark compact and comparison renders. Only arm64 was run. |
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
| Three live five-second window recordings joined in Lumado | 447 H.264 frames over 15.139 s at 1920 × 1080, 29.53 fps average. Largest presentation gap 68.3 ms. Decoded color changes were confirmed in each segment. Audio, cursor and camera were off. |
| Three synthetic five-second segments with dual audio | 15.04 s output. Maximum timing error 4.369 ms across 12 decoded cues, down from 686.44 ms before repair. |
| Interrupted 52 MiB transfer resumed to a verified link | 427 ms direct to S3 and 499 ms via Lumado, one loopback run each |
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

Follow the build and server setup in README.md. Run the first command below for the default tests. The additional commands use explicit local fixtures. Run these only on a Mac where the host already has the relevant access. The Mac integration tests use an ephemeral, uniquely named Keychain account and briefly register a test shortcut. The window test refuses to request permission and targets only an owned window. To create the local storage and API fixtures automatically, use the integrated command with a [local RustFS executable](../server/README.md#verification). Alternatively use the disposable server and bucket variables described in docs/sharing.md.

```sh
./scripts/check.sh
(cd server && LUMADO_RUSTFS=/absolute/path/to/rustfs LUMADO_TEST_MAC=1 npm run integrated)
swift scripts/check-accessibility.swift
python3 scripts/check-updater.py --install
codesign --verify --deep --strict .build/Lumado.app
dir=$(mktemp -d)
.build/Lumado.app/Contents/MacOS/Lumado --render-fixtures "$dir"
.build/Lumado.app/Contents/MacOS/Lumado --measure-idle &
pid=$!
for seconds in 3 3 3 3 2; do sleep "$seconds"; ps -p "$pid" -o rss=,etime=; done
wait "$pid"
```

The allowlist experiment is a separate diagnostic. Run `swift test -Xswiftc -DLUMADO_LIVE_WINDOW -Xswiftc -DLUMADO_DISPLAY_DIAGNOSTIC --filter LiveWindowTests.testIsolatedDisplayMarker` to reproduce it. It draws a small synthetic marker briefly. No full desktop or ambient sound is included.

## Distribution and other limits

The private beta passed Developer ID signing, notarization, stapling and local installation. Automatic updates still need a controlled installation and relaunch with [a signed appcast](update-verification.md). The build script signs ad hoc by default. Keep the matching dependency sources, notices and licenses. Test a real Intel Mac and the minimum supported OS before promising support for them. An actual hosted deployment and internet storage provider have not been exercised.

The owner can resolve or reopen discussion. Published comments cannot be edited or individually deleted. Invitations expire but cannot be revoked early. Removing a remote link takes all its revisions offline together. Test accounts and disposable storage suffice for local checks.

## RC5 development build · 27 December 2026

These tests used the locally signed RC5 archive before Developer ID signing. For installation, use the verified private beta disk image.

- The RC5 release archive contains both Intel and Apple silicon code. The packaged accessibility walkthrough covered Quick Capture, a sample version pair, Copy and Save Before & After, Share via Mac, Save, link setup, privacy review and manual redaction. The test does not contact recipients.
- The default check script passed 65 Mac tests, 10 server tests and the browser suite including 60 accessibility scans. Native transfer tests load the generated PNG through an item provider. The extra server-to-Mac test uses a disposable PostgreSQL cluster and a one-use invitation, checks sign-in, requires an HTTP 401 for an unsigned viewer of a private item and compares every pixel of a publicly shared comparison in the local viewer.
- The scrolling suite includes 171 numbered table offsets, of which 86 are valid forward joins. The opt-in test below captured only its own nonactivating test window five times at 1280 × 800, joined it into one 1280 × 2400 image and checked that the library indexed both ends. Seven browser frames from the offline example matched a full-page render at 800 × 2931 and 1600 × 5862. Both phone and email suggestions were present and absent after covering them.
- Synthetic media tests decode zoom, halo and captions, verify an audio track, exercise rapid clicks and pause boundaries, check SRT round trips and use synthesized narration with an installed English model. The separate updater probe installed build 2 over build 1 in a throwaway host only.

Run from the repository with the development dependencies installed. The isolated window test requires an already authorized host. It never requests screen access or captures a display.

~~~sh
./scripts/build-app.sh
swift scripts/check-accessibility.swift
(cd server && npm run build && node test/team-mac.mjs)
swift test -j 4 -Xswiftc -DLUMADO_LIVE_WINDOW --filter LiveScrollTests
./scripts/check.sh
python3 scripts/check-updater.py --install
~~~

The native scrolling check is recorded above. Sending to a consenting recipient and assessing a live recording remain open. No external hosting, hardware permission changes or public distribution were part of this build. Automatic transcription was exercised on macOS 26. Intel execution, a physical receiving device and macOS 15 runtime behavior remain unverified.
