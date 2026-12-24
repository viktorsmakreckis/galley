#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: render-cask.sh --version <semver> --sha256 <hex> [--output <path>]

Options:
  --version <semver>  Release SemVer string (required)
  --sha256 <hex>      Lowercase 64-character SHA-256 hex digest (required)
  --output <path>     Write rendered Cask atomically to path (default: stdout)
  -h, --help          Show this help message
EOF
}

SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'
SHA256_RE='^[0-9a-f]{64}$'

VERSION=""
SHA256=""
OUTPUT_PATH=""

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
        --sha256)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "Error: --sha256 requires a value" >&2
                exit 1
            fi
            SHA256="$2"
            shift 2
            ;;
        --output)
            if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
                echo "Error: --output requires a path" >&2
                exit 1
            fi
            OUTPUT_PATH="$2"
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

if [[ -z "$SHA256" ]]; then
    echo "Error: --sha256 is required" >&2
    exit 1
fi
if [[ ! "$SHA256" =~ $SHA256_RE ]]; then
    echo "Error: --sha256 must be 64 lowercase hexadecimal characters" >&2
    exit 1
fi

render_cask() {
    cat <<EOF
cask "galley" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "https://github.com/viktorsmakreckis/galley/releases/download/v#{version}/Galley-#{version}-arm64.zip"
  name "Galley"
  desc "Native live-preview plain-text Markdown editor"
  homepage "https://github.com/viktorsmakreckis/galley"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Galley.app"
  binary "#{appdir}/Galley.app/Contents/SharedSupport/galley"

  zap trash: [
    "~/.config/galley",
    "~/Library/Application Support/Galley",
    "~/Library/Preferences/com.galley.app.plist",
  ]
end
EOF
}

if [[ -z "$OUTPUT_PATH" ]]; then
    render_cask
    exit 0
fi

if [[ -d "$OUTPUT_PATH" ]]; then
    echo "Error: --output path is a directory: $OUTPUT_PATH" >&2
    exit 1
fi

OUT_DIR="$(dirname -- "$OUTPUT_PATH")"
mkdir -p "$OUT_DIR"

TMP_FILE=""
cleanup() {
    if [[ -n "$TMP_FILE" ]]; then
        rm -f "$TMP_FILE"
    fi
}
trap cleanup EXIT

TMP_FILE="$(mktemp "$OUT_DIR/.render-cask.XXXXXX")"
render_cask > "$TMP_FILE"
chmod 0644 "$TMP_FILE"
mv -f "$TMP_FILE" "$OUTPUT_PATH"
TMP_FILE=""
