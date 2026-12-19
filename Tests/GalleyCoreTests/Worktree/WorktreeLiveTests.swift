import Foundation
import XCTest
@testable import GalleyCore

final class WorktreeLiveTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDownWithError() throws {
        let fm = FileManager.default
        for dir in tempDirectories.reversed() {
            try? fm.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        try super.tearDownWithError()
    }

    func testGitTortureOracleParityAgainstLiveGit() throws {
        let corpus = try locateGitTortureCorpus()
        let oracleData = try Data(contentsOf: corpus.oracleURL)
        let oracle = try JSONDecoder().decode([String: Bool].self, from: oracleData)
        XCTAssertEqual(oracle.count, 35, "Expected 35 oracle probe paths in git_ignore_oracle.json")

        let snapshot = try WorktreeWalker.walk(rootURL: corpus.repoURL)
        let loadedMatcher = try GitIgnoreMatcher.load(rootURL: corpus.repoURL)
        XCTAssertEqual(snapshot.ignoreMatcher, loadedMatcher)

        var matchedCount = 0
        for path in oracle.keys.sorted() {
            let oracleExpected = try XCTUnwrap(oracle[path])
            let liveGitIgnored = try runGitCheckIgnore(repoURL: corpus.repoURL, relativePath: path)
            XCTAssertEqual(
                oracleExpected,
                liveGitIgnored,
                "Oracle fixture disagrees with live /usr/bin/git for \(path)"
            )

            let snapshotDecision = snapshot.ignoreMatcher.isIgnored(relativePath: path)
            let loaderDecision = loadedMatcher.isIgnored(relativePath: path)
            XCTAssertEqual(
                snapshotDecision,
                liveGitIgnored,
                "WorktreeSnapshot matcher disagrees with live git for \(path)"
            )
            XCTAssertEqual(
                loaderDecision,
                liveGitIgnored,
                "GitIgnoreMatcher.load disagrees with live git for \(path)"
            )
            if snapshotDecision == liveGitIgnored && loaderDecision == liveGitIgnored {
                matchedCount += 1
            }
        }

        XCTAssertEqual(matchedCount, 35)
    }

    func testGitTortureWalkedTreeAndCyclicSymlinkDetection() throws {
        let corpus = try locateGitTortureCorpus()
        let oracleData = try Data(contentsOf: corpus.oracleURL)
        let oracle = try JSONDecoder().decode([String: Bool].self, from: oracleData)

        let snapshot = try WorktreeWalker.walk(rootURL: corpus.repoURL)

        XCTAssertEqual(
            snapshot.skippedCyclicSymlinks,
            [
                "packages/symlink_loop/parent_loop",
                "packages/symlink_loop/self_loop"
            ]
        )
        XCTAssertEqual(snapshot.skippedCyclicSymlinks.count, 2)

        let walkedSet = Set(snapshot.relativePaths)
        XCTAssertTrue(walkedSet.contains("packages/symlink_loop/real.md"))
        XCTAssertFalse(
            snapshot.relativePaths.contains(where: {
                $0.hasPrefix("packages/symlink_loop/parent_loop/")
                    || $0.hasPrefix("packages/symlink_loop/self_loop/")
                    || $0 == ".git"
                    || $0.hasPrefix(".git/")
            })
        )

        let ignoredByLiveGit = try runGitCheckIgnoreBatch(
            repoURL: corpus.repoURL,
            relativePaths: snapshot.relativePaths
        )
        XCTAssertTrue(
            ignoredByLiveGit.isEmpty,
            "Walked files unexpectedly ignored by live git: \(ignoredByLiveGit)"
        )

        let fm = FileManager.default
        for (path, isIgnored) in oracle {
            let fullPath = corpus.repoURL.appendingPathComponent(path).path
            if fm.fileExists(atPath: fullPath) {
                XCTAssertEqual(
                    walkedSet.contains(path),
                    !isIgnored,
                    "Walked presence mismatch for existing oracle file \(path)"
                )
            }
        }
    }

