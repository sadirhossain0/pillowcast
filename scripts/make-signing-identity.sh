#!/bin/bash
# Creates a self-signed "Pillowcast Local Signing" certificate in your login keychain. Run it once.
#
# Why: macOS lets only the app that saved a Keychain item read it back, and it identifies the app
# by its code signature. scripts/build.sh signs every build with this certificate, so new builds
# keep reading your saved Plex sign-in instead of asking you to sign in again.
#
# The certificate can only sign code and never leaves this Mac. To remove it, delete
# "Pillowcast Local Signing" in Keychain Access (it shows a certificate and its private key).
set -euo pipefail

NAME="Pillowcast Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "\"$NAME\" is already in your keychain."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cert.cnf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
PASSWORD="$(openssl rand -hex 16)"
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASSWORD" 2>/dev/null
security import "$WORK/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -f pkcs12 -P "$PASSWORD" -T /usr/bin/codesign

echo "Added \"$NAME\" to your login keychain. Run scripts/build.sh to build with it."
