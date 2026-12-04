#!/usr/bin/env bash
#
# Builds a release: a universal Winnow.app and `winnow` CLI, signed with a
# Developer ID, notarized, the app stapled, each zipped into dist/release/.
#
# Needs a "Developer ID Application" identity in the keychain, and App Store
# Connect API credentials for notarytool in the environment, either
#   WINNOW_NOTARY_KEY       path to an AuthKey_XXXXXXXXXX.p8
#   WINNOW_NOTARY_KEY_ID    that key's ID
#   WINNOW_NOTARY_ISSUER    the issuer ID
# or
#   WINNOW_NOTARY_PROFILE   a profile saved by `xcrun notarytool store-credentials`.
# Nothing secret is read from or written to the repository.
#
# Usage: Scripts/release.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail() { echo "error: $*" >&2; exit 1; }

VERSION="$(sed -n 's/.*version: "\([^"]*\)".*/\1/p' Sources/WinnowCLI/Winnow.swift | head -1)"
[[ -n "$VERSION" ]] || fail "no version in Sources/WinnowCLI/Winnow.swift"
BUILD="$(git rev-list --count HEAD)"

# A release is built from a commit, so the build number names exactly what
# went into it.
[[ -z "$(git status --porcelain)" ]] || fail "uncommitted changes; commit first"

IDENTITY="${WINNOW_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | awk '/Developer ID Application/ { print $2; exit }')}"
[[ -n "$IDENTITY" ]] || fail "no Developer ID Application identity in the keychain"

if [[ -n "${WINNOW_NOTARY_PROFILE:-}" ]]; then
  NOTARY=(--keychain-profile "$WINNOW_NOTARY_PROFILE")
elif [[ -n "${WINNOW_NOTARY_KEY:-}" && -n "${WINNOW_NOTARY_KEY_ID:-}" && -n "${WINNOW_NOTARY_ISSUER:-}" ]]; then
  NOTARY=(--key "$WINNOW_NOTARY_KEY" --key-id "$WINNOW_NOTARY_KEY_ID" --issuer "$WINNOW_NOTARY_ISSUER")
else
  fail "no notary credentials; see the top of this script"
fi

echo "==> building $VERSION ($BUILD), universal"
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}" --product WinnowApp
swift build -c release "${ARCHS[@]}" --product winnow
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)"

OUT="$ROOT/dist/release"
rm -rf "$OUT"
mkdir -p "$OUT"

APP="$OUT/Winnow.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/WinnowApp" "$APP/Contents/MacOS/Winnow"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" \
  Resources/Info.plist > "$APP/Contents/Info.plist"
cp "$BIN/winnow" "$OUT/winnow"

# Hardened runtime and a secure timestamp: both are required for
# notarization. Neither binary needs an entitlement.
echo "==> signing (identity ${IDENTITY:0:8}…)"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$OUT/winnow"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=1 "$APP"

notarize() {
  local zip="$1" result status id
  echo "==> notarizing $(basename "$zip")"
  result="$(xcrun notarytool submit "$zip" "${NOTARY[@]}" --wait --output-format json)"
  status="$(plutil -extract status raw - <<<"$result")"
  id="$(plutil -extract id raw - <<<"$result")"
  if [[ "$status" != "Accepted" ]]; then
    xcrun notarytool log "$id" "${NOTARY[@]}" >&2 || true
    fail "notarization of $(basename "$zip") ended as $status"
  fi
}

APP_ZIP="$OUT/Winnow-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$APP_ZIP"
notarize "$APP_ZIP"
# Stapled, so Gatekeeper can check the app without asking Apple; zipped again
# so the download carries the ticket.
xcrun stapler staple "$APP"
rm "$APP_ZIP"
ditto -c -k --keepParent "$APP" "$APP_ZIP"
spctl --assess --type execute --verbose=1 "$APP"

# A bare executable cannot hold a stapled ticket; Gatekeeper finds its
# notarization online the first time it runs.
CLI_ZIP="$OUT/winnow-cli-$VERSION.zip"
ditto -c -k "$OUT/winnow" "$CLI_ZIP"
notarize "$CLI_ZIP"

(cd "$OUT" && shasum -a 256 ./*.zip | sed 's| \./| |' > SHA256SUMS)
echo "==> done"
cat "$OUT/SHA256SUMS"
