# Lumado 1.0.8 for Mac

[Download Lumado 1.0.8](https://github.com/GregStarling/lumado/releases/download/v1.0.8/Lumado-1.0.8.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.8

- **Reliable auto-scrolling across apps (including Apple Messages):** Fixed window detection so Lumado no longer hits its own closing crosshair overlay, brings the target app forward, moves the pointer cleanly inside the selected scrollable area, and uses a dedicated HID event source so scrolling works automatically without falling back to manual scrolling.
- **Gradient-aware scrolling stitcher:** Scrolling screenshots now match cleanly across screen-space vertical gradients (such as Apple Messages' blue iMessage bubbles) and subtle anti-aliasing shifts while preserving strict guards against mismatched or repeated rows.
- **One-time Accessibility setup for auto-scroll:** Added an **Accessibility (Auto-scroll)** row in **Settings → Access on this Mac** and an **Enable Auto-scroll** button on the scrolling HUD; the moment Accessibility is toggled on, Lumado brings your target window forward and starts auto-scrolling automatically.
- **One-click `⇧⌘4` / `⇧⌘3` shortcut assignment:** Added a **Use ⇧⌘4 / ⇧⌘3** button in **Settings → Global shortcuts** (plus direct **Assign ⇧⌘4** / **Assign ⇧⌘3** buttons while recording) so you can assign macOS's default screenshot shortcuts even while Apple's built-in ones intercept the keypress. The conflict banner now names the exact macOS checkboxes to uncheck and activates your shortcuts automatically once cleared.

## Install or upgrade

If you have Lumado 1.0.3 or later, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.8.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.8/Lumado-1.0.8.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.8.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
