#!/usr/bin/env bash
# Builds GeminiUsageBar.app and installs it into /Applications (or ~/Applications when
# /Applications is not writable), replacing and relaunching a running copy.
#
#   ./scripts/install.sh
#
# Environment:
#   INSTALL_DIR=/path       install somewhere else
#   (plus everything scripts/build-app.sh accepts: UNIVERSAL, CODESIGN_IDENTITY, …)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="GeminiUsageBar"
SOURCE_APP="$ROOT/dist/$APP_NAME.app"

log() { printf '==> %s\n' "$*"; }

"$ROOT/scripts/build-app.sh"

if [[ -n "${INSTALL_DIR:-}" ]]; then
  DEST_DIR="$INSTALL_DIR"
elif [[ -w /Applications ]]; then
  DEST_DIR="/Applications"
else
  DEST_DIR="$HOME/Applications"
fi
mkdir -p "$DEST_DIR"
DEST="$DEST_DIR/$APP_NAME.app"

# Quit a running copy. The app handles SIGTERM like ⌘Q (NSApp.terminate), so no Apple Events
# (and no Automation permission prompt) are needed.
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
  log "Quitting the running $APP_NAME"
  pkill -TERM -x "$APP_NAME" || true
  for _ in $(seq 1 50); do
    pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
    sleep 0.1
  done
  if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    pkill -KILL -x "$APP_NAME" || true
  fi
fi

log "Installing to $DEST"
rm -rf "$DEST"
ditto "$SOURCE_APP" "$DEST"

log "Launching $DEST"
open "$DEST"
echo "Installed $DEST — look for the sparkle in the menu bar (⌥⌘G toggles the popover)."
