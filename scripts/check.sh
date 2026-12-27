#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
flags=()
if [[ -n "${GLINT_TEST_PUBLIC_S3:-}" || -n "${GLINT_TEST_SERVER_PORT:-}" ]]; then
  : "${GLINT_TEST_PUBLIC_S3:?Both loopback fixtures are required}"
  : "${GLINT_TEST_SERVER_PORT:?Both loopback fixtures are required}"
  : "${GLINT_TEST_FIXTURE_TOKEN:?Set a synthetic local server token}"
  flags=(-Xswiftc -DGLINT_LOOPBACK)
fi
if [[ "${GLINT_TEST_MAC:-}" == "1" ]]; then
  flags+=(-Xswiftc -DGLINT_MAC_INTEGRATION -Xswiftc -DGLINT_LIVE_WINDOW)
fi
swift test -j "${GLINT_JOBS:-4}" ${flags[@]+"${flags[@]}"}
cd server
npm test
unset GLINT_TEST_S3
npm run browser
