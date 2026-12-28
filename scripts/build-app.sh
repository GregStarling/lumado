#!/bin/bash
set -euo pipefail
[[ $(uname -m) == arm64 ]] || { echo "Build on Apple silicon in a native terminal." >&2; exit 1; }
cd "$(dirname "$0")/.."
if [[ -n "${GLINT_UPDATE_FEED:-}" || -n "${GLINT_UPDATE_PUBLIC_KEY:-}" ]]; then
  : "${GLINT_UPDATE_FEED:?Configure both the feed and public key}"
  : "${GLINT_UPDATE_PUBLIC_KEY:?Configure both the feed and public key}"
  [[ "$GLINT_UPDATE_FEED" == https://?* ]] || { echo "Expected an HTTPS update feed" >&2; exit 1; }
  [[ $(printf %s "$GLINT_UPDATE_PUBLIC_KEY" | base64 -D | wc -c) -eq 32 ]] ||
    { echo "Expected a base64 Ed25519 public key" >&2; exit 1; }
fi
./scripts/prepare-sparkle.sh
if [[ ! -x .build/record-tools/ffmpeg ]] || [[ $(lipo .build/record-tools/ffmpeg -archs) != arm64 ]]; then
  ./scripts/build-ffmpeg.sh
fi
flags=(-c release -j "${GLINT_JOBS:-4}" -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
swift build "${flags[@]}"
bin=$(swift build "${flags[@]}" --show-bin-path)
dir=$(mktemp -d "$PWD/.build/pack.XXXXXX")
app="$dir/Glint.app"
root="$app/Contents"
mkdir -p "$root/"{MacOS,Frameworks,Helpers,Resources} "$dir/Glint.iconset"
cp Resources/Info.plist "$root/"
cp "$bin/Glint" "$root/MacOS/"
cp .build/record-tools/ffmpeg "$root/Helpers/"
cp COPYING.GPLv3 "$root/Resources/"
cp .build/vendor/LICENSE "$root/Resources/Sparkle-LICENSE"
# Thin the staged copy only. The pinned upstream download stays untouched.
ditto --arch arm64 "$bin/Sparkle.framework" "$root/Frameworks/Sparkle.framework"
./scripts/check-architecture.sh "$app"
swift scripts/Icon.swift "$dir/Glint.iconset"
iconutil -c icns "$dir/Glint.iconset" -o "$root/Resources/Glint.icns"
if [[ -n "${GLINT_UPDATE_FEED:-}" && -n "${GLINT_UPDATE_PUBLIC_KEY:-}" ]]; then
  plutil -insert SUFeedURL -string "$GLINT_UPDATE_FEED" "$root/Info.plist"
  plutil -insert SUPublicEDKey -string "$GLINT_UPDATE_PUBLIC_KEY" "$root/Info.plist"
fi
codesign --force --sign - "$root/Helpers/ffmpeg"
codesign --force --sign - --entitlements Resources/Glint.entitlements "$app"
codesign --verify --strict --deep "$app"
mkdir -p "$dir/test"
"$root/MacOS/Glint" --render-fixtures "$dir/test"
test -s "$dir/test/Editor.png"
if [[ -d .build/Glint.app ]]; then mv .build/Glint.app "$dir/Previous.app"; fi
mv "$app" .build/Glint.app
ditto -c -k --keepParent .build/Glint.app "$dir/Glint.zip"
mv "$dir/Glint.zip" .build/Glint.zip
echo "$PWD/.build/Glint.app"
