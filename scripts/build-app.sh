#!/usr/bin/env bash
# Builds dist/GeminiUsageBar.app from the SwiftPM package (Command Line Tools are enough).
#
#   ./scripts/build-app.sh
#
# Environment:
#   UNIVERSAL=1             build arm64 + x86_64 and merge them with lipo
#   CONFIGURATION=debug     build configuration (default: release)
#   CODESIGN_IDENTITY="…"   sign with a real identity (hardened runtime) instead of ad-hoc "-"
#   VERSION=1.2.3           override CFBundleShortVersionString
#   BUILD_NUMBER=42         override CFBundleVersion
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="GeminiUsageBar"
PRODUCT="GeminiUsageBar"
CONFIGURATION="${CONFIGURATION:-release}"
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
INFO_PLIST="$ROOT/Resources/Info.plist"
ICON="$ROOT/Resources/AppIcon.icns"
MIN_MACOS="14.0"

log() { printf '==> %s\n' "$*"; }

# --- Compile ------------------------------------------------------------------
BIN_DIRS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  UNIVERSAL_DIR="$ROOT/.build/universal-$CONFIGURATION"
  mkdir -p "$UNIVERSAL_DIR"
  SLICES=()
  for ARCH in arm64 x86_64; do
    TRIPLE="$ARCH-apple-macosx$MIN_MACOS"
    log "Building $PRODUCT ($CONFIGURATION, $TRIPLE)"
    swift build -c "$CONFIGURATION" --product "$PRODUCT" --triple "$TRIPLE"
    BIN_DIR="$(swift build -c "$CONFIGURATION" --triple "$TRIPLE" --show-bin-path)"
    BIN_DIRS+=("$BIN_DIR")
    # Newer SwiftPM (Swift Build) uses one products folder for every triple, so take the slice
    # out before the next architecture overwrites it.
    SLICE="$UNIVERSAL_DIR/$PRODUCT-$ARCH"
    cp "$BIN_DIR/$PRODUCT" "$SLICE"
    lipo "$SLICE" -verify_arch "$ARCH" || { echo "error: $SLICE is not $ARCH" >&2; exit 1; }
    SLICES+=("$SLICE")
  done
  BINARY="$UNIVERSAL_DIR/$PRODUCT"
  log "Merging slices with lipo"
  lipo -create -output "$BINARY" "${SLICES[@]}"
else
  log "Building $PRODUCT ($CONFIGURATION)"
  swift build -c "$CONFIGURATION" --product "$PRODUCT"
  BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
  BIN_DIRS+=("$BIN_DIR")
  BINARY="$BIN_DIR/$PRODUCT"
fi
[[ -x "$BINARY" ]] || { echo "error: $BINARY was not built" >&2; exit 1; }

# --- Icon -----------------------------------------------------------------------
if [[ ! -f "$ICON" ]]; then
  log "Generating $ICON"
  swift "$ROOT/scripts/make-icon.swift" "$ICON"
fi

# --- Bundle ---------------------------------------------------------------------
log "Assembling $APP"
plutil -lint "$INFO_PLIST" >/dev/null
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$APP_NAME"
cp "$INFO_PLIST" "$APP/Contents/Info.plist"
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [[ -n "${VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

# SwiftPM resource bundles (none today; copied if a target ever gains resources).
shopt -s nullglob
for BUNDLE in "${BIN_DIRS[0]}"/*.bundle; do
  cp -R "$BUNDLE" "$APP/Contents/Resources/"
done
shopt -u nullglob

# --- Sign -----------------------------------------------------------------------
# Strip extended attributes (Finder info, quarantine) that would invalidate the signature.
xattr -cr "$APP"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  log "Signing ad-hoc"
  codesign --force --sign - "$APP"
else
  log "Signing with \"$SIGN_IDENTITY\""
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"

ARCHS="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
VERSION_STRING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
log "Built $APP (version $VERSION_STRING, $ARCHS)"
echo "$APP"
