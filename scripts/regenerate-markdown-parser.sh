#!/usr/bin/env bash
# Rebuilds Sources/CTreeSitterMarkdown/src/{parser.c,scanner.c} from the pinned upstream grammar plus Galley's patch.
# On an unchanged checkout `git diff` stays empty afterwards.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# v0.5.4. To update, change the commit, the checksums and the name of the patch together.
GRAMMAR_COMMIT="41ff24a6c775492c543b09228aeb98d1cd2b3a0f"
GRAMMAR_URL="https://raw.githubusercontent.com/tree-sitter-grammars/tree-sitter-markdown/$GRAMMAR_COMMIT"
PATCH="$REPO_ROOT/patches/tree-sitter-markdown-${GRAMMAR_COMMIT:0:7}.patch"

# Other CLI versions write a different parser.c from the same grammar.
CLI_VERSION="0.27.1"
case "$(uname -sm)" in
    "Darwin arm64")
        CLI_ASSET="tree-sitter-macos-arm64.gz"
        CLI_SHA256="46cb97d9a2c52c94e22d9a76c2f1116156b8b61f98360e2a9cce05fcb197cd4d"
        ;;
    "Darwin x86_64")
        CLI_ASSET="tree-sitter-macos-x64.gz"
        CLI_SHA256="b740262cb0f35be64e39b50ad68b020433924a7bcee5ae5c8e40e68d71215647"
        ;;
    *)
        echo "No pinned tree-sitter CLI for $(uname -sm)" >&2
        exit 1
        ;;
esac

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

fetch() {
    local url="$1" sha256="$2" output="$3"
    mkdir -p "$(dirname "$output")"
    curl --fail --silent --show-error --location --output "$output" "$url"
    if ! echo "$sha256  $output" | shasum -a 256 --check --status; then
        echo "Checksum mismatch: $url" >&2
        exit 1
    fi
}

GRAMMAR_DIR="$WORK_DIR/grammar"
while read -r sha256 path; do
    fetch "$GRAMMAR_URL/$path" "$sha256" "$GRAMMAR_DIR/$path"
done <<'FILES'
f3ecf47636a4a251f2b06f3007aa5282cf6434262064407af2eca7dad5eb955f tree-sitter-markdown/grammar.js
b4db01bb55acba0c1ccacf78450d1f58cde4a1bcbf4de0ea0afe64c39fc6b311 tree-sitter-markdown/src/scanner.c
d5b0fbb4a12a0965480a06a509ae25a27fc9e47df351a10b73d4bdfaec8776b7 common/common.js
108b7cf9b6b81f27f4b7afab787c83cd633b4d276823c5ec494496426d1457eb common/html_entities.json
fd33b7f893012b4771060fd82fa6651a681384ad52aef9f95de02b5f6b9b21c5 tree-sitter.json
FILES

CLI="$WORK_DIR/cli/tree-sitter"
fetch "https://github.com/tree-sitter/tree-sitter/releases/download/v$CLI_VERSION/$CLI_ASSET" "$CLI_SHA256" "$CLI.gz"
gunzip "$CLI.gz"
chmod +x "$CLI"

patch --directory "$GRAMMAR_DIR" --strip 1 --fuzz 0 --input "$PATCH"

# The grammar turns extensions on and off through environment variables, so it gets an empty environment.
# `native` is the CLI's own JavaScript engine, so Node is not needed.
(cd "$GRAMMAR_DIR/tree-sitter-markdown" && env -i HOME="$WORK_DIR" "$CLI" generate --abi 15 --js-runtime native)

cp "$GRAMMAR_DIR/tree-sitter-markdown/src/parser.c" "$GRAMMAR_DIR/tree-sitter-markdown/src/scanner.c" \
    "$REPO_ROOT/Sources/CTreeSitterMarkdown/src/"
echo "Regenerated Sources/CTreeSitterMarkdown/src/parser.c and scanner.c"
