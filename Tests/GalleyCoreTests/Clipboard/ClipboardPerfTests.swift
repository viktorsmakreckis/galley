import Foundation
import XCTest
@testable import GalleyCore

final class ClipboardPerfTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadHostile50kBytes() throws -> [UInt8] {
        let corpusURL = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent("hostile_50k.md")
        guard FileManager.default.fileExists(atPath: corpusURL.path) else {
            XCTFail("Missing \(corpusURL.path); run python3 scripts/generate-corpus.py")
            return []
        }
        return Array(try Data(contentsOf: corpusURL))
    }

    private func lineSliceRange(startOneBased: Int, lineCount: Int, bridge: UTF8UTF16Bridge) throws -> UTF8ByteRange {
        let startLine = try XCTUnwrap(DocumentLineIndex(oneBased: startOneBased))
        let endLine = try XCTUnwrap(DocumentLineIndex(oneBased: startOneBased + lineCount - 1))
        let startRange = try XCTUnwrap(bridge.lineUTF8Range(for: startLine))
        let endRange = try XCTUnwrap(bridge.lineUTF8Range(for: endLine))
        return try XCTUnwrap(UTF8ByteRange(lowerBound: startRange.lowerBound, upperBound: endRange.upperBound))
    }

    func testHostile50kSlice1000LinesRichTextPerformance() throws {
        try XCTSkipUnless(
            BenchRunner.isBenchmarkModeEnabled,
            "Set GALLEY_BENCH=1 to run Release clipboard performance benchmarks"
        )

        let bytes = try loadHostile50kBytes()
        XCTAssertGreaterThan(bytes.count, 3_000_000)

        let engine = DualGrammarEngine(utf8Bytes: bytes, stabilize: true)
        XCTAssertGreaterThanOrEqual(engine.bridge.lineCount, 50_000)

        let sliceRange = try lineSliceRange(startOneBased: 25_000, lineCount: 1_000, bridge: engine.bridge)
        XCTAssertGreaterThan(sliceRange.length, 40_000)

        var lastHTMLBytes = 0
        var lastRTFBytes = 0
        var lastPlainBytes = 0

        let summary = BenchRunner.run(
            name: "ClipboardFormatter.hostile_50k.slice_1000_lines",
            warmup: 1,
            trials: 5
        ) {
            guard let payload = ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: sliceRange) else {
                return BenchTrialOutcome(workItems: 0, checksum: 0, errorCount: 1)
            }
            let htmlCount = payload.html.utf8.count
            let rtfCount = payload.rtf.utf8.count
            let plainCount = payload.plainText.utf8.count
            lastHTMLBytes = htmlCount
            lastRTFBytes = rtfCount
            lastPlainBytes = plainCount

            guard htmlCount > 0, rtfCount > 0, plainCount > 0 else {
                return BenchTrialOutcome(workItems: 0, checksum: 0, errorCount: 1)
            }

            var checksum = BenchRunner.fnv1a64(payload.html.utf8)
            checksum = BenchRunner.combineChecksum(checksum, with: BenchRunner.fnv1a64(payload.rtf.utf8))
            checksum = BenchRunner.combineChecksum(checksum, with: BenchRunner.fnv1a64(payload.plainText.utf8))
            return BenchTrialOutcome(workItems: 1_000, checksum: checksum, errorCount: 0)
        }

        var extractSamples: [Double] = []
        var htmlSamples: [Double] = []
        var rtfSamples: [Double] = []
        var plainSamples: [Double] = []
        var blockCount = 0

        for run in 0..<6 {
            let t0 = ContinuousClock.now
            let doc = MarkdownRichTextExtractor.extract(from: engine, utf8Range: sliceRange)
            let t1 = ContinuousClock.now
            let html = HTMLRenderer.render(doc)
            let t2 = ContinuousClock.now
            let rtf = RTFRenderer.render(doc)
            let t3 = ContinuousClock.now
            let plain = PlainTextRenderer.render(doc)
            let t4 = ContinuousClock.now

            blockCount = doc.blocks.count
            if run >= 1, !html.isEmpty, !rtf.isEmpty, !plain.isEmpty {
                extractSamples.append(Self.milliseconds(from: t0.duration(to: t1)))
                htmlSamples.append(Self.milliseconds(from: t1.duration(to: t2)))
                rtfSamples.append(Self.milliseconds(from: t2.duration(to: t3)))
                plainSamples.append(Self.milliseconds(from: t3.duration(to: t4)))
            }
        }

        var coldSamples: [Double] = []
        for _ in 0..<5 {
            let coldEngine = DualGrammarEngine(utf8Bytes: bytes, stabilize: false)
            let t0 = ContinuousClock.now
            let coldPayload = ClipboardFormatter.formatRenderedRichText(in: coldEngine, utf8Range: sliceRange)
            let elapsed = Self.milliseconds(from: t0.duration(to: ContinuousClock.now))
            XCTAssertNotNil(coldPayload)
            coldSamples.append(elapsed)
        }

        let extractSorted = extractSamples.sorted()
        let htmlSorted = htmlSamples.sorted()
        let rtfSorted = rtfSamples.sorted()
        let plainSorted = plainSamples.sorted()
        let coldSorted = coldSamples.sorted()

        print(summary.formattedSummary)
        print(
            String(
                format: "Slice bytes=%d blocks=%d | output bytes html=%d rtf=%d plain=%d",
                sliceRange.length,
                blockCount,
                lastHTMLBytes,
                lastRTFBytes,
                lastPlainBytes
            )
        )
        print(
            String(
                format: "Phase breakdown (p50 / p99 ms) | extract=%.3f/%.3f html=%.3f/%.3f rtf=%.3f/%.3f plain=%.3f/%.3f",
                BenchRunner.percentile(extractSorted, 0.50),
                BenchRunner.percentile(extractSorted, 0.99),
                BenchRunner.percentile(htmlSorted, 0.50),
                BenchRunner.percentile(htmlSorted, 0.99),
                BenchRunner.percentile(rtfSorted, 0.50),
                BenchRunner.percentile(rtfSorted, 0.99),
                BenchRunner.percentile(plainSorted, 0.50),
                BenchRunner.percentile(plainSorted, 0.99)
            )
        )
        print(
            String(
                format: "Cold inline cache diagnostic (5 fresh engines) | min=%.3fms median=%.3fms p99=%.3fms max=%.3fms",
                coldSorted.first ?? 0,
                BenchRunner.percentile(coldSorted, 0.50),
                BenchRunner.percentile(coldSorted, 0.99),
                coldSorted.last ?? 0
            )
        )

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertLessThanOrEqual(summary.medianMilliseconds, 5.0)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 12.0)
    }

    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}
