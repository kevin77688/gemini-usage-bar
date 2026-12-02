#!/usr/bin/env bash
# Packages dist/GeminiUsageBar.app into a drag-to-install disk image:
#
#   dist/GeminiUsageBar-<version>.dmg          GeminiUsageBar.app + a shortcut to /Applications
#   dist/GeminiUsageBar-<version>.dmg.sha256   its SHA-256 (`shasum -a 256 -c` format)
#
#   ./scripts/make-dmg.sh            package the app that is already in dist/
#   BUILD=1 ./scripts/make-dmg.sh    build it first with scripts/build-app.sh (`make dmg` does this)
#
# Environment:
#   BUILD=1                 run scripts/build-app.sh first (it reads VERSION, BUILD_NUMBER, …)
#   CODESIGN_IDENTITY="…"   also sign the disk image with this Developer ID identity
#   NOTARY_PROFILE=name     notarize and staple the disk image (needs a Developer ID identity)
#
# Nothing here launches the app or any part of it: the image is checked by mounting it read-only
# and verifying the app's signature.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="GeminiUsageBar"
VOLUME_NAME="Gemini Usage Bar"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

log() { printf '==> %s\n' "$*"; }

if [[ -n "${NOTARY_PROFILE:-}" && "$SIGN_IDENTITY" == "-" ]]; then
  echo "error: NOTARY_PROFILE needs CODESIGN_IDENTITY=\"Developer ID Application: …\" (ad-hoc builds can't be notarized)" >&2
  exit 2
fi

if [[ "${BUILD:-0}" == "1" ]]; then
  "$ROOT/scripts/build-app.sh"
fi
if [[ ! -d "$APP" ]]; then
  echo "error: $APP does not exist; run \`make app\` first (or BUILD=1 $0)" >&2
  exit 1
fi

# Package only a bundle whose signature is intact: a broken one would fail to open after download.
codesign --verify --deep --strict "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
if [[ ! "$VERSION" =~ ^[0-9A-Za-z.+-]+$ ]]; then
  echo "error: unexpected version string \"$VERSION\" in $APP" >&2
  exit 1
fi
ARCHS="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
DMG="$DIST/$APP_NAME-$VERSION.dmg"
CHECKSUM="$DMG.sha256"

WORK="$(mktemp -d -t geminiusagebar-dmg)"
MOUNT=""
cleanup() {
  if [[ -n "$MOUNT" && -d "$MOUNT" ]]; then
    hdiutil detach "$MOUNT" -quiet -force >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# --- Stage ----------------------------------------------------------------------
log "Staging $APP_NAME.app ($VERSION, $ARCHS)"
STAGING="$WORK/staging"
mkdir -p "$STAGING"
ditto "$APP" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"

# --- Create -----------------------------------------------------------------------
# HFS+ and UDZO (zlib) open on every macOS the app supports. `hdiutil create` sometimes fails with
# "Resource busy" on CI machines (a Spotlight or antivirus scan of the new volume), so retry.
rm -f "$DMG" "$CHECKSUM"
log "Creating $DMG"
for ATTEMPT in 1 2 3 4 5; do
  if hdiutil create -quiet -volname "$VOLUME_NAME" -srcfolder "$STAGING" -fs HFS+ \
       -format UDZO -imagekey zlib-level=9 -ov "$DMG"; then
    break
  fi
  if [[ "$ATTEMPT" == 5 ]]; then
    echo "error: hdiutil create failed 5 times" >&2
    exit 1
  fi
  log "hdiutil create failed (attempt $ATTEMPT); retrying"
  sleep $((ATTEMPT * 2))
done

# --- Sign and notarize (optional) ----------------------------------------------------
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  log "Signing the disk image with \"$SIGN_IDENTITY\""
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  codesign --verify --verbose=2 "$DMG"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  log "Notarizing the disk image with profile \"$NOTARY_PROFILE\" (this can take a few minutes)"
  NOTARY_RESULT="$(xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)" || true
  NOTARY_STATUS="$(plutil -extract status raw -o - - <<<"$NOTARY_RESULT" 2>/dev/null)" || NOTARY_STATUS=""
  if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
    echo "error: notarization did not succeed (status: ${NOTARY_STATUS:-unknown})" >&2
    [[ -n "$NOTARY_RESULT" ]] && printf '       %s\n' "$NOTARY_RESULT" >&2
    exit 1
  fi
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
fi

# --- Check ------------------------------------------------------------------------
log "Verifying the image"
hdiutil verify -quiet "$DMG"
MOUNT="$WORK/mount"
mkdir -p "$MOUNT"
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -quiet -mountpoint "$MOUNT"
MOUNTED_APP="$MOUNT/$APP_NAME.app"
[[ -d "$MOUNTED_APP" ]] || { echo "error: $APP_NAME.app is missing from the image" >&2; exit 1; }
[[ "$(readlink "$MOUNT/Applications")" == "/Applications" ]] \
  || { echo "error: the Applications shortcut is missing from the image" >&2; exit 1; }
codesign --verify --deep --strict "$MOUNTED_APP"
MOUNTED_INFO="$(codesign --display --verbose=2 "$MOUNTED_APP" 2>&1)"
if ! grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' <<<"$MOUNTED_INFO"; then
  echo "error: the app in the image is not signed with the hardened runtime" >&2
  exit 1
fi
hdiutil detach "$MOUNT" -quiet
MOUNT=""

# --- Checksum ---------------------------------------------------------------------
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" >"$(basename "$CHECKSUM")")
SIZE="$(du -h "$DMG" | awk '{print $1}')"
log "Built $DMG ($SIZE, $ARCHS)"
cat "$CHECKSUM"
echo "$DMG"
