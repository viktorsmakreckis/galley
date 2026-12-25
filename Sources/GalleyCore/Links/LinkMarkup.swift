import CTreeSitter
import Foundation

enum LinkMarkup {
    struct Segment {
        let startByte: Int
        let bytes: [UInt8]
    }

    static func segments(of node: TSNode, in buffer: UTF8GapBuffer) -> [Segment] {
        var segments: [Segment] = []
        var cursor = Int(ts_node_start_byte(node))

        func appendSegment(upTo end: Int) {
            if let range = byteRange(cursor, end), !range.isEmpty, let bytes = buffer.bytes(in: range) {
                segments.append(Segment(startByte: cursor, bytes: bytes))
            }
        }

        SyntaxNode.forEachDescendant(of: node) { descendant in
            guard SyntaxNode.isType(descendant, "block_continuation") else {
                return true
            }
            appendSegment(upTo: Int(ts_node_start_byte(descendant)))
            cursor = max(cursor, Int(ts_node_end_byte(descendant)))
            return false
        }
        appendSegment(upTo: Int(ts_node_end_byte(node)))
        return segments
    }

    static func text(of node: TSNode, in buffer: UTF8GapBuffer) -> String {
        String(decoding: segments(of: node, in: buffer).flatMap(\.bytes), as: UTF8.self)
    }

    static func text(of node: TSNode, in buffer: UTF8GapBuffer, within included: [UTF8ByteRange]) -> String {
        text(from: Int(ts_node_start_byte(node)), to: Int(ts_node_end_byte(node)), in: buffer, within: included)
    }

