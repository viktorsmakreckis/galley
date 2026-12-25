import Foundation
import XCTest
@testable import GalleyCore

final class DocumentSearchPerfTests: XCTestCase {
    private static let literalBudgetMilliseconds = 10.0

    private func loadHostile50k() throws -> UTF8GapBuffer {
        try XCTSkipUnless(
            BenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release document search benchmarks"
        )
        let corpusURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/test-corpus/markdown/hostile_50k.md")
        guard let data = try? Data(contentsOf: corpusURL) else {
            XCTFail("Missing \(corpusURL.path); run python3 scripts/generate-corpus.py")
            throw CocoaError(.fileReadNoSuchFile)
        }
        let middle = try XCTUnwrap(data.range(of: Data("## Section 2500:".utf8))).lowerBound
        var buffer = UTF8GapBuffer(utf8Bytes: Array(data))
        buffer.replaceBytes(in: UTF8ByteRange(emptyAt: UTF8ByteOffset(UInt32(middle))), with: Array("x".utf8))
        return buffer
    }

    private func measure(
        _ name: String,
        _ query: String,
        _ options: DocumentSearchOptions,
        in buffer: UTF8GapBuffer
    ) throws -> BenchSummary {
        var pattern = options.contains(.regularExpression) ? query : NSRegularExpression.escapedPattern(for: query)
        if options.contains(.wholeWord) {
            pattern = "\\b\(pattern)\\b"
        }
        let text = buffer.fullString()
        let expected = try NSRegularExpression(
            pattern: pattern,
            options: options.contains(.caseSensitive) ? .anchorsMatchLines : [.anchorsMatchLines, .caseInsensitive]
        ).matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)

        let summary = BenchRunner.run(name: "DocumentSearch \(name)", warmup: 1, trials: 5) {
            let matches = try DocumentSearchEngine.search(query, options: options, in: buffer).get()
            var checksum = BenchRunner.fnvOffsetBasis
            checksum = BenchRunner.combineChecksum(checksum, with: UInt64(matches.count))
            if let last = matches.last {
                checksum = BenchRunner.combineChecksum(checksum, with: UInt64(last.range.upperBound.rawValue))
            }
            return BenchTrialOutcome(workItems: matches.count, checksum: checksum)
        }
        print(summary.formattedSummary)

        let matches = try DocumentSearchEngine.search(query, options: options, in: buffer).get()
        XCTAssertEqual(matches.map(\.range.nsRange), expected, name)
        XCTAssertEqual(summary.errorCount, 0, name)
        return summary
    }

    func testPlainSearchOf50kLinesStaysWithinBudget() throws {
        let buffer = try loadHostile50k()
        let scenarios: [(name: String, query: String, options: DocumentSearchOptions)] = [
            ("ignoring case, common word", "with", []),
            ("ignoring case, most common letter", "e", []),
            ("ignoring case, one match", "section 1234:", []),
            ("ignoring case, no match", "zzzq", []),
            ("ignoring case, accented", "CAFÉ", []),
            ("ignoring case, CJK", "日本語", []),
            ("case sensitive, common word", "with", .caseSensitive),
            ("whole word, common word", "with", .wholeWord),
            ("whole word, partly rejected", "section", .wholeWord)
        ]
        for scenario in scenarios {
            let summary = try measure(scenario.name, scenario.query, scenario.options, in: buffer)
            XCTAssertLessThanOrEqual(summary.p99Milliseconds, Self.literalBudgetMilliseconds, scenario.name)
        }
    }

    func testRegularExpressionSearchOf50kLines() throws {
        let buffer = try loadHostile50k()
        let scenarios: [(name: String, query: String, options: DocumentSearchOptions)] = [
            ("regex, headings", "^#+ .*$", .regularExpression),
            ("regex, digits after a word", #"section \d+"#, .regularExpression),
            ("regex, no match", "zzzq", .regularExpression),
            ("regex, whole word", "with", [.regularExpression, .wholeWord]),
            ("regex, two groups", #"(\w+) (\w+)"#, .regularExpression)
        ]
        for scenario in scenarios {
            _ = try measure(scenario.name, scenario.query, scenario.options, in: buffer)
        }
    }

    func testReplaceAllOf50kLines() throws {
        let buffer = try loadHostile50k()
        let matches = try DocumentSearchEngine.search("with", in: buffer).get()
        let summary = BenchRunner.run(name: "DocumentSearch edit for Replace All", warmup: 1, trials: 5) {
            let edit = DocumentSearchEngine.edit(replacing: matches, with: "without", options: [], in: buffer)
            return BenchTrialOutcome(workItems: matches.count, checksum: UInt64(edit?.replacement.utf8.count ?? 0))
        }
        print(summary.formattedSummary)
        XCTAssertEqual(summary.errorCount, 0)
    }

    func testHiddenMatchesOf50kLines() throws {
        let buffer = try loadHostile50k()
        let engine = DualGrammarEngine(utf8Bytes: buffer.bytes(in: buffer.fullRange)!)
        let matches = try DocumentSearchEngine.search("e", in: buffer).get()
        let classifier = try XCTUnwrap(HiddenMatchClassifier(.init(engine)))
        let source = BenchRunner.run(name: "HiddenMatches snapshot, main thread", warmup: 1, trials: 5) {
            _ = HiddenMatchClassifier.Source(engine)
            return BenchTrialOutcome(workItems: 1, checksum: 0)
        }
        let once = BenchRunner.run(name: "HiddenMatches once per text, background", warmup: 1, trials: 5) {
            _ = HiddenMatchClassifier(.init(engine))
            return BenchTrialOutcome(workItems: 1, checksum: 0)
        }
        let afterAnEdit = BenchRunner.run(name: "HiddenMatches after an edit, background", warmup: 1, trials: 5) {
            _ = HiddenMatchClassifier(.init(engine), reusing: classifier)
            return BenchTrialOutcome(workItems: 1, checksum: 0)
        }
        let perKey = BenchRunner.run(name: "HiddenMatches per key, main thread", warmup: 1, trials: 5) {
            BenchTrialOutcome(workItems: matches.count, checksum: UInt64(classifier.hiddenCount(in: matches)))
        }
        for summary in [source, once, afterAnEdit, perKey] {
            print(summary.formattedSummary)
            XCTAssertEqual(summary.errorCount, 0)
        }
        print("HiddenMatches \(classifier.hiddenCount(in: matches)) of \(matches.count)")
        XCTAssertLessThanOrEqual(perKey.p99Milliseconds, Self.literalBudgetMilliseconds)
    }
}
