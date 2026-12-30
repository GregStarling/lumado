# Lumado 1.0.5 for Mac

[Download Lumado 1.0.5](https://github.com/GregStarling/lumado/releases/download/v1.0.5/Lumado-1.0.5.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.5

- **Cleaner Quick Capture deck:** Removed the redundant **Annotate** tab so the top bar shows three genuinely distinct capture types (**Screenshot · Record · GIF**), with screenshot modes (`Window`, `Full Screen`, `Scroll`, `5s Timer`) grouped underneath.
- **Drag screenshots straight into chats:** Upgraded the floating preview card to export a real PNG file URL alongside image data so dropping into Electron/web chat windows and browsers works reliably. When *After a screenshot → Copy automatically* is enabled, the draggable preview now hangs out briefly for 3 seconds (and stays open while hovered or dragging).
- **Menu bar–only mode ("Show in Dock"):** Added a **Show in Dock** checkbox in **Settings → Capture**. Turn it off to hide the Dock icon and keep Lumado in the top menu bar only (you can still open it anytime from Spotlight or Applications).

## Install or upgrade

If you have Lumado 1.0.3 or 1.0.4, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.5.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.5/Lumado-1.0.5.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.5.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
