import Dispatch
import Foundation
import GalleyCore
import os
import XCTest
@testable import GalleyApp

final class FileSystemPerfTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDownWithError() throws {
        for dir in tempDirectories.reversed() {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        try super.tearDownWithError()
    }

    func testAtomicSaveExternalDetectionLatency() async throws {
        guard FileSystemBenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run performance benchmarks.")
        }

        let dir = try FileSystemTestSupport.makeTempDirectory(prefix: "galley-perf-detect")
        tempDirectories.append(dir)
        let fileURL = dir.appendingPathComponent("watched.md")
        try Data("# Initial\n".utf8).write(to: fileURL)

        let io = CoordinatedDocumentIO()
        _ = try await io.load(url: fileURL)

        final class DetectionProbe: Sendable {
            private struct State: Sendable {
                var expectedText: String?
                var expectedSHA256: Data?
                var renameStart: ContinuousClock.Instant?
                var detectedAt: ContinuousClock.Instant?
                var continuation: CheckedContinuation<Void, Never>?
            }

            private let state = OSAllocatedUnfairLock(initialState: State())

            func arm(expectedText: String, expectedSHA256: Data) {
                state.withLock {
                    $0.expectedText = expectedText
                    $0.expectedSHA256 = expectedSHA256
                    $0.renameStart = nil
                    $0.detectedAt = nil
                    $0.continuation = nil
                }
            }

            func markRenameStart() {
                state.withLock { $0.renameStart = ContinuousClock.now }
            }

            func recordIfMatching(snapshot: DocumentSnapshot) {
                let cont = state.withLock { state -> CheckedContinuation<Void, Never>? in
                    guard let expectedText = state.expectedText,
                          let expectedSHA = state.expectedSHA256,
                          snapshot.text == expectedText,
                          snapshot.identity.sha256 == expectedSHA,
                          state.detectedAt == nil else {
                        return nil
                    }
                    state.detectedAt = ContinuousClock.now
                    let waiting = state.continuation
                    state.continuation = nil
                    return waiting
                }
                cont?.resume()
            }

