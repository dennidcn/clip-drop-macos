#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
ARCH_LABEL="${ARCH_LABEL:-universal}"
APP_DIR="$ROOT_DIR/dist/ClipDrop.app"
DMG_PATH="$ROOT_DIR/dist/ClipDrop-${VERSION}-${ARCH_LABEL}.dmg"

if [[ ! -d "$APP_DIR" ]]; then
  echo "Error: $APP_DIR not found. Run scripts/bundle.sh first." >&2
  exit 1
fi

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

ditto "$APP_DIR" "$STAGING/ClipDrop.app"
ln -s /Applications "$STAGING/Applications"

rm -f "$DMG_PATH"
echo "==> Creating $DMG_PATH..."
hdiutil create \
  -volname "ClipDrop" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "==> Created $DMG_PATH"
shasum -a 256 "$DMG_PATH"
