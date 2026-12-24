#!/usr/bin/env bash
# Runs a command and passes its output through. When the command prints nothing for too long, names the last
# test, prints what every process it started is doing, stops them all and exits with 124.
set -uo pipefail

SILENCE=300
if [[ "${1:-}" == "--silence" ]]; then
    SILENCE="${2:-}"
    shift 2 || shift
fi
if [[ "${1:-}" != "--" || $# -lt 2 || ! "$SILENCE" =~ ^[1-9][0-9]*$ ]]; then
    echo "Usage: run-with-watchdog.sh [--silence <seconds>] -- <command> [argument...]" >&2
    exit 2
fi
shift

# Without this, a test process writing to a pipe holds back 16 KB of output, which is about 75 tests.
export NSUnbufferedIO=YES

WORK="$(mktemp -d "${TMPDIR:-/tmp}/galley-watchdog.XXXXXX")"
LOG="$WORK/output"
COMMAND=""
TEE=""

# Children first, because the test process is the deepest one and its sample matters most.
tree() {
    local child
    for child in $(pgrep -P "$1"); do
        tree "$child"
    done
    echo "$1"
}

stop_everything() {
    local pids
    pids="$(tree "$COMMAND")"
    # shellcheck disable=SC2086
    kill -TERM $pids 2> /dev/null
    sleep 1
    # shellcheck disable=SC2086
    kill -KILL $pids 2> /dev/null
}

cleanup() {
    [[ -n "$COMMAND" ]] && stop_everything
    [[ -n "$TEE" ]] && kill "$TEE" 2> /dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

print_samples() {
    local pid
    for pid in $(tree "$COMMAND"); do
        echo "--- $(ps -o pid=,stat=,%cpu=,etime=,command= -p "$pid" | cut -c 1-200)"
        rm -f "$WORK/sample"
        # A system process such as swift-test can only be sampled by root. CI can do that, a person's Mac usually cannot.
        sample "$pid" 3 -mayDie -file "$WORK/sample" > /dev/null 2>&1 \
            || sudo -n sample "$pid" 3 -mayDie -file "$WORK/sample" > /dev/null 2>&1
        # Only the call graph. The list of loaded libraries after it has hundreds of lines.
        sed '/^Total number in stack/,$d' "$WORK/sample" 2> /dev/null || echo "sample failed"
    done
}

mkfifo "$WORK/pipe"
: > "$LOG"
tee "$LOG" < "$WORK/pipe" &
TEE=$!
"$@" > "$WORK/pipe" 2>&1 &
COMMAND=$!

while kill -0 "$COMMAND" 2> /dev/null; do
    sleep 1
    if (( $(date +%s) - $(/usr/bin/stat -f %m "$LOG") >= SILENCE )); then
        LAST_TEST="$(grep -aoE "Test Case '[^']+' started" "$LOG" | tail -n 1)"
        echo "::group::No output for ${SILENCE} s. What each process is doing:"
        print_samples
        echo "::endgroup::"
        echo "::error::Stopped after ${SILENCE} s without output. Last test: ${LAST_TEST:-none}. Last line: $(tail -n 1 "$LOG")"
        exit 124
    fi
done
wait "$COMMAND"
STATUS=$?
COMMAND=""
# A process that outlives the command can keep the pipe open for good.
for _ in $(seq 50); do
    kill -0 "$TEE" 2> /dev/null || break
    sleep 0.1
done
exit "$STATUS"
