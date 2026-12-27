#!/usr/bin/env bash
# One time: makes a self-signed certificate so macOS sees every build as the same app and keeps
# its permissions. It lives in its own locked keychain. That keychain's password is an item in the
# login keychain that no program may read without you approving it.
set -euo pipefail
DIR="$HOME/Library/Application Support/Underglow/signing"
KEYCHAIN="$DIR/signing.keychain-db"
[ -f "$KEYCHAIN" ] && { echo "Signing is already set up."; exit 0; }
umask 077
mkdir -p "$DIR"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS="$(/usr/bin/openssl rand -hex 24)"
cat > "$TMP/cfg" <<'C'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Underglow Local Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cfg" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout "pass:$PASS"
security create-keychain -p "$PASS" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"
security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KEYCHAIN" >/dev/null
security lock-keychain "$KEYCHAIN"
security add-generic-password -U -a underglow -s "Underglow signing" -w "$PASS" -T ""
echo "Signing is set up."
