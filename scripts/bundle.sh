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

if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}(-[A-Za-z0-9.-]+)?$ ]]; then
  echo "Error: invalid VERSION '$VERSION' (expected semver like 0.1.0)" >&2
  exit 1
fi
if [[ ! "$BUILD" =~ ^[0-9]+$ ]]; then
  echo "Error: invalid BUILD '$BUILD' (expected positive integer)" >&2
  exit 1
fi
if [[ -n "$SPARKLE_PUBLIC_KEY" && ! "$SPARKLE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/=]+$ ]]; then
  echo "Error: invalid SPARKLE_PUBLIC_KEY (expected base64)" >&2
  exit 1
fi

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

# Populate Info.plist safely via PlistBuddy (avoiding sed/XML injection).
cp "$ROOT_DIR/Resources/Info.plist.template" "$APP_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP_DIR/Contents/Info.plist"

if [[ -n "$SPARKLE_PUBLIC_KEY" ]]; then
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $SPARKLE_PUBLIC_KEY" "$APP_DIR/Contents/Info.plist"
fi

# Sign bundle inside-out (per Sparkle 2 signing requirements; avoids deprecated --deep).
# Ad-hoc (-) by default for open-source releases; enables Hardened Runtime automatically when a Developer ID is supplied.
echo "==> Signing $APP_DIR (identity: $CODESIGN_IDENTITY)..."
CODESIGN_FLAGS=(--force --sign "$CODESIGN_IDENTITY")
if [[ "$CODESIGN_IDENTITY" != "-" ]]; then
  CODESIGN_FLAGS+=(--options runtime --timestamp)
fi

SPARKLE_DEST="$APP_DIR/Contents/Frameworks/Sparkle.framework"
SPARKLE_VER="$SPARKLE_DEST/Versions/B"
for component in \
  "$SPARKLE_VER/XPCServices/Installer.xpc" \
  "$SPARKLE_VER/XPCServices/Downloader.xpc" \
  "$SPARKLE_VER/Autoupdate" \
  "$SPARKLE_VER/Updater.app" \
  "$SPARKLE_DEST" \
  "$APP_DIR"
do
  if [[ -e "$component" ]]; then
    codesign "${CODESIGN_FLAGS[@]}" "$component"
  fi
done
codesign --verify --strict "$APP_DIR"

echo "==> Built $APP_DIR"
file "$APP_DIR/Contents/MacOS/ClipDrop"
