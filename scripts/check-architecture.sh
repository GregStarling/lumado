#!/bin/bash
# Enforce the support policy on the packaged app, including embedded tools and XPC services.
set -euo pipefail
root="${1:?Pass the path to the packaged .app}/Contents"
for file in "$root/MacOS/Lumado" "$root/Helpers/ffmpeg" "$root/Frameworks/Sparkle.framework/Sparkle"; do
  [[ -f "$file" && -x "$file" ]] || { echo "Missing executable: $file" >&2; exit 1; }
  [[ $(lipo "$file" -archs) == arm64 ]] || { echo "Expected arm64 only in $file" >&2; exit 1; }
done
count=0
while IFS= read -r -d '' file; do
  kind=$(file -b "$file")
  [[ "$kind" == Mach-O* ]] || continue
  archs=$(lipo "$file" -archs)
  [[ "$archs" == arm64 ]] || { echo "Expected arm64 only, found $archs in $file" >&2; exit 1; }
  count=$((count + 1))
done < <(find "$root" -type f -print0)
[[ $count -ge 3 ]] || { echo "Incomplete app bundle" >&2; exit 1; }
echo "Verified $count Apple silicon binaries"
