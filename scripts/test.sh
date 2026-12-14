#!/bin/bash
# Kima test runner with an honest exit code. Filtered xcodebuild output lies — a
# `| grep` pipeline exits 0 on ** TEST FAILED **, and zero matched tests still print
# ** TEST SUCCEEDED ** ("Executed 0 tests"). So green here means: xcodebuild exited 0,
# the log says ** TEST SUCCEEDED **, AND at least one test actually executed.
# Usage: scripts/test.sh [-only-testing:KimaTests/<Class> ...]
# Every run regenerates Kima.xcodeproj first (xcodegen), so a file added since the last
# generate is compiled rather than silently left out. A whole-target green
# (-only-testing:KimaTests) records its tree for the pre-commit hook (scripts/kimatests-green.sh).
# Destination: the UDID pinned by .git/hooks/pre-commit, booted here and left booted;
# override with KIMA_TEST_UDID=<udid> (xcrun simctl list devices available).
# A device with the Mac's keyboard connected (I/O > Keyboard) shows no on-screen keyboard, which
# fails the UI tests that type: for the run only, that device's hardware keyboard is detached,
# and put back after (also on Ctrl-C or kill). Only that device; see scripts/sim-keyboard.sh.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 2

# Scope honesty: bare invocation is the whole scheme — KimaUITests ride along, and many of
# those classes need production :3030. When UI tests are in scope, probe :3030 up front so a
# red can be classified BEFORE the run rather than after 40 minutes of it: while prod is
# down, data-backed classes fail environmentally, not as regressions (CLAUDE.md §Server contract).
if grep -q -- '-only-testing:' <<< "$*"; then
    ui_in_scope=$(grep -qi -- 'KimaUITests' <<< "$*" && echo 1 || echo 0)
else
    echo "scope: FULL SCHEME — KimaUITests included (many need prod :3030); unit-only: -only-testing:KimaTests"
    ui_in_scope=1
fi
if [ "$ui_in_scope" = 1 ]; then
    if curl -so /dev/null --connect-timeout 5 "${KIMA_PROD_URL:-https://listen.chevron7.io:3030}/api/health"; then
        echo "prod :3030: up"
    else
        echo "WARNING: prod :3030 unreachable — data-backed KimaUITests classes will fail environmentally, not as regressions" >&2
    fi
fi

UDID=${KIMA_TEST_UDID:-$(sed -nE 's/.*id=([0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}).*/\1/p' .git/hooks/pre-commit | head -1)}
if [ -z "$UDID" ]; then
    echo "no simulator UDID: pin one in .git/hooks/pre-commit or set KIMA_TEST_UDID" >&2
    exit 2
fi

LOG=$(mktemp "${TMPDIR:-/tmp}/kima-test.XXXXXX") || exit 2
echo "full log: $LOG (destination id=$UDID)"
# Stable pointer for post-mortems: mktemp paths under $TMPDIR are unguessable; build/ is gitignored.
mkdir -p build && ln -sfn "$LOG" build/last-test.log || true

# The tested tree is fingerprinted BEFORE the run, so an edit made mid-run never inherits the
# verdict. No fingerprint means no record: the hook then runs the suite.
tested_tree=""
if [ "$*" = "-only-testing:KimaTests" ]; then
    scripts/kimatests-green.sh clear
    tested_tree=$(scripts/kimatests-green.sh fingerprint) || tested_tree=""
fi
xcodegen generate >/dev/null || { echo "xcodegen generate failed" >&2; exit 2; }
# Boot the simulator here, not in xcodebuild: xcodebuild shuts down a simulator it booted when it
# exits, so every run cold-booted it (76 boots on 2026-12-11), and about 1 boot in 10 crashed the
# simulator's SpringBoard or PosterBoard while it set up the wallpaper. Booted here, it stays up
# between runs. A failed boot is not fatal: xcodebuild then boots it as before.
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || echo "warning: could not pre-boot $UDID; xcodebuild will boot it" >&2
# Run start, for scripts/crash-report.py: only crash reports newer than this are this run's.
since=$(mktemp "${TMPDIR:-/tmp}/kima-test-since.XXXXXX") || exit 2
# The hardware keyboard goes off only when it is on, and back on only if this run turned it off, so a
# device that was already detached is never touched. A failed read leaves it alone with a warning.
keyboard_was_on=0
restore_keyboard() {
    [ "$keyboard_was_on" = 1 ] || return 0
    keyboard_was_on=0
    scripts/sim-keyboard.sh "$UDID" on || echo "warning: could not reattach the hardware keyboard on $UDID (I/O > Keyboard)" >&2
}
# xcodebuild runs in the background and the shell waits on it, so a signal runs the handler now
# (bash defers traps behind a foreground child) instead of after the whole run.
xcodebuild_pid=""
finish() {
    if [ -n "$xcodebuild_pid" ]; then
        kill -TERM "$xcodebuild_pid" 2>/dev/null
        wait "$xcodebuild_pid" 2>/dev/null
    fi
    rm -f "$since"
    restore_keyboard
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
case $(scripts/sim-keyboard.sh "$UDID" get) in
    1)  # Flag first: a signal during the call, or a half-applied call, must still put it back.
        keyboard_was_on=1
        if scripts/sim-keyboard.sh "$UDID" off; then
            echo "hardware keyboard: detached for this run, reattached after"
        else
            echo "warning: could not detach the hardware keyboard on $UDID: keyboard UI tests will fail while it is connected" >&2
        fi ;;
    0)  ;;
    *)  echo "warning: could not read the hardware keyboard state of $UDID; leaving it alone" >&2 ;;
