#!/bin/bash
# Packs the Yuedu Mac app as a disk image people download, outside the Mac App Store.
#
# Usage: scripts/mac_dmg.sh archive|pack|check|update <output folder>
#   archive  Builds the Release app into <output>/YueduReader.xcarchive. Needs no certificate, so
#            the build and its packages' tools never run beside one.
#   pack     Signs the archived app, puts it in <output>/Yuedu-Reader-Mac-<version>.dmg, signs that,
#            has Apple notarize it and staples the ticket. Writes the release's tag to <output>/tag
#            and the update feed that offers the image to installed apps to <output>/feed.
#   check    Installs the app from the image as a reader would, opens it, imports a book and turns
#            a page. Pictures go to <output>/check. Needs a Mac nobody is using: it types.
#   update   Installs an older copy of the app, has it update itself to the image through 檢查更新…,
#            and compares what is installed then with the app in the image. After `check`, whose
#            book the updated app must still have.
#
# `pack` reads the signing from the environment. Without MAC_SIGN_IDENTITY it signs ad hoc: the
# image opens on the Mac that made it, and Gatekeeper refuses it on every other one.
#   MAC_SIGN_IDENTITY  the "Developer ID Application" identity in the keychain
#   MAC_PROFILE        its provisioning profile with the app's iCloud container (mac_dmg/profile.py)
#   NOTARY_KEY         path of the App Store Connect API key (.p8)
#   NOTARY_KEY_ID      that key's id
#   NOTARY_ISSUER      the team's issuer id
#   UPDATE_PRIVATE_KEY the key updates are signed with; SUPublicEDKey in Targets/YueduMac/Info.plist
#                      is its other half. Without it the build trusts a key made for it alone.
# SPM_PACKAGES names the folder packages are checked out in (<output>/packages by default).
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
SPM_PACKAGES="${SPM_PACKAGES:-$OUT/packages}"
RELEASES="https://github.com/CHANG-JUI-LIN/Yuedu-reader/releases"
# Where `update` serves the image and its feed on this Mac.
TEST_PORT=8377
TEST_SITE="http://localhost:$TEST_PORT"

plist() { /usr/libexec/PlistBuddy -c "Print $2" "$1/Contents/Info.plist"; }

