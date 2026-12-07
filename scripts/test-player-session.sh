#!/bin/bash
# Offline player-session checks. They run the real PlayerSession, AVQueuePlayer and PlaybackLookahead on generated
# local movies inside a booted simulator, so this entry only forwards to the continuity runner.
set -euo pipefail
if [[ $# != 1 ]]; then
    echo "Usage: bash scripts/test-player-session.sh BOOTED_SIMULATOR_UDID" >&2
    exit 2
fi
exec bash "$(dirname "$0")/test-playback-continuity.sh" "$1"
