# Lumado 1.0.9 for Mac

[Download Lumado 1.0.9](https://github.com/GregStarling/lumado/releases/download/v1.0.9/Lumado-1.0.9.dmg) for Apple silicon Macs running macOS 15 or later. Apple notarized the app and disk image.

## What's new in 1.0.9

- **Seamless auto-scrolling in Apple Messages and Retina apps:** Fixed immediate "Needs alignment" interruptions when activating a target window before the first scroll tick, widened right-edge Retina overlay scrollbar exclusion (`56px`), upgraded scrolling alignment to verify candidate offsets at full native resolution with 1px subpixel anti-aliasing tolerance, and added continuous scroll event flagging for Mac Catalyst (`UIScrollView`) apps.

## Install or upgrade

If you have Lumado 1.0.3 or later, choose **Lumado → Check for Updates…** or **Quick Capture → More (…) → Check for Updates…**, then choose **Update** to download, verify, install and reopen Lumado automatically.

If you have Lumado 1.0.2 or earlier (or prefer manual install), quit Lumado and Glint, open **Lumado-1.0.9.dmg**, drag Lumado into **Applications**, and open it there. Your local library is stored separately. The disk image includes an offline guide, source code and licenses.

To verify the installer, save the [checksum](https://github.com/GregStarling/lumado/releases/download/v1.0.9/Lumado-1.0.9.dmg.sha256) alongside the disk image and run `shasum -a 256 -c Lumado-1.0.9.dmg.sha256` in that folder. The ZIP and appcast are for the in-app updater.
