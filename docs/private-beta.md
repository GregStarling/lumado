# Private Mac beta archive

For the current Mac release, see the [download and installation instructions](../README.md). This page records the earlier private testing process.

## What to give a tester

The final private candidate was Glint-1.0-RC5-build13.dmg for macOS 15 or later. Keep it local until both Apple tickets are verified and the owner approves distribution. The image contains the signed universal app, an Applications shortcut and a Beta Guide folder. Keep the entire image together. The app’s source, FFmpeg and x264 source, pkgconf, notices and rebuild instructions are included. The guide’s Start Here.html works offline. Answers stay on the page until the tester deliberately copies them to a reply. It sends no analytics or reports.

Quit any other Glint first. Drag Glint to Applications and open it there. Use **Set up screen access** if prompted. Mic and camera are optional. No account is required. Use Copy or Save for the local trial. Creating web links requires a configured destination. For this build, deliver upgrades manually, with Glint closed, using a newer signed app from the same team. If Gatekeeper blocks installation, record the message and stop.

## RC5 build 13 · private testing

The redesigned Mac editor names both versions in Compare. **Copy both** (⌘C), **Save both** and **Share both** include the earlier version. Review it for sensitive details before sending. To leave it out, choose **Copy v2 only**, or return to Edit to save or share the reviewed revision. Spotlight dims the background. Use Redact to hide details. Object storage produces direct public file links without passwords or expiration.

## RC5 build 12 · private testing

Drag a PNG onto the Glint Dock icon or choose **Open With → Glint** in Finder, even when Glint is closed. Glint saves a local copy. With the smaller menu bar target, release when the viewfinder highlights. Very quick automated drags can miss it.

## RC5 build 11 · private testing

On a laptop with a camera cutout, Glint suggests a position on the right for its viewfinder and respects saved positions. In Quick Capture, use **More (…) → Find Glint in Menu Bar**. When available, the menu panel opens just beneath the icon. Drop a small test PNG on the viewfinder and look for the editor to open with one new capture. If there is no room in the menu bar, use the drop area inside Quick Capture.

## RC5 build 10 · private testing

Build 10 includes the build 9 Scroll pointer filter and waits for a fresh screen read when you choose Finish. If capture is interrupted, you can keep the last match or cancel. In Compare, VoiceOver now announces the action that returns to editing. See the [verification record](verification.md) for the native test, controlled click-ring replay and remaining device checks.

## RC5 build 8 · scrolling correction

Build 7 stopped at 1,967 px on the live Chrome test. Build 8 permits up to two compact areas of change in the verified overlap, checks the other pixels at full resolution and chooses a seam outside those areas. A pointer drawn over the page may still be visible. Keep the selection unobstructed while scrolling. Glint captures the display area, including other apps that cover it. For a marked loss of overlap, return to the last match and take a smaller step.

The [verification record](verification.md) separates the successful native Chrome scrolling and redaction test from window replay. The two marks in the build 8 file prompted the build 9 correction. The original finding is closed for the tested workflow. Retain the previous installer for rollback.

## RC5 build 7 record

Apple accepted the signed universal app and the disk image separately on December 27, 2026. Both tickets were stapled and validated. The executable is 1.0.0-rc.5, build 7. The tested archive comes from `8a4b586e6f2928fe69946237b70b84016b99cc2d`. The bundled source and guide use `93961133269df3570a8ee037355e433998ffe648`, which changes documentation and disk image packaging only.

| File | SHA-256 |
| --- | --- |
| Original locally signed Glint.zip | `338ed18b8d58fb66b999b538e7e4a4ba38c03ad77f165fd353f904e231403c28` |
| Developer ID app ZIP submitted to Apple | `bf9de4809656671087080a57cbc89e038dd4e7b4aae62443e96bd6af1e77d147` |
| Final stapled Glint-1.0-RC5.dmg | `4bc9ad2709eaf8f9bdd4b19743c0af6fcdb70e4aa442fd66a81f6f15148b11b6` |

The final image passed Gatekeeper and disk verification. All 102 files and links in the app copied from the mounted image matched the signed bundle. That copy passed distribution checks after ejecting the image. The installed copy also matched, rendered all 18 sample views and launched Quick Capture with Scroll. The RC4 upgrade retained the library, preferences and Dock pin. Check screen access after upgrading. The setup guide is available from Quick Capture if macOS needs approval.

