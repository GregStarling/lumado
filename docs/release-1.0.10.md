# Lumado 1.0.10 for Mac

[Download Lumado 1.0.10](https://github.com/GregStarling/lumado/releases/download/v1.0.10/Lumado-1.0.10.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.10

- **Drag to chat from Recent Captures & Library:** Drag any capture directly out of **Quick Capture → Recent** (menu bar popover or standalone window) or the **Library** sidebar straight into chat windows, browsers, or Finder — complete with baked-in annotations/redactions, original MP4/GIF files, and a thumbnail drag preview.
- **Floating visual guide for macOS `⇧⌘3` / `⇧⌘4` shortcuts:** Clicking **Open Keyboard Shortcuts…** (or the inline **Used by macOS — Fix…** link) now floats a compact guide right beside System Settings showing exactly where **Screenshots** sits in macOS's left sidebar and lighting up live checkmarks as you uncheck Apple's built-in shortcuts.
- **Above-the-fold shortcut conflict card:** Moved the macOS shortcut conflict card directly above the shortcut rows in **Lumado Settings** so it's immediately visible without scrolling.

## Install or upgrade

If you have Lumado 1.0.3 or later, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.10.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.10/Lumado-1.0.10.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.10.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
