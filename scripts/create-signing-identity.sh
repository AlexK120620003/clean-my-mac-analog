#!/bin/zsh
# One-time setup: creates a self-signed code signing identity "CleanAnalog Local Signing" so that
# scripts/build-app.sh signs every build with the same certificate and macOS privacy grants
# (Full Disk Access, Automation, Login Items) survive rebuilds.
# Only needed if you have no "Apple Development" certificate (Xcode > Settings > Accounts >
# Manage Certificates > + > Apple Development is the preferred way).
# Usage: scripts/create-signing-identity.sh [keychain]   (default: login keychain)
set -euo pipefail

NAME="CleanAnalog Local Signing"
KEYCHAIN="${1:-$HOME/Library/Keychains/login.keychain-db}"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
  echo "\"$NAME\" already exists in $KEYCHAIN"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

# /usr/bin/openssl is LibreSSL: its PKCS#12 output is what `security import` accepts
# (Homebrew OpenSSL 3 writes AES/PBKDF2 files that fail with "MAC verification failed").
OPENSSL=/usr/bin/openssl
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS="cleananalog-$RANDOM$RANDOM"
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/identity.p12" -passout "pass:$PASS"
# -T lets codesign use the private key without a keychain prompt on every build.
security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in $KEYCHAIN (valid for 10 years)."
echo "Run scripts/build-app.sh, then re-add dist/CleanAnalog.app to Full Disk Access once."
