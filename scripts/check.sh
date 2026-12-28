#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cmp COPYING.AGPLv3 server/COPYING.AGPLv3
if [[ -n "${LUMADO_TEST_IMAGE:-}" ]]; then
  docker run --rm --pull=never --network none --entrypoint cat "$LUMADO_TEST_IMAGE" \
    /srv/lumado/COPYING.AGPLv3 | cmp - COPYING.AGPLv3
fi
flags=()
if [[ -n "${LUMADO_TEST_PUBLIC_S3:-}" || -n "${LUMADO_TEST_SERVER_PORT:-}" ]]; then
  : "${LUMADO_TEST_PUBLIC_S3:?Both loopback fixtures are required}"
  : "${LUMADO_TEST_SERVER_PORT:?Both loopback fixtures are required}"
  : "${LUMADO_TEST_FIXTURE_TOKEN:?Set a synthetic local server token}"
  flags=(-Xswiftc -DLUMADO_LOOPBACK)
fi
if [[ "${LUMADO_TEST_MAC:-}" == "1" ]]; then
  flags+=(-Xswiftc -DLUMADO_MAC_INTEGRATION -Xswiftc -DLUMADO_LIVE_WINDOW)
fi
swift test -j "${LUMADO_JOBS:-4}" ${flags[@]+"${flags[@]}"}
cd server
npm test
unset LUMADO_TEST_S3
npm run browser
