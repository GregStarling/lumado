# Lumado Windows QA on Google Compute Engine

**Preview 3 ran on Windows Server. Preview 4 is the latest private build and passed local tests and replay.**

Private acceptance run on December 28, 2026. No public Windows release. This report supersedes the earlier statement that Windows execution was entirely untested.

## What actually ran

I used the Active Brains GCP identity and an isolated project. The test system was Windows Server 2025 Datacenter x64, build 26100, on four virtual CPUs. One remote desktop ran at 1,600 × 1,000 and 100% scale. No public IP. IAP carried the administrative connections. The virtual desktop used a separate test profile, synthetic screens, generated tones, and a private bucket. No Mac library or real microphone, camera, recording or clipboard was transferred.

The test used a paid Windows Server image. Client Windows 11 is a separate licensing and compatibility test. [Google's supported Windows images](https://docs.cloud.google.com/compute/docs/images/os-details)

The packaged app ran in an interactive session under a limited token. Installation and removal used silent switches. Playwright controlled the installed Electron app. Windows APIs supplied the display and window pixels. The page fixture was a separate unprotected Electron window with the project's scrolling test page. The script positioned that window and the scroll controls, drove the selector, scrolled the document programmatically and used Finish. The automated run exercised installed Windows code. It did not cover physical mouse interaction, Explorer drag, Chrome, multiple monitors or Windows 11 usability.

## Evidence by version

### Preview 1, version 1.0.1.1

Installer SHA-256 was c08f670c08a89684b2d9ffe2d6a2674d9d8306c6d63e5e4c4a3762e3e54eada0. It matched before installation.

- Windows registered the per-user installation, Start shortcut and five hotkeys. The shortcut and the tray command each reopened the hidden app. The display shortcut was actually sent. Restarting the VM and signing in launched Lumado with the background argument. A local encrypted test value round-tripped. Reinstalling the same build retained 24 capture hashes, edit records, versions and preferences.
- Escape left the item count unchanged. Keyboard resizing captured 801 × 500. Region, recapture into v2, comparison, full display, floating preview and an always-on-top pin worked. A second executable invocation imported a file. The Windows file clipboard returned the image path and pasting reproduced its PNG hash.
- The 800 × 2,933 scrolling result matched fixed-size viewport references at offsets 0, 733, 1,466 and 2,133. All 2,346,400 pixels matched, including the footer and every overlap. The references came from browser screenshots and direct page reads, independently of the Windows capture path. The standard full-page browser screenshot changed the layout by hiding the scrollbar and was excluded. Window content, region, shifted recapture and the 1,116-row partial after a missed step also matched. The control position was set by the test. No obscured third-party app or external pointer overlay was tested.
- Native offline privacy review suggested email and phone in the sample. The actual copied and pasted v2 had 10,535 and 6,685 opaque black pixels in the two recorded rectangles. No pixel outside them changed. In the two source text bands, all 1,955 and 1,390 pixels with any RGB channel below 220 were inside the masks. The original stayed separate. This sample does not establish the quality of OCR on other images.
- A 640 × 360 silent recording exported after two pauses. The 7.53-second file decoded to 226 frames. A 2.54-second GIF decoded to 38 frames. A silent full-desktop recording also played back. A short area test placed the halo in the expected area of the presentation copy. A deliberately killed recorder with a saved part yielded 18.47 seconds and 554 decodable frames through Recover recordings. The entire elapsed take was not verified. An earlier overloaded run had settings only, with no playable chunks.
- The system-only 640 × 360 recording contained all three 1,040 Hz bursts across two pauses. Sound onset minus flash onset was approximately +57, +28 and +23 ms. Analysis used decoded 10 ms audio windows and video frame timestamps. This includes Windows remote audio, browser scheduling and frame quantization. A separate Chromium simulated camera and microphone test showed changing pixels at the bubble, AAC audio and two pauses. Its first audio timestamp was 452 ms after the start of the video. No physical input synchronization can be inferred.
- Two combined large-screen runs stalled. Monitoring showed saturated CPU. One log reported a Windows Graphics Capture frame timeout. A missing camera also left the app on Finishing after the alert. Neither failure was counted as a pass.

### Preview 2, version 1.0.1.2

A real upgrade preserved all 24 files, edits and preferences. The camera and microphone were each requested with no device present. Both failures returned to Quick Capture and allowed a new capture. A native alert remained visible in the first frame of the next scrolling run, which failed to join. That image is excluded from clean-page evidence. It prompted a switch to an in-app dialog. An absent device and an OS policy denial are different cases.

Full-screen recording with system audio alone produced three tones with offsets of about +40, −20 and −36 ms across two pauses. Full-screen capture with effects stalled with and without system audio. Removing the unused display video track and pacing capture alone were insufficient. The machine had to be reset during the investigation. A repeatable association with large effects recordings on this machine does not by itself identify a specific encoder, driver or Windows defect.

### Preview 3, version 1.0.1.3

SHA-256 of the unsigned installer was 66802f98fefd15a9666cd2bd51a4082a2240dae2abfcb8b4c9c0b31530dd7acc. It matched the transferred file. This was the last build run on Windows.

- The upgrade from Preview 2 preserved the ordered set of all 28 item IDs, versions, edits and file hashes, plus the preferences hash. Both missing inputs went through the in-app recovery button. The subsequent scroll was byte-identical to the verified 800 × 2,933 PNG (SHA-256 6d3acbf0cf8b91af9dda1cd0dde66a8cd02904da58567329c4d31da38a81bd07). The recording cancellation path returned to the app with a scripted confirmation.
- Full-screen effects recording now encodes two vertically stacked views into a single stream. Export separates them with the same audio and timing. Older unfinished files retain the previous recovery path. Effects capture on four or fewer logical CPUs is paced at 12 fps from 1280 × 720 pixels upward. Exported frame count includes repeated frames and does not measure the rate of distinct captures.
- Two full-screen trials with halo, click rings, system audio, two pauses and three flash/tone pairs finished without a VM reset. Both trials produced separate 1,600 × 1,000 H.264/AAC videos with identical decoded audio within each pair. The first produced 244 frames over 8.13 seconds, the second 328 frames over 10.94 seconds. Approximate sound minus picture offsets were +3, −13, −83 ms and +20, +3, −60 ms. Negative values mean sound led the flash. All bursts were about 1,040 Hz. These short measurements leave lip sync, long-run stability and the cause of the offsets unresolved.
- During the second trial a Windows-generated 340 ms button press at (425, 420) on the dummy page produced a growing red ring in both videos, frames 83–102 counting from zero. Sampled radii increased from about 12 to 39 px. The presentation-only yellow halo moved from the center to within a pixel of the target. This does not test short physical clicks, exact cursor shape, click zoom or third-party cursor software. The base copy includes requested click rings and camera when enabled. Only the presentation effects are separate.
- The test forcibly stopped Lumado during the second segment. On relaunch, More → Recover recordings restored the completed first segment to both files. Each contained 80 frames, 2.67 seconds of video and one tone with matching decoded audio. The second raw part was present. The bundled Windows decoder reported a premature end at byte 580,784. It was excluded. Both raw parts remained available in the test profile. This is partial recovery.
- Windows reported NotSigned for Preview 3 setup, Lumado.exe and Uninstall.exe. With the app closed, silent uninstall removed the install folder, Start shortcut, Open With registration, uninstall entry and Run value. The ordered list of 37 test items, their versions, marks, file hashes and preferences hash was unchanged before the disposable machine was deleted. Uninstall deliberately leaves user data.

### Preview 4, version 1.0.1.4 · local tests and replay

The current private installer is unsigned. SHA-256 is 8d36d61fa38732e11f579a4b997c2f2773a8a39efcd5b8d04c6d9081f7d67fa8. The temporary Windows VM had already been removed. **This package has not run on Windows.** Preview 3 is the last native run.

An independent review tried five failures against the Preview 3 changes. The existing paired media test caught swapped video halves and missing audio. Concurrent export and discard attempts were rejected. Two faults escaped that suite. Removing the settings file caused the stacked stream to be exported intact and its raw parts deleted. Failing the encoder at startup left an empty recovery entry. Both new regression tests reproduced those failures before the repair.

Preview 4 checks the settings before opening the export, separates new paired files by name and only counts a segment after the recorder starts. Missing, unreadable, malformed and inconsistent paired settings in the test set blocked export and left the source intact. A failed encoder start returned to Quick Capture without a new recovery entry. Existing Preview 3 files with intact paired settings remained readable. An independent recheck verified both repairs with a disposable library and a simulated recorder. This does not ensure detection of every plausible metadata edit to a legacy recording.

The host replay used byte copies of the two actual Windows WebM fragments described above. With the settings removed, both file layouts rejected export and added no library items. With settings restored, both layouts produced two 1,600 × 1,000 AAC videos of 80 frames each, excluded the truncated second part and retained both raw files byte for byte. This exercised the new recovery code on the Mac build host. Repeat on Windows 11 with the signed candidate.

## Release checklist

| Check | Evidence and remaining work | Decision |
| --- | --- | --- |
| C-8 · Install and shell | Install, reinstall, two upgrades, removal, actual logon, launch, tray, hotkey registration and a triggered shortcut worked across the previews. Preview 3 recovered after missing inputs. A denied camera was simulated locally. Windows policy denial, restore, hotkey conflicts and the signed installer on a standard Windows 11 user account remain open. | Partial |
| C-9 · Capture and clipboard | Single-display pixels, scrolling, comparison, pin, path import, paste and privacy evidence above. Repeat on physical displays at different scales, including a negative origin, a partially obscured external window, an Explorer drop, Paint and Chrome. Check capture-control exclusion with default positions. | Partial |
| C-10 · Recording | The two full-screen retests finished. Recovery preserved the complete part. Test real camera and microphone together with loopback, device removal, long and high-resolution recordings, fast clicks, cursor visibility, zoom, and audio/video drift at both pause joins. | Partial |
| C-11 · Mac coverage | The source and workflow comparison below identifies known gaps. The native subset covers several previews. No side-by-side, all-feature Windows 11 acceptance run has passed. | Review complete, parity open |

## Shipping Mac comparison

Baseline is tag v1.0.1, commit ed613f7. The Mac Sources and Package.swift tree matched the Windows branch base. I compared the shipping app commands, capture, editing, recordings, privacy and sharing workflows to the Windows code and test results. This is a workflow inventory. A command with a Windows counterpart can still differ in quality or behavior.

| Area | Windows implementation and differences |
| --- | --- |
| Quick Capture and launch | Start, taskbar and tray replace the Dock and menu bar. Five configurable Ctrl+Alt+Shift keys, post-capture choices, sample, recent search and pin are present. Use the open app or executable for drops. No direct tray drop, Mac menu-bar locator or tray Stop action. Recording controls have Stop. |
| Still images | Area, Annotate, display, window chooser, escape, keyboard movement and resizing, recapture and comparison are present. Win32 capture and window rendering replace Apple's capture stack. Hardware-accelerated, protected or obscured windows, mixed scales and pointer overlays need independent coverage. |
| Scrolling | Manual steps, overlap checks, partial output and final-frame check. The Windows matcher requires exact interior rows. Animation, obstruction and external pointer effects may break matches. A clean page was sufficient on the VM. |
| Editor and history | Selection, arrows, lines, shapes, freehand, highlight, Spotlight, steps, text, redact, blur, pixelate and crop have counterparts. Editable history, undo/redo, uncrop, revisions, two comparison layouts, PNG copy and JPEG export are present. Shortcut modifiers, fonts, compositor, clipboard and codecs differ. Check HEIC/TIFF, native target apps and all gestures. No Mac library migration. |
| Privacy and permissions | Local English Tesseract replaces Apple OCR. Email, phone, card and IPv4 rules suggest masks. Verify all exports visually. Previous revisions can still reveal information. Windows privacy settings replace the Mac access guide. Safe storage depends on the signed-in Windows profile. |
| Recording | Area/display MP4, short silent GIF, camera, microphone, system audio, cursor, rings, zoom, halo, trim, pause and recovery have counterparts. The optional Mac three-second countdown is missing. Windows uses local WebM parts, canvas compositing and FFmpeg. Inputs reopen on resume. Frame pacing, effective resolution and recovery behavior differ. |
| Captions | Manual timing, SRT and burned-in copies are available. Automatic text needs an installed Windows speech engine and a compatible PowerShell policy. It was not validated on this VM. |
| Sharing | Explicit local exports and optional S3-compatible or self-hosted links, replacement and retries. Image sharing uses Web Share where available and an Explorer fallback elsewhere. Disposable API and storage fixtures ran locally. Real customer destinations, provider credentials and native share targets remain unverified. |
| Distribution | Per-user x64 NSIS with manual upgrades. Windows signing, SmartScreen testing, third-party notices and corresponding source review remain release gates. No Windows download was published. |

## Local tests and cleanup

Preview 3 and Preview 4 passed npm run check, including 14 and 15 unit/media tests respectively, the Electron desktop, restart, simulated flows and disposable team-server checks. The temporary HTTPS storage test passed separately. Regression coverage includes a denied camera returning to Quick Capture and three paired segments with independently checked video crops and audio. The installer verifier compared 3,898 payloads and checked the Windows x64 executables. These local checks used a Mac build host. They do not substitute for the Windows results above.

The remote session and tunnels are closed. The VM, boot disk, test bucket, two temporary firewall rules and fixture service account were deleted. Compute and storage listings were empty before project shutdown. GCP reported billing disabled and project state DELETE_REQUESTED. Final purge and the amount of accrued usage charges remain unverified. No ongoing VM is required. The earlier previews remain historical evidence. The Mac release and public downloads were left alone.
