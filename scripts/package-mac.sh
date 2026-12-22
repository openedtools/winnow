#!/bin/bash
# Builds a universal (Apple Silicon + Intel) Winnow.app and zips it for download.
#   ./scripts/package-mac.sh 0.1.0     → dist/Winnow-0.1.0-macOS.zip
# Ad-hoc signed unless WINNOW_SIGN_IDENTITY is set; scripts/notarize-release.sh makes the public download.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: $0 <version, e.g. 0.1.0>}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "version must look like 1.2.3, got '$VERSION'" >&2
    exit 1
fi

WINNOW_VERSION="$VERSION" ./scripts/build-app.sh universal

mkdir -p dist
ZIP="dist/Winnow-$VERSION-macOS.zip"
rm -f "$ZIP"
# ditto (not zip) keeps the bundle's permissions, symlinks and signature intact.
ditto -c -k --keepParent build/Winnow.app "$ZIP"

echo "✓ $ZIP"
echo "  architectures: $(lipo -archs build/Winnow.app/Contents/MacOS/Winnow)"
echo "  version:       $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/Winnow.app/Contents/Info.plist)"
shasum -a 256 "$ZIP"
