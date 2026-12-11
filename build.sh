#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/LocalFind.app
mkdir -p "$app/Contents/MacOS" build/modules
cp Info.plist "$app/Contents/Info.plist"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos14.0 \
    -module-cache-path build/modules Sources/*.swift -o "$app/Contents/MacOS/LocalFind"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
