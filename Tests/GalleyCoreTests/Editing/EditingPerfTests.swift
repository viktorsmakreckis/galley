import XCTest
@testable import GalleyCore

final class EditingPerfTests: XCTestCase {
    private func hostile50kText() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent(".build/test-corpus/markdown/hostile_50k.md")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("Missing hostile_50k.md; run python3 scripts/generate-corpus.py")
        }
        return text
    }

    /// Times each call on its own: one unrecorded pass over `selections`, then five recorded ones.
    @discardableResult
    private func measure(
        _ name: String,
        selections: [UTF16Range],
        _ operation: (UTF16Range) -> MarkdownEditPlan?
    ) -> BenchSummary {
        for selection in selections {
            _ = operation(selection)
        }
        var samples: [Double] = []
        var checksum = BenchRunner.fnvOffsetBasis
        for _ in 0..<5 {
            for selection in selections {
                var plan: MarkdownEditPlan?
                let elapsed = ContinuousClock().measure { plan = operation(selection) }
                samples.append(elapsed / .milliseconds(1))
                checksum = BenchRunner.combineChecksum(checksum, with: UInt64(plan?.replacementText.utf16.count ?? 0))
            }
        }
        let summary = BenchRunner.summarize(
            name: name,
            warmupCount: 1,
            samplesMilliseconds: samples,
            errorCount: 0,
            workItemCount: samples.count,
            checksum: checksum
        )
        print("[EditingPerfTests] \(summary.formattedSummary)")
        return summary
    }

    private func caret(at offset: Int) -> UTF16Range {
        UTF16Range(nsRange: NSRange(location: offset, length: 0))!
    }

    /// Ends of about `count` lines, half of them list items and quotes, spread over the whole document.
    private func lineEnds(in text: String, count: Int) -> [UTF16Range] {
        var offset = 0
        var continuing: [Int] = []
        var other: [Int] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            offset += line.utf16.count
            if MarkdownLinePrefix(Array(line.utf16)).containers.isEmpty {
                other.append(offset)
            } else {
                continuing.append(offset)
            }
            offset += 1
        }
        return [continuing, other].flatMap { ends in
            stride(from: 0, to: ends.count, by: max(1, ends.count / (count / 2))).map { caret(at: ends[$0]) }
        }
    }

    func testEditPlansOnHostile50k() throws {
        try XCTSkipUnless(BenchRunner.isBenchmarkModeEnabled, "Set GALLEY_BENCH=1 to run editing benchmarks")
        let text = try hostile50kText()
        let assistant = MarkdownEditAssistant(engine: DualGrammarEngine(text))
        let carets = lineEnds(in: text, count: 1_000)

        let enter = measure("Enter, hostile_50k", selections: carets) { assistant.insertNewline(selection: $0) }
        XCTAssertLessThan(enter.p99Milliseconds, 0.5)

        let tab = measure("Tab, hostile_50k", selections: carets) {
            guard case .edit(let plan) = assistant.shiftListItems(.indent, selection: $0) else {
                return nil
            }
            return plan
        }
        XCTAssertLessThan(tab.p99Milliseconds, 0.5)

        for style in MarkdownInlineStyle.allCases {
            let toggle = measure("\(style), hostile_50k", selections: carets) { assistant.toggle(style, selection: $0)?.plan }
            XCTAssertLessThan(toggle.p99Milliseconds, 2)
        }
        measure("task, hostile_50k", selections: carets) { assistant.toggleTask(selection: $0) }
        measure("link, hostile_50k", selections: carets) { assistant.insertLink(selection: $0, pasteboardText: nil) }

        let everything = UTF16Range(nsRange: NSRange(location: 0, length: text.utf16.count))!
        measure("bold on all of hostile_50k", selections: [everything]) { assistant.toggle(.bold, selection: $0)?.plan }
    }

    func testEditPlansInOneList() throws {
        try XCTSkipUnless(BenchRunner.isBenchmarkModeEnabled, "Set GALLEY_BENCH=1 to run editing benchmarks")
        let lines = (0..<50_000).map { "\(String(repeating: "   ", count: $0 % 5))\($0 / 5 + 1). item **\($0)**" }
        let text = lines.joined(separator: "\n")
        let assistant = MarkdownEditAssistant(engine: DualGrammarEngine(text))
        let carets = lineEnds(in: text, count: 1_000)
        func shift(_ direction: ListShiftDirection, _ selection: UTF16Range) -> MarkdownEditPlan? {
            guard case .edit(let plan) = assistant.shiftListItems(direction, selection: selection) else {
                return nil
            }
            return plan
        }

        let enter = measure("Enter, 50k-item list", selections: carets) { assistant.insertNewline(selection: $0) }
        XCTAssertLessThan(enter.p99Milliseconds, 0.5)
        let spread = stride(from: 0, to: carets.count, by: 25).map { carets[$0] }
        measure("Tab, 50k-item list", selections: spread) { shift(.indent, $0) }
        measure("Shift+Tab, 50k-item list", selections: spread) { shift(.outdent, $0) }
        let everything = UTF16Range(nsRange: NSRange(location: 0, length: text.utf16.count))!
        measure("Tab on all of a 50k-item list", selections: [everything]) { shift(.indent, $0) }
        measure("Shift+Tab on all of a 50k-item list", selections: [everything]) { shift(.outdent, $0) }
    }
}
