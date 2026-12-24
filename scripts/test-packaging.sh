#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_DIR="$(mktemp -d "${TMP_BASE%/}/galley-test-packaging.XXXXXX")"
cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

TMP_REAL="$(cd -P "$TMP_DIR" && pwd -P)"
PASS_COUNT=0

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
}

LAST_STATUS=0
LAST_STDOUT=""
LAST_STDERR=""

run_capture() {
    local out_file="$TMP_DIR/last.out"
    local err_file="$TMP_DIR/last.err"
    rm -f "$out_file" "$err_file"
    set +e
    "$@" >"$out_file" 2>"$err_file"
    LAST_STATUS=$?
    set -e
    LAST_STDOUT="$(cat "$out_file")"
    LAST_STDERR="$(cat "$err_file")"
}

assert_eq() {
    local label="$1"
    local expected="$2"
    local actual="$3"
    if [[ "$actual" != "$expected" ]]; then
        fail "$label: expected [$expected], got [$actual]"
    fi
    pass
}

assert_contains() {
    local label="$1"
    local haystack="$2"
    local needle="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        fail "$label: expected output to contain [$needle]"
    fi
    pass
}

assert_fails_with_stderr() {
    local label="$1"
    shift
    run_capture "$@"
    if [[ "$LAST_STATUS" -ne 1 ]]; then
        fail "$label: expected exit 1, got $LAST_STATUS (stdout=[$LAST_STDOUT], stderr=[$LAST_STDERR])"
    fi
    if [[ -z "$LAST_STDERR" ]]; then
        fail "$label: expected non-empty stderr"
    fi
    pass
}

sh -n "$REPO_ROOT/Resources/galley"
pass

bash -n \
    "$REPO_ROOT/scripts/build-app.sh" \
    "$REPO_ROOT/scripts/package-release.sh" \
    "$REPO_ROOT/scripts/render-cask.sh" \
    "$REPO_ROOT/scripts/test-packaging.sh"
pass

for script_file in \
    "$REPO_ROOT/Resources/galley" \
    "$REPO_ROOT/scripts/build-app.sh" \
    "$REPO_ROOT/scripts/package-release.sh" \
    "$REPO_ROOT/scripts/render-cask.sh" \
    "$REPO_ROOT/scripts/test-packaging.sh"; do
    if [[ ! -x "$script_file" ]]; then
        fail "expected executable bit on $script_file"
    fi
    pass
done

SPY_BIN="$TMP_REAL/spy-bin"
SPY_LOG="$TMP_REAL/spy-open.log"
mkdir -p "$SPY_BIN"
cat > "$SPY_BIN/open" <<EOF
#!/bin/sh
: > "$SPY_LOG"
for arg in "\$@"; do
    printf 'ARG:%s\n' "\$arg" >> "$SPY_LOG"
done
EOF
chmod 0755 "$SPY_BIN/open"

make_synthetic_bundle() {
    local bundle_dir="$1"
    local version="$2"
    mkdir -p "$bundle_dir/Contents/SharedSupport"
    cp "$REPO_ROOT/Resources/Info.plist" "$bundle_dir/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$bundle_dir/Contents/Info.plist" >/dev/null
    cp "$REPO_ROOT/Resources/galley" "$bundle_dir/Contents/SharedSupport/galley"
    chmod 0755 "$bundle_dir/Contents/SharedSupport/galley"
}

assert_spy_not_called() {
    local label="$1"
    if [[ -e "$SPY_LOG" ]]; then
        fail "$label: expected open not to be called, got $(cat "$SPY_LOG")"
    fi
    pass
}

assert_spy_args() {
    local label="$1"
    shift
    if [[ ! -e "$SPY_LOG" ]]; then
        fail "$label: expected open to be called"
    fi
    local expected=""
    local arg
    for arg in "$@"; do
        expected="${expected}ARG:${arg}"$'\n'
    done
    local actual
    actual="$(cat "$SPY_LOG")"$'\n'
    if [[ "$actual" != "$expected" ]]; then
        fail "$label: spy open args mismatch; expected=[$expected] actual=[$actual]"
    fi
    pass
}

APP_BUNDLE="$TMP_REAL/Galley.app"
make_synthetic_bundle "$APP_BUNDLE" "1.2.3"
GALLEY_BIN="$APP_BUNDLE/Contents/SharedSupport/galley"

