#!/bin/bash
set -euo pipefail
[[ $(uname -m) == arm64 ]] || { echo "Build on Apple silicon in a native terminal." >&2; exit 1; }
cd "$(dirname "$0")/.."
if [[ -n "${LUMADO_UPDATE_FEED:-}" || -n "${LUMADO_UPDATE_PUBLIC_KEY:-}" ]]; then
  : "${LUMADO_UPDATE_FEED:?Configure both the feed and public key}"
  : "${LUMADO_UPDATE_PUBLIC_KEY:?Configure both the feed and public key}"
  [[ "$LUMADO_UPDATE_FEED" == https://?* ]] || { echo "Expected an HTTPS update feed" >&2; exit 1; }
  [[ $(printf %s "$LUMADO_UPDATE_PUBLIC_KEY" | base64 -D | wc -c) -eq 32 ]] ||
    { echo "Expected a base64 Ed25519 public key" >&2; exit 1; }
fi
./scripts/prepare-sparkle.sh
if [[ ! -x .build/record-tools/ffmpeg ]] || [[ $(lipo .build/record-tools/ffmpeg -archs) != arm64 ]]; then
  ./scripts/build-ffmpeg.sh
fi
flags=(-c release -j "${LUMADO_JOBS:-4}" -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
swift build "${flags[@]}"
bin=$(swift build "${flags[@]}" --show-bin-path)
dir=$(mktemp -d "$PWD/.build/pack.XXXXXX")
app="$dir/Lumado.app"
root="$app/Contents"
mkdir -p "$root/"{MacOS,Frameworks,Helpers,Resources} "$dir/Lumado.iconset"
cp server/public/mark.svg "$root/Resources/Lumado.svg"
cp Resources/Photographer.png "$root/Resources/"
cp Resources/Info.plist "$root/"
cp "$bin/Lumado" "$root/MacOS/"
cp .build/record-tools/ffmpeg "$root/Helpers/"
cp COPYING.GPLv3 "$root/Resources/"
cp .build/vendor/LICENSE "$root/Resources/Sparkle-LICENSE"
# Thin the staged copy only. The pinned upstream download stays untouched.
ditto --arch arm64 "$bin/Sparkle.framework" "$root/Frameworks/Sparkle.framework"
./scripts/check-architecture.sh "$app"
swift scripts/Icon.swift "$dir/Lumado.iconset"
iconutil -c icns "$dir/Lumado.iconset" -o "$root/Resources/Lumado.icns"
if [[ -n "${LUMADO_UPDATE_FEED:-}" && -n "${LUMADO_UPDATE_PUBLIC_KEY:-}" ]]; then
  plutil -insert SUFeedURL -string "$LUMADO_UPDATE_FEED" "$root/Info.plist"
  plutil -insert SUPublicEDKey -string "$LUMADO_UPDATE_PUBLIC_KEY" "$root/Info.plist"
fi
codesign --force --sign - "$root/Helpers/ffmpeg"
codesign --force --sign - --entitlements Resources/Lumado.entitlements "$app"
codesign --verify --strict --deep "$app"
mkdir -p "$dir/test"
"$root/MacOS/Lumado" --render-fixtures "$dir/test"
test -s "$dir/test/Editor.png"
if [[ -d .build/Lumado.app ]]; then mv .build/Lumado.app "$dir/Previous.app"; fi
mv "$app" .build/Lumado.app
ditto -c -k --keepParent .build/Lumado.app "$dir/Lumado.zip"
mv "$dir/Lumado.zip" .build/Lumado.zip
echo "$PWD/.build/Lumado.app"
