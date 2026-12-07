#!/bin/bash
set -euo pipefail
if [[ $# != 1 ]]; then
    echo "Usage: bash scripts/test-danmaku-frames.sh BOOTED_SIMULATOR_UDID" >&2
    exit 2
fi
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/hongguo-danmaku-frames.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
derived="$scratch/DerivedData"
products="$derived/Build/Products/Debug-iphonesimulator"
xcodebuild -project Hongguo.xcodeproj -scheme Hongguo -configuration Debug \
    -destination "platform=iOS Simulator,id=$1" -derivedDataPath "$derived" \
    -clonedSourcePackagesDirPath "$PWD/build/DerivedData/SourcePackages" \
    -skipPackageUpdates build -quiet
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator swiftc -parse-as-library -target "$(uname -m)-apple-ios17.0-simulator" \
    -sdk "$sdk" -I "$products" -F "$products/PackageFrameworks" \
    -Xlinker -rpath -Xlinker "$products/Hongguo.app" "$products/Hongguo.app/Hongguo.debug.dylib" \
    Tests/DanmakuFrameChecks.swift -o "$scratch/danmaku-frames"
xcrun simctl spawn "$1" "$scratch/danmaku-frames"
