#!/bin/sh
set -eu

helper="$1/Contents/MacOS/slatejump-shortcut"
if ! launchctl print "gui/$(id -u)" >/dev/null 2>&1; then
    printf '%s\n' 'No graphical login session. The shortcut runtime test was skipped.'
    exit 0
fi

fixture=$(mktemp -d)
export HOME="$fixture/home" XDG_CONFIG_HOME="$fixture/config"
log="$HOME/Library/Logs/Slatejump/shortcut.log"
cleanup() {
    "$helper" remove || true
    pkill -x slatejump || true
    rm -rf "$fixture"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

"$helper" init
printf 'open = Ctrl+Alt+Shift+Super+F12\n' > "$XDG_CONFIG_HOME/slatejump/config.conf"
"$helper" install

i=0
until grep -Fq 'Global shortcut registered' "$log" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -eq 20 ]; then
        "$helper" status || true
        if [ -f "$log" ]; then cat "$log"; fi
        exit 1
    fi
    sleep 1
done
"$helper" status | grep -F 'state = running'
printf '%s\n' 'The signed login helper registered the configured macOS shortcut.'

cat > "$fixture/hotkey.swift" <<'SWIFT'
import CoreGraphics
import Darwin

guard CGPreflightPostEventAccess() else { exit(77) }
for down in [true, false] {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 111, keyDown: down) else {
        exit(1)
    }
    event.flags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
    event.post(tap: .cghidEventTap)
    usleep(100_000)
}
SWIFT
xcrun swift "$fixture/hotkey.swift" || {
    result=$?
    if [ "$result" -eq 77 ]; then
        printf '%s\n' 'This runner cannot post keyboard events. Shortcut registration passed.'
        exit 0
    fi
    exit "$result"
}

i=0
until pgrep -x slatejump >/dev/null; do
    i=$((i + 1))
    if [ "$i" -eq 15 ]; then cat "$log"; exit 1; fi
    sleep 1
done
printf '%s\n' 'The configured shortcut opened Slatejump.'
