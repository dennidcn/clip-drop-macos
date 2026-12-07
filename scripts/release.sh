#!/usr/bin/env bash
set -euo pipefail

# Builds a universal ClipDrop.app + DMG, generates a Sparkle 2 appcast.xml if Sparkle's
# sign_update tool & EdDSA key are available, and optionally publishes a GitHub release.
#
# Usage:
#   scripts/release.sh --version 0.1.0 --build 1 [--sparkle-key <pub-ed-key>] [--publish]

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VERSION=""
BUILD="1"
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
PUBLISH=false
ALLOW_UNSIGNED=false
NOTES_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --build) BUILD="$2"; shift 2 ;;
    --sparkle-key) SPARKLE_PUBLIC_KEY="$2"; shift 2 ;;
    --notes-file) NOTES_FILE="$2"; shift 2 ;;
    --publish) PUBLISH=true; shift ;;
    --allow-unsigned) ALLOW_UNSIGNED=true; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  echo "Usage: scripts/release.sh --version <x.y.z> [--build <n>] [--sparkle-key <base64>] [--notes-file <md>] [--publish] [--allow-unsigned]" >&2
  exit 1
fi
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}(-[A-Za-z0-9.-]+)?$ ]]; then
  echo "Error: invalid VERSION '$VERSION' (expected semver like 0.1.0)" >&2
  exit 1
fi
if [[ ! "$BUILD" =~ ^[0-9]+$ ]]; then
  echo "Error: invalid BUILD '$BUILD' (expected positive integer)" >&2
  exit 1
fi
if [[ "$PUBLISH" == true && "$ALLOW_UNSIGNED" == true ]]; then
  echo "Error: refusing to publish an unsigned Sparkle appcast (--publish cannot be combined with --allow-unsigned)." >&2
  exit 1
fi

VERSION="$VERSION" BUILD="$BUILD" SPARKLE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY" \
  "$ROOT_DIR/scripts/bundle.sh" --universal

VERSION="$VERSION" ARCH_LABEL="universal" "$ROOT_DIR/scripts/create-dmg.sh"

DMG_PATH="$ROOT_DIR/dist/ClipDrop-${VERSION}-universal.dmg"
DMG_SIZE="$(stat -f%z "$DMG_PATH")"
DMG_URL="https://github.com/dennidcn/clip-drop-macos/releases/download/v${VERSION}/ClipDrop-${VERSION}-universal.dmg"
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

# Look for Sparkle's sign_update helper (bundled inside SwiftPM Sparkle artifacts or on PATH).
SIGN_UPDATE="$(command -v sign_update || true)"
if [[ -z "$SIGN_UPDATE" ]] && [[ -x "$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin/sign_update" ]]; then
  SIGN_UPDATE="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin/sign_update"
fi
ED_SIG_ATTR=""
if [[ -n "$SIGN_UPDATE" ]]; then
  echo "==> Signing DMG for Sparkle appcast..."
  SIG_OUT="$("$SIGN_UPDATE" "$DMG_PATH")"
  # sign_update prints: sparkle:edSignature="..." length="..."
  ED_SIG_ATTR="$(echo "$SIG_OUT" | sed -n 's/.*\(sparkle:edSignature="[^"]*"\).*/\1/p')"
fi

if [[ -z "$ED_SIG_ATTR" ]]; then
  if [[ "$ALLOW_UNSIGNED" == true ]]; then
    echo "Warning: writing unsigned appcast.xml (--allow-unsigned was set)." >&2
  else
    echo "Error: Sparkle EdDSA signature was not generated (sign_update missing or failed). Pass --allow-unsigned only for local dry-runs." >&2
    exit 1
  fi
fi

APPCAST_PATH="$ROOT_DIR/dist/appcast.xml"
cat > "$APPCAST_PATH" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>ClipDrop Changelog</title>
    <link>https://github.com/dennidcn/clip-drop-macos/releases</link>
    <description>Most recent updates to ClipDrop for macOS.</description>
    <language>en</language>
    <item>
      <title>ClipDrop ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="${DMG_URL}" length="${DMG_SIZE}" type="application/octet-stream" ${ED_SIG_ATTR}/>
    </item>
  </channel>
</rss>
EOF

echo "==> Wrote $APPCAST_PATH"

if [[ "$PUBLISH" == true ]]; then
  ARGS=("release" "create" "v${VERSION}" "$DMG_PATH" "$APPCAST_PATH" "--title" "ClipDrop v${VERSION}")
  if [[ -n "$NOTES_FILE" ]]; then
    ARGS+=("--notes-file" "$NOTES_FILE")
  else
    ARGS+=("--generate-notes")
  fi
  gh "${ARGS[@]}"
fi
