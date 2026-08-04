#!/bin/sh
# with-registry.sh <command...> — run one command against a freshly started,
# hermetic local mock of the GI registry (the functional suite's
# registry_server.py, serving this sample's registry-fixtures/), then shut
# the mock down. Nothing leaves 127.0.0.1; no auth, no live registry.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
fixtures="$here/registry-fixtures"
portfile="$fixtures/.port"

rm -f "$portfile"
python3 "$repo/tests/functional/mock/registry_server.py" \
  --port-file "$portfile" --fixtures "$fixtures" >"$fixtures/.server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT

i=0
while [ ! -s "$portfile" ]; do
  i=$((i + 1))
  if [ "$i" -gt 100 ]; then
    echo "mock registry did not start; see $fixtures/.server.log" >&2
    exit 1
  fi
  if ! kill -0 "$server" 2>/dev/null; then
    echo "mock registry exited early; see $fixtures/.server.log" >&2
    exit 1
  fi
  sleep 0.1
done

FGLPKG_REGISTRY="http://127.0.0.1:$(cat "$portfile")" \
FGLPKG_TOKEN=mock-token \
FGLPKG_SIGNING=off \
  "$@"
