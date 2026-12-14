#!/bin/bash
# The simulated hardware keyboard of one booted simulator: the state behind I/O > Keyboard >
# Connect Hardware Keyboard (Xcode 27: DeviceHub's "Simulate Hardware Keyboard"). While it is
# attached the device shows no on-screen keyboard, so a UI test that waits for one cannot pass.
# The state is live device state: CoreSimulator has a setter and no getter, and no defaults key
# holds it (the old com.apple.iphonesimulator ConnectHardwareKeyboard is only read by Simulator.app,
# which Xcode 27 no longer ships). So the getter runs inside the device (get.c, GraphicsServices)
# and the setter calls CoreSimulator (set.m); both compile on first use into build/sim-keyboard/.
# Usage: scripts/sim-keyboard.sh <udid> get|on|off
#   get prints 1 (attached) or 0; on/off set it and verify. Exit 0 done, 1 could not, 2 usage.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 2
udid=${1:-} action=${2:-}
case "$action" in get|on|off) ;; *) echo "usage: scripts/sim-keyboard.sh <udid> get|on|off" >&2; exit 2 ;; esac
[ -n "$udid" ] || exit 2

out=build/sim-keyboard
mkdir -p "$out" || exit 1
# Compile to a temp name and mv into place: a clang killed mid-write must not leave a partial
# executable newer than its source, which the freshness check below would never rebuild.
if [ ! -x "$out/get" ] || [ scripts/sim-keyboard/get.c -nt "$out/get" ]; then
    xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=15.0 \
        scripts/sim-keyboard/get.c -o "$out/get.tmp.$$" >&2 \
        && mv -f "$out/get.tmp.$$" "$out/get" || { rm -f "$out/get.tmp.$$"; exit 1; }
fi
if [ ! -x "$out/set" ] || [ scripts/sim-keyboard/set.m -nt "$out/set" ]; then
    xcrun clang -fobjc-arc -framework Foundation scripts/sim-keyboard/set.m -o "$out/set.tmp.$$" >&2 \
        && mv -f "$out/set.tmp.$$" "$out/set" || { rm -f "$out/set.tmp.$$"; exit 1; }
fi

current() { xcrun simctl spawn "$udid" "$PWD/$out/get" 2>/dev/null; }
if [ "$action" = get ]; then
    state=$(current)
    [ "$state" = 0 ] || [ "$state" = 1 ] || exit 1
    echo "$state"
    exit 0
fi
want=1; [ "$action" = off ] && want=0
"$out/set" "$udid" "$want" >&2 || exit 1
[ "$(current)" = "$want" ] || exit 1
