# Lumado 1.0.7 for Mac

[Download Lumado 1.0.7](https://github.com/GregStarling/lumado/releases/download/v1.0.7/Lumado-1.0.7.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.7

- **Custom global keyboard shortcuts:** Click any shortcut in **Settings → Global shortcuts** and press any key combo you like — including `⇧⌘3`, `⇧⌘4`, `⇧⌘5`, or any `⌘`/`⌃`/function-key shortcut. Press **Delete** (or click `×`) to turn a shortcut off, **Esc** to cancel, or **Reset defaults** anytime.
- **macOS `⇧⌘3` / `⇧⌘4` conflict helper:** If you assign a shortcut that macOS's built-in Screenshots tool is still using, Lumado flags it inline with a 1-click **Open Keyboard Shortcuts…** button and automatically activates your shortcut as soon as you turn off the conflicting Apple shortcut.
- **Longer draggable preview hang-out:** Extended the floating screenshot preview dwell time by 1 second (now **4s** in *Copy automatically* mode and **8s** in *Floating preview* mode, pausing while hovered or dragging).

## Install or upgrade

If you have Lumado 1.0.3 or later, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.7.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.7/Lumado-1.0.7.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.7.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
