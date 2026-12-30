# Lumado 1.0.6 for Mac

[Download Lumado 1.0.6](https://github.com/GregStarling/lumado/releases/download/v1.0.6/Lumado-1.0.6.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.6

- **Spacebar window capture in crosshairs:** While in screenshot crosshair mode, press **Space** to toggle into window-picking mode (matching native macOS `⇧⌘4 → Space`). Hover over any open window to highlight it with its app and title badge, then click (or press **Return**) to capture that exact window cleanly. Press **Space** again to return to drag-to-select crosshairs.
- **Visual click-a-window picker (no more dropdown list):** Choosing **Window** in Quick Capture or pressing `⌥⇧⌘2` now opens the interactive hover-and-click window picker directly (with **Tab** / **Shift+Tab** / arrow keys to cycle windows and **Return** to capture), replacing the old popup dropdown dialog.

## Install or upgrade

If you have Lumado 1.0.3 or later, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.6.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.6/Lumado-1.0.6.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.6.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
