import XCTest
@testable import GalleyCore

final class MarkdownEmphasisTests: XCTestCase {
    /// By the CommonMark rules, the last asterisk ends the italic that the first marker opens. cmark-gfm does
    /// not look that far back, because an asterisk before it found nothing to end.
    private static let misreadByCmark: Set<String> = ["**(**~b*€**$”.*", " *é**a**  .__**"]

    func testRandomTextReadsAsInCmark() throws {
        let parts = [
            "a", "b", "é", "👍", " ", " ", "\u{3000}", ".", "(", "”", "€", "$",
            "*", "*", "**", "**", "***", "_", "__", "~", "~~", "~~"
        ]
        var random = SplitMix64(seed: 77)
        var styled = 0
        for _ in 0..<20_000 {
            let text = (0..<Int.random(in: 1...12, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined()
            let units = Array(text.utf16)
            let spans = MarkdownEmphasis(units: units).spans(in: 0..<units.count, skipping: [])
            // In `**a* b*`, Foundation forgets the outer italic where the inner one ends.
            let nestsAStyleInItself = spans.contains { outer in
                spans.contains { $0.kind == outer.kind && outer.content.encloses($0.range) }
            }
            guard !nestsAStyleInItself, !Self.misreadByCmark.contains(text) else {
                continue
            }
            let expected = try RenderedMarkdown(text)
            XCTAssertEqual(rendered(units, spans), expected, text.debugDescription)
            styled += spans.isEmpty ? 0 : 1
        }
        XCTAssertGreaterThan(styled, 4_000)
    }

    private func rendered(_ units: [UInt16], _ spans: [InlineSpan]) -> RenderedMarkdown {
        let styles: [(InlineSpan.Kind, MarkdownInlineStyle)] = [
            (.strong, .bold), (.emphasis, .italic), (.strikethrough, .strikethrough)
        ]
        var result = RenderedMarkdown()
        for (offset, unit) in units.enumerated() {
            if spans.contains(where: { $0.opening.contains(offset) || $0.closing.contains(offset) }) {
                continue
            }
            let around = spans.filter { $0.content.contains(offset) }.map(\.kind)
            result.units.append(unit)
            result.styles.append(Set(styles.filter { around.contains($0.0) }.map(\.1)))
        }
        return result
    }
}
