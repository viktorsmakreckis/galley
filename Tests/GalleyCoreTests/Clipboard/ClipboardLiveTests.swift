import AppKit
import Foundation
import XCTest
import GalleyCore

@MainActor
final class ClipboardLiveTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadCorpusFile(_ filename: String) throws -> String {
        let url = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            XCTFail("Missing \(url.path); run python3 scripts/generate-corpus.py")
            return ""
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func decodeHTML(_ payload: RenderedRichTextPayload) throws -> NSAttributedString {
        let direct = try XCTUnwrap(NSAttributedString(html: payload.htmlData, options: [.timeout: 20], documentAttributes: nil))
        let throwing = try NSAttributedString(
            data: payload.htmlData,
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue,
                .timeout: 20
            ],
            documentAttributes: nil
        )
        XCTAssertEqual(direct.string, throwing.string)
        return throwing
    }

    private func decodeRTF(_ payload: RenderedRichTextPayload) throws -> NSAttributedString {
        let direct = try XCTUnwrap(NSAttributedString(rtf: payload.rtfData, documentAttributes: nil))
        let throwing = try NSAttributedString(
            data: payload.rtfData,
            options: [
                .documentType: NSAttributedString.DocumentType.rtf
            ],
            documentAttributes: nil
        )
        XCTAssertEqual(direct.string, throwing.string)
        return throwing
    }

    private func attributes(
        for substring: String,
        in attributed: NSAttributedString,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> [NSAttributedString.Key: Any] {
        let nsString = attributed.string as NSString
        let range = nsString.range(of: substring)
        XCTAssertNotEqual(range.location, NSNotFound, "Expected '\(substring)' in decoded text", file: file, line: line)
        guard range.location != NSNotFound else {
            return [:]
        }
        return attributed.attributes(at: range.location, effectiveRange: nil)
    }

    private func assertFontTrait(
        _ trait: NSFontDescriptor.SymbolicTraits,
        for substring: String,
        in attributed: NSAttributedString,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let attrs = try attributes(for: substring, in: attributed, file: file, line: line)
        let font = try XCTUnwrap(attrs[.font] as? NSFont, "Missing font for '\(substring)' in \(label)", file: file, line: line)
        XCTAssertTrue(
            font.fontDescriptor.symbolicTraits.contains(trait),
            "Expected trait \(trait) on '\(substring)' in \(label), got font \(font.fontName) traits=\(font.fontDescriptor.symbolicTraits)",
            file: file,
            line: line
        )
    }

    private func assertLinkURL(
        _ expectedURL: String,
        for substring: String,
        in attributed: NSAttributedString,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let attrs = try attributes(for: substring, in: attributed, file: file, line: line)
        let rawLink = attrs[.link]
        let actualURLString: String?
        if let url = rawLink as? URL {
            actualURLString = url.absoluteString
        } else if let str = rawLink as? String {
            actualURLString = str
        } else {
            actualURLString = nil
        }
        let normalizedActual = actualURLString?.hasSuffix("/") == true && !expectedURL.hasSuffix("/")
            ? String(actualURLString!.dropLast())
            : actualURLString
        XCTAssertEqual(normalizedActual, expectedURL, "Unexpected link URL for '\(substring)' in \(label)", file: file, line: line)
    }

    private func assertStrikethrough(
        for substring: String,
        in attributed: NSAttributedString,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let attrs = try attributes(for: substring, in: attributed, file: file, line: line)
        let style = (attrs[.strikethroughStyle] as? NSNumber)?.intValue ?? 0
        XCTAssertNotEqual(style, 0, "Expected strikethroughStyle != 0 for '\(substring)' in \(label)", file: file, line: line)
    }

    func testShowcaseSampleRoundTripsThroughAppKitHTMLAndRTF() throws {
        let markdown = try loadCorpusFile("showcase_sample.md")
        let engine = DualGrammarEngine(markdown)
        let payload = try XCTUnwrap(
            ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: engine.buffer.fullRange)
        )

        let htmlAttr = try decodeHTML(payload)
        let rtfAttr = try decodeRTF(payload)

        for (label, decoded) in [("HTML", htmlAttr), ("RTF", rtfAttr)] {
            XCTAssertTrue(decoded.string.contains("Galley Live Preview"), label)
            XCTAssertTrue(decoded.string.contains("plain-text Markdown"), label)
            XCTAssertTrue(decoded.string.contains("quiet, readable prose"), label)
            XCTAssertTrue(decoded.string.contains("TextKit 2 architecture notes"), label)
            XCTAssertTrue(decoded.string.contains("👩‍👩‍👧‍👦 family"), label)
            XCTAssertTrue(decoded.string.contains("日本語太字"), label)
            XCTAssertTrue(decoded.string.contains("مرحبا بالعالم"), label)
            XCTAssertTrue(decoded.string.contains("func concealRange"), label)

            XCTAssertFalse(decoded.string.contains("**"), "\(label) leaked **")
            XCTAssertFalse(decoded.string.contains("](https://"), "\(label) leaked link syntax")
            XCTAssertFalse(decoded.string.contains("```"), "\(label) leaked code fence")

            try assertFontTrait(.bold, for: "plain-text Markdown", in: decoded, label: label)
            try assertFontTrait(.italic, for: "quiet, readable prose", in: decoded, label: label)
            try assertFontTrait(.monoSpace, for: "NSTextLayoutManager", in: decoded, label: label)
            try assertFontTrait(.monoSpace, for: "func concealRange", in: decoded, label: label)
            try assertFontTrait(.monoSpace, for: "layoutManager.setRenderingAttributes", in: decoded, label: label)
            try assertLinkURL(
                "https://developer.apple.com/documentation/appkit/textkit",
                for: "TextKit 2 architecture notes",
                in: decoded,
                label: label
            )
        }

        XCTAssertFalse(payload.plainText.contains("**"))
        XCTAssertFalse(payload.plainText.contains("](https://"))
        XCTAssertTrue(payload.plainText.contains("👩‍👩‍👧‍👦 family"))
    }

    func testHostileUnicodePreservesEmojiDiacriticsCJKAndRTL() throws {
        let markdown = try loadCorpusFile("hostile_unicode.md")
        let engine = DualGrammarEngine(markdown)
        let payload = try XCTUnwrap(
            ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: engine.buffer.fullRange)
        )

        let htmlAttr = try decodeHTML(payload)
        let rtfAttr = try decodeRTF(payload)

        for (label, decoded) in [("HTML", htmlAttr), ("RTF", rtfAttr)] {
            XCTAssertTrue(decoded.string.contains("👩‍👩‍👧‍👦 bold emoji"), label)
            XCTAssertTrue(decoded.string.contains("🇺🇸 italic"), label)
            XCTAssertTrue(decoded.string.contains("🧑🏽‍💻 code"), label)
            XCTAssertTrue(decoded.string.contains("link 🏳️‍🌈"), label)
            XCTAssertTrue(decoded.string.contains("cafe\u{0301}") || decoded.string.contains("café"), label)
            XCTAssertTrue(decoded.string.contains("re\u{0301}sume\u{0301}") || decoded.string.contains("résumé"), label)
            XCTAssertTrue(decoded.string.contains("日本語の太字テキストと斜体とコード"), label)
            XCTAssertTrue(decoded.string.contains("مرحبا بالعالم"), label)
            XCTAssertTrue(decoded.string.contains("שלום עולם"), label)

            XCTAssertFalse(decoded.string.contains("**"), "\(label) leaked **")
            XCTAssertFalse(decoded.string.contains("](https://example.com)"), "\(label) leaked link syntax")

            try assertFontTrait(.bold, for: "bold emoji", in: decoded, label: label)
            try assertFontTrait(.italic, for: "italic", in: decoded, label: label)
            let nsDecoded = decoded.string as NSString
            let skinToneCodeRange = nsDecoded.range(of: "🧑🏽‍💻 code")
            XCTAssertNotEqual(skinToneCodeRange.location, NSNotFound, "Missing skin-tone code span in \(label)")
            if skinToneCodeRange.location != NSNotFound {
                let codeWordStart = skinToneCodeRange.location + skinToneCodeRange.length - 4
                let attrs = decoded.attributes(at: codeWordStart, effectiveRange: nil)
                let font = try XCTUnwrap(attrs[.font] as? NSFont, "Missing font for skin-tone code in \(label)")
                XCTAssertTrue(
                    font.fontDescriptor.symbolicTraits.contains(.monoSpace),
                    "Expected .monoSpace on '🧑🏽‍💻 code' in \(label), got \(font.fontName)"
                )
            }
            try assertFontTrait(.bold, for: "太字テキスト", in: decoded, label: label)
            try assertLinkURL("https://example.com", for: "link 🏳️‍🌈", in: decoded, label: label)
        }

        XCTAssertTrue(payload.plainText.contains("👩‍👩‍👧‍👦 bold emoji"))
        XCTAssertTrue(payload.plainText.contains("日本語の太字テキストと斜体とコード"))
        XCTAssertTrue(payload.plainText.contains("مرحبا بالعالم"))
        XCTAssertTrue(payload.plainText.contains("שלום עולם"))
        XCTAssertFalse(payload.plainText.contains("**"))
    }

    func testGFMEdgeCasesPreservesStrikethroughTablesTasksAndReferenceLinks() throws {
        let markdown = try loadCorpusFile("gfm_edge_cases.md")
        let engine = DualGrammarEngine(markdown)
        let payload = try XCTUnwrap(
            ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: engine.buffer.fullRange)
        )

        let htmlAttr = try decodeHTML(payload)
        let rtfAttr = try decodeRTF(payload)

        for (label, decoded) in [("HTML", htmlAttr), ("RTF", rtfAttr)] {
            XCTAssertTrue(decoded.string.contains("Top ATX Heading"), label)
            XCTAssertTrue(decoded.string.contains("Setext Heading One"), label)
            XCTAssertTrue(decoded.string.contains("Setext Heading Two"), label)
            XCTAssertTrue(decoded.string.contains("Heading With Code and Ref Link"), label)
            XCTAssertTrue(decoded.string.contains("Closing Hash Heading"), label)
            XCTAssertTrue(decoded.string.contains("☑ Completed task item"), label)
            XCTAssertTrue(decoded.string.contains("☐ Pending task item"), label)
            XCTAssertTrue(decoded.string.contains("Alpha"), label)
            XCTAssertTrue(decoded.string.contains("gamma"), label)

            XCTAssertFalse(decoded.string.contains("~~"), "\(label) leaked ~~")
            XCTAssertFalse(decoded.string.contains("[ref1]:"), "\(label) leaked ref definition")
            XCTAssertFalse(decoded.string.contains("### Closing"), "\(label) leaked closing hash heading markers")

            try assertFontTrait(.bold, for: "bold", in: decoded, label: label)
            try assertFontTrait(.italic, for: "italic", in: decoded, label: label)
            try assertStrikethrough(for: "strikethrough", in: decoded, label: label)
            try assertFontTrait(.monoSpace, for: "inline code", in: decoded, label: label)
            try assertLinkURL("https://commonmark.org", for: "Ref Link", in: decoded, label: label)
            try assertFontTrait(.bold, for: "gamma", in: decoded, label: label)
            try assertFontTrait(.monoSpace, for: "beta", in: decoded, label: label)
            try assertLinkURL("https://example.com", for: "link", in: decoded, label: label)
            try assertStrikethrough(for: "del", in: decoded, label: label)
        }
    }

    func testPartialSelectionFromShowcaseDecodesCleanly() throws {
        let markdown = try loadCorpusFile("showcase_sample.md")
        let engine = DualGrammarEngine(markdown)
        let needle = "When the caret moves into a **formatted span**, raw delimiters reveal cleanly so edits stay exact. See the [TextKit 2 architecture notes](https://developer.apple.com/documentation/appkit/textkit) for layout fragment behavior."
        let range = try XCTUnwrap(markdown.range(of: needle))
        let start = markdown.utf8.distance(from: markdown.startIndex, to: range.lowerBound)
        let end = markdown.utf8.distance(from: markdown.startIndex, to: range.upperBound)
        let byteRange = try XCTUnwrap(
            UTF8ByteRange(
                lowerBound: try XCTUnwrap(UTF8ByteOffset(exact: start)),
                upperBound: try XCTUnwrap(UTF8ByteOffset(exact: end))
            )
        )

        let payload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: byteRange))
        let htmlAttr = try decodeHTML(payload)
        let rtfAttr = try decodeRTF(payload)

        for (label, decoded) in [("HTML", htmlAttr), ("RTF", rtfAttr)] {
            XCTAssertFalse(decoded.string.contains("Galley Live Preview"), label)
            try assertFontTrait(.bold, for: "formatted span", in: decoded, label: label)
            try assertLinkURL(
                "https://developer.apple.com/documentation/appkit/textkit",
                for: "TextKit 2 architecture notes",
                in: decoded,
                label: label
            )
        }
    }
}
