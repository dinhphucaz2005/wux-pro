#!/usr/bin/env bash
# Fast path: rebuild only the core, swap it into the installed app and re-sign. The host binary is untouched.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${INSTALL_PATH:-/Applications/WuxPro.app}"
(cd "$ROOT_DIR" && swift build -c release --product WuxCore)
cp "$ROOT_DIR/.build/release/libWuxCore.dylib" "$APP/Contents/Frameworks/libWuxCore.dylib"
"$ROOT_DIR/scripts/sign.sh" "$APP"
