#!/bin/bash
# Render into an isolated library. Only the final images and their manifest enter the site.
set -euo pipefail
cd "$(dirname "$0")/../.."
app=${1:-/Applications/Lumado.app}
version=$(node --input-type=module -e "import { siteMeta } from './site/data.mjs'; console.log(siteMeta.version)")
tag="v$version"
export SAMPLE_ROOT
SAMPLE_ROOT=$(mktemp -d)
trap 'rm -rf "$SAMPLE_ROOT"' EXIT
mkdir -p "$SAMPLE_ROOT"/{inputs,export,fixtures,Tests/LumadoTests}
git archive "$tag" -- Package.swift Resources Sources | tar -x -C "$SAMPLE_ROOT"
read_plist() { /usr/bin/plutil -extract "$2" raw -o - "$1/Info.plist"; }
build=$(read_plist "$SAMPLE_ROOT/Resources" CFBundleVersion)
if [[ $(read_plist "$app/Contents" CFBundleShortVersionString) != "$version" ||
      $(read_plist "$app/Contents" CFBundleVersion) != "$build" ]]; then
  echo "Expected Lumado $version (build $build) at $app." >&2
  exit 1
fi
/usr/bin/codesign --verify --strict "$app"
"$app/Contents/MacOS/Lumado" --render-fixtures "$SAMPLE_ROOT/fixtures"
cp site/screenshots/Samples.swift "$SAMPLE_ROOT/Tests/LumadoTests/"
node site/screenshots/samples.mjs
swift test --package-path "$SAMPLE_ROOT" --jobs 4 --filter Samples.testWebsiteExamples
node site/screenshots/encode.mjs "$build" "$(git rev-parse "$tag^{commit}")"
# Rebuild the link image from this release's editor and publish it to the local output.
node site/build.mjs
node site/screenshots/social.mjs
node site/build.mjs
