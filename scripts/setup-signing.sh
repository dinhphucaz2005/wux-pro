#!/usr/bin/env bash
# One-time: create a stable local code-signing identity in a private keychain so rebuilds keep their TCC grants.
set -euo pipefail

KC="$HOME/.config/wux-pro/signing.keychain-db"
NAME="WuxPro Local Signing"
[[ -f "$KC" ]] && { echo "Signing keychain already exists: $KC"; exit 0; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/openssl.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/openssl.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
openssl pkcs12 -export -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -passout pass:wux -out "$WORK/id.p12"

mkdir -p "$(dirname "$KC")"
security create-keychain -p "" "$KC"
security set-keychain-settings "$KC"
security unlock-keychain -p "" "$KC"
security import "$WORK/id.p12" -k "$KC" -P wux -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "" "$KC" >/dev/null
security find-certificate -c "$NAME" -p "$KC" > "$(dirname "$KC")/signing-cert.pem"
echo "Created signing identity '$NAME' in $KC"
echo "Next (needs your password once): security add-trusted-cert -r trustRoot -p codeSign $(dirname "$KC")/signing-cert.pem"
