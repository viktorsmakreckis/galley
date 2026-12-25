#!/usr/bin/env bash
# Checks run-with-watchdog.sh against commands that hang, fail, talk slowly and print a lot, and check-test-log.sh
# against the logs of test runs that end early.
set -uo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WATCHDOG="$SCRIPTS/run-with-watchdog.sh"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/galley-watchdog-test.XXXXXX")"
HANG="$OUT/hang"
trap 'pkill -KILL -f "$HANG"; rm -rf "$OUT"' EXIT
FAILED=0

cat > "$HANG.c" <<'C'
#include <signal.h>
#include <stdio.h>
#include <unistd.h>
void waits_forever(void) { for (;;) pause(); }
void spins_forever(void) { for (volatile long i = 0;; i++) {} }
int main(int argc, char **argv) {
    signal(SIGTERM, SIG_IGN);
    puts("Test Case '-[Some.Tests testThatEnds]' started.");
    puts("Test Case '-[Some.Tests testThatEnds]' passed (0.001 seconds).");
    puts("Test Case '-[Some.Tests testThatHangs]' started.");
    puts("last words");
    fflush(stdout);
    if (argv[1][0] == 's') spins_forever();
    waits_forever();
}
C
cc -g -O0 -o "$HANG" "$HANG.c" || exit 1

# The cases spend their time waiting, so they run side by side.
run() {
    local name="$1"
    shift
    { "$WATCHDOG" "$@" > "$OUT/$name.log" 2>&1; echo $? > "$OUT/$name.status"; } &
}

run child --silence 2 -- bash -c "'$HANG' wait-in-child & wait"
run spin --silence 2 -- "$HANG" spin
run slow --silence 4 -- bash -c 'for i in 1 2 3 4 5; do echo $i; sleep 1.5; done'
run failure -- bash -c 'echo no; exit 7'
run missing -- /nonexistent
run leftover -- bash -c "'$HANG' leftover & echo done"
run bad-limit --silence soon -- true
run no-command --silence 5
run long -- seq 1 300000
wait

check() {
    local name="$1"
    shift
    if "$@"; then
        echo "ok   $name"
    else
        echo "FAIL $name"
        FAILED=1
    fi
}

exits() {
    [[ "$(cat "$OUT/$1.status")" -eq "$2" ]] || { echo "     exit $(cat "$OUT/$1.status") instead of $2"; tail -n 5 "$OUT/$1.log"; return 1; }
}

says() {
    grep -q -e "$2" "$OUT/$1.log" || { echo "     not in the output: $2"; return 1; }
}

is_gone() {
    ! pgrep -f "$HANG $1" > /dev/null
}

check "a waiting child of a child is stopped" exits child 124
check "its stack is printed" says child waits_forever
check "its parent is listed too" says child '^--- .* bash -c'
check "the test that hangs is named" says child "::error::.*Last test: Test Case '-\[Some.Tests testThatHangs\]' started"
check "its last line is printed" says child "::error::.*Last line: last words"
check "it is gone, although it ignores SIGTERM" is_gone wait-in-child
check "a spinning process is stopped" exits spin 124
check "its stack is printed" says spin spins_forever
check "a slow command that keeps talking is left alone" exits slow 0
check "the command's own failure is passed on" exits failure 7
check "a missing command fails" exits missing 127
check "a process left behind does not hold it up" exits leftover 0
check "a wrong limit is refused" exits bad-limit 2
check "a missing command is refused" exits no-command 2
check "long output arrives whole" cmp -s "$OUT/long.log" <(seq 1 300000)

LINES=(
    "Test Suite 'Selected tests' started at 2026-01-01 00:00:00.000."
    "Test Case '-[Some.Tests testOne]' started."
    "Test Case '-[Some.Tests testOne]' passed (0.001 seconds)."
    "Test Case '-[Some.Tests testTwo]' started."
    "Test Case '-[Some.Tests testTwo]' passed (0.001 seconds)."
    "Test Suite 'Selected tests' passed at 2026-01-01 00:00:01.000."
)
accepts() {
    printf '%s\n' "$@" > "$OUT/tests.log"
    "$SCRIPTS/check-test-log.sh" "$OUT/tests.log" 2> /dev/null
}
refuses() {
    ! accepts "$@"
}

check "a whole test run is accepted" accepts "${LINES[@]}"
check "a run that ends in a test is refused" refuses "${LINES[@]:0:4}"
check "a run that ends between two tests is refused" refuses "${LINES[@]:0:3}"
check "a test that never ends is refused" refuses "${LINES[@]:0:4}" "${LINES[5]}"
check "a run without tests is refused" refuses "${LINES[0]}" "${LINES[5]}"
exit "$FAILED"
