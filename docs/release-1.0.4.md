# Lumado 1.0.4 for Mac

[Download Lumado 1.0.4](https://github.com/GregStarling/lumado/releases/download/v1.0.4/Lumado-1.0.4.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.4

- **Delete without extra prompts:** Added a **"Don’t ask me again"** checkbox to the delete confirmation sheet, a **Confirm before deleting versions** toggle in Settings, and **Delete this version…** inside Quick Capture's recent captures menu and right-click context menu.
- **Menu bar popover fix:** Fixed Quick Capture opening clipped or misaligned from the macOS menu bar icon so the full tool deck, recent captures, and controls appear cleanly underneath the icon.
- **Scrolling capture visual feedback:** Added a live on-screen capture border around the scrolling region (excluded from captured frames), smoother stepped auto-scroll motion, and an upgraded scrolling HUD with a live bottom-edge preview and active status indicator.
- **Shortcuts and auto-copy discoverability:** Surfaced active global shortcuts in Quick Capture tooltips and added quick links to Settings for auto-copy and shortcuts.
- **Refreshed icons and installer:** Updated the menu bar icon to a cleaner Lumado penguin silhouette, upgraded the Dock icon to a full-bleed close-up portrait, and redesigned the drag-to-Applications DMG backdrop.

## Install or upgrade

If you have Lumado 1.0.3, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.4.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.4/Lumado-1.0.4.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.4.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
