#!/bin/bash
# Builds Winnow for iPad and iPhone and uploads it to TestFlight, internal testing only. The archive is built
# unsigned, then the export signs it for App Store Connect through an App Store Connect API key, so no registered
# device is needed.
#
# Account details never enter this (public) repository. They live in a file outside it, by default
# ~/.config/quire/testflight.env (override with WINNOW_TESTFLIGHT_ENV):
#   TEAM_ID=...  ASC_KEY_ID=...  ASC_ISSUER_ID=...  ASC_KEY_PATH=... (the .p8, mode 600, outside the repo)
#
# Usage: ipad/scripts/testflight.sh           build and upload
#        ipad/scripts/testflight.sh --check   build and sign only, no upload (registers the app's id if needed)
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
settings="${WINNOW_TESTFLIGHT_ENV:-$HOME/.config/quire/testflight.env}"
work="${WINNOW_BUILD_DIR:-$HOME/Developer/cargo-target}/winnow-testflight"
# Uploads need a recent iOS SDK; use the newest Xcode on the external drive when it is plugged in.
newest=/Volumes/T7/DevBuilds/Xcode/Xcode-27.3.app/Contents/Developer
[[ -z "${DEVELOPER_DIR:-}" && -d "$newest" ]] && export DEVELOPER_DIR="$newest"
upload=1
for option in "$@"; do
  case "$option" in
    --check) upload=0 ;;
    *) echo "Unknown option: $option (see the top of this script)." >&2; exit 1 ;;
  esac
done

[[ -f "$settings" ]] || { echo "Missing $settings (see the top of this script)." >&2; exit 1; }
# shellcheck disable=SC1090
source "$settings"
for name in TEAM_ID ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH; do
  [[ -n "${!name:-}" ]] || { echo "$name is not set in $settings" >&2; exit 1; }
done
[[ -f "$ASC_KEY_PATH" ]] || { echo "The API key file named in $settings is missing." >&2; exit 1; }
case "$ASC_KEY_PATH" in "$(dirname "$here")"/*) echo "The API key must live outside the repository." >&2; exit 1;; esac
[[ "$(stat -f %Lp "$ASC_KEY_PATH")" == "600" ]] || { echo "The API key file must have mode 600." >&2; exit 1; }

# Each upload needs a higher build number than the last; it is remembered outside the repo.
last_file="$(dirname "$settings")/winnow-ipad-last-build"
last="$(cat "$last_file" 2>/dev/null || echo 0)"
build="$(git -C "$here" rev-list --count HEAD)"
(( build > last )) || build=$((last + 1))
[[ -n "$(git -C "$here/.." status --porcelain -- ipad Sources/WinnowCore)" ]] && echo "Note: uncommitted changes; the build includes them." >&2

auth=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
rm -rf "$work" && mkdir -p "$work"

(cd "$here" && xcodegen -q)
echo "Archiving build $build"
xcodebuild archive -project "$here/Winnow.xcodeproj" -scheme Winnow -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/Winnow.xcarchive" -derivedDataPath "$work/dd" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="$build" \
  > "$work/archive.log" 2>&1 || { grep -E "error:" "$work/archive.log" | sort -u | head -20; echo "Archive failed; full log: $work/archive.log" >&2; exit 1; }

destination=export
[[ $upload == 1 ]] && destination=upload
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

echo "$([[ $upload == 1 ]] && echo Uploading || echo Exporting) build $build"
xcodebuild -exportArchive -archivePath "$work/Winnow.xcarchive" -exportOptionsPlist "$work/ExportOptions.plist" \
  -exportPath "$work/export" "${auth[@]}" > "$work/export.log" 2>&1 || { grep -E "error:" "$work/export.log" | sort -u | head -20; echo "Export failed; full log: $work/export.log" >&2; exit 1; }
if [[ $upload == 1 ]]; then
  echo "$build" > "$last_file"
  echo "Uploaded build $build. TestFlight shows it after Apple processes it (usually 5 to 30 minutes)."
else
  echo "Signed and exported build $build to $work/export (not uploaded)."
fi
