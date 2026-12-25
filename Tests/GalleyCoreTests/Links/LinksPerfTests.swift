import Foundation
import XCTest
@testable import GalleyCore

final class LinksPerfTests: XCTestCase {
    private static let referenceCount = 2_000
    private static let lookupsPerTrial = 2_000
    private static let budgetMilliseconds = 0.5

    private struct Corpus {
        let engine: DualGrammarEngine
        let referenceLinkOffsets: [Int]
        let inlineLinkOffsets: [Int]
    }

    private func requireBenchmarkMode() throws {
        try XCTSkipUnless(BenchRunner.isBenchmarkModeEnabled, "Set GALLEY_BENCH=1 to run link benchmarks")
    }

    private func makeCorpus() throws -> Corpus {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/test-corpus/markdown/hostile_50k.md")
        guard let source = try? String(contentsOf: url, encoding: .utf8) else {
            XCTFail("Missing \(url.path); run python3 scripts/generate-corpus.py")
            throw CocoaError(.fileNoSuchFile)
        }

        let blocks = source.components(separatedBy: "\n\n")
        let step = max(1, blocks.count / Self.referenceCount)
        var output: [String] = []
        for (index, block) in blocks.enumerated() {
            output.append(block)
            if index % step == 0, index / step < Self.referenceCount {
                let number = index / step
                output.append("See [reference \(number)][Ref \(number)] here.")
                output.append("[ref \(number)]: docs/file-\(number).md#part \"Title \(number)\"")
            }
        }

        let engine = DualGrammarEngine(output.joined(separator: "\n\n"))
        let text = engine.buffer.fullString() as NSString
        func offsets(of needle: String) -> [Int] {
            var found: [Int] = []
            var search = NSRange(location: 0, length: text.length)
            while found.count < Self.referenceCount {
                let match = text.range(of: needle, options: .literal, range: search)
                guard match.location != NSNotFound else { break }
                found.append(match.location + 2)
                search = NSRange(location: NSMaxRange(match), length: text.length - NSMaxRange(match))
            }
            return found
        }
        return Corpus(
            engine: engine,
            referenceLinkOffsets: offsets(of: "[reference "),
            inlineLinkOffsets: offsets(of: "](https://galley.local/")
        )
    }

    private func report(
        _ name: String,
        warmups: Int = 1,
        samples: [[Double]],
        errors: Int,
        checksum: UInt64
    ) -> BenchSummary {
        let summary = BenchRunner.summarize(
            name: name,
            warmupCount: warmups,
            samplesMilliseconds: samples.flatMap { $0 },
            errorCount: errors,
            workItemCount: samples.reduce(0) { $0 + $1.count },
            checksum: checksum
        )
        let trialP99s = samples.map { BenchRunner.percentile($0.sorted(), 0.99) }
        print(summary.formattedSummary)
        print(String(format: "    trial p99 range %.4f...%.4f ms", trialP99s.min() ?? 0, trialP99s.max() ?? 0))
        return summary
    }

    private func timed<T>(_ body: () throws -> T) rethrows -> (value: T, milliseconds: Double) {
        let start = ContinuousClock.now
        let value = try body()
        let elapsed = start.duration(to: .now)
        return (value, Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15)
    }

    private func resolve(_ offset: Int, _ engine: DualGrammarEngine, _ index: LinkReferenceDefinitionIndex) throws -> ResolvedLink? {
        LinkTargetResolver.link(at: try XCTUnwrap(UTF16CodeUnitOffset(exact: offset)), in: engine, references: index)
    }

    func testLookupLatency() throws {
        try requireBenchmarkMode()
        let corpus = try makeCorpus()
        let index = LinkReferenceDefinitionIndex(engine: corpus.engine)
        XCTAssertEqual(index.count, Self.referenceCount)
        XCTAssertEqual(corpus.referenceLinkOffsets.count, Self.referenceCount)

        for (name, offsets) in [("reference", corpus.referenceLinkOffsets), ("inline", corpus.inlineLinkOffsets)] {
            for isWarm in [false, true] {
                var samples: [[Double]] = []
                var errors = 0
                var checksum = BenchRunner.fnvOffsetBasis
                for trial in 0..<6 {
                    let engine = isWarm
                        ? corpus.engine
                        : DualGrammarEngine(utf8Bytes: Array(corpus.engine.buffer.fullString().utf8))
                    let targets = isWarm ? Array(offsets.prefix(500)) : offsets
                    var trialSamples: [Double] = []
                    if isWarm {
                        for offset in targets { _ = try resolve(offset, engine, index) }
                    }
                    for lookup in 0..<Self.lookupsPerTrial {
                        let offset = targets[lookup % targets.count]
                        let (link, milliseconds) = try timed { try resolve(offset, engine, index) }
                        trialSamples.append(milliseconds)
                        errors += link == nil ? 1 : 0
                        checksum = BenchRunner.combineChecksum(checksum, with: UInt64(link?.range.length ?? 0))
                    }
                    if trial > 0 { samples.append(trialSamples) }
                }
                let summary = report(
                    "LinkTargetResolver.\(name).\(isWarm ? "warm" : "cold")",
                    samples: samples,
                    errors: errors,
                    checksum: checksum
                )
                XCTAssertEqual(summary.errorCount, 0)
                XCTAssertLessThanOrEqual(summary.p99Milliseconds, Self.budgetMilliseconds)
            }
        }
    }