WORK_DIR="$TMP_REAL/work"
mkdir -p "$WORK_DIR/dir with spaces"
printf '# Note\n' > "$WORK_DIR/note.md"
printf '# Spaced\n' > "$WORK_DIR/dir with spaces/my doc.md"
printf '# Dash\n' > "$WORK_DIR/-dash-file.md"
ln -s "$WORK_DIR/does-not-exist.md" "$WORK_DIR/broken-link.md"

TEST_PATH="$SPY_BIN:$PATH"

rm -f "$SPY_LOG"
run_capture env PATH="$TEST_PATH" "$GALLEY_BIN" --version
assert_eq "galley --version exit" "0" "$LAST_STATUS"
assert_eq "galley --version stdout" "Galley 1.2.3" "$LAST_STDOUT"
assert_eq "galley --version stderr" "" "$LAST_STDERR"
assert_spy_not_called "galley --version"

rm -f "$SPY_LOG"
run_capture env PATH="$TEST_PATH" "$GALLEY_BIN" -v
assert_eq "galley -v exit" "0" "$LAST_STATUS"
assert_eq "galley -v stdout" "Galley 1.2.3" "$LAST_STDOUT"
assert_eq "galley -v stderr" "" "$LAST_STDERR"
assert_spy_not_called "galley -v"

rm -f "$SPY_LOG"
run_capture env PATH="$TEST_PATH" "$GALLEY_BIN" --help
assert_eq "galley --help exit" "0" "$LAST_STATUS"
assert_contains "galley --help stdout" "$LAST_STDOUT" "Usage:"
assert_eq "galley --help stderr" "" "$LAST_STDERR"
assert_spy_not_called "galley --help"

rm -f "$SPY_LOG"
run_capture env PATH="$TEST_PATH" "$GALLEY_BIN" -h
assert_eq "galley -h exit" "0" "$LAST_STATUS"
assert_contains "galley -h stdout" "$LAST_STDOUT" "Usage:"
assert_eq "galley -h stderr" "" "$LAST_STDERR"
assert_spy_not_called "galley -h"

rm -f "$SPY_LOG"
run_capture env PATH="$TEST_PATH" "$GALLEY_BIN"
assert_eq "galley zero args exit" "0" "$LAST_STATUS"
assert_spy_args "galley zero args" -a "$APP_BUNDLE"

rm -f "$SPY_LOG"
run_capture bash -c 'cd "$1" && PATH="$2" "$3" note.md' _ "$WORK_DIR" "$TEST_PATH" "$GALLEY_BIN"
assert_eq "galley relative file exit" "0" "$LAST_STATUS"
assert_spy_args "galley relative file" -a "$APP_BUNDLE" "$WORK_DIR/note.md"

rm -f "$SPY_LOG"
run_capture bash -c 'cd "$1" && PATH="$2" "$3" .' _ "$WORK_DIR" "$TEST_PATH" "$GALLEY_BIN"
assert_eq "galley relative dir exit" "0" "$LAST_STATUS"
assert_spy_args "galley relative dir" -a "$APP_BUNDLE" "$WORK_DIR"

rm -f "$SPY_LOG"
run_capture bash -c 'cd "$1" && PATH="$2" "$3" "dir with spaces/my doc.md"' _ "$WORK_DIR" "$TEST_PATH" "$GALLEY_BIN"
assert_eq "galley spaced file exit" "0" "$LAST_STATUS"
assert_spy_args "galley spaced file" -a "$APP_BUNDLE" "$WORK_DIR/dir with spaces/my doc.md"

rm -f "$SPY_LOG"
run_capture bash -c 'cd "$1" && PATH="$2" "$3" -- -dash-file.md' _ "$WORK_DIR" "$TEST_PATH" "$GALLEY_BIN"
assert_eq "galley dash file exit" "0" "$LAST_STATUS"
assert_spy_args "galley dash file" -a "$APP_BUNDLE" "$WORK_DIR/-dash-file.md"

rm -f "$SPY_LOG"
run_capture env PATH="$TEST_PATH" "$GALLEY_BIN" /
assert_eq "galley root dir exit" "0" "$LAST_STATUS"
assert_spy_args "galley root dir" -a "$APP_BUNDLE" /

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley missing path" env PATH="$TEST_PATH" "$GALLEY_BIN" "$WORK_DIR/missing.md"
assert_spy_not_called "galley missing path"

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley broken symlink" env PATH="$TEST_PATH" "$GALLEY_BIN" "$WORK_DIR/broken-link.md"
assert_spy_not_called "galley broken symlink"

