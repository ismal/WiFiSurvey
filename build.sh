#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="WiFi Survey.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" -module-cache-path "${TMPDIR:-/tmp}/wifi-survey-cache" Survey.swift Channels.swift -o "$app/Contents/MacOS/Survey"
codesign --force --sign - "$app"
codesign --verify "$app"
"$app/Contents/MacOS/Survey" --self-test
