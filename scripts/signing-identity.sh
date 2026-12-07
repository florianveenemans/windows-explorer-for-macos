#!/bin/bash
# Makes (once) a local code-signing certificate for Explorer and prints the keychain that holds it.
#
# Why: an ad-hoc signature ("codesign --sign -") identifies the app by the hash of its binary,
# which changes with every build, so macOS forgets the folder permissions (Desktop, Documents,
# Downloads, drives...) after each rebuild and asks again. Signed with the same certificate every
# time, the app keeps one identity and the permissions stick.
#
# The certificate lives in its own keychain outside the repo (the login keychain is not touched).
# Remove that folder to start over; macOS will then ask for the permissions once more.
set -euo pipefail

NAME="Explorer Local Signing"
DIR="$HOME/Library/Application Support/explorer-mac-signing"
KEYCHAIN="$DIR/signing.keychain-db"
PASSFILE="$DIR/keychain-password"

if [ ! -f "$KEYCHAIN" ]; then
  mkdir -p "$DIR"
  chmod 700 "$DIR"
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
  # Random password for this keychain only; it guards nothing but this signing key.
  /usr/bin/openssl rand -hex 24 > "$PASSFILE"
  chmod 600 "$PASSFILE"
  PASS="$(cat "$PASSFILE")"

  cat > "$WORK/cert.cnf" <<EOF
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
EOF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$WORK/cert.cnf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$NAME" -passout pass:"$PASS" -out "$WORK/identity.p12"

  security create-keychain -p "$PASS" "$KEYCHAIN"
  security set-keychain-settings "$KEYCHAIN" # no auto-lock timeout
  security unlock-keychain -p "$PASS" "$KEYCHAIN"
  security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
  # Let codesign use the key without a "codesign wants to access..." prompt.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KEYCHAIN" >/dev/null
fi

security unlock-keychain -p "$(cat "$PASSFILE")" "$KEYCHAIN"
echo "$KEYCHAIN"