mkfifo "$WORK_DIR/pipe.md"
rm -f "$SPY_LOG"
assert_fails_with_stderr "galley named pipe" env PATH="$TEST_PATH" "$GALLEY_BIN" "$WORK_DIR/pipe.md"
assert_spy_not_called "galley named pipe"

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley empty path" env PATH="$TEST_PATH" "$GALLEY_BIN" ""
assert_spy_not_called "galley empty path"

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley unknown flag" env PATH="$TEST_PATH" "$GALLEY_BIN" --bogus
assert_spy_not_called "galley unknown flag"

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley extra positional args" env PATH="$TEST_PATH" "$GALLEY_BIN" "$WORK_DIR/note.md" "$WORK_DIR/note.md"
assert_spy_not_called "galley extra positional args"

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley extra args after --version" env PATH="$TEST_PATH" "$GALLEY_BIN" --version extra
assert_spy_not_called "galley extra args after --version"

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley extra args after --help" env PATH="$TEST_PATH" "$GALLEY_BIN" --help extra
assert_spy_not_called "galley extra args after --help"

rm -f "$SPY_LOG"
assert_fails_with_stderr "galley double dash with no path" env PATH="$TEST_PATH" "$GALLEY_BIN" --
assert_spy_not_called "galley double dash with no path"

CUSTOM_APP="$TMP_REAL/My Custom Apps/Galley.app"
make_synthetic_bundle "$CUSTOM_APP" "2.4.6"
mkdir -p "$TMP_REAL/link hop/sub" "$TMP_REAL/user bin"
ln -s "../../My Custom Apps/Galley.app/Contents/SharedSupport/galley" "$TMP_REAL/link hop/sub/galley-mid"
ln -s "../link hop/sub/galley-mid" "$TMP_REAL/user bin/galley"

rm -f "$SPY_LOG"
run_capture env PATH="$TMP_REAL/user bin:$TEST_PATH" galley --version
assert_eq "galley chained symlink --version exit" "0" "$LAST_STATUS"
assert_eq "galley chained symlink --version stdout" "Galley 2.4.6" "$LAST_STDOUT"
assert_spy_not_called "galley chained symlink --version"

rm -f "$SPY_LOG"
run_capture env PATH="$TMP_REAL/user bin:$TEST_PATH" galley
assert_eq "galley chained symlink zero args exit" "0" "$LAST_STATUS"
assert_spy_args "galley chained symlink zero args" -a "$CUSTOM_APP"

rm -f "$SPY_LOG"
run_capture env PATH="$TMP_REAL/user bin:$TEST_PATH" /bin/sh -c "$(cat "$REPO_ROOT/Resources/galley")" galley --version
assert_eq "galley bare argv0 --version exit" "0" "$LAST_STATUS"
assert_eq "galley bare argv0 --version stdout" "Galley 2.4.6" "$LAST_STDOUT"
assert_spy_not_called "galley bare argv0 --version"

mkdir -p "$TMP_REAL/loop"
ln -s "$TMP_REAL/loop/b" "$TMP_REAL/loop/a"
ln -s "$TMP_REAL/loop/a" "$TMP_REAL/loop/b"
rm -f "$SPY_LOG"
assert_fails_with_stderr "galley symlink loop" env PATH="$TEST_PATH" /bin/sh -c "$(cat "$REPO_ROOT/Resources/galley")" "$TMP_REAL/loop/a" --version
assert_spy_not_called "galley symlink loop"

mkdir -p "$TMP_REAL/orphan/Contents/SharedSupport"
cp "$REPO_ROOT/Resources/galley" "$TMP_REAL/orphan/Contents/SharedSupport/galley"
chmod 0755 "$TMP_REAL/orphan/Contents/SharedSupport/galley"
rm -f "$SPY_LOG"
assert_fails_with_stderr "galley missing Info.plist" env PATH="$TEST_PATH" "$TMP_REAL/orphan/Contents/SharedSupport/galley" --version
assert_spy_not_called "galley missing Info.plist"

RENDER_CASK="$REPO_ROOT/scripts/render-cask.sh"
VALID_SHA="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

