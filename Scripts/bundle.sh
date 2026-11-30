#!/usr/bin/env bash
#
# Assembles Winnow.app from the SwiftPM build.
#
# SwiftPM produces a bare executable, and a menu bar app needs a bundle: the
# Info.plist is what carries LSUIElement (no Dock icon) and the bundle
# identifier that macOS files TCC permissions under. Without the bundle the
# app still runs, but it appears in the Dock and its Full Disk Access grant
# cannot be remembered.
#
# Usage: Scripts/bundle.sh [--configuration debug|release] [--open]

set -euo pipefail

CONFIGURATION=release
OPEN_AFTER=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration) CONFIGURATION="$2"; shift 2 ;;
    --open)          OPEN_AFTER=true; shift ;;
    -h|--help)       sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="$(sed -n 's/.*version: "\([^"]*\)".*/\1/p' Sources/WinnowCLI/Winnow.swift | head -1)"
VERSION="${VERSION:-0.0.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

echo "==> building WinnowApp ($CONFIGURATION)"
swift build -c "$CONFIGURATION" --product WinnowApp

BUILD_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"
APP="$ROOT/dist/Winnow.app"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BUILD_DIR/WinnowApp" "$APP/Contents/MacOS/Winnow"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" \
  Resources/Info.plist > "$APP/Contents/Info.plist"

# A bundle with no signature at all is refused by Gatekeeper on first launch.
# Ad hoc signing is enough for a local build; a release goes out with a
# Developer ID identity and notarisation instead.
# Signed with a real identity when the keychain has one. It matters locally,
# not just for release: macOS ties a Full Disk Access grant to the app's
# signature, and an ad hoc signature is different on every build, so each
# rebuild silently lost the grant and the app went back to not being able to
# read the Trash. Set WINNOW_SIGN_IDENTITY to choose one, or to "-" for ad hoc.
IDENTITY="${WINNOW_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  for kind in "Developer ID Application" "Apple Development"; do
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
      | awk -v kind="$kind" 'index($0, kind) { print $2; exit }')"
    [[ -n "$IDENTITY" ]] && break
  done
fi
IDENTITY="${IDENTITY:--}"

if [[ "$IDENTITY" == "-" ]]; then
  echo "==> signing (ad hoc; Full Disk Access will not survive a rebuild)"
else
  echo "==> signing (identity ${IDENTITY:0:8}…)"
fi
codesign --force --sign "$IDENTITY" --timestamp=none "$APP" >/dev/null 2>&1 \
  || { echo "    signing with that identity failed; falling back to ad hoc"
       codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 \
         || echo "    codesign failed; the app will still run locally"; }

echo "==> done: $APP"
if $OPEN_AFTER; then
  pkill -x Winnow 2>/dev/null || true
  open "$APP"
fi
