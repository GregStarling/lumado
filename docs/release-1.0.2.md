# Lumado 1.0.2 for Mac

The camera bird now marks Lumado in the Dock and menu bar. Quick Capture puts screenshots, annotation, recording and GIFs in one place. Use the five-second timer to open a menu before the screen freezes. Record and GIF settings open in the same panel.

The editor remembers your zoom position for each capture. Longer names have more room, and the delete confirmation identifies the capture and version.

## Install or upgrade

Use an Apple silicon Mac running macOS 15 or later. Quit Lumado and Glint, open **Lumado-1.0.2.dmg** and drag Lumado into Applications. Open it there. The disk image includes the offline guide, source and licenses.

On first launch, Lumado imports your 1.0.1 or Glint captures, versions, edits and settings. If you already have a newer Lumado library, its copies take priority. Keep the original Glint folder as a backup. If an import fails, keep both folders and reopen Lumado to retry.

- Check screen access and **Open at login**. macOS may ask you to grant access again.
- If you use hosted links, reconnect in **Sharing**. Old credentials stay in Keychain. Check your destination and use **Retry** in **Uploads** for pending files.
- To verify the download, save the DMG and its checksum in the same folder. Run `shasum -a 256 -c Lumado-1.0.2.dmg.sha256` from that folder.

[Upgrade instructions](https://github.com/GregStarling/lumado/blob/v1.0.2/README.md#upgrading-from-101-or-glint) and [verification notes](https://github.com/GregStarling/lumado/blob/v1.0.2/docs/verification.md)