archive() {
  rm -rf "$ARCHIVE"
  if ! xcodebuild -project Yuedu-Reader.xcodeproj -scheme 'Yuedu Mac' -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
    -clonedSourcePackagesDirPath "$SPM_PACKAGES" -skipMacroValidation -skipPackagePluginValidation \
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

# The app trusts updates signed with the key given, or else with one made here: that build is for
# trying, and no release can update it. Leaves the key in UPDATE_PRIVATE_KEY for the feed.
trust_update_key() {
  local app="$1" public
  if [[ -n "${UPDATE_PRIVATE_KEY:-}" ]]; then
    public="$(swift scripts/mac_dmg/update_key.swift public <<< "$UPDATE_PRIVATE_KEY")"
    if [[ "$(plist "$app" SUPublicEDKey 2>/dev/null)" != "$public" ]]; then
      echo "!! SUPublicEDKey in Targets/YueduMac/Info.plist is not this update key's public half: $public"
      exit 1
    fi
  else
    UPDATE_PRIVATE_KEY="$(swift scripts/mac_dmg/update_key.swift make)"
    public="$(swift scripts/mac_dmg/update_key.swift public <<< "$UPDATE_PRIVATE_KEY")"
    plutil -replace SUPublicEDKey -string "$public" "$app/Contents/Info.plist"
    echo "no update key given: this build trusts one made for it alone"
  fi
}

# Signs an app with the code nested in it, innermost first. `sign` and `entitlements` are pack's.
sign_app() {
  local app="$1" sparkle="$1/Contents/Frameworks/Sparkle.framework"
  codesign "${sign[@]}" "$sparkle/Versions/B/XPCServices/Installer.xpc" \
    "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app"
  codesign "${sign[@]}" "$sparkle"
  codesign "${sign[@]}" "${entitlements[@]}" "$app"
  codesign --verify --deep --strict --verbose=2 "$app"
}

# Writes the feed that offers the image, downloaded from the address given, into a folder.
write_feed() {
  local dmg="$1" folder="$2" address="$3" notes
  notes="Technotes/ReleaseNotes/mac-$(plist "$OUT/$APP_NAME" CFBundleShortVersionString).md"
  rm -rf "$folder"
  mkdir -p "$folder"
  cp "$dmg" "$folder/"
  # A release has its notes; a build made to try the packing may come before them.
  [[ ! -f "$notes" ]] || cp "$notes" "$folder/$(basename "$dmg" .dmg).md"
  "$SPM_PACKAGES/artifacts/sparkle/Sparkle/bin/generate_appcast" --ed-key-file - \
    --download-url-prefix "$address/" --embed-release-notes --maximum-deltas 0 --link "$RELEASES" \
    "$folder" <<< "$UPDATE_PRIVATE_KEY"
  # The tool can end well without a signature, which every installed app would refuse.
  grep -q 'sparkle:edSignature=' "$folder/appcast.xml" || { echo "!! the feed has no signature"; exit 1; }
  cat "$folder/appcast.xml"
}

pack() {
  local identity="${MAC_SIGN_IDENTITY:-}" app="$OUT/$APP_NAME" sign entitlements
  if [[ -n "$identity" ]]; then
    : "${MAC_PROFILE:?}" "${NOTARY_KEY:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER:?}"
    sign=(--force --timestamp --options runtime --sign "$identity")
    entitlements=(--entitlements Targets/YueduMac/YueduMac-DeveloperID.entitlements)
  else
    # Without iCloud, which an ad hoc signature may not claim: this build sees nobody's Pro. And
    # without the hardened runtime, which loads a framework only from the app's own team.
    sign=(--force --sign -)
    entitlements=(--preserve-metadata=entitlements)
  fi

  rm -rf "$app"
  ditto "$ARCHIVE/Products/Applications/$APP_NAME" "$app"
  # The update framework's downloader is for apps that may not use the network themselves.
  rm -rf "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc"
  # Sparkle is the one piece of code nested in the app; `sign_app` knows its parts.
  local nested
  nested="$(find "$app/Contents" -name Sparkle.framework -prune -o \
    \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' -o -name '*.xpc' \) -print)"
  if [[ -n "$nested" ]]; then
    echo "!! the app holds nested code, which this script does not sign yet:"
    echo "$nested"
    exit 1
  fi
  trust_update_key "$app"
  [[ -z "$identity" ]] || cp "$MAC_PROFILE" "$app/Contents/embedded.provisionprofile"
  sign_app "$app"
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

  local version build tag older="$OUT/older/$APP_NAME"
  version="$(plist "$app" CFBundleShortVersionString)"
  build="$(plist "$app" CFBundleVersion)"
  tag="mac-v$version-$build"
  echo "$tag" > "$OUT/tag"
  write_feed "$dmg" "$OUT/feed" "$RELEASES/download/$tag"

  # What `update` starts from: this app one build older, looking for updates on this Mac. Signed
  # here, while the certificate is at hand.
  write_feed "$dmg" "$OUT/update-site" "$TEST_SITE" > /dev/null
  rm -rf "$OUT/older"
  mkdir -p "$OUT/older"
  ditto "$app" "$older"
  plutil -replace CFBundleVersion -string "$((build - 1))" "$older/Contents/Info.plist"
  plutil -replace SUFeedURL -string "$TEST_SITE/appcast.xml" "$older/Contents/Info.plist"
  plutil -replace NSAppTransportSecurity -json '{"NSAllowsLocalNetworking": true}' "$older/Contents/Info.plist"
  sign_app "$older"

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

# Whether the app shows a button with this title, in any of its windows; `press` as the second
# argument presses it.
button() {
  osascript -l JavaScript - "$BUNDLE_ID" "$1" "${2:-}" 2> "$OUT/check/button.log" <<'JS'
function run([bundle, title, action]) {
  const find = (element) => {
    for (const child of element.uiElements()) {
      if (child.role() === "AXButton" && child.title() === title) return child
      const found = find(child)
      if (found) return found
    }
    return null
  }
  for (const window of Application("System Events").processes.whose({ bundleIdentifier: bundle })[0].windows()) {
    const found = find(window)
    if (!found) continue
    if (action === "press") found.actions["AXPress"].perform()
    return
  }
  throw new Error("no button " + title)
}
JS
}
# The hash a signature covers the whole app with.
code_hash() { codesign --display --verbose=4 "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
installed_build() { [[ "$(plist "/Applications/$APP_NAME" CFBundleVersion 2>/dev/null)" == "$1" ]]; }

update() {
  local app="/Applications/$APP_NAME" build server
  build="$(plist "$OUT/$APP_NAME" CFBundleVersion)"
  BUNDLE_ID="$(plist "$OUT/$APP_NAME" CFBundleIdentifier)"
  mkdir -p "$OUT/check"
  rm -rf "$app"
  ditto "$OUT/older/$APP_NAME" "$app"
  python3 -m http.server "$TEST_PORT" --bind localhost --directory "$OUT/update-site" > "$OUT/check/update-server.log" 2>&1 &
  server=$!
  # shellcheck disable=SC2064 # The server's id as it is now.
  trap "kill $server" EXIT

  open "$app" --args -AppleLanguages '(zh-Hant)' -AppleLocale zh_TW
  until_true "the older app's window" has_windows 1
  echo "installed build $(plist "$app" CFBundleVersion)"
  osascript -e "tell application \"System Events\" to tell (first process whose bundle identifier is \"$BUNDLE_ID\")
    set frontmost to true
    click menu item \"檢查更新…\" of menu 1 of menu bar item 2 of menu bar 1
  end tell"
  until_true "the update's window" button "安裝更新項目"
  shot 7-update-offered
  button "安裝更新項目" press
  until_true "the update to be ready" button "安裝並重新啟動"
  shot 8-update-ready
  button "安裝並重新啟動" press
  until_true "build $build in place of the older one" installed_build "$build"
  until_true "the updated app's window" has_windows 1
  sleep 4
  shot 9-updated

  osascript -e "tell application id \"$BUNDLE_ID\" to quit"
  until_true "the app to quit" gone
  # Not --strict: the image hides the app's name extension in Finder information, which the
  # installed copy keeps and --strict refuses. Gatekeeper does not mind it.
  codesign --verify --deep "$app"
  spctl --assess --verbose=4 --type execute "$app"
  if [[ "$(code_hash "$app")" != "$(code_hash "$OUT/$APP_NAME")" ]]; then
    echo "!! the installed app is not the one in the image"
    exit 1
  fi
  echo "updated itself to build $build, the same app as in the image"
}

case "$COMMAND" in
  archive | pack | check | update) "$COMMAND" ;;
  *) echo "unknown command: $COMMAND"; exit 64 ;;
esac
