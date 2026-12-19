import Darwin
import Foundation
import GalleyApp
import GalleyCore
import os
import XCTest

struct FileSystemBenchSummary: Sendable, Equatable {
    let name: String
    let warmupCount: Int
    let trialCount: Int
    let samplesMilliseconds: [Double]
    let minMilliseconds: Double
    let medianMilliseconds: Double
    let p95Milliseconds: Double
    let p99Milliseconds: Double
    let maxMilliseconds: Double
    let errorCount: Int
    let workItemCount: Int
    let checksum: UInt64

    var formattedSummary: String {
        String(
            format: "%@ | warmup=%d trials=%d min=%.3fms median=%.3fms p95=%.3fms p99=%.3fms max=%.3fms errors=%d items=%d checksum=0x%016llx",
            name,
            warmupCount,
            trialCount,
            minMilliseconds,
            medianMilliseconds,
            p95Milliseconds,
            p99Milliseconds,
            maxMilliseconds,
            errorCount,
            workItemCount,
            checksum
        )
    }
}

enum FileSystemBenchRunner {
    static let fnvOffsetBasis: UInt64 = 14_695_981_039_346_656_037
    static let fnvPrime: UInt64 = 1_099_511_628_211

    static var isBenchmarkModeEnabled: Bool {
        guard let raw = ProcessInfo.processInfo.environment["GALLEY_BENCH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() else {
            return false
        }
        return raw == "1" || raw == "true" || raw == "yes"
    }

    static func fnv1a64(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var hash = fnvOffsetBasis
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* fnvPrime
        }
        return hash
    }

    static func combineChecksum(_ existing: UInt64, with value: UInt64) -> UInt64 {
        var hash = existing
        var remaining = value
        for _ in 0..<8 {
            hash ^= remaining & 0xFF
            hash = hash &* fnvPrime
            remaining >>= 8
        }
        return hash
    }

    static func percentile(_ sortedSamples: [Double], _ fraction: Double) -> Double {
        guard !sortedSamples.isEmpty else {
            return 0
        }
        let clamped = min(max(fraction, 0), 1)
        if sortedSamples.count == 1 {
            return sortedSamples[0]
        }
        let rank = clamped * Double(sortedSamples.count - 1)
        let lowerIndex = Int(rank.rounded(.down))
        let upperIndex = Int(rank.rounded(.up))
        if lowerIndex == upperIndex {
            return sortedSamples[lowerIndex]
        }
        let weight = rank - Double(lowerIndex)
        return sortedSamples[lowerIndex] + weight * (sortedSamples[upperIndex] - sortedSamples[lowerIndex])
    }

    static func summarize(
        name: String,
        warmupCount: Int,
        samplesMilliseconds: [Double],
        errorCount: Int,
        workItemCount: Int,
        checksum: UInt64
    ) -> FileSystemBenchSummary {
        let sorted = samplesMilliseconds.sorted()
        return FileSystemBenchSummary(
            name: name,
            warmupCount: warmupCount,
            trialCount: samplesMilliseconds.count,
            samplesMilliseconds: samplesMilliseconds,
            minMilliseconds: sorted.first ?? 0,
            medianMilliseconds: percentile(sorted, 0.50),
            p95Milliseconds: percentile(sorted, 0.95),
            p99Milliseconds: percentile(sorted, 0.99),
            maxMilliseconds: sorted.last ?? 0,
            errorCount: errorCount,
            workItemCount: workItemCount,
            checksum: checksum
        )
    }

    static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}

struct CommandOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

struct LsofFDSnapshot: Sendable {
    let totalNumericFDs: Int
    let workspaceFDs: [String]
}

final class WatcherEventRecorder: @unchecked Sendable {
    private let condition = NSCondition()
    private var storedEvents: [WorktreeWatcherEvent] = []

    func append(_ event: WorktreeWatcherEvent) {
        condition.lock()
        storedEvents.append(event)
        condition.broadcast()
        condition.unlock()
    }

    func events() -> [WorktreeWatcherEvent] {
        condition.lock()
        let copy = storedEvents
        condition.unlock()
        return copy
    }

