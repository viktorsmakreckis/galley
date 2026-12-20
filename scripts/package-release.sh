#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: package-release.sh --version <semver> --build-number <int> --output-dir <dir> [options]

Options:
  --version <semver>          Release SemVer string (required)
  --build-number <int>        Positive integer CFBundleVersion (required)
  --output-dir <dir>          Directory for output zip and sha256 (required)
  --sign-identity <id>        Code signing identity (default: -)
  --notarize                  Submit to Apple notary service, staple, and assess
  --notary-key <path>         App Store Connect API .p8 key path
  --notary-key-id <id>        App Store Connect API Key ID
  --notary-issuer <uuid>      App Store Connect API Issuer UUID
  --notary-profile <profile>  notarytool keychain profile name
  -h, --help                  Show this help message
EOF
}

SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'
BUILD_NUMBER_RE='^[1-9][0-9]*$'

VERSION=""
BUILD_NUMBER=""
OUTPUT_DIR=""
SIGN_IDENTITY="-"
NOTARIZE=0
NOTARY_KEY="${APPLE_NOTARY_KEY_PATH:-}"
NOTARY_KEY_ID="${APPLE_NOTARY_KEY_ID:-}"
NOTARY_ISSUER="${APPLE_NOTARY_ISSUER_ID:-}"
NOTARY_PROFILE="${APPLE_NOTARY_KEYCHAIN_PROFILE:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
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
        --output-dir)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --output-dir requires a value" >&2
                exit 1
            fi
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --sign-identity)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --sign-identity requires a value" >&2
                exit 1
            fi
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --notarize)
            NOTARIZE=1
            shift
            ;;
        --notary-key)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --notary-key requires a value" >&2
                exit 1
            fi
            NOTARY_KEY="$2"
            NOTARY_PROFILE=""
            shift 2
            ;;
        --notary-key-id)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --notary-key-id requires a value" >&2
                exit 1
            fi
            NOTARY_KEY_ID="$2"
            NOTARY_PROFILE=""
            shift 2
            ;;
        --notary-issuer)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --notary-issuer requires a value" >&2
                exit 1
            fi
            NOTARY_ISSUER="$2"
            NOTARY_PROFILE=""
            shift 2
            ;;
        --notary-profile)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --notary-profile requires a value" >&2
                exit 1
            fi
            NOTARY_PROFILE="$2"
            NOTARY_KEY=""
            NOTARY_KEY_ID=""
            NOTARY_ISSUER=""
            shift 2
            ;;
        -*)
            echo "Error: unknown option: $1" >&2
            exit 1
            ;;
        *)
            echo "Error: unexpected positional argument: $1" >&2
            exit 1
            ;;
    esac
done

if [[ -z "$VERSION" ]]; then
    echo "Error: --version is required" >&2
    exit 1
fi
if [[ ! "$VERSION" =~ $SEMVER_RE ]]; then
    echo "Error: invalid SemVer for --version: $VERSION" >&2
    exit 1
fi

if [[ -z "$BUILD_NUMBER" ]]; then
    echo "Error: --build-number is required" >&2
    exit 1
fi
if [[ ! "$BUILD_NUMBER" =~ $BUILD_NUMBER_RE ]]; then
    echo "Error: invalid positive integer for --build-number: $BUILD_NUMBER" >&2
    exit 1
fi

if [[ -z "$OUTPUT_DIR" ]]; then
    echo "Error: --output-dir is required" >&2
    exit 1
fi

NOTARY_AUTH_ARGS=()
if [[ "$NOTARIZE" -eq 1 ]]; then
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        echo "Error: --notarize requires a non-ad-hoc --sign-identity" >&2
        exit 1
    fi
    if [[ -n "$NOTARY_PROFILE" ]]; then
        NOTARY_AUTH_ARGS=(--keychain-profile "$NOTARY_PROFILE")
    elif [[ -n "$NOTARY_KEY" && -n "$NOTARY_KEY_ID" && -n "$NOTARY_ISSUER" ]]; then
        if [[ ! -f "$NOTARY_KEY" ]]; then
            echo "Error: notary key file not found: $NOTARY_KEY" >&2
            exit 1
        fi
        NOTARY_AUTH_ARGS=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
    else
        echo "Error: --notarize requires --notary-profile or all of --notary-key, --notary-key-id, and --notary-issuer" >&2
        exit 1
    fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

STAGE_BASE="${TMPDIR:-/tmp}"
STAGE_DIR="$(mktemp -d "${STAGE_BASE%/}/galley-package.XXXXXX")"
TMP_ZIP=""
TMP_SHA=""

cleanup() {
    rm -rf "$STAGE_DIR"
    if [[ -n "$TMP_ZIP" ]]; then
        rm -f "$TMP_ZIP"
    fi
    if [[ -n "$TMP_SHA" ]]; then
        rm -f "$TMP_SHA"
    fi
}
trap cleanup EXIT

APP_BUNDLE="$("$SCRIPT_DIR/build-app.sh" release \
    --output "$STAGE_DIR/Galley.app" \
    --version "$VERSION" \
    --build-number "$BUILD_NUMBER" \
    --hardened-runtime \
    --sign-identity "$SIGN_IDENTITY")"

plutil -lint "$APP_BUNDLE/Contents/Info.plist" >&2
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE" >&2

if [[ "$NOTARIZE" -eq 1 ]]; then
    SUBMISSION_ZIP="$STAGE_DIR/notary-submission.zip"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$SUBMISSION_ZIP"
    xcrun notarytool submit "$SUBMISSION_ZIP" "${NOTARY_AUTH_ARGS[@]}" --wait >&2
    rm -f "$SUBMISSION_ZIP"
    xcrun stapler staple "$APP_BUNDLE" >&2
    xcrun stapler validate "$APP_BUNDLE" >&2
    spctl --assess --type exec --verbose=4 "$APP_BUNDLE" >&2
fi

ZIP_NAME="Galley-${VERSION}-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$STAGE_DIR/$ZIP_NAME"
(cd "$STAGE_DIR" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")

mkdir -p "$OUTPUT_DIR"
OUT_DIR_CLEAN="$OUTPUT_DIR"
while [[ "$OUT_DIR_CLEAN" == */ && "$OUT_DIR_CLEAN" != "/" ]]; do
    OUT_DIR_CLEAN="${OUT_DIR_CLEAN%/}"
done
if [[ "$OUT_DIR_CLEAN" == "/" ]]; then
    OUT_PREFIX=""
else
    OUT_PREFIX="$OUT_DIR_CLEAN"
fi

TMP_ZIP="$(mktemp "${OUT_PREFIX}/.${ZIP_NAME}.XXXXXX")"
TMP_SHA="$(mktemp "${OUT_PREFIX}/.${ZIP_NAME}.sha256.XXXXXX")"
cp "$STAGE_DIR/$ZIP_NAME" "$TMP_ZIP"
cp "$STAGE_DIR/${ZIP_NAME}.sha256" "$TMP_SHA"
chmod 0644 "$TMP_ZIP" "$TMP_SHA"
mv -f "$TMP_ZIP" "${OUT_PREFIX}/${ZIP_NAME}"
TMP_ZIP=""
mv -f "$TMP_SHA" "${OUT_PREFIX}/${ZIP_NAME}.sha256"
TMP_SHA=""

printf '%s\n' "${OUT_PREFIX}/${ZIP_NAME}"
