#!/usr/bin/env bash
# Fails unless the test run in a log reached its end, a test passed, and every test that started also ended.
# A test process that ends early can still exit with 0.
set -uo pipefail

LOG="${1:?Usage: check-test-log.sh <log>}"

if ! grep -aqE "Test Suite '(All|Selected) tests' passed" "$LOG"; then
    echo "The test run did not reach its end" >&2
    exit 1
fi
if ! grep -aq "Test Case '.*' passed" "$LOG"; then
    echo "No test passed" >&2
    exit 1
fi
UNFINISHED="$(grep -aoE "Test Case '[^']+' (started|passed|failed|skipped)" "$LOG" \
    | awk -F "'" '$3 == " started" { open[$2] = 1; next } { delete open[$2] } END { for (name in open) print name }')"
if [[ -n "$UNFINISHED" ]]; then
    printf 'These tests started and never ended:\n%s\n' "$UNFINISHED" >&2
    exit 1
fi