    func reset() {
        condition.lock()
        storedEvents.removeAll()
        condition.unlock()
    }

    func waitUntil(
        timeout: TimeInterval,
        predicate: ([WorktreeWatcherEvent]) -> Bool
    ) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        condition.lock()
        defer { condition.unlock() }

        while !predicate(storedEvents) {
            if !condition.wait(until: deadline) {
                return predicate(storedEvents)
            }
        }
        return true
    }
}

enum FileSystemTestSupport {
    static func makeTempDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func isolatedGitEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        return env
    }

    @discardableResult
    static func runCommand(
        executable: String,
        arguments: [String],
        workingDirectory: URL? = nil,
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
        defer {
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
        }

        do {
            try process.run()
        } catch {
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            throw error
        }

        let stderrBox = OSAllocatedUnfairLock(initialState: Data())
        let stderrGroup = DispatchGroup()
        stderrGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            stderrBox.withLock { $0 = data }
            stderrGroup.leave()
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        stderrGroup.wait()
        process.waitUntilExit()

        let stderrData = stderrBox.withLock { $0 }
        return CommandOutput(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        )
    }

    @discardableResult
    static func runGit(
        _ arguments: [String],
        in directory: URL
    ) throws -> CommandOutput {
        let fullArgs = [
            "-c", "commit.gpgsign=false",
            "-c", "core.excludesfile=",
            "-c", "core.autocrlf=false",
            "-c", "core.safecrlf=false"
        ] + arguments
        return try runCommand(
            executable: "/usr/bin/git",
            arguments: fullArgs,
            workingDirectory: directory,
            environment: isolatedGitEnvironment()
        )
    }

    static func createTempGitRepo(prefix: String) throws -> URL {
        let dir = try makeTempDirectory(prefix: prefix)
        let initOut = try runGit(["init", "-q", "-b", "main"], in: dir)
        guard initOut.exitCode == 0 else {
            throw NSError(
                domain: "FileSystemTestSupport",
                code: Int(initOut.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "git init failed: \(initOut.stderr)"]
            )
        }
        _ = try runGit(["config", "user.name", "Galley Test"], in: dir)
        _ = try runGit(["config", "user.email", "galley@example.local"], in: dir)
        return dir
    }

    static func countOpenFileDescriptorsViaLsof(
        workspaceCanonicalRoot: String? = nil
    ) throws -> LsofFDSnapshot {
        let pid = String(getpid())
        let output = try runCommand(
            executable: "/usr/sbin/lsof",
            arguments: ["-n", "-P", "-p", pid, "-Fn"]
        )
        guard output.exitCode == 0 else {
            throw NSError(
                domain: "FileSystemTestSupport",
                code: Int(output.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "lsof failed: \(output.stderr)"]
            )
        }

        let workspacePrefix = workspaceCanonicalRoot.map { $0 == "/" ? "/" : $0 + "/" }
        var totalNumericFDs = 0
        var workspaceFDs: [String] = []
        var currentFDIsNumeric = false

        for line in output.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tag = line.first else {
                continue
            }
            let value = line.dropFirst()
            if tag == "f" {
                let isNumeric = !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber }
                currentFDIsNumeric = isNumeric
                if isNumeric {
                    totalNumericFDs += 1
                }
            } else if tag == "n", currentFDIsNumeric, let root = workspaceCanonicalRoot {
                let name = String(value)
                if name == root || (workspacePrefix.map { name.hasPrefix($0) } ?? false) {
                    workspaceFDs.append(name)
                }
            }
        }

        return LsofFDSnapshot(
            totalNumericFDs: totalNumericFDs,
            workspaceFDs: workspaceFDs
        )
    }

    static func countOpenFileDescriptorsInDevFD() throws -> Int {
        guard let dir = Darwin.opendir("/dev/fd") else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.closedir(dir) }

        let dirDescriptor = Darwin.dirfd(dir)
        var count = 0

        while let entry = Darwin.readdir(dir) {
            let length = Int(entry.pointee.d_namlen)
            guard length > 0 else { continue }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: length) { raw in
                    String(decoding: UnsafeBufferPointer(start: raw, count: length), as: UTF8.self)
                }
            }
            if let fd = Int32(name), fd != dirDescriptor {
                count += 1
            }
        }
        return count
    }

    static func prepareTempGitTortureCopy(prefix: String = "galley-git-torture") throws -> URL {
        let tempRoot = try makeTempDirectory(prefix: prefix)
        let destination = tempRoot.appendingPathComponent("git_torture", isDirectory: true)

        if let corpusRepo = locateGitTortureCorpus() {
            let copyOut = try runCommand(
                executable: "/bin/cp",
                arguments: ["-RpP", corpusRepo.path(percentEncoded: false), destination.path(percentEncoded: false)]
            )
            if copyOut.exitCode == 0 {
                return destination
            }
        }

        try generateFallbackGitTorture(at: destination)
        return destination
    }

    private static func locateGitTortureCorpus() -> URL? {
        var current = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fm = FileManager.default

        while current.path != "/" {
            let manifest = current.appendingPathComponent("Package.swift")
            if fm.fileExists(atPath: manifest.path(percentEncoded: false)) {
                let candidate = current.appendingPathComponent(".build/test-corpus/git_torture", isDirectory: true)
                if fm.fileExists(atPath: candidate.appendingPathComponent(".git").path(percentEncoded: false)) {
                    return candidate
                }
                return nil
            }
            current.deleteLastPathComponent()
        }
        return nil
    }

    private static func generateFallbackGitTorture(at repoURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)

        _ = try runGit(["init", "-q", "-b", "main"], in: repoURL)
        _ = try runGit(["config", "user.name", "Galley Test"], in: repoURL)
        _ = try runGit(["config", "user.email", "galley@example.local"], in: repoURL)

        try Data("*.log\nbuild/\n*.tmp\n".utf8)
            .write(to: repoURL.appendingPathComponent(".gitignore"))
        try Data("*.secret\n".utf8)
            .write(to: repoURL.appendingPathComponent(".git/info/exclude"))

        for d in 0..<14 {
            let sub = repoURL.appendingPathComponent(String(format: "packages/mod_%02d", d), isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            for f in 0..<30 {
                let file = sub.appendingPathComponent(String(format: "File_%02d_%02d.md", d, f))
                let text = "# Module \(d) File \(f)\n\nBranch: main\nContent line \(d)-\(f)\n"
                try Data(text.utf8).write(to: file)
            }
        }

        let loopDir = repoURL.appendingPathComponent("packages/symlink_loop", isDirectory: true)
        try fm.createDirectory(at: loopDir, withIntermediateDirectories: true)
        try Data("# Real file\n".utf8).write(to: loopDir.appendingPathComponent("real.md"))
        try fm.createSymbolicLink(
            atPath: loopDir.appendingPathComponent("parent_loop").path(percentEncoded: false),
            withDestinationPath: ".."
        )
        try fm.createSymbolicLink(
            atPath: loopDir.appendingPathComponent("self_loop").path(percentEncoded: false),
            withDestinationPath: "."
        )

        _ = try runGit(["add", ".gitignore", "packages"], in: repoURL)
        _ = try runGit(["commit", "-q", "-m", "Initial main branch"], in: repoURL)

        _ = try runGit(["checkout", "-q", "-b", "feature-branch"], in: repoURL)
        for d in 0..<14 {
            let sub = repoURL.appendingPathComponent(String(format: "packages/mod_%02d", d), isDirectory: true)
            for f in 0..<30 where d * 30 + f < 400 {
                let file = sub.appendingPathComponent(String(format: "File_%02d_%02d.md", d, f))
                let text = "# Module \(d) File \(f)\n\nBranch: feature-branch\nUpdated content \(d)-\(f)\nExtra line!\n"
                try Data(text.utf8).write(to: file)
            }
        }
        _ = try runGit(["add", "-A", "packages"], in: repoURL)
        _ = try runGit(["commit", "-q", "-m", "Modify 400 files on feature-branch"], in: repoURL)
        _ = try runGit(["checkout", "-q", "main"], in: repoURL)
    }
}
