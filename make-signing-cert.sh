#!/bin/bash
set -euo pipefail

# Creates a stable, self-signed code-signing certificate in a DEDICATED keychain.
# Run this ONCE. Afterwards build.sh signs ScreenMaster with this identity so
# macOS keeps the Screen Recording permission across rebuilds.
#
# Uses its own keychain (not your login keychain), so it needs no password from
# you. The keychain password is generated and stored locally with 0600 perms.

IDENTITY="ScreenMaster Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/screenmaster-signing.keychain-db"
PASSFILE="$HOME/Library/Keychains/.screenmaster-signing.pass"

if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
    echo "✓ Signing identity \"$IDENTITY\" already exists. Nothing to do."
    exit 0
fi

# Generate (or reuse) a keychain password.
if [[ -f "$PASSFILE" ]]; then
    KCPASS="$(cat "$PASSFILE")"
else
    KCPASS="$(openssl rand -hex 16)"
    printf '%s' "$KCPASS" > "$PASSFILE"
    chmod 600 "$PASSFILE"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 1. Create + configure the dedicated keychain.
rm -f "$KEYCHAIN"
security create-keychain -p "$KCPASS" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"          # no auto-lock timeout
security unlock-keychain -p "$KCPASS" "$KEYCHAIN"

# Add it to the user's keychain search list (preserving existing entries).
EXISTING="$(security list-keychains -d user | sed 's/[" ]//g' | tr '\n' ' ')"
security list-keychains -d user -s $EXISTING "$KEYCHAIN"

# 2. Self-signed cert with code-signing key usage.
openssl req -x509 -newkey rsa:2048 -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
    -days 3650 -nodes \
    -subj "/CN=$IDENTITY" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" 2>/dev/null

# 3. Import into the dedicated keychain.
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -out "$TMP/id.p12" -passout pass:tmp -name "$IDENTITY" 2>/dev/null
security import "$TMP/id.p12" -k "$KEYCHAIN" -P tmp -A >/dev/null

# 4. Allow codesign to use the key without prompts, and trust it for signing.
security set-key-partition-list -S apple-tool:,apple: -s -k "$KCPASS" "$KEYCHAIN" >/dev/null 2>&1 || true
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem" >/dev/null 2>&1 || true

echo
if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
    echo "✓ Created signing identity \"$IDENTITY\"."
else
    echo "⚠️  Could not verify the identity — see Keychain Access."
    exit 1
fi
