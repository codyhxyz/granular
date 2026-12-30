#!/bin/sh
# Build release and install it as /Applications/granular.app.
# The shaders are embedded in the binary, so the bundle is binary + plist + icon.
set -eu
cd "$(dirname "$0")/../.."
APP=/Applications/granular.app

swift build -c release
BIN=$(swift build -c release --show-bin-path)/granular

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/granular"
cp Tools/app/Info.plist "$APP/Contents/Info.plist"
cp Tools/app/granular.icns "$APP/Contents/Resources/granular.icns"
codesign --force --sign - "$APP"

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
mdimport "$APP"
echo "installed $APP"
