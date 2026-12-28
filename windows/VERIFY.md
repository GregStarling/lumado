# Lumado Windows preview verification

Start with [the Preview 5 report](PREVIEW-5.md) for the latest local evidence. Exercise both drop surfaces, taskbar actions, a fast Pause followed by Stop, canceled device setup, interrupted export and a missing second revision on the actual installed build. Use disposable test files for the missing-revision exercise.

Read [the Windows Server 2025 test results and Mac workflow comparison](GCP-QA.md) for current evidence through Preview 4, including fixes, partial passes and remaining Windows 11 work. Refer to [the Windows signing plan](SIGNING.md) for the release requirements. All four previews are private and unsigned.

## Initial development baseline, before Windows VM testing

This section records the initial Mac-hosted checks for Preview 1. The desktop code ran under Electron on Apple silicon with a separate test profile. Gaps below describe that baseline. The linked report supersedes its native test status.

| Workflow | Implemented in Windows | Evidence and gaps |
| --- | --- | --- |
| Launch and capture | Start, notification area menu, sign-in option, keyboard shortcuts, three post-capture choices, floating preview, pin, Windows Open With, dropping and pasting into the app | Empty state and sample tested. Real Windows startup, hotkey collisions, drag targets, file clipboard and pins need a PC. Drop files on the open window or executable. Dropping on the notification icon is unsupported. |
| Screenshot | Frozen area and display selection, Escape, arrows and sizing, annotate, window picker, display under pointer, same-region recapture | Synthetic 150% display and window fixtures passed. Native GDI, PrintWindow, mixed DPI, protected windows and cursor exclusion are unverified. |
| Scroll | Manual overlapping steps, duplicate rejection, interrupted overlap recovery, keep partial, finish check, 24,000 px and 36 MP caps | Deterministic pixel replay and immediate Finish passed. The Windows matcher requires exact interior rows. Changing regions and third-party pointer overlays may prevent a join. No native six-section result yet. |
| Edit | Select, arrow, line, rectangle, ellipse, pen, highlight, Spotlight, text, step, redact, blur, pixelate and crop. Move, resize, recolor, width, history, zoom, uncrop, pin and JPEG quality | Desktop sample, compare, mask, undo, redo and separate review walkthrough passed. Every Windows gesture and codec combination has not been tested. |
| Local history | Originals and editable revisions, local import, title search, recognized text, recapture, comparison in both layouts, per-version deletion | Reopen and deletion recovery, edited-only OCR, earlier version preservation and comparison export tested. Data is separate from the Mac. HEIC, TIFF and other import formats need Windows fixtures. |
| Privacy | English OCR with email, phone, payment card and IPv4 suggestions. Separate opaque blocks. Reindex edited pixels. Copy text | Two suggestions from a rendered sample, opaque export pixel and post-edit search checked. Pattern tests cover all four types. No OCR guarantees. Older versions may show the original private information in a comparison. |
| Record | Display and area, MP4, GIF with frame rate and size, cursor and clicks, system sound, mic, camera, pause, resume, effects, trim and interrupted recovery | Silent simulated display recording and generated audio/video files passed. Real Windows loopback, camera, mic, input changes, control exclusion, frame rate and sync remain open. Recovery preserves suspect folders. It cannot reconstruct missing frames. |
| Captions | Manual timings, SRT import/export, burned copy, optional installed Windows desktop speech recognizer | Subtitle timing and burned pixels checked. Automatic recognition depends on installed speech support and PowerShell policy. No policy changes are requested. |
| Share | Local by default. Flattened PNG, full media file, local protected credentials, invite and sign-in, link replacement, copy link, S3 multipart and retries | Disposable server and test storage requests passed. Live providers and credential vault are unverified. The native share option uses Web Share where available for images and otherwise saves and selects the file in Explorer. |
| Install | Private x64 user installer with app, OCR data, Windows bridge, media tool, offline guide and uninstaller | Installer unpacked and checked against staged files. Windows setup, update and removal have not run. Manual updates. No public Windows release or signature. |

## Reproduce the automated checks

From the windows directory use the development setup in README.md. Run npm run check for the unit, desktop, restart, simulated display and team runs. Run node test/https-storage.mjs with OpenSSL installed for the local TLS object request test. It trusts a temporary certificate in the test child only. The storage fixture checks bytes, path, methods and presence or absence of the authorization header. It does not validate a real provider's signature or permissions. Run npm run package and npm run verify to build and extract.

## Windows 11 release checks

Use a disposable Windows 11 x64 desktop with non-sensitive material. Run these checks under a standard account. Do not disable SmartScreen, endpoint protection or organizational policy. If a policy blocks the unsigned preview, record the message and use a signed build for that environment.

1. Verify the installer with Get-FileHash and the accompanying SHA-256 file. Check setup, Start, tray, close and reopen, sign-in after restarting, shortcut collisions, cancel and recovery from denied inputs. Check an in-place update and removal with a disposable library.
2. In Quick Capture choose Try a sample. Compare the two versions, edit v2, apply both privacy suggestions, copy v2 into Paint and verify opaque pixels. Verify that v1 remains separate. Reopen, search, drop an image, paste a file, pin and delete one disposable version.
3. Test Escape, keyboard region sizing, full display, a partially covered window, arrows, recapture and comparison. Repeat across monitors at different scales. Check negative origins, screen borders and the pointer. A protected surface may be blank.
4. In More open Offline guide and its scrolling sample. Select the visible page column, scroll manually and finish immediately after the last movement. Check the title, 01–06, A–F, 101–106 and footer once each, seams, absence of pointers, and flattened redactions. Repeat with a missed step and Keep last match.
5. Record a synthetic clock and sound, first with system sound only. With consent, repeat with optional microphone and camera. Pause twice, verify sync and controls, then check GIF, captions, effects and recovery after interruption. Keep these tests local.
6. If needed, use a disposable server and bucket with synthetic captures only. Check encrypted profile reuse after reopening, permissions, retries, replacement and cancellation. Confirm real clipboard preservation during a delayed upload.

## Resume here

Continue with a Windows 11 x64 test PC, two monitors at different scaling settings, a microphone and camera. Recheck physical input, denied access and recovery, capture-control exclusion, long recording sync and signed installation. Keep the unsigned previews private. See [the latest report](GCP-QA.md) for which checks were automated on Windows Server and what remains open.
