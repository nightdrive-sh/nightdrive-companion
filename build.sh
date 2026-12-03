#!/usr/bin/env bash
# build.sh [--archive-only | --export-only] — archives the app and uploads it to App Store Connect for TestFlight.
# Runs on the Mac (from Linux: tools/mac.sh ./build.sh). Ferry's ios/build.sh is the model: the app and its
# notification extension.
#
# Needs no Apple account in Xcode and no unlocked login keychain (#4405): the team's App Store Connect API key in
# ~/.appstoreconnect/private_keys/ with ASC_KEY_ID and ASC_ISSUER_ID in the environment or in .env (git-ignored; the
# same key as Ferry's), and the team's distribution keychain made once by tools/signing-setup.sh.
# tools/signing-check.sh checks both first and says in one line what is missing.
# --archive-only builds without signing or uploading, to check the chain; --export-only signs the ipa (build/export)
# without uploading it, which spends no build number.
set -euo pipefail
cd "$(dirname "$0")"

# xcode-select points to the Command Line Tools; switching it would need sudo
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

ARCHIVE_ONLY=false
EXPORT_ONLY=false
case "${1:-}" in
  --archive-only) ARCHIVE_ONLY=true ;;
  --export-only) EXPORT_ONLY=true ;;
  "") ;;
  *) echo "usage: build.sh [--archive-only | --export-only]" >&2; exit 2 ;;
esac

# Before the archive's minutes: a build that can't be signed fails here, in one line
if [ "$ARCHIVE_ONLY" = false ]; then
  tools/signing-check.sh
fi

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

# Credentials from .env unless already in the environment, read with sed rather than sourced (signing-check.sh has
# checked them)
ENV_FILE="$PWD/.env"
env_value() { [ -f "$ENV_FILE" ] && sed -n "s/^$1=//p" "$ENV_FILE" | tr -d '"' | head -1; }
: "${ASC_KEY_ID:=$(env_value ASC_KEY_ID)}"
: "${ASC_ISSUER_ID:=$(env_value ASC_ISSUER_ID)}"
export ASC_KEY_ID ASC_ISSUER_ID

# Entitlements reach the export ONLY through the archived app's signature (Ferry's build.sh found this): an unsigned
# archive carries none. So the archive gets an ad hoc signature with the project's entitlements, which the export
# replaces with its own.
# - Xcode expands $(AppIdentifierPrefix) in a build, codesign doesn't: the release copies carry the team's prefix.
# - The push entitlement goes in as production: without it a TestFlight build launches fine and APNs registration
#   fails silently ("no valid aps-environment").
# - The notification extension is signed first (a bundle's signature covers what is inside it), with the keychain
#   group: without it, it can't read the keys, and every notification shows the relay's fallback line.
TEAM=279G2UNHPN
APP="$ARCHIVE/Products/Applications/Nightdrive.app"
APPEX="$APP/PlugIns/NightdriveNotifications.appex"
release_entitlements() { sed "s/\$(AppIdentifierPrefix)/$TEAM./" "$1" > "$2"; }
release_entitlements NightdriveNotifications/NightdriveNotifications.entitlements build/release-notifications.entitlements
release_entitlements Nightdrive/Nightdrive.entitlements build/release.entitlements
plutil -replace aps-environment -string production build/release.entitlements
codesign --force --sign - --entitlements build/release-notifications.entitlements "$APPEX"
codesign --force --sign - --entitlements build/release.entitlements "$APP"

# Signed with the distribution keychain's certificate and App Store profiles made for it with the API key, not with
# Xcode's Apple account: that lives in the login keychain, locked over ssh or signed out, and the export then failed
# with 'No signing certificate "iOS Distribution" found … No Accounts' (#4405). The key can't use the team's
# cloud-managed certificate (that needs an Admin key), so the signing is manual, with tools/profiles.py's options.
echo "==> App Store profiles (API key)"
tools/profiles.py ExportOptions.plist build/ExportOptions.plist sh.nightdrive.app sh.nightdrive.app.notifications
echo "==> exporting and signing (the distribution keychain)"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist build/ExportOptions.plist \
  -exportPath "$PWD/build/export" \
  -authenticationKeyPath "$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8" \
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"

# Checked before the upload, which can't be taken back (the build number is spent)
echo "==> checking the exported app"
mkdir -p build/verify
unzip -q "$PWD/build/export/Nightdrive.ipa" -d build/verify
PLIST=build/verify/Payload/Nightdrive.app/Info.plist
[ "$(plutil -extract CFBundleIdentifier raw -o - "$PLIST")" = sh.nightdrive.app ] || {
  echo "ERROR: the exported app isn't sh.nightdrive.app: not uploading." >&2; exit 1; }
plutil -extract NSMicrophoneUsageDescription raw -o - "$PLIST" >/dev/null || {
  echo "ERROR: no NSMicrophoneUsageDescription: the app would crash at the microphone. Not uploading." >&2; exit 1; }
# A missing entitlement shows nowhere until notifications simply never arrive, or arrive unopened
entitlements() { codesign -d --entitlements - --xml "build/verify/Payload/$1" 2>/dev/null; }
fail() { echo "ERROR: $1: not uploading." >&2; echo "       $2" >&2; exit 1; }
entitlements Nightdrive.app | plutil -extract aps-environment raw -o - - 2>/dev/null | grep -qx production ||
  fail "the exported app has no aps-environment=production" "Enable Push Notifications for sh.nightdrive.app at developer.apple.com."
[ -d build/verify/Payload/Nightdrive.app/PlugIns/NightdriveNotifications.appex ] ||
  fail "the notification extension is missing" "Check the app's Embed Foundation Extensions."
for bundle in Nightdrive.app Nightdrive.app/PlugIns/NightdriveNotifications.appex; do
  entitlements "$bundle" | grep -q "$TEAM.sh.nightdrive.app.shared" ||
    fail "$bundle has no keychain group $TEAM.sh.nightdrive.app.shared" "Check its entitlements file and the export's profile."
done

if [ "$EXPORT_ONLY" = true ]; then
  echo "==> done: $PWD/build/export/Nightdrive.ipa (signed, not uploaded)"
  exit 0
fi

echo "==> uploading to App Store Connect (API key)"
xcrun altool --upload-app -f "$PWD/build/export/Nightdrive.ipa" -t ios \
  --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"

echo "==> uploaded. The build shows in TestFlight after processing (a few minutes):"
echo "    https://appstoreconnect.apple.com → Nightdrive → TestFlight"
