import Foundation
import XCTest
@testable import GalleyCore

/// Folders that can't be read, and links to folders.
final class WorktreeLinkTests: XCTestCase {
    private var base = URL(fileURLWithPath: "/")
    private var root: URL { base.appendingPathComponent("root") }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("galley-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for path in FileManager.default.enumerator(atPath: base.path) ?? NSEnumerator() {
            guard let path = path as? String else { continue }
            allowReading("../" + path, true)
        }
        try FileManager.default.removeItem(at: base)
    }

    private func write(_ paths: String...) throws {
        for path in paths {
            let url = root.appendingPathComponent(path).standardizedFileURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("\(path)\n".utf8).write(to: url)
        }
    }

    private func link(_ path: String, to target: String) throws {
        let link = root.appendingPathComponent(path).standardizedFileURL.path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
    }

    private func remove(_ path: String) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(path).standardizedFileURL)
    }

    private func allowReading(_ path: String, _ isAllowed: Bool) {
        let path = root.appendingPathComponent(path).standardizedFileURL.path
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
            chmod(path, isAllowed ? 0o755 : 0)
        }
    }

    private func walk() throws -> WorktreeSnapshot {
        try WorktreeWalker.walk(rootURL: root)
    }

    /// The closed entries, with the folder each one stands for.
    private func closedLinks(_ snapshot: WorktreeSnapshot) -> [String: String] {
        var found: [String: String] = [:]
        func look(in node: WorktreeNode) {
            if case .directorySymlink(let target) = node.kind {
                found[node.relativePath] = target
            }
            node.children.forEach(look)
        }
        look(in: snapshot.root)
        return found
    }

    /// Applies what changed, and checks that a new walk finds the same.
    private func update(_ snapshot: inout WorktreeSnapshot, _ changed: String..., line: UInt = #line) throws {
        snapshot = try snapshot.applying(changedPaths: changed)
        XCTAssertEqual(snapshot, try walk(), line: line)
    }

    // MARK: - Unreadable folders

    func testAnUnreadableSubfolderIsSkippedAndComesBack() throws {
        try write("a.md", "locked/in.md", "docs/deep/b.md")
        allowReading("locked", false)
        var snapshot = try walk()
        XCTAssertEqual(snapshot.relativePaths, ["a.md", "docs/deep/b.md"])

        try write("late.md")
        try update(&snapshot, "late.md")
        XCTAssertEqual(snapshot.relativePaths, ["a.md", "docs/deep/b.md", "late.md"])

        allowReading("locked", true)
        try update(&snapshot, "locked")
        XCTAssertEqual(snapshot.relativePaths, ["a.md", "docs/deep/b.md", "late.md", "locked/in.md"])

        allowReading("docs/deep", false)
        try update(&snapshot, "docs/deep")
        XCTAssertEqual(snapshot.relativePaths, ["a.md", "late.md", "locked/in.md"])
    }

    func testAnUnreadableRootIsNamed() throws {
        try write("a.md")
        let path = try WorktreeWalker.readableRoot(root).path
        allowReading("", false)
        for read in [{ _ = try self.walk() }, { _ = try WorktreeWalker.readableRoot(self.root) }] {
            XCTAssertThrowsError(try read()) {
                XCTAssertEqual($0 as? WorktreeError, .unreadableDirectory(path: path, errno: EACCES))
            }
        }
    }

    // MARK: - Links

    /// Every folder links twice to the next one. This froze Galley for 34 seconds.
    func testEighteenLevelsOfLinksListEveryFileOnce() throws {
        for outside in [false, true] {
            let folder = outside ? "../far" : "."
            for level in 0...18 {
                try write("\(folder)/level\(level)/note.md")
                guard level < 18 else { continue }
                try link("\(folder)/level\(level)/left", to: "../level\(level + 1)")
                try link("\(folder)/level\(level)/right", to: "../level\(level + 1)")
            }
            try write("README.md")
            if outside {
                for level in 0...18 {
                    try remove("level\(level)")
                }
                try link("far", to: "../far/level0")
            }

            let start = ContinuousClock.now
            let snapshot = try walk()
            XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
            XCTAssertEqual(snapshot.relativePaths.count, 20)
            XCTAssertEqual(closedLinks(snapshot).count, outside ? 18 : 36)
        }
    }

    func testALinkInsideTheFolderIsAClosedEntry() throws {
        try write("a/a.md", "b/b.md")
        try link("a/to_b", to: "../b")
        try link("b/to_a", to: "../a")
        let snapshot = try walk()
        XCTAssertEqual(snapshot.relativePaths, ["a/a.md", "b/b.md"])
        XCTAssertEqual(closedLinks(snapshot), ["a/to_b": "b", "b/to_a": "a"])
        XCTAssertEqual(snapshot.skippedCyclicSymlinks, [])
        XCTAssertEqual(snapshot.root.children[0].children.map(\.name), ["to_b", "a.md"], "a link goes with the folders")
    }

    /// Its files are listed already, and the root has no row to select.
    func testALinkToAFolderItIsInIsNotWalked() throws {
        try write("a/a.md", "../neighbor/n.md")
        try link("a/self", to: ".")
        try link("a/root", to: "..")
        try link("a/above", to: "../..")
        try link("a/disk", to: "/")
        let snapshot = try walk()
        XCTAssertEqual(snapshot.relativePaths, ["a/a.md"])
        XCTAssertEqual(closedLinks(snapshot), ["a/self": "a"])
        XCTAssertEqual(snapshot.skippedCyclicSymlinks, ["a/above", "a/disk", "a/root", "a/self"])
    }

    func testAnIgnoredFolderIsWalkedOnceThroughItsLink() throws {
        try write("build/site/x.md", "build/y.md", "a.md")
        try Data("/build/\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
        try link("one", to: "build")
        try link("two", to: "build")
        try link("zoom", to: "build/site")
        var snapshot = try walk()
        XCTAssertEqual(snapshot.relativePaths, [".gitignore", "a.md", "one/site/x.md", "one/y.md"])
        XCTAssertEqual(closedLinks(snapshot), ["two": "one", "zoom": "one/site"])

        // The file system reports the real path.
        try write("build/new.md")
        try update(&snapshot, "build/new.md")
        XCTAssertTrue(snapshot.relativePaths.contains("one/new.md"))
        try remove("build")
        try update(&snapshot, "build")
        XCTAssertEqual(snapshot.relativePaths, [".gitignore", "a.md"])
        try write("build/back.md")
        try update(&snapshot, "build/back.md")
        XCTAssertEqual(snapshot.relativePaths, [".gitignore", "a.md", "one/back.md"])

        try Data("".utf8).write(to: root.appendingPathComponent(".gitignore"))
        try update(&snapshot, ".gitignore")
        XCTAssertEqual(closedLinks(snapshot), ["one": "build", "two": "build"])
    }

    func testTwoLinksToOneOutsideFolderListItOnce() throws {
        try write("a.md", "../far/f.md", "../far/sub/s.md")
        try link("one", to: "../far")
        try link("two", to: "../far")
        var snapshot = try walk()
        XCTAssertEqual(snapshot.relativePaths, ["a.md", "one/f.md", "one/sub/s.md"])
        XCTAssertEqual(closedLinks(snapshot), ["two": "one"])

        try remove("one")
        try update(&snapshot, "one")
        XCTAssertEqual(snapshot.relativePaths, ["a.md", "two/f.md", "two/sub/s.md"])
    }

    func testLinksFollowTheirFolderWhileTheTreeIsOpen() throws {
        try write("a/a.md", "b/b.md", "c/c.md", "b/sub/s.md")
        try link("a/link", to: "../b")
        var snapshot = try walk()

        try remove("a/link")
        try link("a/link", to: "../c")
        try update(&snapshot, "a/link")
        XCTAssertEqual(closedLinks(snapshot), ["a/link": "c"])

        try FileManager.default.moveItem(at: root.appendingPathComponent("c"), to: root.appendingPathComponent("d"))
        try update(&snapshot, "c", "d")
        XCTAssertEqual(closedLinks(snapshot), [:], "it leads nowhere now")

        try FileManager.default.moveItem(at: root.appendingPathComponent("d"), to: root.appendingPathComponent("c"))
        try update(&snapshot, "c", "d")
        XCTAssertEqual(closedLinks(snapshot), ["a/link": "c"])

        allowReading("c", false)
        try update(&snapshot, "c")
        XCTAssertEqual(snapshot.relativePaths, ["a/a.md", "b/b.md", "b/sub/s.md"])
        XCTAssertEqual(closedLinks(snapshot), ["a/link": "c"])
    }

    func testABrokenLinkShowsItsFileOnceThatIsThere() throws {
        try write("a.md")
        try link("latest.md", to: "../far.md")
        var snapshot = try walk()
        XCTAssertEqual(snapshot.relativePaths, ["a.md"])
        try write("../far.md", "b.md")
        try update(&snapshot, "b.md")
        XCTAssertEqual(snapshot.relativePaths, ["a.md", "b.md", "latest.md"])
    }

    // MARK: - Cancelling

    func testAWalkStopsWhenItIsCancelled() throws {
        for folder in 0..<40 {
            try write("folder\(folder)/a.md")
        }
        var questions = 0
        XCTAssertThrowsError(try WorktreeWalker.walk(rootPath: root.path) {
            questions += 1
            return questions > 5
        }) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(questions, 6)
    }

    /// Background threads have a sixteenth of the stack of the main thread.
    func testTheDeepestPathFitsOnABackgroundThread() throws {
        let depth = (Int(PATH_MAX) - root.path.utf8.count - 60) / 2
        try write(Array(repeating: "d", count: depth).joined(separator: "/") + "/x.md")
        let isWalked = expectation(description: "walked")
        let path = root.path
        DispatchQueue(label: "deep").async {
            XCTAssertEqual(try? WorktreeWalker.walk(rootPath: path).relativePaths.count, 1)
            isWalked.fulfill()
        }
        wait(for: [isWalked], timeout: 10)
    }

    func testAFileThatASaveIsWritingIsNotListed() throws {
        try write("a.md", ".galley-tmp-3F2504E0-4F89-11D3-9A0C-0305E82C3301.tmp", "notes/.galley-tmp-1.tmp", "notes/.galley-tmp.md")
        XCTAssertEqual(try WorktreeWalker.walk(rootPath: root.path).relativePaths, ["a.md", "notes/.galley-tmp.md"])
    }

    /// A folder like this crashed Galley: each link goes on where the deepest path ends.
    func testAChainOfDeepLinksEndsWhereAPathEnds() throws {
        let depth = (Int(PATH_MAX) - root.path.utf8.count - 60) / 2
        let folders = Array(repeating: "d", count: depth).joined(separator: "/")
        for index in 0..<8 {
            try write("h\(index)/\(folders)/x.md")
            try link("h\(index)/\(folders)/n", to: root.appendingPathComponent("h\(index + 1)").path)
        }
        try write("h8/x.md")
        try Data("/h*/\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
        try link("start", to: root.appendingPathComponent("h0").path)
        let isWalked = expectation(description: "walked")
        let path = root.path
        nonisolated(unsafe) var walked: WorktreeSnapshot?
        DispatchQueue(label: "deep").async {
            walked = try? WorktreeWalker.walk(rootPath: path)
            isWalked.fulfill()
        }
        wait(for: [isWalked], timeout: 30)
        let tree = try XCTUnwrap(walked)
        XCTAssertTrue(tree.relativePaths.contains("start/\(folders)/x.md"))
        XCTAssertLessThan(tree.relativePaths.map(\.utf8.count).max() ?? .max, Int(PATH_MAX))
        XCTAssertEqual(tree, try WorktreeWalker.walk(rootPath: path))
        XCTAssertEqual(try tree.applying(changedPaths: [path + "/start/\(folders)/x.md"]), tree)
    }
}