            func waitForDetection(timeoutSeconds: Double) async -> (ContinuousClock.Instant?, ContinuousClock.Instant?) {
                let alreadyDone = state.withLock { $0.detectedAt != nil }
                if !alreadyDone {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        let shouldResumeImmediately = state.withLock { state -> Bool in
                            if state.detectedAt != nil {
                                return true
                            }
                            state.continuation = continuation
                            return false
                        }
                        if shouldResumeImmediately {
                            continuation.resume()
                            return
                        }
                        DispatchQueue.global(qos: .userInitiated).asyncAfter(
                            deadline: .now() + timeoutSeconds
                        ) { [self] in
                            let timedOut = self.state.withLock { state -> CheckedContinuation<Void, Never>? in
                                let waiting = state.continuation
                                state.continuation = nil
                                return waiting
                            }
                            timedOut?.resume()
                        }
                    }
                }
                return state.withLock { ($0.renameStart, $0.detectedAt) }
            }
        }

        let probe = DetectionProbe()

        let watcher = try WorktreeFSEventsWatcher(
            rootURL: dir,
            documentIO: io,
            latency: 0.15,
            onEvent: { event in
                guard case .documentReloaded(_, .autoReloaded(let snapshot), _) = event else {
                    return
                }
                probe.recordIfMatching(snapshot: snapshot)
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        let warmupCount = 1
        let trialCount = 5
        var samples: [Double] = []
        samples.reserveCapacity(trialCount)
        var errors = 0
        var checksum = FileSystemBenchRunner.fnvOffsetBasis

        for step in 0..<(warmupCount + trialCount) {
            try await Task.sleep(for: .milliseconds(250))

            let payloadText = "# External Save Probe\n\nIteration \(step) token \(UUID().uuidString)\n"
            let payloadData = Data(payloadText.utf8)
            let expectedSHA = FileIdentity.sha256(of: payloadData)

            probe.arm(expectedText: payloadText, expectedSHA256: expectedSHA)

            _ = try AtomicFileWriter.write(
                payloadData,
                to: fileURL,
                beforeRename: { _ in
                    probe.markRenameStart()
                }
            )

            let timing = await probe.waitForDetection(timeoutSeconds: 5.0)

            if step >= warmupCount {
                if let start = timing.0, let end = timing.1 {
                    let ms = FileSystemBenchRunner.milliseconds(from: start.duration(to: end))
                    samples.append(ms)
                    checksum = FileSystemBenchRunner.combineChecksum(
                        checksum,
                        with: FileSystemBenchRunner.fnv1a64(expectedSHA)
                    )
                } else {
                    errors += 1
                    samples.append(5_000.0)
                }
            }
        }

        let summary = FileSystemBenchRunner.summarize(
            name: "atomic_save_external_detection",
            warmupCount: warmupCount,
            samplesMilliseconds: samples,
            errorCount: errors,
            workItemCount: trialCount,
            checksum: checksum
        )
        let perTrial = samples.map { String(format: "%.3fms", $0) }.joined(separator: ", ")
        print(summary.formattedSummary)
        print("atomic_save_external_detection trials: [\(perTrial)]")

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
        XCTAssertLessThanOrEqual(summary.medianMilliseconds, 25.0)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 40.0)
    }

    func testGitCheckout400FilesMainThreadStall() throws {
        guard FileSystemBenchRunner.isBenchmarkModeEnabled else {
            throw XCTSkip("Set GALLEY_BENCH=1 to run performance benchmarks.")
        }

        let repoURL = try FileSystemTestSupport.prepareTempGitTortureCopy(prefix: "galley-perf-checkout")
        tempDirectories.append(repoURL.deletingLastPathComponent())

        let cleanURLs: [URL] = (0..<10).flatMap { d in
            let modDir = repoURL.appendingPathComponent(String(format: "packages/mod_%02d", d), isDirectory: true)
            return (0..<3).map { f in
                modDir.appendingPathComponent(String(format: "File_%02d_%02d.md", d, f))
            }
        }
        let dirtyURLs: [URL] = (0..<10).map { d in
            let modDir = repoURL.appendingPathComponent(String(format: "packages/mod_%02d", d), isDirectory: true)
            return modDir.appendingPathComponent(String(format: "File_%02d_03.md", d))
        }

        let io = CoordinatedDocumentIO()
        let loadExpectation = expectation(description: "Initial tracked buffer load")
        let initialLoadErrors = OSAllocatedUnfairLock(initialState: 0)
        let memoryState = OSAllocatedUnfairLock(initialState: [CanonicalFilePath: String]())

        Task.detached(priority: .userInitiated) {
            do {
                for url in cleanURLs + dirtyURLs {
                    let snap = try await io.load(url: url)
                    memoryState.withLock { $0[snap.canonicalPath] = snap.text }
                }
                for (index, url) in dirtyURLs.enumerated() {
                    let canonical = CanonicalFilePath(url: url)
                    memoryState.withLock { $0[canonical] = "# Dirty Local Edit \(index)\n" }
                    _ = io.markBufferEdited(url: url)
                }
            } catch {
                initialLoadErrors.withLock { $0 += 1 }
            }
            loadExpectation.fulfill()
        }
        wait(for: [loadExpectation], timeout: 15.0)
        XCTAssertEqual(initialLoadErrors.withLock { $0 }, 0)

        let cleanSet = Set(cleanURLs.map { CanonicalFilePath(url: $0) })
        let dirtySet = Set(dirtyURLs.map { CanonicalFilePath(url: $0) })

        final class TrialTracker: @unchecked Sendable {
            var targetBranch: String = ""
            var reloadedClean: Set<CanonicalFilePath> = []
            var conflictedDirty: Set<CanonicalFilePath> = []
            var callbackCount: Int = 0
            var checkoutFinished = false
            var expectation: XCTestExpectation?

            func checkComplete(cleanSet: Set<CanonicalFilePath>, dirtySet: Set<CanonicalFilePath>) {
                if checkoutFinished,
                   cleanSet.isSubset(of: reloadedClean),
                   dirtySet.isSubset(of: conflictedDirty),
                   let exp = expectation {
                    expectation = nil
                    exp.fulfill()
                }
            }
        }

        let tracker = TrialTracker()

        let watcher = try WorktreeFSEventsWatcher(
            rootURL: repoURL,
            documentIO: io,
            latency: 0.15,
            deliveryQueue: .main,
            onEvent: { event in
                tracker.callbackCount += 1
                switch event {
                case .documentReloaded(let url, .autoReloaded(let snap), _):
                    memoryState.withLock { $0[snap.canonicalPath] = snap.text }
                    if snap.text.contains("Branch: \(tracker.targetBranch)") {
                        tracker.reloadedClean.insert(CanonicalFilePath(url: url))
                        tracker.checkComplete(cleanSet: cleanSet, dirtySet: dirtySet)
                    }
                case .documentReloaded(let url, .conflictDetected(_, _, let diskText), _):
                    if diskText.contains("Branch: \(tracker.targetBranch)") {
                        tracker.conflictedDirty.insert(CanonicalFilePath(url: url))
                        tracker.checkComplete(cleanSet: cleanSet, dirtySet: dirtySet)
                    }
                default:
                    break
                }
            }
        )
        try watcher.start()
        defer { watcher.stop() }

        let warmupCount = 1
        let trialCount = 5
        let branchSequence = ["feature-branch", "main", "feature-branch", "main", "feature-branch", "main"]
        var stallSamples: [Double] = []
        var rawGapSamples: [Double] = []
        var wallTimeSamples: [Double] = []
        var callbackCounts: [Int] = []
        var tickCounts: [Int] = []
        stallSamples.reserveCapacity(trialCount)
        rawGapSamples.reserveCapacity(trialCount)
        wallTimeSamples.reserveCapacity(trialCount)
        callbackCounts.reserveCapacity(trialCount)
        tickCounts.reserveCapacity(trialCount)
        var errors = 0
        var checksum = FileSystemBenchRunner.fnvOffsetBasis

        for (step, targetBranch) in branchSequence.enumerated() {
            let trialExp = expectation(description: "Checkout trial \(step) -> \(targetBranch)")
            tracker.targetBranch = targetBranch
            tracker.reloadedClean.removeAll()
            tracker.conflictedDirty.removeAll()
            tracker.callbackCount = 0
            tracker.checkoutFinished = false
            tracker.expectation = trialExp

            var lastTick: ContinuousClock.Instant?
            var maxStallMs: Double = 0
            var maxGapMs: Double = 0
            var tickCount = 0

            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now(), repeating: .milliseconds(1), leeway: .microseconds(100))
            timer.setEventHandler {
                let now = ContinuousClock.now
                if let previous = lastTick {
                    let gapMs = FileSystemBenchRunner.milliseconds(from: previous.duration(to: now))
                    let stallMs = max(0.0, gapMs - 1.0)
                    if gapMs > maxGapMs { maxGapMs = gapMs }
                    if stallMs > maxStallMs { maxStallMs = stallMs }
                }
                lastTick = now
                tickCount += 1
            }
            timer.resume()

            let trialStart = ContinuousClock.now
            let checkoutFailed = OSAllocatedUnfairLock(initialState: false)
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try FileSystemTestSupport.runGit(["checkout", "-q", targetBranch], in: repoURL)
                    if result.exitCode != 0 {
                        checkoutFailed.withLock { $0 = true }
                    }
                } catch {
                    checkoutFailed.withLock { $0 = true }
                }
                watcher.flushSync()
                DispatchQueue.main.async {
                    tracker.checkoutFinished = true
                    tracker.checkComplete(cleanSet: cleanSet, dirtySet: dirtySet)
                }
            }

            wait(for: [trialExp], timeout: 15.0)
            let trialElapsedMs = FileSystemBenchRunner.milliseconds(
                from: trialStart.duration(to: ContinuousClock.now)
            )
            let trialCallbackCount = tracker.callbackCount
            timer.cancel()

            let freshWalk = try WorktreeWalker.walk(rootURL: repoURL)
            let snapshotMatches = watcher.currentSnapshot == freshWalk
            let currentMemory = memoryState.withLock { $0 }

            var trialValid = !checkoutFailed.withLock { $0 }
                && snapshotMatches
                && tickCount >= 5
                && trialCallbackCount > 0
            for url in cleanURLs {
                let diskBytes = try Data(contentsOf: url)
                let diskText = String(decoding: diskBytes, as: UTF8.self)
                if !diskText.contains("Branch: \(targetBranch)")
                    || currentMemory[CanonicalFilePath(url: url)] != diskText {
                    trialValid = false
                }
            }
            for (index, url) in dirtyURLs.enumerated() {
                if currentMemory[CanonicalFilePath(url: url)] != "# Dirty Local Edit \(index)\n"
                    || io.syncState(for: url)?.hasConflict != true {
                    trialValid = false
                }
            }

            if step >= warmupCount {
                stallSamples.append(maxStallMs)
                rawGapSamples.append(maxGapMs)
                wallTimeSamples.append(trialElapsedMs)
                callbackCounts.append(trialCallbackCount)
                tickCounts.append(tickCount)
                if !trialValid {
                    errors += 1
                }
                checksum = FileSystemBenchRunner.combineChecksum(
                    checksum,
                    with: UInt64(freshWalk.relativePaths.count)
                )
            }

            for url in dirtyURLs {
                _ = io.keepMyEdits(url: url)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        }

        let summary = FileSystemBenchRunner.summarize(
            name: "git_checkout_400_main_thread_stall",
            warmupCount: warmupCount,
            samplesMilliseconds: stallSamples,
            errorCount: errors,
            workItemCount: trialCount * 400,
            checksum: checksum
        )
        let perTrialDetails = (0..<stallSamples.count).map { index in
            String(
                format: "t%d(stall=%.3fms gap=%.3fms wall=%.1fms callbacks=%d ticks=%d)",
                index + 1,
                stallSamples[index],
                rawGapSamples[index],
                wallTimeSamples[index],
                callbackCounts[index],
                tickCounts[index]
            )
        }.joined(separator: ", ")
        print(summary.formattedSummary)
        print("git_checkout_400_main_thread_stall trials: [\(perTrialDetails)]")

        XCTAssertEqual(summary.errorCount, 0)
        XCTAssertEqual(io.mainThreadIOBlockCount, 0)
        XCTAssertLessThanOrEqual(summary.medianMilliseconds, 5.0)
        XCTAssertLessThanOrEqual(summary.p99Milliseconds, 5.0)
        XCTAssertLessThanOrEqual(summary.maxMilliseconds, 5.0)
    }
}
