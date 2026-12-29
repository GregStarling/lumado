#!/bin/bash
# Render the six example screens with the exact Swift views for the website's Mac version.
set -euo pipefail
cd "$(dirname "$0")/../.."
tag="v$(node --input-type=module -e "import { siteMeta } from './site/data.mjs'; console.log(siteMeta.version)")"
export SAMPLE_ROOT
SAMPLE_ROOT=$(mktemp -d)
trap 'rm -rf "$SAMPLE_ROOT"' EXIT
mkdir -p "$SAMPLE_ROOT"/{inputs,export,Tests/LumadoTests}
git archive "$tag" -- Package.swift Resources Sources | tar -x -C "$SAMPLE_ROOT"
cp site/screenshots/Samples.swift "$SAMPLE_ROOT/Tests/LumadoTests/"
node site/screenshots/samples.mjs
swift test --package-path "$SAMPLE_ROOT" --jobs 4 --filter Samples.testWebsiteExamples
for name in trail booking fixed compare comparison meet chart receipt; do
  cwebp -metadata icc -quiet -q 88 -m 6 "$SAMPLE_ROOT/export/$name.png" -o "site/assets/$name.webp"
done
