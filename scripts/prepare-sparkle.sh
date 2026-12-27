#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
zip=.build/sparkle.zip
sha=a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628
if [[ ! -f "$zip" ]] || ! echo "$sha  $zip" | shasum -a 256 -c --status; then
  curl -fLsS --retry 3 https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-for-Swift-Package-Manager.zip -o "$zip"
fi
echo "$sha  $zip" | shasum -a 256 -c
ditto -x -k "$zip" .build/vendor
