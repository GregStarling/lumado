# Lumado for Windows · Preview 5

Private x64 build 1.0.1.5 · December 28, 2026

**Ready for controlled testing. Full Windows 11 parity remains open.** This is an unsigned installer. No Windows build was published, no signing request was made, and the Mac release and public downloads are unchanged. Preview 4 was retained and its checksum was rechecked.

| Artifact | Value |
| --- | --- |
| File | Lumado-Windows-x64-Preview-5.exe |
| Bytes | 259,335,961 |
| SHA-256 | 2df158014c849742532f2abdf452c4fb1163dab41f3b3b571fc5055792dbc1f4 |
| Mac baseline | v1.0.1, ed613f7. The comparison found no difference between the shipping Sources tree and the one used for this review. |
| Evidence boundary | Mac-hosted Electron with disposable profiles, simulated screens and inputs, local FFmpeg, disposable network endpoints, Win32 binding tests and static Windows package inspection. No new Windows VM or physical Windows session. |

## What changed

| Workflow | Preview 5 | Remaining difference or risk |
| --- | --- | --- |
| Quick Capture | Right-click the tray icon for capture commands and recording controls. Taskbar tasks route to both cold and running instances. More offers a tray locator and a movable drop target. | Windows shell placement and shortcut association need a native test. Drop onto Quick Capture or the target. Electron exposes [direct tray file drops on macOS](https://www.electronjs.org/docs/latest/api/tray#event-drop-files-macos). |
| Screenshots | A selector on each display, physical monitor bounds, negative coordinates, recapture guards when a monitor changes, and control placement away from the selected area where possible. | The simulated 125% and 150% test does not exercise the Windows compositor. Check protected or obscured windows, real scaling, cursor overlays and where the controls appear. |
| Scroll | Live thumbnail, join count and height. The matcher tolerates small localized changes and chooses a cut from existing pixels. It rejects ambiguous offsets. Finish rechecks the last frame. | This does not erase cursors. A pointer outside the overlap can remain. Animation, fixed headers and other windows can still interfere. |
| Editor and library | Select revisions, compare an earlier version, open recent actions, save or remove a particular version, recapture, copy text and see the live count. An unreadable revision leaves the active version selected. Marked previews and resumed OCR use edited pixels. | Originals and earlier versions remain local until deleted. Check every export. English OCR can miss private material. Windows image codecs, desktop clipboard and other apps need testing. |
| Import and share | The two drop surfaces now deliver real file paths. A failing batch does not insert the preceding items. Ordinary attachments are local, copyable and exportable. The editor does not render their contents. Explicit link sharing was exercised with disposable destinations. | Contents of ordinary files are not redacted. Nonstandard extensions may become .bin. Real Explorer drops, third-party share targets and customer accounts remain untested. |
| Recordings | Choose a monitor and format, optional three-second countdown, cursor and ring choices, tray Pause, Resume and Stop. Cancel while waiting for a device or during export. Recover unfinished work from launch or recording setup. | The Windows recorder reopens inputs on resume. A damaged final part may be unusable. With effects on four or fewer logical processors at 921,600 pixels or above the target is 12 fps. Real device performance and drift need measurement. |
| Captions and output | Manual lines, SRT, burned-in copies, trim, GIF and clean or presentation views. Closing a processing dialog cancels the associated job. | Windows automatic transcription depends on the installed speech engine and policy. Live recognition is unverified. |
| Settings and updates | Camera and microphone status where available, Windows settings links, and a user-initiated Windows-only update check. A public GitHub query returned no eligible build. Test responses covered version order and incomplete uploads. | No automatic download, install or background update. The check inspects up to 100 releases. It recognizes stable windows-vA.B.C.D tags with a matching x64 installer and checksum. It cannot validate the publisher. |

## Evidence from this build

- **npm run check** passed all 25 Node tests, then the Electron editor, restart, capture, parity and disposable team-server workflows. The media suite decoded generated audio and video, canceled export and caption conversion, recovered retained originals, and checked incompatible parts. Native functions were exercised with stand-ins. The camera denial, stuck mic and late grant were simulated.
- **npm run parity** used two synthetic displays, negative coordinates, a 500 × 300 region, v2 recapture and rejection after disconnect. Secondary-screen capture produced playable 852 × 600 video. Both drop tests used a real test PNG and constructed DOM drag events. Eight rapid open-file events preserved all eight files and opened the last. An early development run reported an unavailable version once on import. It did not recur in subsequent runs, including the burst test. Its precise cause was not established.
- **npm run restart** recovered the unfinished-recording prompt in two places. Three untouched samples were indexed. A fourth with a redaction produced no contact hit and the sampled thumbnail pixel was black with alpha 255. The desktop workflow checked a flattened black pixel and the earlier version separately.
- **Scroll replay** used eight overlapping 800 × 800 slices of a previously saved Windows test-page image. Each joined prefix and the final 800 × 2,933 image matched byte for byte, including the footer. This checks 2,346,400 pixels of previously captured content. The immediate-Finish UI scenario was a separate 600 × 740 synthetic result.
- **npm run team** and **node test/https-storage.mjs** exercised disposable API and HTTPS endpoints, including file upload, replacement, attachment headers, exact bytes and reads. No customer destination was used.
- **npm run package** and **npm run verify** built and unpacked the NSIS installer. All 3,900 staged files matched. Windows app binaries were x64. The branded PE file and product versions both read 1.0.1.5. The desktop test ran again from the extracted JavaScript on Mac Electron. A separate test reopened a 340 × 269 crop, restored 1,024 × 560, then decoded JPEGs at quality 20 and 95. A 462 × 676 layout check found no clipped controls in editing or comparison.
- The evidence archive includes the command output, synthetic UI screenshots, a production inventory of 42 installed npm dependencies and a detailed checklist. The application source archive excludes third-party runtime binaries. It is not a complete corresponding-source distribution.

## What escaped the earlier tests

A first-use reviewer found an outdated library count and a Pause button still announced as Pause after it became Resume. Both were fixed and independently rechecked along with v1 to v2 navigation. A separate reviewer passed the earlier parity tests but broke rapid Pause then Stop, retrying a partial import, choosing an unavailable v2, and removing a missing original. A fifth probe, microphone denial followed by a new recording, already worked. A fresh recheck passed all five, including the Save and Delete targets. The automated suite now covers the four failures. The earlier drop implementation also lost files at the renderer bridge. Both drop surfaces are now covered.

## Resume here

1. **C-8 · Windows shell.** On a clean standard Windows 11 x64 account, test install, upgrade from an earlier preview, restart and sign-in, tray and taskbar commands, hotkey conflicts, privacy denial and restore, then uninstall with the library preserved. Follow normal Windows security policy. A retained installer alone does not guarantee an older version can read newly imported attachment types. Use a disposable profile for downgrade tests.
2. **C-9 · Capture.** Use two physical displays at different scales, one left of the primary. Capture and recapture on each, unplug one, test a partly covered window, scroll to the fixture footer with a moving pointer, pin, paste into Paint, and drop from Explorer. Include an actual short drop.
3. **C-10 · Devices.** Use a synthetic clock and tone, then opt in to camera, mic and system audio. Check both sides of two pauses, actual frame rate, long recordings, device removal, cancel and recover, speech recognition, and effects beside the untouched original.
4. **C-11 · Parity and release.** Compare the same workflows on shipping Mac and installed Windows. Preview 3 remains the most recent Windows Server run. Confirm native sharing, codecs, supported Windows update and rollback behavior. Obtain Microsoft approval, verify publisher identity and timestamp trust for the application, installer and uninstaller on a protected Windows host, retest the actual signed build, and finish dependency notices and corresponding source review including the pinned FFmpeg build. No public download until a separate release decision.

The source archive contains windows/VERIFY.md, windows/GCP-QA.md for historical Windows results, windows/SIGNING.md and the offline guide.
