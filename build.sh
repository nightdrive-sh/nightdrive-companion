#!/usr/bin/env bash
# build.sh [--archive-only] — archives the app and uploads it to App Store Connect for TestFlight. Runs on the Mac
# (from Linux: tools/mac.sh ./build.sh). Ferry's ios/build.sh is the model, without its extensions and entitlements.
#
# Needs: Xcode with team 279G2UNHPN's Apple account added, and an App Store Connect API key in
# ~/.appstoreconnect/private_keys/ with ASC_KEY_ID and ASC_ISSUER_ID in the environment or in .env (git-ignored; the
# team's key, the same as Ferry's). --archive-only builds without signing or uploading, to check the chain.
set -euo pipefail
cd "$(dirname "$0")"

# xcode-select points to the Command Line Tools; switching it would need sudo
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

ARCHIVE_ONLY=false
[ "${1:-}" = "--archive-only" ] && ARCHIVE_ONLY=true

ARCHIVE="$PWD/build/Nightdrive.xcarchive"

# TestFlight wants a new build number on every upload, above the last one
BUILD_NUMBER=$(tools/build-number.sh)
echo "==> build number: $BUILD_NUMBER"

rm -rf build/Nightdrive.xcarchive build/export build/verify

# The archive is made UNSIGNED and signed on export: automatic signing at archive time asks for a development profile,
# which needs devices registered to the team, and TestFlight needs none (Ferry's build.sh found this)
echo "==> archiving (signed on export)"
xcodebuild -project Nightdrive.xcodeproj -scheme Nightdrive \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  archive -quiet

if [ "$ARCHIVE_ONLY" = true ]; then
  echo "==> done: $ARCHIVE (not signed, not uploaded)"
  exit 0
fi

# Credentials from .env unless already in the environment, read with sed rather than sourced
ENV_FILE="$PWD/.env"
env_value() { [ -f "$ENV_FILE" ] && sed -n "s/^$1=//p" "$ENV_FILE" | tr -d '"' | head -1; }
: "${ASC_KEY_ID:=$(env_value ASC_KEY_ID)}"
: "${ASC_ISSUER_ID:=$(env_value ASC_ISSUER_ID)}"
: "${ASC_KEY_ID:?ASC_KEY_ID missing: put it in .env or the environment}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID missing: put it in .env or the environment}"

# An ad hoc signature for the export to replace: it signs what the archive's signature says (none yet, no entitlements)
codesign --force --sign - "$ARCHIVE/Products/Applications/Nightdrive.app"

# Signing and uploading use DIFFERENT credentials: Xcode's Apple account makes the distribution certificate and
# profile (-allowProvisioningUpdates, which also registers the App ID sh.nightdrive.app the first time); an App Store
# Connect API key would need the Admin role for cloud signing.
echo "==> exporting and signing (Xcode's Apple account)"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist ExportOptions.plist \
  -exportPath "$PWD/build/export" \
  -allowProvisioningUpdates

# Checked before the upload, which can't be taken back (the build number is spent)
echo "==> checking the exported app"
mkdir -p build/verify
unzip -q "$PWD/build/export/Nightdrive.ipa" -d build/verify
PLIST=build/verify/Payload/Nightdrive.app/Info.plist
[ "$(plutil -extract CFBundleIdentifier raw -o - "$PLIST")" = sh.nightdrive.app ] || {
  echo "ERROR: the exported app isn't sh.nightdrive.app: not uploading." >&2; exit 1; }
plutil -extract NSMicrophoneUsageDescription raw -o - "$PLIST" >/dev/null || {
  echo "ERROR: no NSMicrophoneUsageDescription: the app would crash at the microphone. Not uploading." >&2; exit 1; }

echo "==> uploading to App Store Connect (API key)"
xcrun altool --upload-app -f "$PWD/build/export/Nightdrive.ipa" -t ios \
  --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"

echo "==> uploaded. The build shows in TestFlight after processing (a few minutes):"
echo "    https://appstoreconnect.apple.com → Nightdrive → TestFlight"
