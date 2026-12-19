import Foundation
import XCTest
@testable import GalleyCore

final class CodecLiveTests: XCTestCase {
    private static let corpusFileNames: [String] = [
        "hostile_crlf.md",
        "hostile_mixed_eol.md",
        "hostile_bom_no_trailing_nl.md",
        "hostile_unicode.md",
        "gfm_edge_cases.md"
    ]

    func testHostileCorpusGitRoundTripAndMinimalSingleCharEdit() throws {
        let corpusDir = Self.markdownCorpusDirectory()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: corpusDir.path(percentEncoded: false)),
            "Missing test corpus at \(corpusDir.path(percentEncoded: false)). Run python3 scripts/generate-corpus.py"
        )

        let repoDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-codec-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repoDir) }

        var originalDigests: [String: String] = [:]
        var expectedXattrs: [String: String] = [:]

        for fileName in Self.corpusFileNames {
            let sourceURL = corpusDir.appendingPathComponent(fileName)
            let destURL = repoDir.appendingPathComponent(fileName)
            try FileManager.default.copyItem(at: sourceURL, to: destURL)

            let shasumOutput = try runCommand(
                executable: "/usr/bin/shasum",
                arguments: ["-a", "256", destURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(shasumOutput.exitCode, 0, shasumOutput.stderr)
            let digestHex = String(shasumOutput.stdout.prefix(64))
            originalDigests[fileName] = digestHex

            let chmodResult = try runCommand(
                executable: "/bin/chmod",
                arguments: ["0640", destURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(chmodResult.exitCode, 0, chmodResult.stderr)

            let attrValue = "galley-live-\(fileName)"
            expectedXattrs[fileName] = attrValue
            let xattrWrite = try runCommand(
                executable: "/usr/bin/xattr",
                arguments: ["-w", "com.galley.test", attrValue, destURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(xattrWrite.exitCode, 0, xattrWrite.stderr)
        }

        let gitEnv = Self.isolatedGitEnvironment()
        XCTAssertEqual(
            try runGit(["init", "-b", "main"], in: repoDir, environment: gitEnv).exitCode,
            0
        )
        XCTAssertEqual(
            try runGit(["add", "."], in: repoDir, environment: gitEnv).exitCode,
            0
        )
        XCTAssertEqual(
            try runGit(
                ["-c", "user.name=Galley Test", "-c", "user.email=galley@example.local", "commit", "-m", "Add hostile corpus"],
                in: repoDir,
                environment: gitEnv
            ).exitCode,
            0
        )

        for fileName in Self.corpusFileNames {
            let fileURL = repoDir.appendingPathComponent(fileName)
            let rawData = try Data(contentsOf: fileURL)
            let decoded = FileCodec.decode(rawData)
            let encoded = try FileCodec.encode(decoded.text, metadata: decoded.metadata)
            let writeResult = try AtomicFileWriter.write(encoded, to: fileURL)

            let expectedDigest = try XCTUnwrap(originalDigests[fileName])
            XCTAssertEqual(writeResult.identity.sha256Hex, expectedDigest, fileName)

            let shasumAfter = try runCommand(
                executable: "/usr/bin/shasum",
                arguments: ["-a", "256", fileURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(shasumAfter.exitCode, 0, shasumAfter.stderr)
            XCTAssertEqual(String(shasumAfter.stdout.prefix(64)), expectedDigest, fileName)

            let modeOut = try runCommand(
                executable: "/usr/bin/stat",
                arguments: ["-f", "%Lp", fileURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(modeOut.exitCode, 0, modeOut.stderr)
            XCTAssertEqual(modeOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "640", fileName)

            let inodeOut = try runCommand(
                executable: "/usr/bin/stat",
                arguments: ["-f", "%i", fileURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(inodeOut.exitCode, 0, inodeOut.stderr)
            XCTAssertEqual(
                inodeOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                String(writeResult.identity.inode),
                fileName
            )

            let xattrOut = try runCommand(
                executable: "/usr/bin/xattr",
                arguments: ["-p", "com.galley.test", fileURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(xattrOut.exitCode, 0, xattrOut.stderr)
            XCTAssertEqual(
                xattrOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                expectedXattrs[fileName],
                fileName
            )
        }

        let gitDiffClean = try runGit(["diff", "--exit-code"], in: repoDir, environment: gitEnv)
        XCTAssertEqual(gitDiffClean.exitCode, 0, "Unexpected git diff after round-trip:\n\(gitDiffClean.stdout)")

        try assertNoTempFiles(in: repoDir)

        for fileName in Self.corpusFileNames {
            let fileURL = repoDir.appendingPathComponent(fileName)
            let originalBytes = try Data(contentsOf: fileURL)
            let decoded = FileCodec.decode(originalBytes)

            let editedText = try mutateFirstASCIILetter(in: decoded.text)
            let encoded = try FileCodec.encode(editedText, metadata: decoded.metadata)
            _ = try AtomicFileWriter.write(encoded, to: fileURL)

            let diffResult = try runGit(
                ["diff", "--unified=0", "--", fileName],
                in: repoDir,
                environment: gitEnv
            )
            XCTAssertEqual(diffResult.exitCode, 0, diffResult.stderr)

            let diffLines = diffResult.stdout.utf8
                .split(separator: 0x0A, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            let removedCount = diffLines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
            let addedCount = diffLines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
            XCTAssertEqual(removedCount, 1, "Expected 1 removed line for \(fileName), got:\n\(diffResult.stdout)")
            XCTAssertEqual(addedCount, 1, "Expected 1 added line for \(fileName), got:\n\(diffResult.stdout)")

            let editedBytes = try Data(contentsOf: fileURL)
            XCTAssertEqual(editedBytes.count, originalBytes.count, fileName)
            let byteDiffCount = zip(originalBytes, editedBytes).filter { $0 != $1 }.count
            XCTAssertEqual(byteDiffCount, 1, "Expected exact 1-byte diff for \(fileName)")

            let modeOut = try runCommand(
                executable: "/usr/bin/stat",
                arguments: ["-f", "%Lp", fileURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(modeOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "640", fileName)

            let xattrOut = try runCommand(
                executable: "/usr/bin/xattr",
                arguments: ["-p", "com.galley.test", fileURL.path(percentEncoded: false)],
                workingDirectory: repoDir
            )
            XCTAssertEqual(
                xattrOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                expectedXattrs[fileName],
                fileName
            )
        }

        try assertNoTempFiles(in: repoDir)
    }

    private enum LiveTestError: Error {
        case noEditableASCIILetter
    }

    private func mutateFirstASCIILetter(in text: String) throws -> String {
        var bytes = Array(text.utf8)
        for index in bytes.indices {
            let b = bytes[index]
            if b >= 0x41 && b <= 0x59 {
                bytes[index] = b + 1
                return String(decoding: bytes, as: UTF8.self)
            }
            if b >= 0x61 && b <= 0x79 {
                bytes[index] = b + 1
                return String(decoding: bytes, as: UTF8.self)
            }
        }
        throw LiveTestError.noEditableASCIILetter
    }

    private func assertNoTempFiles(in directory: URL) throws {
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        let leftovers = entries.filter { $0.hasPrefix(".galley-tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "Unexpected temp files remained: \(leftovers)")
    }

    private static func markdownCorpusDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/test-corpus/markdown", isDirectory: true)
    }

    private static func isolatedGitEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        return env
    }

    private struct CommandOutput {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func runGit(
        _ arguments: [String],
        in directory: URL,
        environment: [String: String]
    ) throws -> CommandOutput {
        let fullArgs = [
            "-c", "commit.gpgsign=false",
            "-c", "core.autocrlf=false",
            "-c", "core.safecrlf=false"
        ] + arguments
        return try runCommand(
            executable: "/usr/bin/git",
            arguments: fullArgs,
            workingDirectory: directory,
            environment: environment
        )
    }

    private func runCommand(
        executable: String,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String]? = nil
    ) throws -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        if let environment {
            process.environment = environment
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return CommandOutput(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        )
    }
}