    func testFirstReferenceLookupAfterAnEdit() throws {
        try requireBenchmarkMode()
        let corpus = try makeCorpus()
        var index = LinkReferenceDefinitionIndex(engine: corpus.engine)
        var lookups: [[Double]] = []
        var updates: [[Double]] = []
        var errors = 0
        var checksum = BenchRunner.fnvOffsetBasis

        for trial in 0..<6 {
            var lookupSamples: [Double] = []
            var updateSamples: [Double] = []
            for step in 0..<400 {
                let offset = corpus.referenceLinkOffsets[(step * 5 + trial) % corpus.referenceLinkOffsets.count]
                let caret = try XCTUnwrap(UTF16Range(nsRange: NSRange(location: offset + 3, length: 0)))
                let result = try XCTUnwrap(corpus.engine.applyEdit(utf16Range: caret, replacement: "x"))
                updateSamples.append(timed { index.update(after: result, in: corpus.engine) }.milliseconds)

                let (link, milliseconds) = try timed { try resolve(offset, corpus.engine, index) }
                lookupSamples.append(milliseconds)
                errors += link == nil ? 1 : 0
                checksum = BenchRunner.combineChecksum(checksum, with: UInt64(link?.range.length ?? 0))

                let typed = try XCTUnwrap(UTF16Range(nsRange: NSRange(location: offset + 3, length: 1)))
                let undo = try XCTUnwrap(corpus.engine.applyEdit(utf16Range: typed, replacement: ""))
                index.update(after: undo, in: corpus.engine)
            }
            if trial > 0 {
                lookups.append(lookupSamples)
                updates.append(updateSamples)
            }
        }
        XCTAssertEqual(index, LinkReferenceDefinitionIndex(engine: corpus.engine))

        let lookup = report("LinkTargetResolver.first_after_edit", samples: lookups, errors: errors, checksum: checksum)
        let update = report("LinkReferenceDefinitionIndex.update", samples: updates, errors: 0, checksum: checksum)
        XCTAssertEqual(lookup.errorCount, 0)
        XCTAssertLessThanOrEqual(lookup.p99Milliseconds, Self.budgetMilliseconds)
        XCTAssertLessThanOrEqual(update.p99Milliseconds, Self.budgetMilliseconds)
    }

    /// Runs for each key that changes the label of a definition, and never for other keys.
    func testFindingTheUsesOfALabel() throws {
        try requireBenchmarkMode()
        let corpus = try makeCorpus()
        let label = LinkMarkup.normalizedLabel(try XCTUnwrap(firstLabel(in: corpus.engine)))
        for (name, labels) in [("one_label", Set([label])), ("no_use", Set(["zz no such label"]))] {
            let summary = BenchRunner.run(name: "LinkReferenceUse.all.\(name)", warmup: 1, trials: 20) {
                let uses = LinkReferenceUse.all(of: labels, in: corpus.engine)
                return BenchTrialOutcome(workItems: 1, checksum: UInt64(uses.count), errorCount: uses.isEmpty == (name == "no_use") ? 0 : 1)
            }
            print(summary.formattedSummary)
            XCTAssertEqual(summary.errorCount, 0)
            XCTAssertLessThan(summary.p99Milliseconds, 8.33)
        }
    }

    private func firstLabel(in engine: DualGrammarEngine) -> String? {
        let text = engine.buffer.fullString()
        return text.range(of: #"(?m)^\[[^\]\n]+\](?=: )"#, options: .regularExpression).map { String(text[$0]) }
    }

    func testFullIndexBuild() throws {
        try requireBenchmarkMode()
        let corpus = try makeCorpus()
        let summary = BenchRunner.run(name: "LinkReferenceDefinitionIndex.full_build", warmup: 1, trials: 5) {
            let index = LinkReferenceDefinitionIndex(engine: corpus.engine)
            return BenchTrialOutcome(
                workItems: index.count,
                checksum: UInt64(index.count),
                errorCount: index.count == Self.referenceCount ? 0 : 1
            )
        }
        print(summary.formattedSummary)
        XCTAssertEqual(summary.errorCount, 0)
    }
}
