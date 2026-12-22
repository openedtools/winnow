#!/bin/bash
# Adds the Mac download to a draft release: tested, built and signed here, and notarized by Apple so it opens
# without a warning. GitHub makes the draft with the Windows download when a version tag is pushed.
#   ./scripts/notarize-release.sh 0.1.6            test, build, notarize, and add the files to the DRAFT release
#   ./scripts/notarize-release.sh 0.1.6 --check    test, build and notarize only; the release is not touched
#
# Runs on the maintainer's Mac, not on GitHub: the signing certificate's key stays in the login keychain, and the
# App Store Connect key stays in a file outside this public repository (default ~/.config/quire/testflight.env,
# override with WINNOW_NOTARY_ENV), holding ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: $0 <version, e.g. 0.1.6> [--check]}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like 1.2.3, got '$VERSION'" >&2; exit 1; }
CHECK=0
case "${2:-}" in "") ;; --check) CHECK=1 ;; *) echo "Unknown option: $2" >&2; exit 1 ;; esac
TAG="v$VERSION"

# Everything that can be wrong is checked before the slow part.
SETTINGS="${WINNOW_NOTARY_ENV:-$HOME/.config/quire/testflight.env}"
[ -f "$SETTINGS" ] || { echo "Missing $SETTINGS (see the top of this script)." >&2; exit 1; }
# shellcheck disable=SC1090
source "$SETTINGS"
for name in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
    [ -n "${!name:-}" ] || { echo "$name is not set in $SETTINGS" >&2; exit 1; }
done
IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)"
[ -n "$IDENTITY" ] || { echo "No Developer ID Application certificate in the keychain." >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Uncommitted changes: the download must match the tag." >&2; exit 1; }
if [ "$CHECK" = 0 ]; then
    [ "$(git rev-parse HEAD)" = "$(git rev-parse "$TAG^{commit}")" ] || { echo "Check out $TAG first." >&2; exit 1; }
    [ "$(gh release view "$TAG" --json isDraft --jq .isDraft)" = "true" ] || { echo "$TAG is not a draft release; published files are never replaced." >&2; exit 1; }
fi

swift test
WINNOW_SIGN_IDENTITY="$IDENTITY" ./scripts/package-mac.sh "$VERSION"
APP=build/Winnow.app
ZIP="dist/Winnow-$VERSION-macOS.zip"

echo "Sending it to Apple (usually a few minutes)"
RESULT="$(xcrun notarytool submit "$ZIP" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" \
    --wait --timeout 30m --output-format json)" || true
if [ "$(plutil -extract status raw -o - - <<<"$RESULT" 2>/dev/null)" != "Accepted" ]; then
    echo "Apple did not accept it: $RESULT" >&2
    ID="$(plutil -extract id raw -o - - <<<"$RESULT" 2>/dev/null || true)"
    [ -n "$ID" ] && xcrun notarytool log "$ID" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" >&2
    exit 1
fi

# Attach Apple's ticket to the app, so it also opens on a Mac that is offline, then zip it again.
xcrun stapler staple "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

# Prove it on a fresh copy out of the zip, as a downloader gets it.
TRY="$(mktemp -d)"
trap 'rm -rf "$TRY"' EXIT
ditto -x -k "$ZIP" "$TRY"
xcrun stapler validate "$TRY/Winnow.app"
spctl --assess --type execute --verbose "$TRY/Winnow.app"
echo "✓ Notarized: $ZIP"
[ "$CHECK" = 0 ] || exit 0

# The names the website links to, with checksums for both platforms.
FILES="$TRY/files"
mkdir "$FILES"
gh release download "$TAG" --dir "$FILES" --pattern "Winnow-$VERSION-Windows-x64.zip"
cp "$ZIP" "$FILES/"
(cd "$FILES" && shasum -a 256 "Winnow-$VERSION-Windows-x64.zip" "Winnow-$VERSION-macOS.zip" > SHA256SUMS.txt)
cp "$ZIP" "$FILES/Winnow-macOS.zip"
gh release upload "$TAG" --clobber "$FILES/Winnow-$VERSION-macOS.zip" "$FILES/Winnow-macOS.zip" "$FILES/SHA256SUMS.txt"
gh release edit "$TAG" --title "Winnow $VERSION" >/dev/null
echo "✓ $TAG (still a draft) now has the notarized Mac download. Check it, then publish it."
