#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/env.sh
swift test ${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"} "$@"
