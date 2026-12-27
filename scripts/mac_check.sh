#!/bin/bash
# Opens a book in the Yuedu Mac app, runs steps on it, and keeps what the app logged and a picture
# of the screen at each `shot:<name>` step. The steps are `-mac-check-steps`' own, listed in
# Targets/YueduMac/MacReaderChecks.swift; the app is a Debug build.
#
# Usage: scripts/mac_check.sh <閱讀.app> <book.epub | -> <output folder> <steps> [launch arguments…]
#   The book is imported as a picked file is. `-` opens the shelf's most recently read book instead.
#   A folder of books is for the main window's steps, `-mac-check-pages`' own (MacMainWindowChecks.swift):
#   `@` in them is where the app finds that folder.
set -euo pipefail

APP="$1" BOOK="$2" OUT="$3" STEPS="$4"
shift 4
TIMEOUT=240

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")"
CONTAINER="$HOME/Library/Containers/$BUNDLE_ID/Data"
mkdir -p "$OUT"
LOG="$OUT/app.log"
: > "$LOG"
touch "$OUT/started"
swiftc -o "$OUT/press" "$(dirname "$0")/mac_check_press.swift"

# What a crash since then left: the reason, and the thread that crashed.
crashes() {
  local report found=1
  sleep 3
  while IFS= read -r report; do
    # Another app's report is not this one's.
    [[ "$(head -1 "$report")" == *"$(defaults read "$APP/Contents/Info.plist" CFBundleIdentifier)"* ]] || continue
    found=0
    cp "$report" "$OUT/"
    echo "!! crashed: $(basename "$report")"
    python3 - "$report" <<'PY'
import json, sys
report = json.loads(open(sys.argv[1]).read().split("\n", 1)[1])
print(report.get("exception"), report.get("termination"), report.get("asi"))
images = report["usedImages"]
frames = report.get("lastExceptionBacktrace", []) + report["threads"][report["faultingThread"]]["frames"]
for frame in frames[:60]:
    print("  ", images[frame["imageIndex"]].get("name"), frame.get("symbol", ""), frame.get("sourceFile", ""), frame.get("sourceLine", ""))
PY
  done < <(find ~/Library/Logs/DiagnosticReports -name '*.ips' -newer "$OUT/started" 2>/dev/null)
  return $found
}

# The app reads only its own container, which its first launch makes.
if [[ "$BOOK" != "-" && ! -d "$CONTAINER" ]]; then
  open -n -W "$APP" --args -mac-quit-after 3 &
  FIRST=$!
  for (( waited = 0; waited < 60; waited++ )); do kill -0 "$FIRST" 2>/dev/null || break; sleep 1; done
  if kill -0 "$FIRST" 2>/dev/null; then
    echo "!! the first launch did not quit"
    screencapture -x "$OUT/first-launch.png" || true
    pkill -f "$APP/Contents/MacOS/" || true
  fi
fi

ARGS=(-ApplePersistenceIgnoreState YES)
if [[ -d "$BOOK" ]]; then
  rm -rf "$CONTAINER/tmp/check-books"
  mkdir -p "$CONTAINER/tmp"
  cp -R "$BOOK" "$CONTAINER/tmp/check-books"
  ARGS+=(-mac-check-pages "${STEPS//@/$CONTAINER/tmp/check-books},quit")
else
  ARGS+=(-mac-check-steps "$STEPS,quit")
fi
if [[ -d "$BOOK" ]]; then
  :
elif [[ "$BOOK" == "-" ]]; then
  ARGS+=(-mac-open-shelf-book YES)
else
  mkdir -p "$CONTAINER/tmp"
  cp "$BOOK" "$CONTAINER/tmp/"
  ARGS+=(-mac-import-book "$CONTAINER/tmp/$(basename "$BOOK")")
fi

open -n -W --stdout "$LOG" --stderr "$OUT/app-errors.log" "$APP" --args "${ARGS[@]}" "$@" &
OPENED=$!
answered=0
for (( waited = 0; waited < TIMEOUT * 2; waited++ )); do
  kill -0 "$OPENED" 2>/dev/null || break
  asks=()
  while IFS= read -r ask; do asks+=("$ask"); done < <(sed -nE 's/.*\[MacCheck\] step ((shot|type|app|web|press|double|labels|text):.*)$/\1/p' "$LOG")
  while (( answered < ${#asks[@]} )); do
    ask="${asks[$answered]}" value="${asks[$answered]#*:}"
    case "$ask" in
      shot:*)
        # A popover or a menu has opened by then.
        sleep 1
        screencapture -x "$OUT/$value.png" || echo "!! no picture of $value" ;;
      type:shift+*) osascript -e "tell application \"System Events\" to keystroke \"${value#shift+}\" using {command down, shift down}" || echo "!! could not type $value" ;;
      type:*) osascript -e "tell application \"System Events\" to keystroke \"$value\" using command down" || echo "!! could not type $value" ;;
      press:*|double:*) "$OUT/press" "$(pgrep -nf "$APP/Contents/MacOS/")" "${ask%%:*}" "$value" || true ;;
      labels:*) "$OUT/press" "$(pgrep -nf "$APP/Contents/MacOS/")" labels > "$OUT/$value.txt" || true ;;
      text:*) osascript -e "tell application \"System Events\" to keystroke \"$value\"" || echo "!! could not type $value" ;;
      app:*) open -a "$value" ;;
      # The app draws it itself: the web page's own picture, which this Mac's screen may not show.
      web:*) sleep 2; cp "$CONTAINER/tmp/$value.png" "$OUT/" || echo "!! no picture of $value" ;;
    esac
    answered=$((answered + 1))
  done
  sleep 0.5
done

grep -E '\[MacCheck\]|\[MacReader\]|❌|error' "$LOG" || true
if kill -0 "$OPENED" 2>/dev/null; then
  echo "!! the steps did not finish in ${TIMEOUT}s"
  pkill -f "$APP/Contents/MacOS/" || true
  exit 1
fi
if crashes; then exit 1; fi
rm -f "$OUT/press"
grep -q '\[MacCheck\]' "$LOG" || { echo "!! no step ran"; exit 1; }
