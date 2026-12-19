#!/bin/bash
# Start a booted iPhone simulator with the Ren build being tested installed.
set -euo pipefail
cd "$(dirname "$0")"
device=${1:-$(xcrun simctl list devices booted | awk -F '[()]' '/iPhone.*Booted/ {print $2; exit}')}
: "${device:?Boot an iPhone simulator first}"
xcrun simctl get_app_container "$device" local.liquid-glass.browser.ios app >/dev/null
work=$(mktemp -d "${TMPDIR:-/tmp}/ren-viewport.XXXXXXXX")
cp project.yml ViewportTests.swift "$work/"
python3 -m http.server 18746 --bind 127.0.0.1 --directory Fixtures &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
cd "$work"
xcodegen generate
kill -0 "$server"
xcodebuild test -scheme ViewportTests -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO -derivedDataPath "$work/build" -resultBundlePath "$work/result.xcresult"
