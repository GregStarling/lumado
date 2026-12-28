#!/bin/bash
# A logged-in Mac is needed for AppKit. Only the synthetic picker and panel
# appear briefly. The test never asks for permission or samples a real display.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp Package.swift "$tmp/"
ditto Sources "$tmp/Sources"
mkdir -p "$tmp/Tests/LumadoTests"
cp scripts/scroll-test/Catalog.swift "$tmp/Sources/Lumado/"
cp scripts/scroll-test/RouteTests.swift "$tmp/Tests/LumadoTests/"
swift test --package-path "$tmp" -j 4 --filter RouteTests
