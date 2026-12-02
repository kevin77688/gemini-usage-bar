#!/usr/bin/env bash
# Builds dist/GeminiUsageBar.app from the SwiftPM package (Command Line Tools are enough).
#
#   ./scripts/build-app.sh
#
# Environment:
#   UNIVERSAL=1             build arm64 + x86_64 and merge them with lipo
#   CONFIGURATION=debug     build configuration (default: release)
#   CODESIGN_IDENTITY="…"   sign with this identity (plus a secure timestamp) instead of ad-hoc "-"
#   NOTARY_PROFILE=name     notarize and staple the app; needs a Developer ID CODESIGN_IDENTITY and
#                           a profile saved with `xcrun notarytool store-credentials name …`
#   VERSION=1.2.3           override CFBundleShortVersionString
#   BUILD_NUMBER=42         override CFBundleVersion
#
# Every build, ad-hoc or not, is signed with the hardened runtime (no entitlements needed), and the
# script fails if the signature lacks it. Without it, any process running as the user could inject a
# library (DYLD_INSERT_LIBRARIES) and inherit the app's Full Disk Access and Keychain permissions.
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

if [[ -n "${NOTARY_PROFILE:-}" && "$SIGN_IDENTITY" == "-" ]]; then
  echo "error: NOTARY_PROFILE needs CODESIGN_IDENTITY=\"Developer ID Application: …\" (ad-hoc builds can't be notarized)" >&2
  exit 2
fi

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
# Hardened runtime in both cases: CODESIGN_IDENTITY only changes the signer (and adds a timestamp).
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  log "Signing ad-hoc (hardened runtime)"
  codesign --force --options runtime --sign - "$APP"
else
  log "Signing with \"$SIGN_IDENTITY\" (hardened runtime)"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
# Captured first, not piped into `grep -q`: an early grep exit could SIGPIPE codesign under pipefail.
SIGNATURE_INFO="$(codesign --display --verbose=2 "$APP" 2>&1)"
if ! grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' <<<"$SIGNATURE_INFO"; then
  echo "error: $APP is not signed with the hardened runtime:" >&2
  grep '^CodeDirectory' <<<"$SIGNATURE_INFO" >&2 || true
  exit 1
fi

# --- Notarize (optional) --------------------------------------------------------
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  NOTARY_DIR="$(mktemp -d -t geminiusagebar-notary)"
  trap 'rm -rf "$NOTARY_DIR"' EXIT
  NOTARY_ZIP="$NOTARY_DIR/$APP_NAME.zip"
  ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
  log "Notarizing with profile \"$NOTARY_PROFILE\" (this can take a few minutes)"
  # notarytool's exit status is not relied on: the JSON status decides, and stapling fails without a ticket.
  NOTARY_RESULT="$(xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)" || true
  NOTARY_STATUS="$(plutil -extract status raw -o - - <<<"$NOTARY_RESULT" 2>/dev/null)" || NOTARY_STATUS=""
  if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
    echo "error: notarization did not succeed (status: ${NOTARY_STATUS:-unknown})" >&2
    # The JSON result holds only the submission id, status and message (no credentials).
    if [[ -n "$NOTARY_RESULT" ]]; then
      printf '       %s\n' "$NOTARY_RESULT" >&2
    fi
    NOTARY_ID="$(plutil -extract id raw -o - - <<<"$NOTARY_RESULT" 2>/dev/null)" || NOTARY_ID=""
    if [[ -n "$NOTARY_ID" ]]; then
      echo "       details: xcrun notarytool log $NOTARY_ID --keychain-profile \"$NOTARY_PROFILE\"" >&2
    fi
    exit 1
  fi
  log "Stapling the notarization ticket"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
fi

ARCHS="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
VERSION_STRING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
log "Built $APP (version $VERSION_STRING, $ARCHS)"
echo "$APP"
