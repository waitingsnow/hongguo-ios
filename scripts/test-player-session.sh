#!/bin/bash
set -euo pipefail
if [[ $# -gt 1 ]]; then
    echo "Usage: bash scripts/test-player-session.sh [BOOTED_SIMULATOR_UDID]" >&2
    exit 2
fi
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/hongguo-player-session.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library \
    Sources/Core/Models.swift Sources/UI/SleepTimer.swift Tests/PlayerSessionSelfTest.swift \
    -o "$test_dir/player-session"
"$test_dir/player-session"
if [[ $# == 1 ]]; then
    bash scripts/test-playback-continuity.sh "$1"
fi