CASK_OUT1="$TMP_REAL/cask-stdout-1.rb"
CASK_OUT2="$TMP_REAL/cask-stdout-2.rb"
"$RENDER_CASK" --version 1.2.3 --sha256 "$VALID_SHA" > "$CASK_OUT1"
"$RENDER_CASK" --version 1.2.3 --sha256 "$VALID_SHA" > "$CASK_OUT2"

SHA1="$(shasum -a 256 "$CASK_OUT1" | awk '{print $1}')"
SHA2="$(shasum -a 256 "$CASK_OUT2" | awk '{print $1}')"
assert_eq "render-cask deterministic sha256" "$SHA1" "$SHA2"

CASK_FILE="$TMP_REAL/Casks/galley.rb"
"$RENDER_CASK" --version 1.2.3 --sha256 "$VALID_SHA" --output "$CASK_FILE"
if ! cmp -s "$CASK_OUT1" "$CASK_FILE"; then
    fail "render-cask --output differs from stdout"
fi
pass

"$RENDER_CASK" --version 1.2.3 --sha256 "$VALID_SHA" --output "$CASK_FILE"
if ! cmp -s "$CASK_OUT1" "$CASK_FILE"; then
    fail "render-cask idempotent overwrite differs from stdout"
fi
pass

ruby -c "$CASK_FILE" >/dev/null
pass

CASK_TEXT="$(cat "$CASK_FILE")"
assert_contains "cask version stanza" "$CASK_TEXT" 'version "1.2.3"'
assert_contains "cask sha256 stanza" "$CASK_TEXT" "sha256 \"$VALID_SHA\""
assert_contains "cask url stanza" "$CASK_TEXT" 'url "https://github.com/viktorsmakreckis/galley/releases/download/v#{version}/Galley-#{version}-arm64.zip"'
assert_contains "cask arch stanza" "$CASK_TEXT" 'depends_on arch: :arm64'
assert_contains "cask macos stanza" "$CASK_TEXT" 'depends_on macos: :sequoia'
assert_contains "cask app stanza" "$CASK_TEXT" 'app "Galley.app"'
assert_contains "cask binary stanza" "$CASK_TEXT" 'binary "#{appdir}/Galley.app/Contents/SharedSupport/galley"'
assert_contains "cask zap config" "$CASK_TEXT" '"~/.config/galley"'
assert_contains "cask zap app support" "$CASK_TEXT" '"~/Library/Application Support/Galley"'
assert_contains "cask zap preferences" "$CASK_TEXT" '"~/Library/Preferences/com.galley.app.plist"'

assert_fails_with_stderr "render-cask missing args" "$RENDER_CASK"
assert_fails_with_stderr "render-cask missing version" "$RENDER_CASK" --sha256 "$VALID_SHA"
assert_fails_with_stderr "render-cask missing sha256" "$RENDER_CASK" --version 1.2.3
assert_fails_with_stderr "render-cask invalid version" "$RENDER_CASK" --version 1.2 --sha256 "$VALID_SHA"
assert_fails_with_stderr "render-cask four-part version" "$RENDER_CASK" --version 1.2.3.4 --sha256 "$VALID_SHA"
assert_fails_with_stderr "render-cask prefixed version" "$RENDER_CASK" --version v1.2.3 --sha256 "$VALID_SHA"
run_capture "$RENDER_CASK" --version 1.0.0-rc.1 --sha256 "$VALID_SHA"
assert_eq "render-cask prerelease version exit" "0" "$LAST_STATUS"
assert_contains "render-cask prerelease version stanza" "$LAST_STDOUT" 'version "1.0.0-rc.1"'
assert_fails_with_stderr "render-cask short sha256" "$RENDER_CASK" --version 1.2.3 --sha256 0123456789abcdef
assert_fails_with_stderr "render-cask non-hex sha256" "$RENDER_CASK" --version 1.2.3 --sha256 "g123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
assert_fails_with_stderr "render-cask uppercase sha256" "$RENDER_CASK" --version 1.2.3 --sha256 "0123456789ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef"
assert_fails_with_stderr "render-cask unknown flag" "$RENDER_CASK" --version 1.2.3 --sha256 "$VALID_SHA" --bogus
assert_fails_with_stderr "render-cask unexpected positional" "$RENDER_CASK" --version 1.2.3 --sha256 "$VALID_SHA" extra

