import Darwin
import Foundation
import GalleyCore
import os
import XCTest
@testable import GalleyApp

final class FileSystemTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirectories.reversed() {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        try super.tearDownWithError()
    }

    private func makeTempDir(_ prefix: String = "galley-fs-unit") throws -> URL {
        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: prefix)
        tempDirectories.append(dir)
        return dir
    }

    func testCanonicalFilePathNormalizesExistingAndNonExistentPaths() throws {
        let dir = try makeTempDir()
        let existingFile = dir.appendingPathComponent("note.md")
        try Data("# Hello\n".utf8).write(to: existingFile)

        let rawPath = existingFile.path(percentEncoded: false)
        let privatePath = rawPath.hasPrefix("/private") ? rawPath : "/private" + rawPath
        let nonPrivatePath = rawPath.hasPrefix("/private/") ? String(rawPath.dropFirst("/private".count)) : rawPath

        XCTAssertEqual(CanonicalFilePath(path: privatePath), CanonicalFilePath(path: nonPrivatePath))
        XCTAssertEqual(CanonicalFilePath(url: existingFile), CanonicalFilePath(path: privatePath))

        let missingLeaf = dir.appendingPathComponent("future/nested/doc.md")
        let missingRaw = missingLeaf.path(percentEncoded: false)
        let missingPrivate = missingRaw.hasPrefix("/private") ? missingRaw : "/private" + missingRaw
        let missingNonPrivate = missingRaw.hasPrefix("/private/") ? String(missingRaw.dropFirst("/private".count)) : missingRaw
        XCTAssertEqual(CanonicalFilePath(path: missingPrivate), CanonicalFilePath(path: missingNonPrivate))

        let trailingDir = CanonicalFilePath(path: dir.path(percentEncoded: false) + "///")
        let canonicalDir = CanonicalFilePath(url: dir)
        XCTAssertEqual(trailingDir, canonicalDir)
        XCTAssertTrue(CanonicalFilePath(url: existingFile).isEqualOrDescendant(of: canonicalDir))
        XCTAssertTrue(canonicalDir.isEqualOrDescendant(of: canonicalDir))

        let siblingDir = CanonicalFilePath(path: canonicalDir.path + "-sibling")
        XCTAssertFalse(siblingDir.isEqualOrDescendant(of: canonicalDir))
        XCTAssertEqual(CanonicalFilePath(path: "/").path, "/")

        let unicodeDir = CanonicalFilePath(path: canonicalDir.path + "/cafe\u{0301}")
        let unicodeChild = CanonicalFilePath(path: unicodeDir.path + "/note.md")
        let unicodeSibling = CanonicalFilePath(path: unicodeDir.path + "\u{0301}/note.md")
        XCTAssertTrue(unicodeChild.isEqualOrDescendant(of: unicodeDir))
        XCTAssertFalse(unicodeSibling.isEqualOrDescendant(of: unicodeDir))
    }

    func testCoalescerLeadingEdgeAndBurstDeduplication() {
        var state = FSEventCoalescerState()
        XCTAssertEqual(state.drainState, .idle)

        let first = state.enqueue(paths: ["/repo/a.md/"], requiresFullRescan: false)
        XCTAssertEqual(first, CoalescedFSEventBatch(paths: ["/repo/a.md"], requiresFullRescan: false))
        XCTAssertEqual(
            state.drainState,
            .draining(pendingPaths: [], pendingDirectorySubtreePaths: [], requiresFullRescan: false)
        )

        let chunk1 = (0..<30).map { "/repo/mod/file_\($0).md" }
        let chunk2 = (20..<50).map { "/repo/mod/file_\($0).md/" }
        XCTAssertNil(state.enqueue(paths: chunk1, requiresFullRescan: false))
        XCTAssertNil(state.enqueue(paths: chunk2, requiresFullRescan: false))

        let merged = state.finishDrain()
        XCTAssertEqual(merged?.paths.count, 50)
        XCTAssertEqual(merged?.directorySubtreePaths, [])
        XCTAssertEqual(merged?.requiresFullRescan, false)
        XCTAssertEqual(
            state.drainState,
            .draining(pendingPaths: [], pendingDirectorySubtreePaths: [], requiresFullRescan: false)
        )

        XCTAssertNil(state.finishDrain())
        XCTAssertEqual(state.drainState, .idle)
    }

    func testCoalescerPreservesAndMergesDirectorySubtreePathsSeparatelyFromPlainPaths() {
        var state = FSEventCoalescerState()

        let leading = state.enqueue(
            paths: ["/repo/sub", "/repo/sub/doc.md"],
            directorySubtreePaths: ["/repo/sub/"],
            requiresFullRescan: false
        )
        XCTAssertEqual(
            leading,
            CoalescedFSEventBatch(
                paths: ["/repo/sub", "/repo/sub/doc.md"],
                directorySubtreePaths: ["/repo/sub"],
                requiresFullRescan: false
            )
        )

        XCTAssertNil(
            state.enqueue(
                paths: ["/repo/plain_1.md", "/repo/dir_a/"],
                directorySubtreePaths: ["/repo/dir_a/"],
                requiresFullRescan: false
            )
        )
        XCTAssertNil(
            state.enqueue(
                paths: ["/repo/plain_2.md", "/repo/dir_a", "/repo/dir_b"],
                directorySubtreePaths: ["", "/repo/.galley-tmp-01.tmp", "/repo/dir_b/", "/repo/dir_a"],
                requiresFullRescan: false
            )
        )

        let merged = state.finishDrain()
        XCTAssertEqual(
            merged,
            CoalescedFSEventBatch(
                paths: ["/repo/dir_a", "/repo/dir_b", "/repo/plain_1.md", "/repo/plain_2.md"],
                directorySubtreePaths: ["/repo/dir_a", "/repo/dir_b"],
                requiresFullRescan: false
            )
        )

        XCTAssertNil(
            state.enqueue(
                paths: [],
                directorySubtreePaths: ["/repo/moved_dir/"],
                requiresFullRescan: false
            )
        )
        let subtreeOnly = state.finishDrain()
        XCTAssertEqual(
            subtreeOnly,
            CoalescedFSEventBatch(
                paths: [],
                directorySubtreePaths: ["/repo/moved_dir"],
                requiresFullRescan: false
            )
        )

        XCTAssertNil(state.finishDrain())
        XCTAssertEqual(state.drainState, .idle)
    }

    func testCoalescerFiltersEmptyPathsAndGalleyTempFiles() {
        let coalescer = FSEventBatchCoalescer()

        let ignored = coalescer.enqueue(
            paths: [
                "",
                "/repo/.galley-tmp-1234.tmp",
                "/repo/sub/.galley-tmp-ABCD-EF01.tmp/"
            ],
            requiresFullRescan: false
        )
        XCTAssertNil(ignored)
        XCTAssertEqual(coalescer.currentState.drainState, .idle)

        let rescanOnly = coalescer.enqueue(
            paths: ["/repo/.galley-tmp-9999.tmp"],
            requiresFullRescan: true
        )
        XCTAssertEqual(rescanOnly, CoalescedFSEventBatch(paths: [], requiresFullRescan: true))

        XCTAssertNil(coalescer.enqueue(paths: ["/repo/.gitignore", "/repo/.galley-tmp-00.tmp"], requiresFullRescan: false))
        XCTAssertNil(coalescer.enqueue(paths: ["/repo/doc.md"], requiresFullRescan: true))

        let second = coalescer.finishDrain()
        XCTAssertEqual(
            second,
            CoalescedFSEventBatch(paths: ["/repo/.gitignore", "/repo/doc.md"], requiresFullRescan: true)
        )
        XCTAssertNil(coalescer.finishDrain())
        XCTAssertEqual(coalescer.currentState.drainState, .idle)
    }

    func testCoordinatedDocumentIOLosslessRoundTripAndSelfSaveEchoSuppression() async throws {
        let dir = try makeTempDir()
        let fileURL = dir.appendingPathComponent("hostile.md")
        let originalBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\nLine one\r\nNo trailing nl".utf8)
        try originalBytes.write(to: fileURL)

        let chmodOut = try FileSystemTestSupport.runCommand(
            executable: "/bin/chmod",
            arguments: ["0640", fileURL.path(percentEncoded: false)]
        )
        XCTAssertEqual(chmodOut.exitCode, 0)

        let xattrSet = try FileSystemTestSupport.runCommand(
            executable: "/usr/bin/xattr",
            arguments: ["-w", "com.galley.test", "preserved-value", fileURL.path(percentEncoded: false)]
        )
        XCTAssertEqual(xattrSet.exitCode, 0)

        let io = CoordinatedDocumentIO()
        let snapshot = try await io.load(url: fileURL)
        XCTAssertTrue(snapshot.metadata.hasUTF8BOM)
        XCTAssertEqual(snapshot.metadata.lineEndingProfile, .crlf)
        XCTAssertFalse(snapshot.metadata.hasTrailingNewline)
        XCTAssertEqual(snapshot.metadata.posixPermissions, 0o640)
        XCTAssertEqual(io.syncState(for: fileURL), .clean(inode: snapshot.identity.inode, sha256: snapshot.identity.sha256))

        let writeResult = try await io.save(text: snapshot.text, metadata: snapshot.metadata, to: fileURL)
        XCTAssertEqual(writeResult.identity.sha256, FileIdentity.sha256(of: originalBytes))
        XCTAssertEqual(try Data(contentsOf: fileURL), originalBytes)
        XCTAssertEqual(writeResult.posixPermissions, 0o640)

        let modeOut = try FileSystemTestSupport.runCommand(
            executable: "/usr/bin/stat",
            arguments: ["-f", "%Lp", fileURL.path(percentEncoded: false)]
        )
        XCTAssertEqual(modeOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "640")

        let xattrGet = try FileSystemTestSupport.runCommand(
            executable: "/usr/bin/xattr",
            arguments: ["-p", "com.galley.test", fileURL.path(percentEncoded: false)]
        )
        XCTAssertEqual(xattrGet.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "preserved-value")

        let evaluated = try await io.evaluateExternalChange(at: fileURL)
        XCTAssertEqual(evaluated?.outcome, .echoIgnored)
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testCoordinatedDocumentIOCleanAutoReloadAndDirtyConflictLifecycle() async throws {
        let dir = try makeTempDir()
        let fileURL = dir.appendingPathComponent("doc.md")
        try Data("# V1\n".utf8).write(to: fileURL)

        let io = CoordinatedDocumentIO()
        let initial = try await io.load(url: fileURL)
        var inMemoryText = initial.text

        let extV2 = try AtomicFileWriter.write(Data("# V2 external\n".utf8), to: fileURL)
        let reloadV2 = try await io.evaluateExternalChange(at: fileURL)
        guard case .autoReloaded(let reloadedSnapshot)? = reloadV2?.outcome else {
            return XCTFail("Expected .autoReloaded, got \(String(describing: reloadV2))")
        }
        XCTAssertEqual(reloadedSnapshot.text, "# V2 external\n")
        XCTAssertEqual(reloadedSnapshot.identity, extV2.identity)
        inMemoryText = reloadedSnapshot.text

        XCTAssertEqual(
            io.markBufferEdited(url: fileURL),
            .dirty(baseInode: extV2.identity.inode, baseSHA256: extV2.identity.sha256)
        )
        XCTAssertEqual(
            io.markBufferRevertedToBase(url: fileURL),
            .clean(inode: extV2.identity.inode, sha256: extV2.identity.sha256)
        )

        inMemoryText = "# Unsaved local edit\n"
        _ = io.markBufferEdited(url: fileURL)

        let extV3 = try AtomicFileWriter.write(Data("# V3 conflicting\n".utf8), to: fileURL)
        let conflictEval = try await io.evaluateExternalChange(at: fileURL)
        XCTAssertEqual(
            conflictEval?.outcome,
            .conflictDetected(
                diskInode: extV3.identity.inode,
                diskSHA256: extV3.identity.sha256,
                diskText: "# V3 conflicting\n"
            )
        )
        XCTAssertEqual(inMemoryText, "# Unsaved local edit\n")
        XCTAssertEqual(
            io.syncState(for: fileURL),
            .conflict(
                baseInode: extV2.identity.inode,
                diskInode: extV3.identity.inode,
                diskSHA256: extV3.identity.sha256
            )
        )

        let repeatConflict = try await io.evaluateExternalChange(at: fileURL)
        XCTAssertEqual(repeatConflict?.outcome, .echoIgnored)

        let kept = io.keepMyEdits(url: fileURL)
        XCTAssertEqual(kept?.effect, .conflictDismissed)
        XCTAssertEqual(
            io.syncState(for: fileURL),
            .dirty(baseInode: extV3.identity.inode, baseSHA256: extV3.identity.sha256)
        )
        let afterKeep = try await io.evaluateExternalChange(at: fileURL)
        XCTAssertEqual(afterKeep?.outcome, .echoIgnored)

        let extV4 = try AtomicFileWriter.write(Data("# V4 reload target\n".utf8), to: fileURL)
        let conflictAgain = try await io.evaluateExternalChange(at: fileURL)
        guard case .conflictDetected(let diskInode, let diskSHA, let diskText)? = conflictAgain?.outcome else {
            return XCTFail("Expected second conflict")
        }
        XCTAssertEqual(diskInode, extV4.identity.inode)
        XCTAssertEqual(diskSHA, extV4.identity.sha256)
        XCTAssertEqual(diskText, "# V4 reload target\n")

        let reloaded = try await io.load(url: fileURL)
        XCTAssertEqual(reloaded.text, "# V4 reload target\n")
        XCTAssertEqual(
            io.syncState(for: fileURL),
            .clean(inode: extV4.identity.inode, sha256: extV4.identity.sha256)
        )
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testCoordinatedDocumentIOSaveEpochStaleReadDropVsConcurrentUserEdit() async throws {
        let dir = try makeTempDir()
        let fileURL = dir.appendingPathComponent("race.md")
        try Data("# V1\n".utf8).write(to: fileURL)

        let io = CoordinatedDocumentIO()
        let v1 = try await io.load(url: fileURL)
        let epochAfterLoad = try XCTUnwrap(io.saveEpoch(for: fileURL))

        let saveV2 = try await io.save(text: "# V2 saved\n", metadata: v1.metadata, to: fileURL)
        let epochAfterSave = try XCTUnwrap(io.saveEpoch(for: fileURL))
        XCTAssertGreaterThan(epochAfterSave, epochAfterLoad)

        let staleExternal = DocumentSnapshot(
            url: fileURL,
            canonicalPath: v1.canonicalPath,
            text: "# Stale disk snapshot\n",
            metadata: v1.metadata,
            identity: FileIdentity(inode: 999_999, sha256: FileIdentity.sha256(of: Data("# Stale disk snapshot\n".utf8)))
        )
        let staleResult = io.commitExternalSnapshot(
            staleExternal,
            for: v1.canonicalPath,
            expectedSaveEpoch: epochAfterLoad
        )
        XCTAssertEqual(staleResult?.outcome, .echoIgnored)
        XCTAssertEqual(
            io.syncState(for: fileURL),
            .clean(inode: saveV2.identity.inode, sha256: saveV2.identity.sha256)
        )

        _ = io.markBufferEdited(url: fileURL)
        XCTAssertEqual(io.saveEpoch(for: fileURL), epochAfterSave)

        let externalV3Bytes = Data("# V3 external during edit\n".utf8)
        let externalV3Identity = FileIdentity(inode: 888_888, sha256: FileIdentity.sha256(of: externalV3Bytes))
        let externalV3Snapshot = DocumentSnapshot(
            url: fileURL,
            canonicalPath: v1.canonicalPath,
            text: "# V3 external during edit\n",
            metadata: v1.metadata,
            identity: externalV3Identity
        )
        let concurrentEditResult = io.commitExternalSnapshot(
            externalV3Snapshot,
            for: v1.canonicalPath,
            expectedSaveEpoch: epochAfterSave
        )
        XCTAssertEqual(
            concurrentEditResult?.outcome,
            .conflictDetected(
                diskInode: externalV3Identity.inode,
                diskSHA256: externalV3Identity.sha256,
                diskText: "# V3 external during edit\n"
            )
        )
        XCTAssertEqual(
            io.syncState(for: fileURL),
            .conflict(
                baseInode: saveV2.identity.inode,
                diskInode: externalV3Identity.inode,
                diskSHA256: externalV3Identity.sha256
            )
        )
    }

    func testCoordinatedDocumentIOErrorHandling() async throws {
        let dir = try makeTempDir()
        let io = CoordinatedDocumentIO()

        do {
            _ = try await io.load(url: URL(string: "https://example.com/doc.md")!)
            XCTFail("Expected invalidFileURL")
        } catch CoordinatedDocumentIOError.invalidFileURL {
        }

        let missingURL = dir.appendingPathComponent("does-not-exist.md")
        do {
            _ = try await io.load(url: missingURL)
            XCTFail("Expected fileNotFound")
        } catch CoordinatedDocumentIOError.fileNotFound {
        }

        let untrackedResult = try await io.evaluateExternalChange(at: missingURL)
        XCTAssertNil(untrackedResult)

        let windowsTarget = dir.appendingPathComponent("windows.md")
        let windowsMeta = DocumentMetadata(encoding: .windows1252, hasUTF8BOM: false, lineEndingProfile: .lf, hasTrailingNewline: true)
        do {
            _ = try await io.save(text: "Emoji 👩‍👩‍👧‍👦", metadata: windowsMeta, to: windowsTarget)
            XCTFail("Expected codecError")
        } catch CoordinatedDocumentIOError.codecError {
        }

        let folderTarget = dir.appendingPathComponent("subdir", isDirectory: false)
        try FileManager.default.createDirectory(at: folderTarget, withIntermediateDirectories: true)
        do {
            _ = try await io.save(text: "hello", metadata: DocumentMetadata(), to: folderTarget)
            XCTFail("Expected atomicWriteError")
        } catch CoordinatedDocumentIOError.atomicWriteError {
        }
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testANamedPipeIsRefusedWithoutWaitingForAWriter() async throws {
        let pipe = try makeNamedPipe()
        let start = ContinuousClock.now
        do {
            _ = try await CoordinatedDocumentIO().load(url: pipe)
            XCTFail("Expected notRegularFile")
        } catch {
            XCTAssertEqual(error as? CoordinatedDocumentIOError, .notRegularFile(path: pipe.path(percentEncoded: false)))
            XCTAssertEqual(error.localizedDescription, "“pipe.md” isn’t a file Galley can open.")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    @MainActor
    func testTheEditorRefusesANamedPipeAndKeepsItsText() throws {
        let pipe = try makeNamedPipe()
        let editor = GalleyEditorController(frame: .zero, chromeMode: .monospaceWriter)
        editor.loadDocument(text: "kept")
        let start = ContinuousClock.now
        XCTAssertThrowsError(try editor.loadFile(at: pipe)) { error in
            XCTAssertEqual(error as? CoordinatedDocumentIOError, .notRegularFile(path: pipe.path(percentEncoded: false)))
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        XCTAssertEqual(editor.textView.string, "kept")
    }

    /// A reader that waits for a writer gets one after ten seconds, so a regression fails instead of hanging.
    private func makeNamedPipe() throws -> URL {
        let pipe = try makeTempDir().appendingPathComponent("pipe.md")
        let path = pipe.path(percentEncoded: false)
        XCTAssertEqual(mkfifo(path, 0o644), 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
            let writer = open(path, O_RDWR | O_NONBLOCK)
            if writer >= 0 {
                sleep(1)
                close(writer)
            }
        }
        return pipe
    }

    func testLiveWatcher50SaveEchoStorm() async throws {
        let dir = try makeTempDir("galley-tsan-echo")
        let fileURL = dir.appendingPathComponent("storm.md")
        try Data("# Initial\n".utf8).write(to: fileURL)

        let io = CoordinatedDocumentIO()
        let initial = try await io.load(url: fileURL)
        let recorder = WatcherEventRecorder()

        let watcher = try WorktreeFSEventsWatcher(
            rootURL: dir,
            documentIO: io,
            latency: 0.15,
            onEvent: { event in
                recorder.append(event)
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        var lastResult: AtomicWriteResult?
        for iteration in 1...50 {
            let content = "# Echo Storm\n\nSave iteration \(iteration)\n"
            lastResult = try await io.save(text: content, metadata: initial.metadata, to: fileURL)
        }

        watcher.flushSync()
        try await Task.sleep(for: .milliseconds(250))
        watcher.flushSync()

        let events = recorder.events()
        let echoIgnored = events.filter {
            if case .documentReloaded(_, .echoIgnored, _) = $0 { return true }
            return false
        }
        let autoReloads = events.filter {
            if case .documentReloaded(_, .autoReloaded, _) = $0 { return true }
            return false
        }
        let conflicts = events.filter {
            if case .documentReloaded(_, .conflictDetected, _) = $0 { return true }
            return false
        }
        let errors = events.filter {
            if case .watcherError = $0 { return true }
            return false
        }

        XCTAssertGreaterThanOrEqual(echoIgnored.count, 1, "Expected watcher to observe and suppress self-save echoes")
        XCTAssertEqual(autoReloads.count, 0, "Expected 0 spurious auto-reloads during 50 self-saves")
        XCTAssertEqual(conflicts.count, 0, "Expected 0 spurious conflicts during 50 self-saves")
        XCTAssertEqual(errors.count, 0, "Unexpected watcher errors: \(errors)")
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)

        let finalResult = try XCTUnwrap(lastResult)
        let diskBytes = try Data(contentsOf: fileURL)
        XCTAssertEqual(FileIdentity.sha256(of: diskBytes), finalResult.identity.sha256)
        XCTAssertEqual(
            io.syncState(for: fileURL),
            .clean(inode: finalResult.identity.inode, sha256: finalResult.identity.sha256)
        )
    }

    func testLiveWatcherConcurrentDirtyEditAndExternalAtomicReplace() async throws {
        let dir = try makeTempDir("galley-tsan-concurrent")
        let cleanURLs = (0..<10).map { dir.appendingPathComponent("clean_\($0).md") }
        let dirtyURLs = (0..<10).map { dir.appendingPathComponent("dirty_\($0).md") }
        let removedURL = dir.appendingPathComponent("removed.md")

        for url in cleanURLs + dirtyURLs + [removedURL] {
            try Data("# Initial \(url.lastPathComponent)\n".utf8).write(to: url)
        }

        let io = CoordinatedDocumentIO()
        let memoryBuffers = OSAllocatedUnfairLock(initialState: [CanonicalFilePath: String]())

        for url in cleanURLs + dirtyURLs + [removedURL] {
            let snap = try await io.load(url: url)
            memoryBuffers.withLock { $0[snap.canonicalPath] = snap.text }
        }

        for url in dirtyURLs {
            let canonical = CanonicalFilePath(url: url)
            memoryBuffers.withLock { $0[canonical] = "# Local Unsaved \(url.lastPathComponent)\n" }
            _ = io.markBufferEdited(url: url)
        }

        let recorder = WatcherEventRecorder()
        let watcher = try WorktreeFSEventsWatcher(
            rootURL: dir,
            documentIO: io,
            latency: 0.15,
            onEvent: { event in
                if case .documentReloaded(_, .autoReloaded(let snapshot), _) = event {
                    memoryBuffers.withLock { $0[snapshot.canonicalPath] = snapshot.text }
                }
                recorder.append(event)
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        let addedURL = dir.appendingPathComponent("added.md")
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for url in cleanURLs + dirtyURLs {
                    _ = try AtomicFileWriter.write(
                        Data("# External \(url.lastPathComponent)\n".utf8),
                        to: url
                    )
                }
                try FileManager.default.removeItem(at: removedURL)
                _ = try AtomicFileWriter.write(Data("# Newly added\n".utf8), to: addedURL)
            }
            group.addTask {
                for url in dirtyURLs {
                    _ = io.markBufferEdited(url: url)
                }
            }
            try await group.waitForAll()
        }

        let cleanCanonicalSet = Set(cleanURLs.map { CanonicalFilePath(url: $0) })
        let dirtyCanonicalSet = Set(dirtyURLs.map { CanonicalFilePath(url: $0) })
        let removedCanonical = CanonicalFilePath(url: removedURL)

        let settled = recorder.waitUntil(timeout: 10.0) { events in
            var reloadedClean = Set<CanonicalFilePath>()
            var conflictedDirty = Set<CanonicalFilePath>()
            var sawMissing = false
            var sawAdded = false

            for event in events {
                switch event {
                case .documentReloaded(let url, .autoReloaded, _):
                    reloadedClean.insert(CanonicalFilePath(url: url))
                case .documentReloaded(let url, .conflictDetected, _):
                    conflictedDirty.insert(CanonicalFilePath(url: url))
                case .documentMissing(let url):
                    if CanonicalFilePath(url: url) == removedCanonical {
                        sawMissing = true
                    }
                case .worktreeUpdated(let snapshot, _):
                    if snapshot.relativePaths.contains("added.md") && !snapshot.relativePaths.contains("removed.md") {
                        sawAdded = true
                    }
                default:
                    break
                }
            }

            return cleanCanonicalSet.isSubset(of: reloadedClean)
                && dirtyCanonicalSet.isSubset(of: conflictedDirty)
                && sawMissing
                && sawAdded
        }

        watcher.flushSync()
        XCTAssertTrue(settled, "Watcher did not deliver all expected concurrent events in time")

        let finalMemory = memoryBuffers.withLock { $0 }
        for url in cleanURLs {
            XCTAssertEqual(finalMemory[CanonicalFilePath(url: url)], "# External \(url.lastPathComponent)\n")
        }
        for url in dirtyURLs {
            XCTAssertEqual(finalMemory[CanonicalFilePath(url: url)], "# Local Unsaved \(url.lastPathComponent)\n")
            XCTAssertEqual(io.syncState(for: url)?.hasConflict, true)
        }
        XCTAssertEqual(watcher.currentSnapshot, try WorktreeWalker.walk(rootURL: dir))
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testLiveWatcherStartStopChurnAndDeinitSafety() throws {
        let dir = try makeTempDir("galley-asan-churn")
        let fileURL = dir.appendingPathComponent("churn.md")
        try Data("# Start\n".utf8).write(to: fileURL)

        let io = CoordinatedDocumentIO()
        let watcher = try WorktreeFSEventsWatcher(
            rootURL: dir,
            documentIO: io,
            latency: 0.05,
            onEvent: { _ in }
        )

        for cycle in 0..<8 {
            try watcher.start()
            try watcher.start()
            XCTAssertTrue(watcher.isRunning)
            _ = try AtomicFileWriter.write(Data("# Cycle \(cycle)\n".utf8), to: fileURL)
            watcher.flushSync()
            watcher.stop()
            watcher.stop()
            XCTAssertFalse(watcher.isRunning)
        }

        do {
            let ephemeral = try WorktreeFSEventsWatcher(
                rootURL: dir,
                documentIO: io,
                latency: 0.05,
                onEvent: { _ in }
            )
            try ephemeral.start()
            _ = try AtomicFileWriter.write(Data("# During deinit\n".utf8), to: fileURL)
        }

        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testSingleFileEditAvoidsSiblingFanOutAndParentDirectoryRenameEvaluatesChildren() async throws {
        let dir = try makeTempDir("galley-dir-fanout")
        let subDir = dir.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        var fileURLs: [URL] = []
        fileURLs.reserveCapacity(20)
        for index in 0..<20 {
            let url = subDir.appendingPathComponent(String(format: "doc_%02d.md", index))
            try Data("# Initial \(index)\n".utf8).write(to: url)
            fileURLs.append(url)
        }

        let io = CoordinatedDocumentIO()
        for url in fileURLs {
            _ = try await io.load(url: url)
        }

        let recorder = WatcherEventRecorder()
        let watcher = try WorktreeFSEventsWatcher(
            rootURL: dir,
            documentIO: io,
            latency: 0.05,
            onEvent: { event in
                recorder.append(event)
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(100))
        watcher.flushSync()
        recorder.reset()

        let modifiedURL = fileURLs[0]
        let modifiedCanonical = CanonicalFilePath(url: modifiedURL)
        _ = try AtomicFileWriter.write(Data("# Updated doc 0\n".utf8), to: modifiedURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)],
            ofItemAtPath: subDir.path(percentEncoded: false)
        )

        let sawModifiedReload = recorder.waitUntil(timeout: 5.0) { events in
            events.contains { event in
                if case .documentReloaded(let url, .autoReloaded(let snap), _) = event {
                    return CanonicalFilePath(url: url) == modifiedCanonical
                        && snap.text == "# Updated doc 0\n"
                }
                return false
            }
        }
        watcher.flushSync()
        try await Task.sleep(for: .milliseconds(150))
        watcher.flushSync()

        XCTAssertTrue(sawModifiedReload, "Expected auto-reload for the modified file")

        let editEvents = recorder.events()
        let reloadURLs = editEvents.compactMap { event -> CanonicalFilePath? in
            if case .documentReloaded(let url, _, _) = event {
                return CanonicalFilePath(url: url)
            }
            return nil
        }
        let siblingReloads = reloadURLs.filter { $0 != modifiedCanonical }
        let editErrors = editEvents.filter {
            if case .watcherError = $0 { return true }
            return false
        }
        XCTAssertFalse(reloadURLs.isEmpty, "Expected .documentReloaded for modified file")
        XCTAssertEqual(siblingReloads, [], "Unexpected sibling reload evaluations: \(siblingReloads)")
        XCTAssertEqual(editErrors, [], "Unexpected watcher errors: \(editErrors)")

        recorder.reset()
        let renamedDir = dir.appendingPathComponent("shared-renamed", isDirectory: true)
        try FileManager.default.moveItem(at: subDir, to: renamedDir)

        let allTrackedCanonical = Set(fileURLs.map { CanonicalFilePath(url: $0) })
        let sawAllMissing = recorder.waitUntil(timeout: 5.0) { events in
            let missingSet = Set(events.compactMap { event -> CanonicalFilePath? in
                if case .documentMissing(let url) = event {
                    return CanonicalFilePath(url: url)
                }
                return nil
            })
            return allTrackedCanonical.isSubset(of: missingSet)
        }
        watcher.flushSync()

        XCTAssertTrue(
            sawAllMissing,
            "Renaming parent directory should trigger evaluation for all 20 tracked buffers inside it"
        )
        XCTAssertEqual(watcher.currentSnapshot, try WorktreeWalker.walk(rootURL: dir))
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
    }

    func testAPathStaysTheSameWhileItsFolderIsMissing() throws {
        let dir = try makeTempDir("galley-missing-folder")
        let folder = dir.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent("Note.md")
        try Data("x".utf8).write(to: fileURL)
        let before = CanonicalFilePath(url: fileURL)
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(CanonicalFilePath(url: fileURL), before)
    }

    func testARenameOfAFolderAboveTheWatchedOneIsReported() async throws {
        let dir = try makeTempDir("galley-parent-rename")
        let root = dir.appendingPathComponent("up/notes", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fileURL = root.appendingPathComponent("a.md")
        try Data("# A\n".utf8).write(to: fileURL)
        let io = CoordinatedDocumentIO()
        _ = try await io.load(url: fileURL)
        let recorder = WatcherEventRecorder()
        let watcher = try WorktreeFSEventsWatcher(rootURL: root, documentIO: io, latency: 0.05) { recorder.append($0) }
        try watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(watcher.waitForTree()?.relativePaths, ["a.md"])
        recorder.reset()

        let up = dir.appendingPathComponent("up")
        let away = dir.appendingPathComponent("away")
        try FileManager.default.moveItem(at: up, to: away)
        XCTAssertTrue(recorder.waitUntil(timeout: 5) { $0.contains(.documentMissing(url: fileURL)) })
        try FileManager.default.moveItem(at: away, to: up)
        let isBack = recorder.waitUntil(timeout: 5) { events in
            events.contains { event in
                if case .documentReloaded = event { return true }
                return false
            }
        }
        XCTAssertTrue(isBack)
        XCTAssertEqual(recorder.events().count, 2, "\(recorder.events())")
    }
}
