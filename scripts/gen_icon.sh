#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET" "$ROOT_DIR/Resources"
swift "$ROOT_DIR/scripts/gen_icon.swift" "$SET"
iconutil -c icns "$SET" -o "$ROOT_DIR/Resources/AppIcon.icns"
echo "Wrote Resources/AppIcon.icns"
