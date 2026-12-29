#!/bin/bash
# Stage only the signed application and the source corresponding to its build.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${CODESIGN_ID:?Set the Developer ID certificate hash}"
[[ "$CODESIGN_ID" =~ ^[a-fA-F0-9]{40}$ ]] || exit 2
root=${1:?Pass an absolute staging directory containing the signed Lumado.app}
commit=${2:?Pass the Git commit used to build the app}
[[ "$root" == /* && "$commit" =~ ^[a-f0-9]{40}$ && ! -e "$root/Lumado.dmg" ]] || {
  echo "Expected an absolute directory, a full source commit and no existing disk image" >&2
  exit 2
}
app="$root/Lumado.app"
./scripts/check-architecture.sh "$app"
codesign --verify --deep --strict --all-architectures -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
git show "$commit:Resources/Info.plist" | cmp - "$app/Contents/Info.plist"
git diff --exit-code "$commit" -- Sources Resources Package.swift server/public/mark.svg scripts/{build-app.sh,build-ffmpeg.sh,check-architecture.sh,Icon.swift,prepare-sparkle.sh}
stage=$(mktemp -d "$root/assembly.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Lumado.app"
guide="$stage/Lumado Guide"
mkdir "$guide"
sources="$guide/Source and licenses"
mkdir "$sources" "$sources/inputs"
git archive --format=zip --prefix=lumado/ -o "$sources/Lumado-source.zip" "$commit"
cp docs/beta.html "$guide/Start Here.html"
cp docs/bird.png "$guide/bird.png"
cp docs/mac-check.html "$guide/Optional Mac checks.html"
cp docs/scroll-check.html "$guide/scroll-check.html"
cp COPYING.GPLv3 COPYING.AGPLv3 "$sources/"
cp "$app/Contents/Resources/Sparkle-LICENSE" "$sources/"
# Sparkle's development ZIP contains build tools. The source tree already
# pins and downloads that package. Ship only the signed runtime framework.
git show "$commit:scripts/build-ffmpeg.sh" > "$stage/pins"
for src in .build/record-tools/{ffmpeg-8.1.4.tar.xz,x264.tar.gz,pkgconf-2.4.3.tar.xz}; do
  hash=$(shasum -a 256 "$src" | cut -d' ' -f1)
  expected=$(awk -v name="${src##*/}" '$1 == "fetch" && $2 == name {print $NF}' "$stage/pins")
  [[ "$hash" == "$expected" ]] || { echo "Unrecognized input $src" >&2; exit 1; }
  cp "$src" "$sources/inputs/"
done
cp scripts/beta/Rebuild.txt "$sources/"
(cd "$sources"; shasum -a 256 Lumado-source.zip COPYING.* Sparkle-LICENSE Rebuild.txt inputs/* > SHA256SUMS)
swift scripts/beta/Layout.swift "$stage"
dmgbuild -s scripts/beta/layout.py -D "root=$stage" Lumado "$stage/Lumado.dmg"
codesign --force --timestamp --sign "$CODESIGN_ID" --identifier app.lumado.desktop.image "$stage/Lumado.dmg"
codesign --verify --strict "$stage/Lumado.dmg"
mv -n "$stage/Lumado.dmg" "$root/Lumado.dmg"
test ! -e "$stage/Lumado.dmg"
echo 'Disk image signed. Check notarization and Gatekeeper before sharing.'
