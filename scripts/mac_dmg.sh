#!/bin/bash
# Packs the Yuedu Mac app as a disk image people download, outside the Mac App Store.
#
# Usage: scripts/mac_dmg.sh archive|pack|check <output folder>
#   archive  Builds the Release app into <output>/YueduReader.xcarchive. Needs no certificate, so
#            the build and its packages' tools never run beside one.
#   pack     Signs the archived app, puts it in <output>/Yuedu-Reader-Mac-<version>.dmg, signs that,
#            has Apple notarize it and staples the ticket.
#   check    Installs the app from the image as a reader would, opens it, imports a book and turns
#            a page. Pictures go to <output>/check. Needs a Mac nobody is using: it types.
#
# `pack` reads the signing from the environment. Without MAC_SIGN_IDENTITY it signs ad hoc: the
# image opens on the Mac that made it, and Gatekeeper refuses it on every other one.
#   MAC_SIGN_IDENTITY  the "Developer ID Application" identity in the keychain
#   MAC_PROFILE        its provisioning profile with the app's iCloud container (mac_dmg/profile.py)
#   NOTARY_KEY         path of the App Store Connect API key (.p8)
#   NOTARY_KEY_ID      that key's id
#   NOTARY_ISSUER      the team's issuer id
#
# How a release is made: Technotes/MacRelease.md.
set -euo pipefail

cd "$(dirname "$0")/.."
COMMAND="${1:-}" OUT="${2:-}"
if [[ -z "$COMMAND" || -z "$OUT" ]]; then
  sed -n '2,/^set -euo/p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'
  exit 64
fi
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
ARCHIVE="$OUT/YueduReader.xcarchive"
APP_NAME="閱讀.app"

plist() { /usr/libexec/PlistBuddy -c "Print $2" "$1/Contents/Info.plist"; }

archive() {
  local packages=()
  [[ -n "${SPM_PACKAGES:-}" ]] && packages=(-clonedSourcePackagesDirPath "$SPM_PACKAGES")
  rm -rf "$ARCHIVE"
  if ! xcodebuild -project Yuedu-Reader.xcodeproj -scheme 'Yuedu Mac' -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
    ${packages[@]+"${packages[@]}"} -skipMacroValidation -skipPackagePluginValidation \
    archive > "$OUT/archive.log" 2>&1; then
    grep -E 'error:' "$OUT/archive.log" || tail -60 "$OUT/archive.log"
    exit 1
  fi
  local app="$ARCHIVE/Products/Applications/$APP_NAME"
  echo "$(plist "$app" CFBundleShortVersionString) ($(plist "$app" CFBundleVersion)) for $(lipo -archs "$app/Contents/MacOS/YueduReader")"
}

# Prints Apple's log whatever the verdict: a warning in it is the next submission's error.
notarize() {
  local file="$1" result="$OUT/notarization.json" id status
  local key=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  # Exits 0 for a submission Apple refuses, so the verdict is read from the answer.
  xcrun notarytool submit "$file" "${key[@]}" --wait --timeout 60m --output-format json > "$result"
  id="$(plutil -extract id raw "$result")"
  status="$(plutil -extract status raw "$result")"
  echo "notarization $id: $status"
  xcrun notarytool log "$id" "${key[@]}" "$OUT/notarization-log.json"
  cat "$OUT/notarization-log.json"
  [[ "$status" == "Accepted" ]]
}