    func testLiveIncrementalUpdatesParityWithLiveGit() throws {
        let repoURL = try makeTempDirectory()
        try runGit(repoURL: repoURL, arguments: ["init", "-q", "-b", "main"])

        try writeFile(at: repoURL.appendingPathComponent(".gitignore"), contents: "*.log\nbuild/\n")
        try writeFile(at: repoURL.appendingPathComponent(".git/info/exclude"), contents: "*.secret\n")
        try writeFile(at: repoURL.appendingPathComponent("docs/readme.md"), contents: "# Readme\n")
        try writeFile(at: repoURL.appendingPathComponent("docs/trace.log"), contents: "log\n")
        try writeFile(at: repoURL.appendingPathComponent("packages/app/.gitignore"), contents: "*.tmp\n!keep.tmp\n")
        try writeFile(at: repoURL.appendingPathComponent("packages/app/drop.tmp"), contents: "drop\n")
        try writeFile(at: repoURL.appendingPathComponent("packages/app/keep.tmp"), contents: "keep\n")

        var snapshot = try WorktreeWalker.walk(rootURL: repoURL)

        try writeFile(at: repoURL.appendingPathComponent("packages/app/.gitignore"), contents: "*.tmp\n!keep.tmp\n!drop.tmp\n")
        try writeFile(at: repoURL.appendingPathComponent("packages/app/new.secret"), contents: "secret\n")
        try writeFile(at: repoURL.appendingPathComponent("packages/app/new.md"), contents: "# New\n")
        snapshot = try snapshot.applying(changedPaths: [
            "packages/app/.gitignore",
            "packages/app/new.secret",
            "packages/app/new.md"
        ])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootURL: repoURL))

        let probes = [
            "docs/readme.md",
            "docs/trace.log",
            "packages/app/drop.tmp",
            "packages/app/keep.tmp",
            "packages/app/new.secret",
            "packages/app/new.md"
        ]
        for probe in probes {
            let expected = try runGitCheckIgnore(repoURL: repoURL, relativePath: probe)
            XCTAssertEqual(
                snapshot.ignoreMatcher.isIgnored(relativePath: probe),
                expected,
                "Incremental matcher diverged from live git on \(probe)"
            )
        }
    }

    private func locateGitTortureCorpus() throws -> (repoURL: URL, oracleURL: URL) {
        var current = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fm = FileManager.default

        while current.path != "/" {
            let packageManifest = current.appendingPathComponent("Package.swift")
            if fm.fileExists(atPath: packageManifest.path) {
                let corpusRoot = current.appendingPathComponent(".build/test-corpus", isDirectory: true)
                let repoURL = corpusRoot.appendingPathComponent("git_torture", isDirectory: true)
                let oracleURL = corpusRoot.appendingPathComponent("git_ignore_oracle.json", isDirectory: false)
                guard fm.fileExists(atPath: repoURL.path), fm.fileExists(atPath: oracleURL.path) else {
                    XCTFail("Missing git_torture corpus at \(corpusRoot.path). Run: python3 scripts/generate-corpus.py")
                    throw CorpusMissingError(path: corpusRoot.path)
                }
                return (repoURL, oracleURL)
            }
            current.deleteLastPathComponent()
        }

        XCTFail("Unable to locate Package.swift from \(#filePath)")
        throw CorpusMissingError(path: #filePath)
    }

    private struct CorpusMissingError: Error {
        let path: String
    }

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-worktree-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDirectories.append(base)
        return base
    }

    private func writeFile(at url: URL, contents: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
    }

    private func gitEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        return env
    }

    private func runGit(repoURL: URL, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.excludesfile="] + arguments
        process.currentDirectoryURL = repoURL
        process.environment = gitEnvironment()
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) failed")
    }

    private func runGitCheckIgnore(repoURL: URL, relativePath: String) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.excludesfile=", "check-ignore", "-q", "--no-index", relativePath]
        process.currentDirectoryURL = repoURL
        process.environment = gitEnvironment()
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let status = process.terminationStatus
        XCTAssertTrue(status == 0 || status == 1, "Unexpected git check-ignore exit \(status) for \(relativePath)")
        return status == 0
    }

    private func runGitCheckIgnoreBatch(repoURL: URL, relativePaths: [String]) throws -> [String] {
        guard !relativePaths.isEmpty else {
            return []
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.excludesfile=", "check-ignore", "--no-index", "--stdin", "-z"]
        process.currentDirectoryURL = repoURL
        process.environment = gitEnvironment()

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        var payload = Data()
        for path in relativePaths {
            payload.append(contentsOf: path.utf8)
            payload.append(0)
        }
        stdinPipe.fileHandleForWriting.write(payload)
        try stdinPipe.fileHandleForWriting.close()

        let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let status = process.terminationStatus
        XCTAssertTrue(status == 0 || status == 1, "Unexpected batch git check-ignore exit \(status)")
        guard !outputData.isEmpty else {
            return []
        }

        return outputData
            .split(separator: 0)
            .map { String(decoding: $0, as: UTF8.self) }
    }
}
