#!/usr/bin/env bash
# Sign an app bundle with the stable local identity (keeps TCC grants across rebuilds); ad-hoc if it is not trusted yet.
set -euo pipefail

APP="$1"
KC="$HOME/.config/wux-pro/signing.keychain-db"
BUNDLE_ID="dev.phuc.wux-pro"

if [[ -f "$KC" ]] && security find-identity -v -p codesigning "$KC" | grep -qE "^ +[1-9][0-9]* valid identities"; then
    security unlock-keychain -p "" "$KC"
    ORIGINAL=()
    while IFS= read -r line; do ORIGINAL+=("$(echo "$line" | tr -d '" ')"); done < <(security list-keychains -d user)
    trap 'security list-keychains -d user -s "${ORIGINAL[@]}"' EXIT
    security list-keychains -d user -s "$KC" "${ORIGINAL[@]}"
    codesign --force --deep --sign "WuxPro Local Signing" "$APP"
else
    echo "No trusted signing identity: ad-hoc signing, TCC grants reset on every build (see scripts/setup-signing.sh)" >&2
    codesign --force --deep --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
fi
