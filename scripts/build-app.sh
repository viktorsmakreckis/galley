#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: build-app.sh [release|debug] [options]

Options:
  --sign-identity <id>    Code signing identity (default: -)
  --hardened-runtime      Enable Hardened Runtime (--options runtime)
  --output <path>         Output .app bundle path
  --version <semver>      Stamp CFBundleShortVersionString
  --build-number <int>    Stamp numeric CFBundleVersion
  -h, --help              Show this help message
EOF
}

SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'
BUILD_NUMBER_RE='^[1-9][0-9]*$'

CONFIG=""
SIGN_IDENTITY="-"
HARDENED_RUNTIME=0
OUTPUT_PATH=""
VERSION=""
BUILD_NUMBER=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --sign-identity)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --sign-identity requires a non-empty value" >&2
                exit 1
            fi
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --hardened-runtime)
            HARDENED_RUNTIME=1
            shift
            ;;
        --output)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "Error: --output requires a non-empty .app path" >&2
                exit 1
            fi
            OUTPUT_PATH="$2"
            shift 2
            ;;
        --version)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "Error: --version requires a value" >&2
                exit 1
            fi
            VERSION="$2"
            shift 2
            ;;
        --build-number)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "Error: --build-number requires a value" >&2
                exit 1
            fi
            BUILD_NUMBER="$2"
            shift 2
            ;;
        -*)
            echo "Error: unknown option: $1" >&2
            exit 1
            ;;
        *)
            if [[ -n "$CONFIG" ]]; then
                echo "Error: duplicate configuration argument: $1" >&2
                exit 1
            fi
            if [[ "$1" != "release" && "$1" != "debug" ]]; then
                echo "Error: invalid configuration: $1 (expected release or debug)" >&2
                exit 1
            fi
            CONFIG="$1"
            shift
            ;;
    esac
done

CONFIG="${CONFIG:-release}"

if [[ -n "$OUTPUT_PATH" ]]; then
    if [[ "$OUTPUT_PATH" != *.app || "$(basename -- "$OUTPUT_PATH")" == ".app" ]]; then
        echo "Error: --output must end with .app: $OUTPUT_PATH" >&2
        exit 1
    fi
fi

if [[ -n "$VERSION" && ! "$VERSION" =~ $SEMVER_RE ]]; then
    echo "Error: invalid SemVer for --version: $VERSION" >&2
    exit 1
fi

if [[ -n "$BUILD_NUMBER" && ! "$BUILD_NUMBER" =~ $BUILD_NUMBER_RE ]]; then
    echo "Error: invalid positive integer for --build-number: $BUILD_NUMBER" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -n "$OUTPUT_PATH" ]]; then
    if [[ "$OUTPUT_PATH" != /* ]]; then
        APP_BUNDLE="$PWD/$OUTPUT_PATH"
    else
        APP_BUNDLE="$OUTPUT_PATH"
    fi
else
    APP_BUNDLE="$REPO_ROOT/.build/$CONFIG/Galley.app"
fi

cd "$REPO_ROOT"

swift build -c "$CONFIG" --product GalleyApp >&2

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
EXECUTABLE="$BIN_DIR/GalleyApp"

if [[ ! -x "$EXECUTABLE" ]]; then
    echo "Error: built executable not found at $EXECUTABLE" >&2
    exit 1
fi

mkdir -p "$(dirname -- "$APP_BUNDLE")"
rm -rf "$APP_BUNDLE"
mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$APP_BUNDLE/Contents/SharedSupport" \
    "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/GalleyApp"
chmod 0755 "$APP_BUNDLE/Contents/MacOS/GalleyApp"

cp "$REPO_ROOT/Resources/galley" "$APP_BUNDLE/Contents/SharedSupport/galley"
chmod 0755 "$APP_BUNDLE/Contents/SharedSupport/galley"

cp "$REPO_ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$REPO_ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

if [[ -n "$VERSION" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist" >&2
fi

if [[ -n "$BUILD_NUMBER" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist" >&2
fi

plutil -lint "$APP_BUNDLE/Contents/Info.plist" >&2

CODESIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$HARDENED_RUNTIME" -eq 1 ]]; then
    CODESIGN_ARGS+=(--options runtime)
fi
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    CODESIGN_ARGS+=(--timestamp)
fi

codesign "${CODESIGN_ARGS[@]}" "$APP_BUNDLE/Contents/MacOS/GalleyApp" >&2
codesign "${CODESIGN_ARGS[@]}" "$APP_BUNDLE/Contents/SharedSupport/galley" >&2
codesign "${CODESIGN_ARGS[@]}" "$APP_BUNDLE" >&2

printf '%s\n' "$APP_BUNDLE"