Open **Beta Guide → scroll-check.html** or use the link in **Start Here.html**. Capture only the page content with **Scroll**, advancing about half a window at a time. Check for one copy of each section and each row from 101 through 106. Review the fictional email and phone number in section 04 before copying a flattened image. Check any redactions visually.

## RC4 record

The executable comes from the universal RC4 archive built at `71d00497a16468edfb236b9bcbb74a1c35240e5a`. It retains version 1.0.0-rc.4 and build 6. RC5 supersedes this build. No public release, hosted feedback collection or update feed was created.

| File | SHA-256 |
| --- | --- |
| Original locally signed Glint.zip | `fe41cbc0a38a2eced97b4c2dccae3eced7ee259aa1d7f8b6f2323faf5a0f1abb` |
| Final stapled Glint-1.0-RC4.dmg | `a9418eb41bd1e9a3919cbd01616f6de7170b3ad6624d93fdd71756f61a807301` |

Both the application and final disk image have valid Apple tickets. A mounted copy installed into a disposable Applications directory retained all 102 app files and links after ejecting the image. It passed Gatekeeper and syspolicy_check and rendered 11 offscreen app states. The actual installation then used that same copy. This is local evidence. A new recipient downloading to a separate Mac is the next real install test.

## Release workflow

Use the same source tree and immutable inputs for the app and its included source. The scripts expect a clean build from the given commit. Verify the archive digest from the build record independently. Resolve and review any differences. Before a new beta, update the version and guide together, create a new staging path and use an authorized Developer ID identity and notarytool profile. The following commands include real submissions to Apple. They do not upload to a host or contact testers.

```sh
./scripts/build-app.sh
./scripts/check.sh
python3 scripts/check-updater.py --install
node scripts/beta/check-guide.cjs
python3 -m venv .build/dmg-tools
.build/dmg-tools/bin/python -m pip install dmgbuild==1.6.7 ds_store==1.3.4 mac_alias==2.2.4
export PATH="$PWD/.build/dmg-tools/bin:$PATH"
export CODESIGN_ID='<Developer ID Application certificate SHA-1>'
export GLINT_ZIP_SHA256='<reviewed Glint.zip digest>'
export NOTARY_PROFILE='<approved Keychain profile name>'
build_commit=$(git rev-parse HEAD)
stage="$PWD/.build/beta-$(date +%Y%m%d-%H%M%S)"
./scripts/beta/sign.sh "$stage"
./scripts/beta/notarize.sh "$stage" app
./scripts/beta/image.sh "$stage" "$build_commit"
./scripts/beta/notarize.sh "$stage" dmg
```

Run the steps separately and stop on errors. A pending receipt is keyed by the submitted file digest. Resume the corresponding notarize step with the original folder and file. For an invalid submission review the Apple log, correct the inputs and work in a fresh stage. The signed runtime contains Sparkle. Its separate developer download contains tools that are unsuitable for shipping inside the notarized image. The exact release and hash are pinned in the included source.

## Before handing over

```sh
xcrun stapler validate "$stage/Glint.dmg"
codesign --verify --strict "$stage/Glint.dmg"
spctl --assess --type open --context context:primary-signature -vv "$stage/Glint.dmg"
hdiutil verify "$stage/Glint.dmg"
testroot=$(mktemp -d)
mkdir "$testroot/volume" "$testroot/renders"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$testroot/volume" "$stage/Glint.dmg"
test "$(readlink "$testroot/volume/Applications")" = /Applications
node scripts/beta/check-guide.cjs "$testroot/volume/Beta Guide/Start Here.html"
cmp docs/scroll-check.html "$testroot/volume/Beta Guide/scroll-check.html"
(cd "$testroot/volume/Beta Guide/Source and licenses" && shasum -a 256 -c SHA256SUMS)
ditto "$testroot/volume/Glint.app" "$testroot/Glint.app"
hdiutil detach "$testroot/volume"
codesign --verify --deep --strict --all-architectures "$testroot/Glint.app"
xcrun stapler validate "$testroot/Glint.app"
spctl --assess --type exec -vv "$testroot/Glint.app"
syspolicy_check distribution "$testroot/Glint.app"
"$testroot/Glint.app/Contents/MacOS/Glint" --render-fixtures "$testroot/renders"
shasum -a 256 "$stage/Glint.dmg"
```

Verify the copied artifact after delivery. See [Apple’s distribution checks](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [notarization workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
