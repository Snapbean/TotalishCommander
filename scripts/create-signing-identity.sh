#!/bin/sh
# One-time setup: creates a self-signed code-signing certificate in its own keychain
# (see signing.env). Safe to re-run: does nothing if the identity already exists.
# To remove it: security delete-keychain "$HOME/Library/Keychains/TotalishCommander-signing.keychain-db"
set -eu
cd "$(dirname "$0")"
. ./signing.env

if [ -f "$SIGNING_KEYCHAIN" ]; then
    echo "Signing keychain already exists: $SIGNING_KEYCHAIN"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT # the private key only ever exists here and in the keychain

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -subj "/CN=$SIGNING_IDENTITY" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" 2>/dev/null
# Legacy PKCS#12 algorithms: what `security import` understands.
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/identity.p12" \
    -passout pass:import -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1

security create-keychain -p "$SIGNING_KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN"
security set-keychain-settings "$SIGNING_KEYCHAIN" # no auto-lock
security unlock-keychain -p "$SIGNING_KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN"
security import "$WORK/identity.p12" -k "$SIGNING_KEYCHAIN" -P import -T /usr/bin/codesign >/dev/null
# Let codesign use the key without a keychain access prompt.
security set-key-partition-list -S apple-tool:,apple: -s -k "$SIGNING_KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN" >/dev/null

echo "Created \"$SIGNING_IDENTITY\" in $SIGNING_KEYCHAIN"
