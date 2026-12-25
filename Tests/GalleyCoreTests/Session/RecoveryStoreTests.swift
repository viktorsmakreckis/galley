import Foundation
@testable import GalleyCore
import XCTest

final class RecoveryStoreTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-recovery-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: folder.path) {
            try setPermissions(0o700, of: folder)
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func setPermissions(_ permissions: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    private func permissions(of url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    /// No process has this number.
    private func ended(_ start: Int64 = 1) -> ProcessIdentity {
        ProcessIdentity(pid: 999_999, startMicroseconds: start)
    }

    private func store(of process: ProcessIdentity = .current) -> RecoveryStore {
        RecoveryStore(folderURL: folder, process: process)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func makeCopy(_ text: String, id: UUID = UUID(), date: Date = Date(timeIntervalSince1970: 1)) -> RecoveryCopy {
        RecoveryCopy(id: id, text: text, filePath: nil, baseSHA256: nil, metadata: DocumentMetadata(), workspace: nil, date: date)
    }

    func testACopyComesBackAsItWas() throws {
        let text = "# Ä 😀\u{0}\u{2028}\ttext \\ \"\ne\u{301} é\n"
        let mixed = Array("a\r\nb\nc\r\n".utf8)
        let decoded = FileCodec.decode(Data(mixed))
        let copy = RecoveryCopy(
            id: UUID(),
            text: text,
            filePath: "/Users/someone/Notes/ä.md",
            baseSHA256: Data([1, 2, 255]),
            metadata: decoded.metadata,
            workspace: .init(id: WorkspaceID(), rootPath: "/Users/someone/Notes"),
            noteFolderPath: "/Users/someone",
            place: DocumentPlace(top: 2, distanceFromTop: 4.5, selection: NSRange(location: 1, length: 3), in: text as NSString),
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertNotNil(copy.metadata.lineEndingBase)
        try store(of: ended()).write(copy)
        let returned = store().takeOver()
        XCTAssertEqual(returned, [copy])
        XCTAssertEqual(returned.first.map { Array($0.text.utf8) }, Array(text.utf8))
    }

    func testOnlyTheUserCanReadACopy() throws {
        try store().write(makeCopy("private"))
        XCTAssertEqual(try permissions(of: folder), 0o700)
        let name = try XCTUnwrap(names().first)
        XCTAssertEqual(try permissions(of: folder.appendingPathComponent(name)), 0o600)
        XCTAssertTrue(name.contains("\(getpid())"), "the name says whose it is")
    }

    func testCopiesOfARunningProcessAreLeftAlone() throws {
        let parent = try XCTUnwrap(ProcessIdentity(runningAs: getppid()))
        try store(of: parent).write(makeCopy("of a peer"))
        try Data("half".utf8).write(to: folder.appendingPathComponent("\(UUID()).\(parent.text).tmp"))
        let before = try names()
        XCTAssertEqual(store().takeOver(), [])
        XCTAssertEqual(try names(), before)
    }

    func testAProcessNumberThatWasGivenToAnotherProgramProtectsNothing() throws {
        let current = ProcessIdentity.current
        let earlier = ProcessIdentity(pid: current.pid, startMicroseconds: current.startMicroseconds - 1)
        try store(of: earlier).write(makeCopy("before the restart"))
        XCTAssertEqual(store().takeOver().map(\.text), ["before the restart"])
    }

    func testAProcessThatHasEndedIsNotRunningEvenIfItsParentDoesNotKnow() throws {
        var pid: pid_t = 0
        let path = "/usr/bin/true"
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        defer { free(arguments[0]) }
        XCTAssertEqual(posix_spawn(&pid, path, nil, nil, &arguments, nil), 0)
        defer { waitpid(pid, nil, 0) }
        var info = siginfo_t()
        XCTAssertEqual(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT), 0)
        XCTAssertEqual(kill(pid, 0), 0)
        XCTAssertNil(ProcessIdentity(runningAs: pid))
    }

    func testACopyIsHandedOverOnceAndOutlivesTheNextCrashToo() throws {
        let copy = makeCopy("typed")
        try store(of: ended(1)).write(copy)
        let second = store(of: ended(2))
        XCTAssertEqual(second.takeOver(), [copy])
        XCTAssertEqual(try names(), ["\(copy.id).\(ended(2).text).json"])
        XCTAssertEqual(store().takeOver(), [copy])
        XCTAssertEqual(store().takeOver(), [], "its process runs now")
    }

    func testOfProcessesThatStartAtOnceOnlyOneGetsACopy() throws {
        let copies = (0..<40).map { makeCopy("\($0)") }
        for copy in copies {
            try store(of: ended()).write(copy)
        }
        let parent = try XCTUnwrap(ProcessIdentity(runningAs: getppid()))
        let stores = [store(), store(of: parent)]
        let taken = Locked<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            let texts = stores[index].takeOver().map(\.text)
            taken.update { $0 += texts }
        }
        XCTAssertEqual(taken.value.sorted(), copies.map(\.text).sorted())
    }

    func testTheNewestTextComesFirst() throws {
        for second in [2, 3, 1] {
            try store(of: ended()).write(makeCopy("\(second)", date: Date(timeIntervalSince1970: Double(second))))
        }
        XCTAssertEqual(store().takeOver().map(\.text), ["3", "2", "1"])
    }

    func testACrashDuringAWriteLeavesTheVersionBefore() throws {
        let copy = makeCopy("whole")
        try store(of: ended()).write(copy)
        try Data("{\"text\":\"ha".utf8).write(to: folder.appendingPathComponent("\(copy.id).\(ended().text).tmp"))
        XCTAssertEqual(store().takeOver(), [copy])
        XCTAssertEqual(try names(), ["\(copy.id).\(ProcessIdentity.current.text).json"])
    }

    func testWhatCannotBeReadStays() throws {
        try store().write(makeCopy("fine"))
        let damaged = "\(UUID()).\(ended().text).json"
        for name in [damaged, "notes.txt", "x.y.json"] {
            try Data("{}".utf8).write(to: folder.appendingPathComponent(name))
        }
        let before = try names()
        XCTAssertEqual(store().takeOver(), [])
        XCTAssertEqual(try names(), before)
    }

    func testAWriteThatFailsKeepsTheVersionBefore() throws {
        let copy = makeCopy("first")
        let store = store()
        try store.write(copy)
        try setPermissions(0o500, of: folder)
        XCTAssertThrowsError(try store.write(makeCopy("second", id: copy.id)))
        try setPermissions(0o700, of: folder)
        XCTAssertEqual(self.store(of: ended()).takeOver(), [])
        try store.leaveForNextStart(copy.id)
        XCTAssertEqual(self.store(of: ended()).takeOver(), [copy])
    }

    /// The user's file is written over once the copy is safe, so nothing that a disk refuses may count as a copy.
    func testACopyThatTheDiskRefusesLateIsNoCopy() throws {
        let copy = makeCopy("first")
        try store().write(copy)
        let refusals: [DiskCalls] = [
            .refusing(fcntl: ENOSPC),
            .refusing(fcntl: ENOTTY, fsync: EIO),
            .refusing(fcntl: ENOTTY, fsync: ENOTSUP),
            .refusing(close: ENOSPC)
        ]
        for (index, disk) in refusals.enumerated() {
            for isDurable in [false, true] {
                let store = RecoveryStore(folderURL: folder, disk: disk)
                XCTAssertThrowsError(try store.write(makeCopy("second", id: copy.id), isDurable: isDurable), "\(index)")
            }
            XCTAssertEqual(try names(), ["\(copy.id).\(ProcessIdentity.current.text).json"], "\(index)")
        }
        var refusingTheName = DiskCalls()
        refusingTheName.fcntl = { _, command in command == F_FULLFSYNC ? EIO : 0 }
        let last = RecoveryStore(folderURL: folder, disk: refusingTheName)
        XCTAssertThrowsError(try last.write(makeCopy("another"), isDurable: true))
        try store().leaveForNextStart(copy.id)
        XCTAssertTrue(store(of: ended()).takeOver().contains(copy), "the version before is still there")
    }

    func testACopyInAFolderThatCannotBeWrittenStillShowsUp() throws {
        let copy = makeCopy("typed")
        try store(of: ended()).write(copy)
        try setPermissions(0o500, of: folder)
        XCTAssertEqual(store().takeOver(), [copy])
    }

    func testACopyThatIsLeftForTheNextStartNeedsNoEnd() throws {
        let copy = makeCopy("typed")
        let store = store()
        try store.write(copy, isDurable: true)
        try store.leaveForNextStart(copy.id)
        XCTAssertEqual(try names(), ["\(copy.id).json"])
        XCTAssertEqual(store.takeOver(), [copy])
        store.remove(copy.id)
        XCTAssertEqual(try names(), [])
        XCTAssertThrowsError(try store.leaveForNextStart(copy.id))
    }

    // MARK: - Starts

    func testEarlyEndsInARowAreCounted() throws {
        XCTAssertEqual(store(of: ended(1)).noteStart(), 0)
        XCTAssertEqual(store(of: ended(2)).noteStart(), 1)
        XCTAssertEqual(store(of: ended(3)).noteStart(), 2)
        XCTAssertEqual(try names().count, 1)
        let fourth = store(of: ended(4))
        XCTAssertEqual(fourth.noteStart(), 3)
        fourth.noteGoodStart()
        XCTAssertEqual(try names(), [])
        XCTAssertEqual(store().noteStart(), 0)
    }

    func testTheStartOfARunningProcessIsNoEarlyEnd() throws {
        let parent = try XCTUnwrap(ProcessIdentity(runningAs: getppid()))
        XCTAssertEqual(store(of: parent).noteStart(), 0)
        XCTAssertEqual(store().noteStart(), 0)
        store().noteGoodStart()
        XCTAssertEqual(try names(), ["start-0.\(parent.text)"])
    }

    func testAMarkerThatCannotBeChangedIsNoCrash() throws {
        _ = store(of: ended(1)).noteStart()
        _ = store(of: ended(2)).noteStart()
        let before = try names()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertEqual(store().noteStart(), 0, "or it would count at every start")
        XCTAssertEqual(try names(), before)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(store().noteStart(), 2)
    }

    func testStartsLeaveTheCopiesAlone() throws {
        let copy = makeCopy("typed")
        try store(of: ended()).write(copy)
        _ = store(of: ended(1)).noteStart()
        _ = store(of: ended(2)).noteStart()
        XCTAssertEqual(store().noteStart(), 2)
        XCTAssertEqual(store().takeOver(), [copy])
    }

    // MARK: - Writer

    func testTheWriterKeepsTheOrderAndSkipsVersionsThatAreOutOfDate() throws {
        let writer = RecoveryWriter(store: store())
        let gate = DispatchSemaphore(value: 0)
        writer.perform { _ in gate.wait() }
        let first = UUID()
        let second = UUID()
        let made = Locked<[String]>([])
        for text in ["a", "ab", "abc"] {
            let copy = makeCopy(text, id: first)
            writer.write(first) {
                made.update { $0.append(text) }
                return copy
            } onFailure: {
                XCTFail("can't write")
            }
        }
        let gone = makeCopy("gone", id: second)
        writer.write(second, makeCopy: { gone }, onFailure: {})
        writer.remove(second)
        gate.signal()
        writer.waitUntilDone()
        XCTAssertEqual(made.value, ["abc"])
        try store().leaveForNextStart(first)
        XCTAssertEqual(store().takeOver().map(\.text), ["abc"])
    }

    func testTheWriterTellsWhenItFails() throws {
        try Data().write(to: folder)
        let writer = RecoveryWriter(store: store())
        let failures = Locked(0)
        let copy = makeCopy("typed")
        writer.write(copy.id, makeCopy: { copy }, onFailure: { failures.update { $0 += 1 } })
        writer.waitUntilDone()
        XCTAssertEqual(failures.value, 1)
    }
}

private final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        lock.withLock { stored }
    }

    func update(_ change: (inout Value) -> Void) {
        lock.withLock { change(&stored) }
    }
}
