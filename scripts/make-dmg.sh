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
#   GUB_DMG_FORCE_HDIUTIL=1 mount the image for the check with `hdiutil attach` even where
#                           `diskutil image attach` exists (exercises the older-macOS path)
#
# Nothing here launches the app or any part of it: the image is checked by mounting it read-only
# (`diskutil image attach` where the system has it, `hdiutil attach` otherwise, or as a fallback
# when the diskutil attach fails) and verifying the app's signature.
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

# --- Mounting helpers -------------------------------------------------------------
# macOS 27 deprecates `hdiutil attach` and `hdiutil detach` in favour of `diskutil image attach` and
# `diskutil eject`. Older systems (possibly the macos-26 CI runner) lack `diskutil image` or some of
# its options, so probe for exactly the options used below instead of comparing version numbers.
# The probe reads the help text, not the status: diskutil exits 0 for unknown `image` subcommands.
pick_attach_tool() {
  local help=""
  if [[ "${GUB_DMG_FORCE_HDIUTIL:-0}" != "1" ]]; then
    help="$(diskutil image attach --help 2>&1)" || help=""
  fi
  if [[ "$help" == *--readOnly* && "$help" == *--mountOptions* && "$help" == *--mountPoint* ]]; then
    echo diskutil
  else
    echo hdiutil
  fi
}

# Mounts $DMG read-only at $MOUNT, hidden from the Finder.
attach_image() {
  if [[ "$ATTACH_TOOL" == "diskutil" ]]; then
    diskutil image attach --readOnly --mountOptions nobrowse --mountPoint "$MOUNT" "$DMG" >/dev/null
  else
    hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -quiet -mountpoint "$MOUNT"
  fi
}

# Detaches the image mounted at, or attached as, $1 (a mount point or a /dev node). With "force"
# (cleanup only), busy volumes are unmounted anyway.
detach_image() {
  local target="$1" force="${2:-}"
  if [[ "$ATTACH_TOOL" == "hdiutil" ]]; then
    hdiutil detach "$target" -quiet ${force:+-force}
    return
  fi
  if [[ -n "$force" ]]; then
    # `diskutil eject` can't be forced, and once its volume is unmounted a mount point no longer
    # names the device, so resolve the whole disk before unmounting.
    if [[ "$target" != /dev/* ]]; then
      target="/dev/$(diskutil info -plist "$target" | plutil -extract ParentWholeDisk raw -o - -)" \
        || return 1
    fi
    diskutil unmountDisk force "$target" >/dev/null || true
  fi
  diskutil eject "$target" >/dev/null
}

# Whole-disk devices (disk4 …) attached from the image file $1, mounted or not, one per line.
# `hdiutil info` is not deprecated and lists images attached by either tool.
attached_devices() {
  local physical
  physical="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
  { hdiutil info 2>/dev/null || true; } | IMAGE="$1" PHYSICAL="$physical" awk '
    /^=+$/ { ours = 0; next }
    /^image-(path|alias) +: / {
      sub(/^image-(path|alias) +: /, "")
      if ($0 == ENVIRON["IMAGE"] || $0 == ENVIRON["PHYSICAL"]) ours = 1
      next
    }
    ours && $1 ~ /^\/dev\/disk[0-9]+$/ { print substr($1, 6) }'
}

# True while a volume is mounted at $1 (its root is then on another device than its parent).
is_mount_point() {
  [[ -d "$1" && "$(stat -f %d "$1" 2>/dev/null)" != "$(stat -f %d "$1/.." 2>/dev/null)" ]]
}

WORK="$(mktemp -d -t geminiusagebar-dmg)"
MOUNT=""            # set from just before the attach until the image is detached again
ATTACH_TOOL=""
ATTACHED_BEFORE=""  # devices already attached from $DMG's path before the check (normally none)

# After a check stopped with the image attached, or halfway through attaching it (a device with or
# without a mounted volume): detaches every device this run attached from $DMG, then whatever is
# still mounted at $MOUNT in case `hdiutil info` could not name it. Fails while $MOUNT is still a
# mount point.
detach_leftovers() {
  local dev
  for dev in $(attached_devices "$DMG"); do
    if [[ " $ATTACHED_BEFORE " != *" $dev "* ]]; then
      detach_image "/dev/$dev" force >/dev/null 2>&1 || true
    fi
  done
  if is_mount_point "$MOUNT"; then
    detach_image "$MOUNT" force >/dev/null 2>&1 || true
  fi
  ! is_mount_point "$MOUNT"
}

cleanup() {
  if [[ -n "$MOUNT" ]] && ! detach_leftovers; then
    # Never `rm -rf` through a mounted volume.
    echo "warning: could not unmount $MOUNT; leaving $WORK in place" >&2
    return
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
# macOS 27 calls `hdiutil create` deprecated too (-quiet hides the notice), but its replacement,
# `diskutil image create from`, makes an APFS volume from a folder and has no zlib level, so it
# can't produce this image; keep hdiutil here.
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
# `hdiutil verify` is not deprecated, and `diskutil image` has no counterpart.
log "Verifying the image"
hdiutil verify -quiet "$DMG"
ATTACH_TOOL="$(pick_attach_tool)"
ATTACHED_BEFORE="$(attached_devices "$DMG" | tr '\n' ' ')"
MOUNT="$WORK/mount"
mkdir -p "$MOUNT"
log "Mounting it read-only ($ATTACH_TOOL)"
if ! attach_image; then
  [[ "$ATTACH_TOOL" == "diskutil" ]] || exit 1
  # The probe can't tell whether every option works on this system (an older macOS, such as the
  # CI runner's): fall back once to the `hdiutil attach` that always worked there.
  log "diskutil image attach failed; mounting with hdiutil instead"
  if ! detach_leftovers; then
    echo "error: could not undo the failed attach at $MOUNT" >&2
    exit 1
  fi
  ATTACH_TOOL=hdiutil
  attach_image
fi
# The whole disk behind the volume: once a detach attempt has unmounted the volume, $MOUNT no
# longer names the image, so the detach below (and its retries) targets the device.
DETACH_TARGET="$MOUNT"
DEVICE="$(diskutil info -plist "$MOUNT" 2>/dev/null | plutil -extract ParentWholeDisk raw -o - - 2>/dev/null)" || DEVICE=""
if [[ "$DEVICE" =~ ^disk[0-9]+$ ]]; then
  DETACH_TARGET="/dev/$DEVICE"
fi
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
# Unmounting right after the checks can briefly fail while something still has the volume open.
for ATTEMPT in 1 2 3; do
  if detach_image "$DETACH_TARGET"; then
    break
  fi
  if [[ "$ATTEMPT" == 3 ]]; then
    echo "error: could not detach the image ($DETACH_TARGET, mounted at $MOUNT)" >&2
    exit 1
  fi
  log "Detaching the image failed (attempt $ATTEMPT); retrying"
  sleep "$ATTEMPT"
done
MOUNT=""

# --- Checksum ---------------------------------------------------------------------
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" >"$(basename "$CHECKSUM")")
SIZE="$(du -h "$DMG" | awk '{print $1}')"
log "Built $DMG ($SIZE, $ARCHS)"
cat "$CHECKSUM"
echo "$DMG"