esac

# The transcript goes to $LOG, never stdout: a full run is ~100KB, and an agent that pipes
# that away to save context loses the exit code with it. Green prints one count line;
# red prints its own failure tail below. Read $LOG (also build/last-test.log) for the transcript.
xcodebuild -project Kima.xcodeproj -scheme Kima \
    -destination "platform=iOS Simulator,id=$UDID" \
    test "$@" >"$LOG" 2>&1 &
xcodebuild_pid=$!
wait "$xcodebuild_pid"
status=$?
xcodebuild_pid=""
restore_keyboard

# The run's last count line, whatever follows the count (failures, skips): the gate and the
# green line read the same match. "Executed 0 tests" never matches, so it is never green.
summary=$(grep -oE 'Executed [1-9][0-9]* tests?, with [^(]*' "$LOG" | tail -1 | sed 's/ *$//')
if [ "$status" -eq 0 ] && grep -q '\*\* TEST SUCCEEDED \*\*' "$LOG" && [ -n "$summary" ]; then
    echo "green: $summary"
    [ -n "$tested_tree" ] && scripts/kimatests-green.sh record "$tested_tree"
    exit 0
fi
echo "not green (xcodebuild exit $status):" >&2
grep -E '\*\* TEST (SUCCEEDED|FAILED) \*\*|Executed [0-9]+ tests?' "$LOG" | tail -4 >&2
# Per-test failure messages: XCTest emits `File.swift:NN: error: -[Suite test] : reason`.
# The summary above buries them when a class fails en masse — print them whole (capped)
# so a red needs no xcresulttool dig.
# Error lines only: `file:line[:col]: error:` (tests, thrown tests as `<unknown>:0`, Swift,
# Metal), clang/ld/xcodebuild, and bare `error:`. Simulator system logs that merely say
# "error:" mid-line stay out.
grep -E '^[[:space:]]*([^[:space:]]+:[0-9]+(:[0-9]+)?: error: |(clang|xcodebuild): error: |ld: |error: )' "$LOG" | head -40 >&2
# Non-test reds read like test failures; name them when the log shows them.
if grep -qE "failed preflight checks|Simulator device failed to launch" "$LOG"; then
    echo "hint: simulator refused the launch (often 'Busy' after an earlier hung run): xcrun simctl shutdown $UDID 2>/dev/null; xcrun simctl bootstatus $UDID -b, then rerun" >&2
fi
crashes=""
if grep -q "Restarting after unexpected exit, crash, or test timeout" "$LOG"; then
    echo "hint: the runner restarted mid-run — classes before that marker may not have rerun; the blamed test hung or crashed rather than failed" >&2
    # The log never says why; macOS's crash report does. KIMA-CRASH: lines in $LOG are
    # scripts/mutant.sh's crash verdict.
    crashes=$(python3 -I scripts/crash-report.py "$since" "$UDID")
    if [ -n "$crashes" ]; then
        printf '%s\n' "$crashes" >&2
        printf 'KIMA-CRASH: %s\n' "$crashes" >>"$LOG"
    fi
fi
# A test that started and never printed a result is the hang itself (key on the quoted
# identifier: the class-space-method name means $3 alone is shared across a whole class).
# Unanchored: a stub's stderr can land mid-line ahead of "Test Case '…' passed".
hung=$(awk '/Test Case \047/ { id = $0; sub(/^.*Test Case \047/, "", id); sub(/\047.*$/, "", id)
     if ($0 ~ /started\./) t[id] = 1; else delete t[id] } END { for (n in t) print "  " n }' "$LOG")
if [ -n "$hung" ] && [ -n "$crashes" ]; then
    echo "no result ever printed for these — the crash above ended the run:" >&2
    printf '%s\n' "$hung" >&2
elif [ -n "$hung" ]; then
    echo "hint: no result ever printed for these — an unbounded wait hung the runner (polling waits ride waitUntil, KimaTests/Support):" >&2
    printf '%s\n' "$hung" >&2
fi
[ "$status" -ne 0 ] && exit "$status"
exit 1
