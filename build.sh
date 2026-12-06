#!/bin/bash
# Builds "Jarvis.app" into ./build (needs the Xcode command line tools: xcode-select --install).
#
#   ./build.sh                      normal build
#   STABLE_SIGNATURE=1 ./build.sh   keep macOS permissions across rebuilds (see below)
set -euo pipefail
cd "$(dirname "$0")"

APP="${APP:-build/Jarvis.app}"
ID="local.jarvis.assistant"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

swiftc -O -swift-version 5 \
    -target "$(uname -m)-apple-macos14.0" \
    -o "$APP/Contents/MacOS/Jarvis" \
    Sources/*.swift

# The app is signed ad hoc (no developer account needed). macOS ties the screen recording and
# accessibility permissions to the exact build, so every rebuild asks for them again.
# With STABLE_SIGNATURE=1 the signature names the app by its identifier instead, and the
# permissions survive rebuilds. The price: any program on this Mac that signs itself with the
# same identifier would get those permissions too. Handy while developing; never for a build you hand out.
# --options runtime (hardened runtime) stops other programs from injecting code into Jarvis
# (e.g. via DYLD_INSERT_LIBRARIES) to borrow its screen recording and accessibility permissions.
if [ "${STABLE_SIGNATURE:-0}" = "1" ]; then
    codesign --force --sign - --options runtime --identifier "$ID" \
        -r="designated => identifier \"$ID\"" "$APP" >/dev/null 2>&1
else
    codesign --force --sign - --options runtime --identifier "$ID" "$APP" >/dev/null 2>&1
fi
echo "Fertig: $(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
