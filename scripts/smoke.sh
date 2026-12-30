#!/bin/bash
# Run in a logged-in desktop session. Temporarily holds three assertions, never enables lid mode.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
bin="$(swift build --show-bin-path)"
bundle=.build/Preview.app
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Resources/Info.plist "$bundle/Contents/"
plutil -replace CFBundleIdentifier -string io.github.SimonAnonymous.NeverSleep.UIPreview "$bundle/Contents/Info.plist"
cp "$bin/NeverSleep" "$bin/LidGuard" "$bundle/Contents/MacOS/"
codesign -s - --force "$bundle"
ioclasscount RootDomainUserClient
"$bundle/Contents/MacOS/NeverSleep" --check-ui "$@" >.build/ui.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for attempt in {1..60}; do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    pmset -g assertions | grep "pid $pid(" >.build/active.txt || true
    if grep -q 'PreventDiskIdle' .build/active.txt; then break; fi
    sleep 0.25
done
cat .build/active.txt
for kind in PreventDiskIdle PreventUserIdleSystemSleep PreventUserIdleDisplaySleep; do
    grep -q "$kind" .build/active.txt
done
wait "$pid"
trap - EXIT
cat .build/ui.log
grep -q 'status item: true popover: true' .build/ui.log
grep -q 'anchor follow: true' .build/ui.log
grep -q 'clear options: true' .build/ui.log
grep -q 'lid link: true' .build/ui.log
grep -q 'charge label: true' .build/ui.log
grep -q 'running: (3, 0, 3)' .build/ui.log
grep -q 'expired: true totals: (3, 3, 0)' .build/ui.log
grep -q 'settings: true' .build/ui.log
grep -q 'settings exited: true' .build/ui.log
grep -q 'clock hidden: true' .build/ui.log
grep -q 'hidden expired: true' .build/ui.log
grep -q 'notification isolated: true' .build/ui.log
grep -q 'stable tabs: true fresh deadline: true' .build/ui.log
grep -q 'one click: true .*layout: true' .build/ui.log
grep -q 'quick close: true' .build/ui.log
grep -q 'panel bounds: requested .*fits: true' .build/ui.log
if grep -q 'fits: false' .build/ui.log; then exit 1; fi
grep -q 'menu start: true' .build/ui.log
grep -q 'menu end: true' .build/ui.log
grep -q 'renewed: true' .build/ui.log
grep -q 'lid stopped: true' .build/ui.log
grep -q 'time entry: true' .build/ui.log
grep -q 'switch loop: true' .build/ui.log
grep -q 'policy replay: true' .build/ui.log
grep -q 'battery transitions: true' .build/ui.log
grep -q 'history retained: true' .build/ui.log
for state in 'open battery' 'closed battery' 'open AC' 'closed AC'; do
    grep -q "phase: $state receipts:" .build/ui.log
done
if pmset -g assertions | grep -F "pid $pid("; then exit 1; fi
ioclasscount RootDomainUserClient
