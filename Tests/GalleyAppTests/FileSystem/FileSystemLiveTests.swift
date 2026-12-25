import Foundation
import GalleyCore
import os
import XCTest
@testable import GalleyApp

final class FileSystemLiveTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirectories.reversed() {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        try super.tearDownWithError()
    }

    private func trackTempRoot(_ url: URL) {
        tempDirectories.append(url)
    }

    func testFiftyRapidAtomicSavesZeroSpuriousReloadLoops() async throws {
        let repoURL = try FileSystemTestSupport.createTempGitRepo(prefix: "galley-live-echo")
        trackTempRoot(repoURL)

        let fileURL = repoURL.appendingPathComponent("document.md")
        let initialBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# Echo Storm\r\n\r\nSave #0\r\n".utf8)
        try initialBytes.write(to: fileURL)

        XCTAssertEqual(
            try FileSystemTestSupport.runCommand(
                executable: "/bin/chmod",
                arguments: ["0640", fileURL.path(percentEncoded: false)]
            ).exitCode,
            0
        )
        XCTAssertEqual(
            try FileSystemTestSupport.runCommand(
                executable: "/usr/bin/xattr",
                arguments: ["-w", "com.galley.test", "echo-storm-xattr", fileURL.path(percentEncoded: false)]
            ).exitCode,
            0
        )
        _ = try FileSystemTestSupport.runGit(["add", "document.md"], in: repoURL)
        _ = try FileSystemTestSupport.runGit(["commit", "-q", "-m", "Initial doc"], in: repoURL)

        let io = CoordinatedDocumentIO()
        let initialSnapshot = try await io.load(url: fileURL)
        let recorder = WatcherEventRecorder()

        let watcher = try WorktreeFSEventsWatcher(
            rootURL: repoURL,
            documentIO: io,
            latency: 0.15,
            onEvent: { event in
                recorder.append(event)
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        var lastResult: AtomicWriteResult?
        for step in 1...50 {
            let nextText = "# Echo Storm\n\nSave #\(step)\n"
            lastResult = try await io.save(text: nextText, metadata: initialSnapshot.metadata, to: fileURL)
        }

        watcher.flushSync()
        try await Task.sleep(for: .milliseconds(300))
        watcher.flushSync()

        let events = recorder.events()
        let echoIgnored = events.filter {
            if case .documentReloaded(_, .echoIgnored, _) = $0 { return true }
            return false
        }
        let spuriousAutoReloads = events.filter {
            if case .documentReloaded(_, .autoReloaded, _) = $0 { return true }
            return false
        }
        let spuriousConflicts = events.filter {
            if case .documentReloaded(_, .conflictDetected, _) = $0 { return true }
            return false
        }
        let errors = events.filter {
            if case .watcherError = $0 { return true }
            return false
        }

        XCTAssertGreaterThanOrEqual(echoIgnored.count, 1, "Expected watcher to observe and suppress self-save echoes")
        XCTAssertEqual(spuriousAutoReloads.count, 0, "Expected 0 spurious auto-reloads")
        XCTAssertEqual(spuriousConflicts.count, 0, "Expected 0 spurious conflicts")
        XCTAssertEqual(errors.count, 0, "Unexpected watcher errors: \(errors)")
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)

        let finalResult = try XCTUnwrap(lastResult)
        let expectedFinalBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# Echo Storm\r\n\r\nSave #50\r\n".utf8)
        let shasumOut = try FileSystemTestSupport.runCommand(
            executable: "/usr/bin/shasum",
            arguments: ["-a", "256", fileURL.path(percentEncoded: false)]
        )
        XCTAssertEqual(shasumOut.exitCode, 0)
        XCTAssertEqual(
            String(shasumOut.stdout.prefix(64)),
            FileIdentity.hexString(for: FileIdentity.sha256(of: expectedFinalBytes))
        )
        XCTAssertEqual(finalResult.identity.sha256, FileIdentity.sha256(of: expectedFinalBytes))

        let modeOut = try FileSystemTestSupport.runCommand(
            executable: "/usr/bin/stat",
            arguments: ["-f", "%Lp", fileURL.path(percentEncoded: false)]
        )
        XCTAssertEqual(modeOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "640")

        let xattrOut = try FileSystemTestSupport.runCommand(
            executable: "/usr/bin/xattr",
            arguments: ["-p", "com.galley.test", fileURL.path(percentEncoded: false)]
        )
        XCTAssertEqual(xattrOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "echo-storm-xattr")

        let entries = try FileManager.default.contentsOfDirectory(atPath: repoURL.path(percentEncoded: false))
        let leftovers = entries.filter { $0.hasPrefix(".galley-tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "Leftover temp files found: \(leftovers)")
    }

    func testExternalEditsAcross200TrackedCleanAndDirtyFiles() async throws {
        let repoURL = try FileSystemTestSupport.createTempGitRepo(prefix: "galley-live-200")
        trackTempRoot(repoURL)

        var fileURLs: [URL] = []
        fileURLs.reserveCapacity(200)
        for index in 0..<200 {
            let subdir = repoURL.appendingPathComponent(String(format: "docs/group_%02d", index / 20), isDirectory: true)
            try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
            let url = subdir.appendingPathComponent(String(format: "doc_%03d.md", index))
            try Data("# Document \(index)\n\nInitial version\n".utf8).write(to: url)
            fileURLs.append(url)
        }
        _ = try FileSystemTestSupport.runGit(["add", "docs"], in: repoURL)
        _ = try FileSystemTestSupport.runGit(["commit", "-q", "-m", "Add 200 docs"], in: repoURL)

        let io = CoordinatedDocumentIO()
        let memoryState = OSAllocatedUnfairLock(initialState: [CanonicalFilePath: String]())
        let conflicts = OSAllocatedUnfairLock(initialState: [CanonicalFilePath: String]())

        let cleanURLs = Array(fileURLs.prefix(140))
        let dirtyURLs = Array(fileURLs.suffix(60))

        for url in fileURLs {
            let snap = try await io.load(url: url)
            memoryState.withLock { $0[snap.canonicalPath] = snap.text }
        }
        for (offset, url) in dirtyURLs.enumerated() {
            let canonical = CanonicalFilePath(url: url)
            memoryState.withLock { $0[canonical] = "# Local Dirty Edit \(offset)\n" }
            _ = io.markBufferEdited(url: url)
        }

        let recorder = WatcherEventRecorder()
        let watcher = try WorktreeFSEventsWatcher(
            rootURL: repoURL,
            documentIO: io,
            latency: 0.15,
            onEvent: { event in
                switch event {
                case .documentReloaded(_, .autoReloaded(let snapshot), _):
                    memoryState.withLock { $0[snapshot.canonicalPath] = snapshot.text }
                case .documentReloaded(let url, .conflictDetected(_, _, let diskText), _):
                    conflicts.withLock { $0[CanonicalFilePath(url: url)] = diskText }
                default:
                    break
                }
                recorder.append(event)
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        var expectedDiskText: [CanonicalFilePath: String] = [:]
        var expectedDiskSHA: [CanonicalFilePath: Data] = [:]
        for (index, url) in fileURLs.enumerated() {
            let updatedText = "# Document \(index)\n\nExternal update batch\n"
            let bytes = Data(updatedText.utf8)
            _ = try AtomicFileWriter.write(bytes, to: url)
            let canonical = CanonicalFilePath(url: url)
            expectedDiskText[canonical] = updatedText
            expectedDiskSHA[canonical] = FileIdentity.sha256(of: bytes)
        }

        let cleanSet = Set(cleanURLs.map { CanonicalFilePath(url: $0) })
        let dirtySet = Set(dirtyURLs.map { CanonicalFilePath(url: $0) })

        let settled = recorder.waitUntil(timeout: 15.0) { events in
            var seenClean = Set<CanonicalFilePath>()
            var seenDirty = Set<CanonicalFilePath>()
            for event in events {
                switch event {
                case .documentReloaded(let url, .autoReloaded, _):
                    seenClean.insert(CanonicalFilePath(url: url))
                case .documentReloaded(let url, .conflictDetected, _):
                    seenDirty.insert(CanonicalFilePath(url: url))
                default:
                    break
                }
            }
            return cleanSet.isSubset(of: seenClean) && dirtySet.isSubset(of: seenDirty)
        }
        watcher.flushSync()
        XCTAssertTrue(settled, "Timed out waiting for 200 external file updates")

        let finalMemory = memoryState.withLock { $0 }
        let finalConflicts = conflicts.withLock { $0 }

        for url in cleanURLs {
            let canonical = CanonicalFilePath(url: url)
            XCTAssertEqual(finalMemory[canonical], expectedDiskText[canonical])
            if case .clean(_, let sha)? = io.syncState(for: url) {
                XCTAssertEqual(sha, expectedDiskSHA[canonical])
            } else {
                XCTFail("Expected .clean state for \(url.lastPathComponent)")
            }
        }

        for (offset, url) in dirtyURLs.enumerated() {
            let canonical = CanonicalFilePath(url: url)
            XCTAssertEqual(finalMemory[canonical], "# Local Dirty Edit \(offset)\n", "Dirty buffer memory was overwritten")
            XCTAssertEqual(finalConflicts[canonical], expectedDiskText[canonical])
            XCTAssertEqual(io.syncState(for: url)?.hasConflict, true)
        }

        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testReal400FileGitCheckoutMainAndFeatureBranch() async throws {
        let repoURL = try FileSystemTestSupport.prepareTempGitTortureCopy(prefix: "galley-live-checkout")
        trackTempRoot(repoURL.deletingLastPathComponent())

        var cleanURLs: [URL] = []
        var dirtyURLs: [URL] = []
        for d in 0..<10 {
            let modDir = repoURL.appendingPathComponent(String(format: "packages/mod_%02d", d), isDirectory: true)
            for f in 0..<4 {
                cleanURLs.append(modDir.appendingPathComponent(String(format: "File_%02d_%02d.md", d, f)))
            }
            dirtyURLs.append(modDir.appendingPathComponent(String(format: "File_%02d_04.md", d)))
        }

        let io = CoordinatedDocumentIO()
        let memoryBuffers = OSAllocatedUnfairLock(initialState: [CanonicalFilePath: String]())
        let conflictDiskTexts = OSAllocatedUnfairLock(initialState: [CanonicalFilePath: String]())

        for url in cleanURLs + dirtyURLs {
            let snap = try await io.load(url: url)
            XCTAssertTrue(snap.text.contains("Branch: main"))
            memoryBuffers.withLock { $0[snap.canonicalPath] = snap.text }
        }
        for (index, url) in dirtyURLs.enumerated() {
            let canonical = CanonicalFilePath(url: url)
            memoryBuffers.withLock { $0[canonical] = "# Unsaved User Edit \(index)\n" }
            _ = io.markBufferEdited(url: url)
        }

        let recorder = WatcherEventRecorder()
        let watcher = try WorktreeFSEventsWatcher(
            rootURL: repoURL,
            documentIO: io,
            latency: 0.15,
            onEvent: { event in
                switch event {
                case .documentReloaded(_, .autoReloaded(let snapshot), _):
                    memoryBuffers.withLock { $0[snapshot.canonicalPath] = snapshot.text }
                case .documentReloaded(let url, .conflictDetected(_, _, let diskText), _):
                    conflictDiskTexts.withLock { $0[CanonicalFilePath(url: url)] = diskText }
                default:
                    break
                }
                recorder.append(event)
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        let checkoutFeature = try FileSystemTestSupport.runGit(["checkout", "-q", "feature-branch"], in: repoURL)
        XCTAssertEqual(checkoutFeature.exitCode, 0, checkoutFeature.stderr)

        let cleanSet = Set(cleanURLs.map { CanonicalFilePath(url: $0) })
        let dirtySet = Set(dirtyURLs.map { CanonicalFilePath(url: $0) })

        let featureSettled = recorder.waitUntil(timeout: 15.0) { events in
            var reloaded = Set<CanonicalFilePath>()
            var conflicted = Set<CanonicalFilePath>()
            for event in events {
                switch event {
                case .documentReloaded(let url, .autoReloaded(let snap), _):
                    if snap.text.contains("Branch: feature-branch") {
                        reloaded.insert(CanonicalFilePath(url: url))
                    }
                case .documentReloaded(let url, .conflictDetected(_, _, let text), _):
                    if text.contains("Branch: feature-branch") {
                        conflicted.insert(CanonicalFilePath(url: url))
                    }
                default:
                    break
                }
            }
            return cleanSet.isSubset(of: reloaded) && dirtySet.isSubset(of: conflicted)
        }
        watcher.flushSync()
        XCTAssertTrue(featureSettled, "Timed out waiting for feature-branch checkout reload")

        let afterFeatureMemory = memoryBuffers.withLock { $0 }
        let afterFeatureConflicts = conflictDiskTexts.withLock { $0 }
        for url in cleanURLs {
            let diskText = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            XCTAssertTrue(diskText.contains("Branch: feature-branch"))
            XCTAssertEqual(afterFeatureMemory[CanonicalFilePath(url: url)], diskText)
        }
        for (index, url) in dirtyURLs.enumerated() {
            let canonical = CanonicalFilePath(url: url)
            XCTAssertEqual(afterFeatureMemory[canonical], "# Unsaved User Edit \(index)\n")
            XCTAssertEqual(afterFeatureConflicts[canonical]?.contains("Branch: feature-branch"), true)
            XCTAssertEqual(io.syncState(for: url)?.hasConflict, true)
        }
        XCTAssertEqual(watcher.currentSnapshot, try WorktreeWalker.walk(rootURL: repoURL))

        let keptDirty = Array(dirtyURLs.prefix(5))
        let reloadedDirty = Array(dirtyURLs.suffix(5))
        for url in keptDirty {
            XCTAssertEqual(io.keepMyEdits(url: url)?.effect, .conflictDismissed)
        }
        for url in reloadedDirty {
            let reloaded = try await io.load(url: url)
            memoryBuffers.withLock { $0[reloaded.canonicalPath] = reloaded.text }
        }

        recorder.reset()
        conflictDiskTexts.withLock { $0.removeAll() }

        let checkoutMain = try FileSystemTestSupport.runGit(["checkout", "-q", "main"], in: repoURL)
        XCTAssertEqual(checkoutMain.exitCode, 0, checkoutMain.stderr)

        let expectedAutoReloadMain = Set((cleanURLs + reloadedDirty).map { CanonicalFilePath(url: $0) })
        let expectedConflictMain = Set(keptDirty.map { CanonicalFilePath(url: $0) })

        let mainSettled = recorder.waitUntil(timeout: 15.0) { events in
            var reloaded = Set<CanonicalFilePath>()
            var conflicted = Set<CanonicalFilePath>()
            for event in events {
                switch event {
                case .documentReloaded(let url, .autoReloaded(let snap), _):
                    if snap.text.contains("Branch: main") {
                        reloaded.insert(CanonicalFilePath(url: url))
                    }
                case .documentReloaded(let url, .conflictDetected(_, _, let text), _):
                    if text.contains("Branch: main") {
                        conflicted.insert(CanonicalFilePath(url: url))
                    }
                default:
                    break
                }
            }
            return expectedAutoReloadMain.isSubset(of: reloaded) && expectedConflictMain.isSubset(of: conflicted)
        }
        watcher.flushSync()
        XCTAssertTrue(mainSettled, "Timed out waiting for main checkout reload")

        let afterMainMemory = memoryBuffers.withLock { $0 }
        for url in cleanURLs + reloadedDirty {
            let diskText = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            XCTAssertTrue(diskText.contains("Branch: main"))
            XCTAssertEqual(afterMainMemory[CanonicalFilePath(url: url)], diskText)
        }
        for (index, url) in keptDirty.enumerated() {
            XCTAssertEqual(afterMainMemory[CanonicalFilePath(url: url)], "# Unsaved User Edit \(index)\n")
            XCTAssertEqual(io.syncState(for: url)?.hasConflict, true)
        }
        XCTAssertEqual(watcher.currentSnapshot, try WorktreeWalker.walk(rootURL: repoURL))
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testOpenFileDescriptorCountIsO1Across1_50_200Buffers() async throws {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-live-fd")
        trackTempRoot(dir)

        var fileURLs: [URL] = []
        fileURLs.reserveCapacity(200)
        for index in 0..<200 {
            let url = dir.appendingPathComponent(String(format: "buf_%03d.md", index))
            try Data("# Buffer \(index)\n".utf8).write(to: url)
            fileURLs.append(url)
        }

        let io = CoordinatedDocumentIO()
        let recorder = WatcherEventRecorder()
        let watcher = try WorktreeFSEventsWatcher(
            rootURL: dir,
            documentIO: io,
            latency: 0.15,
            onEvent: { recorder.append($0) }
        )
        try watcher.start()
        defer { watcher.stop() }

        let canonicalRoot = watcher.rootPath.path
        // To notice when the folder itself is renamed, the system may keep that one open.
        let expected = [[], [canonicalRoot]]

        _ = try await io.load(url: fileURLs[0])
        watcher.flushSync()
        let lsof1 = try FileSystemTestSupport.countOpenFileDescriptorsViaLsof(workspaceCanonicalRoot: canonicalRoot)
        let devFD1 = try FileSystemTestSupport.countOpenFileDescriptorsInDevFD()

        for index in 1..<50 {
            _ = try await io.load(url: fileURLs[index])
        }
        watcher.flushSync()
        let lsof50 = try FileSystemTestSupport.countOpenFileDescriptorsViaLsof(workspaceCanonicalRoot: canonicalRoot)
        let devFD50 = try FileSystemTestSupport.countOpenFileDescriptorsInDevFD()

        for index in 50..<200 {
            _ = try await io.load(url: fileURLs[index])
        }
        watcher.flushSync()
        let lsof200 = try FileSystemTestSupport.countOpenFileDescriptorsViaLsof(workspaceCanonicalRoot: canonicalRoot)
        let devFD200 = try FileSystemTestSupport.countOpenFileDescriptorsInDevFD()

        for index in 0..<20 {
            _ = try AtomicFileWriter.write(Data("# Reloaded \(index)\n".utf8), to: fileURLs[index])
        }
        let allReloaded = recorder.waitUntil(timeout: 15.0) { events in
            var reloaded = Set<CanonicalFilePath>()
            for event in events {
                if case .documentReloaded(let url, _, _) = event {
                    reloaded.insert(CanonicalFilePath(url: url))
                }
            }
            return reloaded.count == 20
        }
        XCTAssertTrue(allReloaded, "Timed out waiting for the 20 changed files")
        // The system can report a file twice, and the second read may still be on its way. A leaked descriptor stays open.
        var lsofAfterReload = try FileSystemTestSupport.countOpenFileDescriptorsViaLsof(workspaceCanonicalRoot: canonicalRoot)
        let deadline = Date(timeIntervalSinceNow: 5)
        while !expected.contains(lsofAfterReload.workspaceFDs), Date() < deadline {
            watcher.flushSync()
            lsofAfterReload = try FileSystemTestSupport.countOpenFileDescriptorsViaLsof(workspaceCanonicalRoot: canonicalRoot)
        }
        let devFDAfterReload = try FileSystemTestSupport.countOpenFileDescriptorsInDevFD()

        print(
            "FD counts | 1-buf: lsof=\(lsof1.totalNumericFDs) devfd=\(devFD1) ws=\(lsof1.workspaceFDs.count) | "
                + "50-buf: lsof=\(lsof50.totalNumericFDs) devfd=\(devFD50) ws=\(lsof50.workspaceFDs.count) | "
                + "200-buf: lsof=\(lsof200.totalNumericFDs) devfd=\(devFD200) ws=\(lsof200.workspaceFDs.count) | "
                + "post-reload: lsof=\(lsofAfterReload.totalNumericFDs) devfd=\(devFDAfterReload) ws=\(lsofAfterReload.workspaceFDs.count)"
        )

        XCTAssertTrue(expected.contains(lsof1.workspaceFDs), "Unexpected open workspace FDs at 1 buffer: \(lsof1.workspaceFDs)")
        XCTAssertTrue(expected.contains(lsof50.workspaceFDs), "Unexpected open workspace FDs at 50 buffers: \(lsof50.workspaceFDs)")
        XCTAssertTrue(expected.contains(lsof200.workspaceFDs), "Unexpected open workspace FDs at 200 buffers: \(lsof200.workspaceFDs)")
        XCTAssertTrue(expected.contains(lsofAfterReload.workspaceFDs), "Leaked workspace FDs after reload: \(lsofAfterReload.workspaceFDs)")

        XCTAssertLessThanOrEqual(abs(lsof50.totalNumericFDs - lsof1.totalNumericFDs), 4)
        XCTAssertLessThanOrEqual(abs(lsof200.totalNumericFDs - lsof1.totalNumericFDs), 4)
        XCTAssertLessThanOrEqual(abs(devFD50 - devFD1), 4)
        XCTAssertLessThanOrEqual(abs(devFD200 - devFD1), 4)
        XCTAssertLessThanOrEqual(abs(devFDAfterReload - devFD1), 4)
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }
}
