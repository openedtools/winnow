#!/bin/bash
# Builds Winnow.app into ./build/
#   ./scripts/build-app.sh            release build for this Mac
#   ./scripts/build-app.sh debug      debug build
#   ./scripts/build-app.sh universal  release build for Apple Silicon + Intel
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-release}"
ARCHS=()
CONFIG="release"
case "$MODE" in
    debug) CONFIG="debug" ;;
    universal) ARCHS=(--arch arm64 --arch x86_64) ;;
    release) ;;
    *) echo "usage: $0 [release|debug|universal]"; exit 1 ;;
esac

swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/Winnow"

APP="build/Winnow.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Winnow"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Releases stamp the version from the git tag: WINNOW_VERSION=1.2.3 ./scripts/build-app.sh
if [ -n "${WINNOW_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $WINNOW_VERSION" \
                            -c "Set :CFBundleVersion $WINNOW_VERSION" "$APP/Contents/Info.plist"
fi
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# WINNOW_SIGN_IDENTITY names a Developer ID certificate, for a download that opens without a warning
# (scripts/notarize-release.sh sets it). Without one, an ad-hoc signature is enough to run on the Mac that built it.
# Both turn on the hardened runtime, which notarizing requires, so every build behaves like the released one.
if [ -n "${WINNOW_SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$WINNOW_SIGN_IDENTITY" "$APP"
else
    codesign --force --options runtime --sign - "$APP"
fi
echo "✓ Built $APP"
