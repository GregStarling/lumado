# Lumado 1.0.3 for Mac

[Download Lumado 1.0.3](https://github.com/GregStarling/lumado/releases/download/v1.0.3/Lumado-1.0.3.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## Scrolling screenshots

Choose **Scroll** in Quick Capture and drag around the page content. Keep the toolbar, scrollbar and sticky headers outside the selection. Lumado scrolls down and joins the sections into one editable screenshot. It finishes when the page stops moving.

- Choose **Done** to keep the screenshot early or press **Esc** to discard it.
- **Pause** lets you scroll by hand. Choose **Auto-scroll** to resume.
- Auto-scroll uses macOS Accessibility access. You can scroll by hand without granting it.
- If the page loses its place, scroll back up until Lumado finds the overlap. During a warning, **Done** keeps the last verified result.

## Install or upgrade

If you have Lumado 1.0.2 or earlier, quit Lumado and Glint. Open **Lumado-1.0.3.dmg**, drag Lumado into Applications and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

From 1.0.3 onward, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**. When an update is available, choose **Update** to download, verify, install and reopen Lumado. Finish any capture or export first. Choose **Not Now** to keep working.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.3/Lumado-1.0.3.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.3.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
