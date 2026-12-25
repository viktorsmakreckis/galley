import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// A process that types into a file and into a note, and saves now and then, until somebody kills it. The test starts
/// itself once more for that, so what is left behind is what a real `kill -9` leaves, also in the middle of a save.
///
/// Before each letter reaches the page, the process writes it into a journal.
///
/// In every second life the user only types: no pause, no save, no other page. Then nothing but the limit for typing
/// brings the text to the disk.
@MainActor
enum KilledGalley {
    typealias Desk = FileLifecycleTestCase.Desk

    static let variable = "GALLEY_ORACLE_KILLED"
    /// Typing that never pauses is written after this time. It is 10 seconds in the app.
    static let typingDelay = Duration.milliseconds(400)

    struct Places {
        let folder: URL
        var file: URL { folder.appendingPathComponent("a.md") }
        var recovery: URL { folder.appendingPathComponent("recovery") }
        var session: URL { folder.appendingPathComponent("session.json") }
        func journal(_ life: Int) -> URL { folder.appendingPathComponent("journal-\(life).txt") }
    }

    struct Journal {
        /// When each letter was typed, in nanoseconds since the Mac started.
        var letters: [(letter: Unicode.Scalar, time: UInt64)] = []
        /// Each text that the page of the file had. A save that waits for another one writes what is there by then.
        var versions: [String] = []
        /// How long the machine held up the process at most, in nanoseconds.
        var longestPause: UInt64 = 0

        init(_ file: URL) {
            for line in ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n") {
                let words = line.components(separatedBy: " ")
                // The last line can be cut off.
                guard words.count == 4, words[3] == ".", let time = UInt64(words[0]) else {
                    continue
                }
                switch words[1] {
                case "letter": letters.append((words[2].unicodeScalars.first!, time))
                case "version": versions.append(String(decoding: Data(base64Encoded: words[2])!, as: UTF8.self))
                default: longestPause = max(longestPause, UInt64(words[2]) ?? 0)
                }
            }
        }

        /// The letters that have to be on the disk at `moment`: the limit for typing, a second for the disk of a slow
        /// machine, and what the machine held up besides.
        func owed(at moment: UInt64) -> [Unicode.Scalar] {
            let allowance = 1_400_000_000 + 2 * longestPause
            return letters.filter { $0.time + allowance < moment }.map(\.letter)
        }
    }

    static func makeDesk(_ places: Places) throws -> Desk {
        let desk = try Desk(in: places.folder, recovery: RecoveryStore(folderURL: places.recovery))
        desk.controller.workspaceCoordinator.recovery!.delays = (.milliseconds(60), typingDelay)
        if FileManager.default.fileExists(atPath: places.session.path) {
            try FileManager.default.copyItem(at: places.session, to: desk.url("session.json"))
            _ = try desk.controller.restoreSession()
        }
        return desk
    }

    // MARK: - In the test

    /// Starts Galley, lets it type for a while, and kills it. A slow machine gets more time, until there is enough to lose.
    static func live(_ life: Int, for time: Duration, in places: Places, test: String) async throws -> (journal: Journal, end: UInt64) {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["-XCTest", test, Bundle(for: V12OraclesTests.self).bundlePath]
        process.environment = ProcessInfo.processInfo.environment.merging([variable: "\(life) \(places.folder.path)"]) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            kill(process.processIdentifier, SIGKILL)
        }
        let isTyping = await oracleWaitUntil(timeout: 60) { !Journal(places.journal(life)).letters.isEmpty }
        XCTAssertTrue(isTyping, "life \(life) never typed a letter")
        try await Task.sleep(for: time)
        let hasTypedEnough = await oracleWaitUntil(timeout: 40) {
            Journal(places.journal(life)).owed(at: DispatchTime.now().uptimeNanoseconds).count > 12
        }
        XCTAssertTrue(hasTypedEnough, "life \(life) was too short to say anything")
        XCTAssertTrue(process.isRunning, "life \(life) ended by itself")
        kill(process.processIdentifier, SIGKILL)
        let end = DispatchTime.now().uptimeNanoseconds
        let isDead = await oracleWaitUntil(timeout: 30) { !process.isRunning }
        XCTAssertTrue(isDead)
        return (Journal(places.journal(life)), end)
    }

    // MARK: - In the process that gets killed

    static func typeUntilKilled(_ value: String) async throws {
        let words = value.split(separator: " ", maxSplits: 1)
        let life = Int(words[0])!
        let places = Places(folder: URL(fileURLWithPath: String(words[1]), isDirectory: true))
        let journal = Pen(places.journal(life))
        journal.watchTheMachine()
        var dice = OraclePRNG(seed: UInt64(life) + 1)

        let desk = try makeDesk(places)
        if desk.controller.workspaces.isEmpty {
            _ = try desk.controller.openStandaloneFile(at: places.file)
        }
        if !desk.controller.workspaces.contains(where: { $0.activeFileURL == nil }) {
            desk.press("n")
        }
        try desk.controller.saveSession()
        try Data(contentsOf: desk.url("session.json")).write(to: places.session, options: .atomic)

        func noteVersion() {
            if desk.editor.currentFileURL != nil {
                journal.write("version", Data(desk.text.utf8).base64EncodedString())
            }
        }
        for index in desk.controller.workspaces.indices {
            _ = try desk.controller.selectWorkspace(atZeroBasedIndex: index)
            noteVersion()
        }
        // Comes before anything else can see the letter.
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated { noteVersion() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let onlyTypes = life.isMultiple(of: 2)
        if onlyTypes {
            // The note in the second life, and the file in the fourth.
            let index = desk.controller.workspaces.firstIndex { ($0.activeFileURL == nil) == (life == 2) }!
            _ = try desk.controller.selectWorkspace(atZeroBasedIndex: index)
        }
        let start = ContinuousClock.now
        var number = life * 1_000
        while ContinuousClock.now - start < .seconds(60) {
            if !onlyTypes, dice.nextInt(upperBound: 12) == 0 {
                _ = try desk.controller.selectWorkspace(atZeroBasedIndex: dice.nextInt(upperBound: desk.controller.workspaces.count))
            }
            if !onlyTypes, dice.nextInt(upperBound: 6) == 0, desk.editor.currentFileURL != nil {
                desk.press("s")
            }
            number += 1
            let letter = String(Unicode.Scalar(UInt32(0x4E00 + number))!)
            journal.write("letter", letter)
            desk.typeKeys(letter)
            let pauses = !onlyTypes && dice.nextInt(upperBound: 20) == 0
            try await Task.sleep(for: .milliseconds(pauses ? 150 : 15))
        }
        _exit(1)
    }

    private final class Pen: Sendable {
        private let file: Int32

        init(_ url: URL) {
            file = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        }

        func write(_ kind: String, _ value: String) {
            let line = Array("\(DispatchTime.now().uptimeNanoseconds) \(kind) \(value) .\n".utf8)
            _ = line.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        }

        func watchTheMachine() {
            Thread.detachNewThread { [self] in
                var last = DispatchTime.now().uptimeNanoseconds
                while true {
                    usleep(20_000)
                    let now = DispatchTime.now().uptimeNanoseconds
                    if now - last > 100_000_000 {
                        write("pause", "\(now - last)")
                    }
                    last = now
                }
            }
        }
    }
}
