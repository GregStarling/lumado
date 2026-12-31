# Lumado 1.0.11 for Mac

[Download Lumado 1.0.11](https://github.com/GregStarling/lumado/releases/download/v1.0.11/Lumado-1.0.11.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.11

- **Return cleanly from Settings to Lumado:** Opening **Lumado Settings** from Quick Capture no longer hides the Quick Capture window, and Settings now includes a pinned **Back to Lumado** button (plus **Open Library**) at the top so you never have to click the Dock icon to get back.
- **"Open App" button in the menu bar popover:** The menu bar popover now displays a compact **Open App** button in the header (and in the `…` and right-click menus) to open Lumado in its own standalone window.
- **Auto-delete media retention policy:** Added an optional **Auto-delete media** setting in **Lumado Settings** (defaulting strictly to **Off (keep forever)**, with **7**, **30**, **90**, and **365 day** options) plus a **Clean up now** action. Cleanup runs safely on launch and hourly while protecting captures currently open, edited, captioned, reviewed, or queued for sharing, and sweeps stale temporary export folders.

## Install or upgrade

If you have Lumado 1.0.3 or later, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.11.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.11/Lumado-1.0.11.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.11.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
