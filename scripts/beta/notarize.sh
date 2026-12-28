#!/bin/bash
# Submit one verified Developer ID artifact. Resume a pending submission using its receipt.
set -euo pipefail
: "${NOTARY_PROFILE:?Set the name of an approved notarytool Keychain profile}"
cd "${1:?Pass the beta staging directory}"
case "${2:-}" in
  app)
    file=Lumado.zip
    target=Lumado.app
    ;;
  dmg)
    file=Lumado.dmg
    target=Lumado.dmg
    ;;
  *) echo 'Choose app or dmg.' >&2; exit 2 ;;
esac
test -f "$file"
codesign --verify --strict --deep -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$target"
if xcrun stapler validate "$target" >/dev/null 2>&1; then
  echo "Ticket already attached to $target"
  exit 0
fi
# Only submit the companion ZIP with the same signed bundle contents.
if [[ "$2" == app ]]; then
  check=$(mktemp -d)
  trap 'rm -rf "$check"' EXIT
  ditto -x -k "$file" "$check"
  python3 - "$check" <<'PY'
from pathlib import Path
import os, sys, hashlib
def entries(root):
    return {f.relative_to(root):os.readlink(f) if f.is_symlink() else hashlib.sha256(f.read_bytes()).digest()
            for f in root.rglob('*') if f.is_symlink() or f.is_file()}
expected = Path('Lumado.app')
tmp = Path(sys.argv[1])
if list(tmp.iterdir()) != [tmp / expected] or entries(tmp / expected) != entries(expected):
    sys.exit("Signed zip and candidate do not match")
PY
fi
digest=$(shasum -a 256 "$file" | awk '{print $1}')
receipt="receipt-$digest.json"
if [[ ! -s "$receipt" ]]; then
  echo "Submitting $file to Apple"
  xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --output-format json > "$receipt.tmp"
  mv "$receipt.tmp" "$receipt"
fi
id=$(plutil -extract id raw "$receipt")
echo "Waiting for $file submission $id"
xcrun notarytool wait "$id" --keychain-profile "$NOTARY_PROFILE" --timeout 15m --output-format json > "result-$digest.json"
status=$(plutil -extract status raw "result-$digest.json")
echo "$file status $status"
if [[ "$status" != Accepted ]]; then
  xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" "details-$digest.json"
  exit 1
fi
xcrun stapler staple "$target"
xcrun stapler validate "$target"
codesign --verify --deep --strict "$target"
