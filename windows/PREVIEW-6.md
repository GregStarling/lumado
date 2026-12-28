# Lumado for Windows · changes in 1.0.1.6

December 28, 2026. **Not run on Windows yet.** The recorder is unchanged from [Preview 5](PREVIEW-5.md), and its open checks still apply.

| Area | Change | Check on Windows 11 |
| --- | --- | --- |
| Privacy review | Uses the Mac phone rule, which covers international formats, and requires a valid card checksum. | Review a page with real-looking test numbers. |
| Floating preview | Drag the picture out as a named PNG. A capture with marks is refused, so its original cannot leave by mistake. Copies in the Drag folder go when the capture is deleted or Lumado closes. | Drop into Explorer, Paint, Chrome and Teams. The preview should stay open and not switch to the editor. |
| Dark mode | Follows the Windows app theme, including changes while Lumado is open. | Title bar, menus, floating panels and a live theme switch. |
| Window capture | Crops to the frame reported by the compositor, without the invisible resize border. | Normal, maximized and scaled windows. Look for dark edges. |
| Captions | Passes the speech script as a command. Windows blocks script files by default, so the earlier launch was expected to fail on ordinary PCs. That is inferred from the default, not observed. No policy is changed. | Transcribe on a PC with an installed speech recognizer. A managed PC may still refuse. Accuracy of the Windows recognizer is unmeasured. |
| S3 sharing | If the reply to a finished multipart upload is lost, the stored object is recognized by its marker. An expired session starts over. The access key now also needs read access for that check, otherwise the file is sent again. | A disposable bucket with an interrupted upload. |
| Release build | One version source, an ASCII installer script, and signed file names that match the update check. | The signed build on a Windows host. |

## Evidence

All checks ran on a Mac build host: 31 unit tests, the desktop, restart, flow, parity, theme, team and HTTPS storage suites, then `npm run package` and `npm run verify` (3,902 files). Window cropping used stand-in Windows calls. The drag test stops just before the native drag. The caption test covers only how the script is launched. The theme test covers the main window, not the title bar or floating panels.
