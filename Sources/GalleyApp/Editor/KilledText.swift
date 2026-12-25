import AppKit
import GalleyCore

/// The text that Ctrl+K and its relatives have cut and Ctrl+Y inserts. AppKit keeps it for all documents and text fields.
/// Cut from a damaged file, the stand-ins in it are bytes, and only another damaged file can take them.
@MainActor
enum KilledText {
    private static var isFromDamagedFile = false
    /// What AppKit has now in place of text from a damaged file, and that text.
    private static var replaced: (clean: String, original: String)?

    /// AppKit joins what several cuts in a row take away. Bytes and characters that look like them must not mix there.
    static func willCut(inDamagedFile isDamaged: Bool) {
        if isFromDamagedFile, !isDamaged {
            willLeaveDamagedFile()
        } else if isDamaged, !isFromDamagedFile {
            // Reading it ends the row.
            _ = current()
        }
    }

    static func hasCut(inDamagedFile isDamaged: Bool) {
        isFromDamagedFile = isDamaged
        replaced = nil
    }

    /// Call this before Ctrl+Y can insert the text anywhere but in a damaged file.
    static func willLeaveDamagedFile() {
        guard isFromDamagedFile else {
            return
        }
        isFromDamagedFile = false
        let original = current()
        let clean = DamagedByte.replaced(in: original)
        guard clean != original else {
            return
        }
        let view = NSTextView()
        view.string = clean
        view.selectAll(nil)
        view.deleteToEndOfParagraph(nil)
        replaced = (clean, original)
    }

    /// `text` is what AppKit is about to insert.
    static func forDamagedFile(_ text: String) -> String {
        if isFromDamagedFile {
            return text
        }
        return text == replaced?.clean ? replaced?.original ?? text : DamagedByte.replaced(in: text)
    }

    private static func current() -> String {
        let view = NSTextView()
        view.yank(nil)
        return view.string
    }
}
