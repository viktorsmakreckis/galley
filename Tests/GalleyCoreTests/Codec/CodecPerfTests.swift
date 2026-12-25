import Darwin
import Foundation
import XCTest
@testable import GalleyCore

final class CodecPerfTests: XCTestCase {
    func testCodecRoundTripHostile50k() throws {
        guard BenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run CodecPerfTests")
        }

        let corpusFile = Self.markdownCorpusDirectory().appendingPathComponent("hostile_50k.md")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: corpusFile.path(percentEncoded: false)),
            "Missing hostile_50k.md at \(corpusFile.path(percentEncoded: false))"
        )

        let rawBytes = try Data(contentsOf: corpusFile)
        let expectedSHA256 = FileIdentity.sha256(of: rawBytes)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-codec-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetURL = tempDir.appendingPathComponent("hostile_50k.md")
        try rawBytes.write(to: targetURL)
        let targetPath = targetURL.path(percentEncoded: false)
        XCTAssertEqual(Darwin.chmod(targetPath, mode_t(0o640)), 0)

        let attrValue = Data("perf-xattr".utf8)
        let setStatus = attrValue.withUnsafeBytes { buf in
            Darwin.setxattr(targetPath, "com.galley.test", buf.baseAddress, buf.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(setStatus, 0)

        let summary = BenchRunner.run(
            name: "CodecRoundTrip.hostile_50k",
            warmup: 1,
            trials: 5
        ) {
            let decoded = FileCodec.decode(rawBytes)
            let encoded = try FileCodec.encode(decoded.text, metadata: decoded.metadata)
            let result = try AtomicFileWriter.write(encoded, to: targetURL)
            let mismatchCount = result.identity.sha256 == expectedSHA256 ? 0 : 1
            return BenchTrialOutcome(
                workItems: 50_000,
                checksum: BenchRunner.fnv1a64(result.identity.sha256),
                errorCount: mismatchCount
            )
        }

        print(summary.formattedSummary)

        let diskBytes = try Data(contentsOf: targetURL)
        XCTAssertEqual(FileIdentity.sha256(of: diskBytes), expectedSHA256)

        var st = stat()
        XCTAssertEqual(Darwin.lstat(targetPath, &st), 0)
        XCTAssertEqual(UInt16(st.st_mode & 0o7777), 0o640)

        let attrSize = Darwin.getxattr(targetPath, "com.galley.test", nil, 0, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(attrSize, attrValue.count)

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertLessThanOrEqual(summary.medianMilliseconds, 25.0, summary.formattedSummary)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 45.0, summary.formattedSummary)
    }

    /// The part of a save that knows about line endings, for ten edited lines in 50,000.
    func testEncodeEditedFile50k() throws {
        guard BenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run CodecPerfTests")
        }

        var medians: [String: Double] = [:]
        for name in ["uniform", "mixed", "mixed, saved before"] {
            let isMixed = name != "uniform"
            let file = (0..<50_000).map { "Line \($0) of a caf\u{E9} menu." + (isMixed && $0 % 7 == 0 ? "\r\n" : "\n") }.joined()
            let decoded = FileCodec.decode(Data(file.utf8))
            var lines = decoded.text.components(separatedBy: "\n")
            var metadata = decoded.metadata
            for round in 0..<(name == "mixed, saved before" ? 2 : 1) {
                metadata = metadata.withLineEndings(for: lines.joined(separator: "\n"))
                for line in 0..<10 {
                    lines[2_000 + line * 4_700 + round] += " edited"
                }
            }
            let text = lines.joined(separator: "\n")
            let summary = BenchRunner.run(name: "EncodeEdited.50k.\(name)", warmup: 1, trials: 15) {
                let encoded = try FileCodec.encode(text, metadata: metadata)
                return BenchTrialOutcome(workItems: 50_000, checksum: UInt64(encoded.count), errorCount: 0)
            }
            print(summary.formattedSummary)
            medians[name] = summary.medianMilliseconds
        }
        XCTAssertLessThan(try XCTUnwrap(medians["mixed"]), 25)
        XCTAssertLessThan(try XCTUnwrap(medians["mixed, saved before"]), 50)
        XCTAssertLessThan(try XCTUnwrap(medians["uniform"]), 3)
    }

    private static func markdownCorpusDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/test-corpus/markdown", isDirectory: true)
    }
}
