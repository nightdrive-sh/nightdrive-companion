#!/usr/bin/env bash
# tools/signing-setup.sh — once per Mac: makes the team's Apple Distribution certificate with the App Store Connect
# API key and puts it in a keychain of its own, which build.sh unlocks itself (#4405). Runs on the Mac (from Linux:
# tools/mac.sh tools/signing-setup.sh).
#
# Why: the export used to sign with Xcode's Apple account, which lives in the login keychain. Over ssh that keychain
# is locked ("User interaction is not allowed") or the account is gone, and the export failed with 'No signing
# certificate "iOS Distribution" found … No Accounts'. The team's API key can't use cloud-managed certificates (that
# needs an Admin key), but it can make a certificate whose private key stays here. Ferry's ios/build.sh uses the same
# keychain (same team).
#
# Leaves: ~/Library/Keychains/team-distribution.keychain-db (the identity), ~/.appstoreconnect/signing.env (its
# password, SIGNING_KEYCHAIN_PASSWORD) and ~/.appstoreconnect/distribution.p12 (a copy, same password), all 600.
# Revoke the certificate at developer.apple.com › Certificates if the Mac is lost.
set -euo pipefail
cd "$(dirname "$0")/.."

KEYCHAIN=$HOME/Library/Keychains/team-distribution.keychain-db
SIGNING_ENV=$HOME/.appstoreconnect/signing.env
P12=$HOME/.appstoreconnect/distribution.p12

[ -e "$KEYCHAIN" ] && { echo "signing-setup: $KEYCHAIN is already there (tools/signing-check.sh uses it)" >&2; exit 1; }

ENV_FILE="$PWD/.env"
env_value() { [ -f "$ENV_FILE" ] && sed -n "s/^$1=//p" "$ENV_FILE" | tr -d '"' | head -1; }
: "${ASC_KEY_ID:=$(env_value ASC_KEY_ID)}"
: "${ASC_ISSUER_ID:=$(env_value ASC_ISSUER_ID)}"
export ASC_KEY_ID ASC_ISSUER_ID

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
umask 077

echo "==> a private key and its request"
openssl genrsa -out "$WORK/key.pem" 2048 2>/dev/null
openssl req -new -key "$WORK/key.pem" -subj "/CN=Feature Design Oy distribution/C=FI" -outform DER -out "$WORK/csr.der"

echo "==> the certificate, from App Store Connect"
body=$(printf '{"data":{"type":"certificates","attributes":{"certificateType":"DISTRIBUTION","csrContent":"%s"}}}' \
  "$(base64 < "$WORK/csr.der" | tr -d '\n')")
tools/asc.py POST /v1/certificates "$body" > "$WORK/answer.json"
python3 -c 'import json,sys,base64; a=json.load(open(sys.argv[1]))["data"]["attributes"]
open(sys.argv[2],"wb").write(base64.b64decode(a["certificateContent"])); print("    ", a["name"], "until", a["expirationDate"])' \
  "$WORK/answer.json" "$WORK/cert.der"
openssl x509 -inform DER -in "$WORK/cert.der" -out "$WORK/cert.pem"

echo "==> the keychain"
PASSWORD=$(openssl rand -hex 24)
# openssl reads the password from the environment, not its command line. security has no other way than -p, so
# it is in ps for the moments these run: accepted on the build Mac, which has one user
SIGNING_PASSWORD=$PASSWORD openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "Apple Distribution" \
  -passout env:SIGNING_PASSWORD -out "$P12"
security create-keychain -p "$PASSWORD" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"          # no lock on a timeout or on sleep: build.sh unlocks it anyway
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
security import "$P12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
# Lets codesign use the key without a dialog, which nobody would see over ssh
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null
printf 'SIGNING_KEYCHAIN_PASSWORD=%s\n' "$PASSWORD" > "$SIGNING_ENV"

tools/signing-check.sh
echo "==> done: build.sh signs with $KEYCHAIN"