    static func text(from start: Int, to end: Int, in buffer: UTF8GapBuffer, within included: [UTF8ByteRange]) -> String {
        var bytes: [UInt8] = []
        for range in included {
            let clipped = byteRange(max(start, range.lowerBound.rawValue), min(end, range.upperBound.rawValue))
            if let clipped, let slice = buffer.bytes(in: clipped) {
                bytes.append(contentsOf: slice)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func includedRanges(of descriptor: InlineNodeDescriptor) -> [UTF8ByteRange] {
        guard !descriptor.relativeIncludedRanges.isEmpty else {
            return [descriptor.byteRange]
        }
        let base = descriptor.byteRange.lowerBound.rawValue
        return descriptor.relativeIncludedRanges.compactMap { relative in
            byteRange(
                base + relative.byteRange.lowerBound.rawValue,
                base + relative.byteRange.upperBound.rawValue
            )
        }
    }

    static func destination(fromRaw raw: String) -> String {
        var destination = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if destination.count >= 2, destination.hasPrefix("<"), destination.hasSuffix(">") {
            destination.removeFirst()
            destination.removeLast()
        }
        return unescape(destination)
    }

    static func title(fromRaw raw: String) -> String {
        let quotes: [(open: String, close: String)] = [("\"", "\""), ("'", "'"), ("(", ")")]
        let isQuoted = raw.count >= 2 && quotes.contains { raw.hasPrefix($0.open) && raw.hasSuffix($0.close) }
        return unescape(isQuoted ? String(raw.dropFirst().dropLast()) : raw)
    }

    /// What names the definition of a reference link or picture. In `[text][]` and `[text]` it is the text.
    static func label(ofReference node: TSNode) -> TSNode? {
        let children = SyntaxNode.namedChildren(of: node)
        return children.first { SyntaxNode.isType($0, "link_label") }
            ?? children.first { SyntaxNode.isType($0, "link_text") || SyntaxNode.isType($0, "image_description") }
    }

    /// CommonMark label matching: no brackets, collapsed whitespace, case folded.
    static func normalizedLabel(_ rawLabel: String) -> String {
        var label = rawLabel[...]
        if label.count >= 2, label.hasPrefix("["), label.hasSuffix("]") {
            label = label.dropFirst().dropLast()
        }
        return label
            .split { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
            .joined(separator: " ")
            .lowercased()
    }

    static func byteRange(_ start: Int, _ end: Int) -> UTF8ByteRange? {
        guard let lower = UTF8ByteOffset(exact: start), let upper = UTF8ByteOffset(exact: end) else {
            return nil
        }
        return UTF8ByteRange(lowerBound: lower, upperBound: upper)
    }

    private static func isASCIIPunctuation(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E:
            return true
        default:
            return false
        }
    }

    static func unescape(_ raw: String) -> String {
        let bytes = Array(raw.utf8)
        var needsWork = false
        for byte in bytes {
            if byte == UInt8(ascii: "\\") || byte == UInt8(ascii: "&") {
                needsWork = true
                break
            }
        }
        guard needsWork else {
            return raw
        }

        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var idx = 0
        while idx < bytes.count {
            let byte = bytes[idx]
            if byte == UInt8(ascii: "\\"), idx + 1 < bytes.count, isASCIIPunctuation(bytes[idx + 1]) {
                out.append(bytes[idx + 1])
                idx += 2
                continue
            }
            if byte == UInt8(ascii: "&") {
                let searchLimit = min(bytes.count, idx + 32)
                var semi = idx + 1
                while semi < searchLimit && bytes[semi] != UInt8(ascii: ";") {
                    semi += 1
                }
                if semi < searchLimit && bytes[semi] == UInt8(ascii: ";") {
                    let candidate = String(decoding: bytes[idx...semi], as: UTF8.self)
                    if let decoded = decodeNumericCharacterReference(candidate) ?? decodeNamedEntity(candidate) {
                        out.append(contentsOf: decoded.utf8)
                        idx = semi + 1
                        continue
                    }
                }
            }
            out.append(byte)
            idx += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func decodeNumericCharacterReference(_ raw: String) -> String? {
        guard raw.count >= 4, raw.hasPrefix("&#"), raw.hasSuffix(";") else {
            return nil
        }
        let body = raw.dropFirst(2).dropLast()
        guard !body.isEmpty else {
            return nil
        }
        let codePoint: UInt32?
        if body.hasPrefix("x") || body.hasPrefix("X") {
            let hex = body.dropFirst()
            guard !hex.isEmpty, hex.count <= 6 else {
                return nil
            }
            codePoint = UInt32(hex, radix: 16)
        } else {
            guard body.count <= 7 else {
                return nil
            }
            codePoint = UInt32(body, radix: 10)
        }
        guard let value = codePoint else {
            return nil
        }
        if value == 0 {
            return "\u{FFFD}"
        }
        guard let scalar = Unicode.Scalar(value) else {
            return "\u{FFFD}"
        }
        return String(scalar)
    }

    static func decodeNamedEntity(_ raw: String) -> String? {
        guard raw.count >= 3, raw.hasPrefix("&"), raw.hasSuffix(";") else {
            return nil
        }
        let name = String(raw.dropFirst().dropLast())
        return namedEntities[name]
    }

    private static let namedEntities: [String: String] = [
        "amp": "&",
        "AMP": "&",
        "lt": "<",
        "LT": "<",
        "gt": ">",
        "GT": ">",
        "quot": "\"",
        "QUOT": "\"",
        "apos": "'",
        "nbsp": "\u{00A0}",
        "ensp": "\u{2002}",
        "emsp": "\u{2003}",
        "thinsp": "\u{2009}",
        "shy": "\u{00AD}",
        "ndash": "\u{2013}",
        "mdash": "\u{2014}",
        "lsquo": "\u{2018}",
        "rsquo": "\u{2019}",
        "ldquo": "\u{201C}",
        "rdquo": "\u{201D}",
        "laquo": "\u{00AB}",
        "raquo": "\u{00BB}",
        "lsaquo": "\u{2039}",
        "rsaquo": "\u{203A}",
        "bull": "\u{2022}",
        "middot": "\u{00B7}",
        "hellip": "\u{2026}",
        "copy": "\u{00A9}",
        "COPY": "\u{00A9}",
        "reg": "\u{00AE}",
        "REG": "\u{00AE}",
        "trade": "\u{2122}",
        "times": "\u{00D7}",
        "divide": "\u{00F7}",
        "plusmn": "\u{00B1}",
        "minus": "\u{2212}",
        "deg": "\u{00B0}",
        "sect": "\u{00A7}",
        "para": "\u{00B6}",
        "euro": "\u{20AC}",
        "pound": "\u{00A3}",
        "yen": "\u{00A5}",
        "cent": "\u{00A2}",
        "larr": "\u{2190}",
        "uarr": "\u{2191}",
        "rarr": "\u{2192}",
        "darr": "\u{2193}",
        "harr": "\u{2194}",
        "lArr": "\u{21D0}",
        "rArr": "\u{21D2}",
        "ne": "\u{2260}",
        "le": "\u{2264}",
        "ge": "\u{2265}",
        "infin": "\u{221E}",
        "check": "\u{2713}",
        "cross": "\u{2717}",
        "dagger": "\u{2020}",
        "Dagger": "\u{2021}",
        "permil": "\u{2030}",
        "prime": "\u{2032}",
        "Prime": "\u{2033}",
        "iexcl": "\u{00A1}",
        "iquest": "\u{00BF}",
        "frac14": "\u{00BC}",
        "frac12": "\u{00BD}",
        "frac34": "\u{00BE}",
        "sup1": "\u{00B9}",
        "sup2": "\u{00B2}",
        "sup3": "\u{00B3}",
        "micro": "\u{00B5}",
        "not": "\u{00AC}"
    ]
}
