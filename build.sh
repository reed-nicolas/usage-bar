#!/bin/sh
set -eu
cd "$(dirname "$0")"
unset SDKROOT
app="Usage Bar.app"
mkdir -p "$app/Contents/MacOS"
xcrun --sdk macosx swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" Sources/*.swift -o "$app/Contents/MacOS/UsageBar"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "Built $PWD/$app"
