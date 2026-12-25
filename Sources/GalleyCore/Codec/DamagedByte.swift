/// A UTF-8 file can hold a few bytes that are no UTF-8. In the text, a private character of its own stands for each of them,
/// so that a save can write the byte back. Only `DocumentMetadata.hasDamagedBytes` tells such a stand-in from the same
/// character in a healthy file.
public enum DamagedByte {
    /// For the bytes 80 to FF. No font has a picture for these characters.
    public static let standIns: ClosedRange<Unicode.Scalar> = "\u{10FF80}"..."\u{10FFFF}"

    /// For text that leaves the document or comes from outside, where nothing would turn a stand-in back into its byte.
    public static func replaced(in text: String) -> String {
        replacing(in: text, with: "\u{FFFD}")
    }

    /// For text on the page, where every place has to stay the same. A stand-in takes two UTF-16 units and `�` takes one,
    /// so an invisible character that no caret can be in front of comes with it.
    public static func drawn(in text: String) -> String {
        replacing(in: text, with: "\u{FFFD}\u{034F}")
    }

    private static func replacing(in text: String, with replacement: String) -> String {
        guard text.utf8.contains(0xF4) else {
            return text
        }
        var result = "".unicodeScalars
        for scalar in text.unicodeScalars {
            if standIns.contains(scalar) {
                result.append(contentsOf: replacement.unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    // MARK: - In UTF-8

    static func utf8(for byte: UInt8) -> [UInt8] {
        [0xF4, 0x8F, 0xBE | (byte >> 6 & 1), 0x80 | (byte & 0x3F)]
    }

    /// `text` has to be valid UTF-8 with a character at `i`.
    @inline(__always)
    static func isStandIn(at i: Int, in text: UnsafeBufferPointer<UInt8>) -> Bool {
        text[i] == 0xF4 && text[i &+ 1] == 0x8F && text[i &+ 2] >= 0xBE
    }

    static func byte(at i: Int, in text: UnsafeBufferPointer<UInt8>) -> UInt8 {
        0x80 | (text[i &+ 2] & 1) << 6 | (text[i &+ 3] & 0x3F)
    }
}
