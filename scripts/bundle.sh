#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-1}"
ARCH_MODE="${ARCH_MODE:-native}" # native | universal
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/ClipDrop.app"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --universal) ARCH_MODE="universal"; shift ;;
    --native) ARCH_MODE="native"; shift ;;
    --version) VERSION="$2"; shift 2 ;;
    --build) BUILD="$2"; shift 2 ;;
    --sparkle-key) SPARKLE_PUBLIC_KEY="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

echo "==> Building ClipDrop ($ARCH_MODE, v$VERSION+$BUILD)..."

# On Command Line Tools with macOS 27 SDK, SwiftUI @State requires SwiftUIMacros (Xcode-only);
# fall back to MacOSX26.5.sdk automatically when present.
if [[ -z "${SDKROOT:-}" ]] && [[ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
  if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    echo "==> Using SDKROOT=$SDKROOT (Command Line Tools without SwiftUIMacros)"
  fi
fi

SWIFT_FLAGS=()
if [[ "${SWIFT_DISABLE_SANDBOX:-0}" == "1" ]]; then
  SWIFT_FLAGS+=(--disable-sandbox)
fi

if [[ "$ARCH_MODE" == "universal" ]]; then
  swift build "${SWIFT_FLAGS[@]}" -c release --arch arm64 --arch x86_64 --product ClipDrop
  BIN_PATH="$(swift build "${SWIFT_FLAGS[@]}" -c release --arch arm64 --arch x86_64 --show-bin-path)/ClipDrop"
else
  swift build "${SWIFT_FLAGS[@]}" -c release --product ClipDrop
  BIN_PATH="$(swift build "${SWIFT_FLAGS[@]}" -c release --show-bin-path)/ClipDrop"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Frameworks" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/ClipDrop"
chmod +x "$APP_DIR/Contents/MacOS/ClipDrop"

# Embed Sparkle.framework from SwiftPM artifacts.
SPARKLE_FW="$(find "$ROOT_DIR/.build/artifacts" -path "*/macos-*/Sparkle.framework" -type d 2>/dev/null | head -n 1 || true)"
if [[ -z "$SPARKLE_FW" ]]; then
  SPARKLE_FW="$(find "$ROOT_DIR/.build" -name "Sparkle.framework" -type d 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "$SPARKLE_FW" ]]; then
  echo "Error: Sparkle.framework not found under .build" >&2
  exit 1
fi
ditto "$SPARKLE_FW" "$APP_DIR/Contents/Frameworks/Sparkle.framework"

# Generate native macOS squircle AppIcon.icns.
swift "$ROOT_DIR/scripts/generate-icon.swift" "$APP_DIR/Contents/Resources/AppIcon.icns"

# Populate Info.plist.
sed \
  -e "s|__VERSION__|$VERSION|g" \
  -e "s|__BUILD__|$BUILD|g" \
  "$ROOT_DIR/Resources/Info.plist.template" > "$APP_DIR/Contents/Info.plist"

if [[ -n "$SPARKLE_PUBLIC_KEY" ]]; then
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $SPARKLE_PUBLIC_KEY" "$APP_DIR/Contents/Info.plist"
fi

# Sign bundle (ad-hoc by default for open-source local/unsigned releases).
echo "==> Signing $APP_DIR (identity: $CODESIGN_IDENTITY)..."
codesign --force --deep --sign "$CODESIGN_IDENTITY" "$APP_DIR"

echo "==> Built $APP_DIR"
file "$APP_DIR/Contents/MacOS/ClipDrop"