pack() {
  local identity="${MAC_SIGN_IDENTITY:-}" app="$OUT/$APP_NAME" sign
  if [[ -n "$identity" ]]; then
    : "${MAC_PROFILE:?}" "${NOTARY_KEY:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER:?}"
    sign=(--force --timestamp --options runtime --sign "$identity"
      --entitlements Targets/YueduMac/YueduMac-DeveloperID.entitlements)
  else
    # Without iCloud, which an ad hoc signature may not claim: this build sees nobody's Pro.
    sign=(--force --options runtime --sign - --preserve-metadata=entitlements)
  fi

  rm -rf "$app"
  ditto "$ARCHIVE/Products/Applications/$APP_NAME" "$app"
  # The app is one executable today. Code nested in it has to be signed before it, piece by piece.
  if [[ -n "$(find "$app/Contents" \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' -o -name '*.xpc' \) -print -quit)" ]]; then
    echo "!! the app holds nested code, which this script does not sign yet:"
    find "$app/Contents" \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' -o -name '*.xpc' \)
    exit 1
  fi
  [[ -z "$identity" ]] || cp "$MAC_PROFILE" "$app/Contents/embedded.provisionprofile"
  codesign "${sign[@]}" "$app"
  codesign --verify --strict --verbose=2 "$app"
  local signature
  signature="$(codesign --display --verbose=2 --entitlements - "$app" 2>&1)"
  echo "$signature"
  # Apple refuses an app that lets a debugger attach.
  if [[ "$signature" == *get-task-allow* ]]; then
    echo "!! the app is signed for debugging (get-task-allow)"
    exit 1
  fi
  # A release without it opens, and takes every reader for one without Pro.
  if [[ -n "$identity" && "$signature" != *com.apple.developer.icloud-services* ]]; then
    echo "!! the app is signed without iCloud"
    exit 1
  fi

  local dmg tools
  dmg="$OUT/Yuedu-Reader-Mac-$(plist "$app" CFBundleShortVersionString).dmg"
  tools="$(mktemp -d)"
  python3 -m venv "$tools"
  "$tools/bin/pip" install --quiet --disable-pip-version-check --no-deps --only-binary=:all: \
    --require-hashes -r scripts/mac_dmg/requirements.txt
  rm -f "$OUT"/*.dmg
  "$tools/bin/dmgbuild" -s scripts/mac_dmg/window.py -D app="$app" "$(plist "$app" CFBundleDisplayName)" "$dmg"
  rm -rf "$tools"
  hdiutil verify -quiet "$dmg"

  if [[ -n "$identity" ]]; then
    codesign --force --timestamp --sign "$identity" "$dmg"
    notarize "$dmg"
    xcrun stapler staple "$dmg"
    # What a Mac that downloaded the image asks: may it be opened, and may the app in it run?
    xcrun stapler validate "$dmg"
    spctl --assess --verbose=4 --type open --context context:primary-signature "$dmg"
    spctl --assess --verbose=4 --type execute "$app"
  else
    echo "signed ad hoc: for trying on this Mac only"
  fi
  (cd "$OUT" && shasum -a 256 "$(basename "$dmg")" | tee "$(basename "$dmg").sha256")
  ls -l "$dmg"
}

shot() { screencapture -x "$OUT/check/$1.png" || echo "!! no picture of $1"; }
windows() {
  osascript -e "tell application \"System Events\" to count windows of (first process whose bundle identifier is \"$BUNDLE_ID\")" 2>/dev/null || echo 0
}
# Polls for up to 30 s until the command given succeeds.
until_true() {
  local what="$1"
  shift
  for (( i = 0; i < 60; i++ )); do
    "$@" && return 0
    sleep 0.5
  done
  echo "!! still waiting for: $what"
  shot failed
  return 1
}
has_windows() { (( $(windows) >= $1 )); }
gone() { ! pgrep -xq YueduReader; }
key() { osascript -e "tell application \"System Events\" to $1"; }
# Double-clicks a point of the front window, given from its top left corner.
double_click() {
  osascript -l JavaScript - "$BUNDLE_ID" "$1" "$2" <<'JS'
ObjC.import("CoreGraphics")
function run([bundle, x, y]) {
  const app = Application("System Events").processes.whose({ bundleIdentifier: bundle })[0]
  const [left, top] = app.windows[0].position()
  const point = { x: left + Number(x), y: top + Number(y) }
  for (const click of [1, 2]) {
    for (const type of [$.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp]) {
      const event = $.CGEventCreateMouseEvent($(), type, point, $.kCGMouseButtonLeft)
      $.CGEventSetIntegerValueField(event, $.kCGMouseEventClickState, click)
      $.CGEventPost($.kCGHIDEventTap, event)
      delay(0.05)
    }
  }
}
JS
}

check() {
  local dmg volume book="Tests/iOS/yuedu appTests/Fixtures/MOBI/gutenberg-11.epub"
  dmg="$(ls "$OUT"/*.dmg)"
  rm -rf "$OUT/check"
  mkdir -p "$OUT/check"

  open "$dmg"
  volume="/Volumes/$(plist "$OUT/$APP_NAME" CFBundleDisplayName)"
  BUNDLE_ID="$(plist "$OUT/$APP_NAME" CFBundleIdentifier)"
  until_true "the image to mount" test -d "$volume/$APP_NAME"
  sleep 3 # Finder draws the window.
  shot 1-image
  ls -la "$volume"
  rm -rf "/Applications/$APP_NAME"
  ditto "$volume/$APP_NAME" "/Applications/$APP_NAME"
  osascript -e 'tell application "Finder" to close every window' || true
  hdiutil detach -quiet "$volume"

  open "/Applications/$APP_NAME" --args -AppleLanguages '(zh-Hant)' -AppleLocale zh_TW
  until_true "the library window" has_windows 1
  sleep 2
  shot 2-library

  # 匯入書籍… (⌘O), then the open panel's own 前往檔案夾 (/).
  cp "$book" "$HOME/Downloads/alice.epub"
  key 'keystroke "o" using command down'
  sleep 3
  shot 3-import
  key 'keystroke "/"'
  sleep 1
  key "keystroke \"$HOME/Downloads/alice.epub\""
  sleep 2
  key 'key code 36'
  sleep 2
  key 'key code 36'
  sleep 4
  shot 4-shelf
  # The shelf's one book: its cover is at the top left, beside the sidebar.
  double_click 300 190
  until_true "the book's window" has_windows 2
  sleep 4
  shot 5-book
  for _ in 1 2 3; do key 'key code 124'; done
  sleep 2
  shot 6-turned

  osascript -e "tell application id \"$BUNDLE_ID\" to quit"
  until_true "the app to quit" gone
  echo "installed, opened a book, turned pages and quit"
}

case "$COMMAND" in
  archive | pack | check) "$COMMAND" ;;
  *) echo "unknown command: $COMMAND"; exit 64 ;;
esac
