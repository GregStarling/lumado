# Lumado for Windows

Private preview for Windows 11 x64. Install for the current user, launch from Start, and open Quick Capture from the notification area. Closing the window leaves Lumado running. Quit from the tray before updating or uninstalling. See [the offline guide](guide.html) and [Windows acceptance checks](VERIFY.md).

The [Mac build](../README.md) and public site are separate. Do not replace the public release or advertise a Windows download until native acceptance, signing, distribution rights, and the matching source bundle are verified.

The source is at 1.0.1.6. See [what changed since Preview 5](PREVIEW-6.md). The latest private build handed out for testing is [Preview 5 (1.0.1.5)](PREVIEW-5.md). It adds monitor selection, tray controls, an optional countdown, taskbar commands, a movable drop target, live scroll progress, private attachments and manual Windows update checks. See the [Preview 5 evidence and remaining gaps](PREVIEW-5.md) before testing. Preview 3 was the last build tested on Windows Server. See [native VM results and known differences from the Mac](GCP-QA.md) and [Windows signing](SIGNING.md). In this version, the base and presentation views share a recording stream. On four or fewer logical processors, recording with zoom or halo at 921,600 pixels or above targets 12 frames per second before export.

## Develop

Use Node 22.16 or later and npm. From this directory run:

~~~sh
npm ci
npm start
~~~

Capture, Windows file clipboard operations, device access, startup, and speech recognition need Windows. For development, put a full FFmpeg build on PATH. Packaged builds use their included helper. The Windows library lives in %APPDATA%\Lumado. The Windows port has no Mac library migration. Data is scoped to the signed-in local user.

The main process owns native handles, encrypted credentials, local originals, persisted edits and staged exports. The sandboxed interface gets commands through preload.cjs. Screen selection and editor gestures use image coordinates. Each display carries an origin and scale used to translate regions to physical pixels. GDI reads top-down BGRA frames. Cursor graphics are drawn separately during recording only if selected. The stitching code rejects ambiguous offsets. Avoid fixed headers and moving content.

A multi-file import only enters the library after all files can be staged. Generic attachments are copied locally without in-app rendering. A non-standard extension may be normalized to .bin. Verify contents before sharing. A thumbnail for a marked image uses the edited pixels or a shield placeholder. A pending edited OCR scan also uses the edited image after restart.

The recorder saves numbered WebM takes, closes device inputs when paused and uses local FFmpeg for output. Recovery retains the folder on a damaged, missing or incompatible part. Captions can use manual timing, SRT, or an installed Windows speech engine where available. The speech script runs under the existing Windows execution policy. No model is downloaded.

OCR uses bundled English Tesseract data. The original and edit history are local. Edited captures are rescanned. A submitted PNG is flattened with opaque blocks applied last. Movies and GIFs retain their file metadata. No upload is made by default. Only explicit link creation or replacement stages an upload. Credentials use Electron safeStorage on Windows. Endpoint changes do not forward a saved token. Jobs resume only for an active profile. Canceling a job does not remove remote parts. Use an appropriate storage lifecycle policy.

## Verify

The Node media tests need FFmpeg with libvpx, libopus, libx264, libass and palette filters, and ffprobe. The team integration test uses the repository server's disposable PostgreSQL fixture. Install the server dependencies and build it first.

~~~sh
(cd ../server && npm ci && npm run build)
npm run check
node test/https-storage.mjs
~~~

The optional HTTPS endpoint check also requires OpenSSL and runs on loopback. The desktop tests use disposable library roots and an in-memory clipboard. The flow suite uses a generated display and never grants actual screen, camera or microphone access. The development harness accepts ELECTRON_EXECUTABLE for an already verified matching runtime. A Mac run proves shared interface and protocol behavior only. Windows smoke checks remain separate.

## Build a private installer

On a Mac or Windows host with curl, NSIS 3 and full 7-Zip, run these from this directory. Set MAKENSIS and SEVENZIP to executable paths when outside PATH. If NSIS has a relocatable install, set NSISDIR to its share/nsis directory.

~~~sh
npm run package
npm run verify
~~~

The script checks the pinned Electron Windows archive against the installed Electron checksum list, and the FFmpeg archive against its pinned release digest. LUMADO_CACHE can point to an archive cache. Production dependencies are installed for win32-x64 with lifecycle scripts disabled. NSIS generates a current-user setup executable named Lumado-Windows-x64-VERSION-Preview.exe under dist, along with a separate SHA-256 checksum. The verification command unpacks the NSIS payload into a temporary directory, compares every staged file, checks the architecture of app binaries and checks the packaged source against the checkout. NSIS itself uses a Windows installer stub.

The version lives only in package.json and package-lock.json. Change it with `npm version 1.0.1-win.7 --no-git-tag-version`. The app, installer, file properties and update check all read it from there.

The default preview build is unsigned. The separate [Microsoft Artifact Signing procedure](SIGNING.md) uses package:signed and verify:signed on a protected Windows x64 host. The Apple Developer ID cannot sign a Windows release. Before any public release, validate the actual installed app and uninstaller, sign the Windows binaries and installer with the publisher's Windows signing identity, timestamp, and regenerate the checksum from the signed output.

## Third-party components

The desktop code uses [GPLv3](../COPYING.GPLv3). The release must carry all required notices and the corresponding source for distributed components. The installer includes the Electron/Chromium notices and the FFmpeg license. FFmpeg is the pinned GPL win64 build in scripts/package.cjs. Retain its exact sources, dependencies, configuration and build scripts before distributing it. The npm lockfile pins application and build dependencies including Koffi, Tesseract and its language data, Lucide and the AWS SDK.
