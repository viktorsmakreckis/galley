#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage: $0 <master-icon.png> [output.icns]" >&2
    exit 1
fi

INPUT_PNG="$1"
OUTPUT_ICNS="${2:-$REPO_ROOT/Resources/AppIcon.icns}"

if [[ ! -f "$INPUT_PNG" ]]; then
    echo "Input PNG not found: $INPUT_PNG" >&2
    exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

ICONSET_DIR="$WORK_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
mkdir -p "$(dirname "$OUTPUT_ICNS")"

MASTER_1024="$ICONSET_DIR/icon_512x512@2x.png"

# Inset the full-bleed squircle to macOS HIG proportions (824x824 centered on
# a transparent 1024x1024 canvas with a subtle drop shadow).
swift - "$INPUT_PNG" "$MASTER_1024" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let inputPath = CommandLine.arguments[1]
let outputPath = CommandLine.arguments[2]

let inputURL = URL(fileURLWithPath: inputPath)
guard
    let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
    let inputImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
else {
    fputs("Failed to load input image: \(inputPath)\n", stderr)
    exit(1)
}

let canvasSize = 1024
let insetRect = CGRect(x: 100, y: 100, width: 824, height: 824)

guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    fputs("Failed to create sRGB color space\n", stderr)
    exit(1)
}

let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
guard let context = CGContext(
    data: nil,
    width: canvasSize,
    height: canvasSize,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: bitmapInfo
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

context.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
context.interpolationQuality = .high

if let shadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.28]) {
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: shadowColor)
}

context.draw(inputImage, in: insetRect)

guard let outputImage = context.makeImage() else {
    fputs("Failed to render inset icon image\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: outputPath)
guard let destination = CGImageDestinationCreateWithURL(
    outputURL as CFURL,
    UTType.png.identifier as CFString,
    1,
    nil
) else {
    fputs("Failed to create PNG destination: \(outputPath)\n", stderr)
    exit(1)
}

CGImageDestinationAddImage(destination, outputImage, nil)
guard CGImageDestinationFinalize(destination) else {
    fputs("Failed to write output PNG: \(outputPath)\n", stderr)
    exit(1)
}
SWIFT

# Generate all remaining .iconset sizes from the padded 1024x1024 master using sips.
sips -z 16 16   "$MASTER_1024" --out "$ICONSET_DIR/icon_16x16.png"      >/dev/null
sips -z 32 32   "$MASTER_1024" --out "$ICONSET_DIR/icon_16x16@2x.png"   >/dev/null
sips -z 32 32   "$MASTER_1024" --out "$ICONSET_DIR/icon_32x32.png"      >/dev/null
sips -z 64 64   "$MASTER_1024" --out "$ICONSET_DIR/icon_32x32@2x.png"   >/dev/null
sips -z 128 128 "$MASTER_1024" --out "$ICONSET_DIR/icon_128x128.png"    >/dev/null
sips -z 256 256 "$MASTER_1024" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$MASTER_1024" --out "$ICONSET_DIR/icon_256x256.png"    >/dev/null
sips -z 512 512 "$MASTER_1024" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$MASTER_1024" --out "$ICONSET_DIR/icon_512x512.png"    >/dev/null

iconutil -c icns "$ICONSET_DIR" -o "$OUTPUT_ICNS"

echo "$OUTPUT_ICNS"