BUILD_APP="$REPO_ROOT/scripts/build-app.sh"
run_capture "$BUILD_APP" --help
assert_eq "build-app --help exit" "0" "$LAST_STATUS"

assert_fails_with_stderr "build-app invalid config" "$BUILD_APP" staging
assert_fails_with_stderr "build-app duplicate config" "$BUILD_APP" release debug
assert_fails_with_stderr "build-app unknown flag" "$BUILD_APP" --bogus
assert_fails_with_stderr "build-app missing --sign-identity value" "$BUILD_APP" --sign-identity
assert_fails_with_stderr "build-app missing --output value" "$BUILD_APP" --output
assert_fails_with_stderr "build-app missing --version value" "$BUILD_APP" --version
assert_fails_with_stderr "build-app missing --build-number value" "$BUILD_APP" --build-number
assert_fails_with_stderr "build-app --output without .app suffix" "$BUILD_APP" --output "$TMP_REAL/not-an-app"
assert_fails_with_stderr "build-app --output bare .app" "$BUILD_APP" --output "$TMP_REAL/.app"
assert_fails_with_stderr "build-app invalid version" "$BUILD_APP" --version 1.2
assert_fails_with_stderr "build-app zero build number" "$BUILD_APP" --build-number 0
assert_fails_with_stderr "build-app non-numeric build number" "$BUILD_APP" --build-number abc

PACKAGE_RELEASE="$REPO_ROOT/scripts/package-release.sh"
run_capture "$PACKAGE_RELEASE" --help
assert_eq "package-release --help exit" "0" "$LAST_STATUS"

CLEAN_NOTARY_ENV=(
    env
    -u APPLE_NOTARY_KEY_PATH
    -u APPLE_NOTARY_KEY_ID
    -u APPLE_NOTARY_ISSUER_ID
    -u APPLE_NOTARY_KEYCHAIN_PROFILE
)

assert_fails_with_stderr "package-release missing version" "$PACKAGE_RELEASE" --build-number 1 --output-dir "$TMP_REAL/dist"
assert_fails_with_stderr "package-release missing build number" "$PACKAGE_RELEASE" --version 1.0.0 --output-dir "$TMP_REAL/dist"
assert_fails_with_stderr "package-release missing output dir" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1
assert_fails_with_stderr "package-release invalid semver" "$PACKAGE_RELEASE" --version 1.0 --build-number 1 --output-dir "$TMP_REAL/dist"
assert_fails_with_stderr "package-release zero build number" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 0 --output-dir "$TMP_REAL/dist"
assert_fails_with_stderr "package-release negative build number" "$PACKAGE_RELEASE" --version 1.0.0 --build-number -5 --output-dir "$TMP_REAL/dist"
assert_fails_with_stderr "package-release non-int build number" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1a --output-dir "$TMP_REAL/dist"
assert_fails_with_stderr "package-release notarize ad-hoc default" "${CLEAN_NOTARY_ENV[@]}" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1 --output-dir "$TMP_REAL/dist" --notarize --notary-profile test-prof
assert_fails_with_stderr "package-release notarize ad-hoc explicit" "${CLEAN_NOTARY_ENV[@]}" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1 --output-dir "$TMP_REAL/dist" --sign-identity - --notarize --notary-profile test-prof
assert_fails_with_stderr "package-release notarize missing creds" "${CLEAN_NOTARY_ENV[@]}" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1 --output-dir "$TMP_REAL/dist" --sign-identity "Developer ID Application: Test" --notarize
assert_fails_with_stderr "package-release notarize missing key file" "${CLEAN_NOTARY_ENV[@]}" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1 --output-dir "$TMP_REAL/dist" --sign-identity "Developer ID Application: Test" --notarize --notary-key "$TMP_REAL/missing.p8" --notary-key-id KEY1234567 --notary-issuer 00000000-0000-0000-0000-000000000000
assert_fails_with_stderr "package-release unknown flag" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1 --output-dir "$TMP_REAL/dist" --bogus
assert_fails_with_stderr "package-release unexpected positional" "$PACKAGE_RELEASE" --version 1.0.0 --build-number 1 --output-dir "$TMP_REAL/dist" extra

printf 'PASS: %d packaging assertions succeeded\n' "$PASS_COUNT"
