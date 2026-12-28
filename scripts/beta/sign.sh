#!/bin/bash
# Sign the exact local candidate in a new directory. Never re-sign the installed copy.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${CODESIGN_ID:?Use the SHA-1 identifier of a valid Developer ID Application certificate}"
: "${LUMADO_ZIP_SHA256:?Set the independently checked local Lumado.zip digest}"
target=${1:?Pass a new staging directory}
[[ "$CODESIGN_ID" =~ ^[A-Fa-f0-9]{40}$ && "$LUMADO_ZIP_SHA256" =~ ^[a-f0-9]{64}$ ]] || exit 2
[[ $(shasum -a 256 .build/Lumado.zip | awk '{print $1}') == "$LUMADO_ZIP_SHA256" ]] || { echo 'Wrong Lumado archive' >&2; exit 1; }
mkdir "$target"
ditto -x -k .build/Lumado.zip "$target"
app="$target/Lumado.app"
codesign --verify --strict --deep "$app"
root="$app/Contents"
[[ $(plutil -extract CFBundleIdentifier raw "$root/Info.plist") == app.lumado.desktop ]] || exit 2
cmp Resources/Info.plist "$root/Info.plist" # Friends use manual upgrades, with no live feed.
cmp COPYING.GPLv3 "$root/Resources/COPYING.GPLv3"
cmp .build/vendor/LICENSE "$root/Resources/Sparkle-LICENSE"
framework="$root/Frameworks/Sparkle.framework"
v="$framework/Versions/B"
./scripts/check-architecture.sh "$app"
sign() {
  codesign --force --options runtime --timestamp --sign "$CODESIGN_ID" "$@"
}
# SwiftPM packages the unsandboxed Sparkle helper tools with ad hoc signatures.
for file in "$v"/XPCServices/{Downloader,Installer}.xpc "$v/Autoupdate" "$v/Updater.app" "$framework" "$root/Helpers/ffmpeg"; do
  sign "$file"
done
sign --entitlements Resources/Lumado.entitlements "$app"
codesign --verify --deep --strict --all-architectures -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
ditto -c -k --keepParent "$app" "$target/Lumado.zip"
echo "Signed $target/Lumado.zip. Verify Apple acceptance separately."
