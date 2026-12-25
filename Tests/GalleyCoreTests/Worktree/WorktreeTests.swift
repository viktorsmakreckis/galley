import Darwin
import Foundation
import XCTest
@testable import GalleyCore

final class WorktreeTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDownWithError() throws {
        let fm = FileManager.default
        for dir in tempDirectories.reversed() {
            try? restorePermissionsRecursively(at: dir)
            try? fm.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        try super.tearDownWithError()
    }

    func testCommentsBlanksBOMCRLFAndEscapedLeaders() {
        let raw = "\u{FEFF}# comment line\r\n\r\n   \r!\n/\n!/\n\\#hashfile\n\\!bangfile\r!\\!bangfile\n*.bak\rnotes.tmp"
        let rules = GitIgnoreRule.parseRules(from: raw)
        XCTAssertEqual(rules.map(\.rawPattern), ["\\#hashfile", "\\!bangfile", "!\\!bangfile", "*.bak", "notes.tmp"])

        let matcher = GitIgnoreMatcher().addingGitIgnore(contents: raw)
        XCTAssertTrue(matcher.isIgnored(relativePath: "#hashfile"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "!bangfile"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "sub/a.bak"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "notes.tmp"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "# comment line"))
        XCTAssertFalse(matcher.isIgnored(relativePath: ""))

        let bomData = Data([0xEF, 0xBB, 0xBF]) + Data("bom_target.txt\n".utf8)
        let dataRules = GitIgnoreRule.parseRules(fromUTF8: bomData)
        XCTAssertEqual(dataRules.count, 1)
        XCTAssertTrue(dataRules[0].matches(relativePath: "bom_target.txt"))
    }

    func testTrailingSpacesTabsAndBackslashEscaping() {
        let contents = [
            "trimmed.txt   ",
            "escaped_space\\ ",
            "double_bs\\\\ ",
            "keep_tab\t",
            "dangling_bs\\",
            "a\\/b",
            "esc_slash\\/"
        ].joined(separator: "\n")

        let matcher = GitIgnoreMatcher().addingGitIgnore(contents: contents)

        XCTAssertTrue(matcher.isIgnored(relativePath: "trimmed.txt"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "trimmed.txt   "))

        XCTAssertTrue(matcher.isIgnored(relativePath: "escaped_space "))
        XCTAssertFalse(matcher.isIgnored(relativePath: "escaped_space"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "double_bs\\"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "double_bs\\ "))

        XCTAssertTrue(matcher.isIgnored(relativePath: "keep_tab\t"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "keep_tab"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "dangling_bs\\"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "dangling_bs"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "a/b"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "sub/a/b"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "esc_slash", isDirectory: true))
        XCTAssertFalse(matcher.isIgnored(relativePath: "esc_slash/", isDirectory: true))
    }

    func testWildcardsBracketsPOSIXClassesAndBacktrackingResistance() {
        let contents = [
            "?.one",
            "??.two",
            "[a-c].txt",
            "[!a-c].log",
            "[^a-c].tmp",
            "[]a].x",
            "[!]].y",
            "[\\]].z",
            "[a\\-c].dash",
            "[[:digit:]].num",
            "[[:alpha:]].alpha",
            "[unclosed",
            "a[/]b",
            "*a*a*a*a*a*a*a*a*a*a*b"
        ].joined(separator: "\n")

        let matcher = GitIgnoreMatcher().addingGitIgnore(contents: contents)

        XCTAssertTrue(matcher.isIgnored(relativePath: "x.one"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "é.one"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "é.two"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "ab.two"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "日.two"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "b.txt"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "d.txt"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "a.log"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "d.log"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "c.tmp"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "z.tmp"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "].x"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "a.x"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "b.x"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "].y"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "q.y"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "].z"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "a.dash"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "-.dash"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "c.dash"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "b.dash"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "7.num"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "q.num"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "Z.alpha"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "9.alpha"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "[unclosed"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "a/b"))

        let pathological = String(repeating: "a", count: 80) + "c"
        XCTAssertFalse(matcher.isIgnored(relativePath: pathological))
        XCTAssertTrue(matcher.isIgnored(relativePath: String(repeating: "a", count: 20) + "b"))
    }

    func testAnchoringAndDirectoryOnlyRules() {
        let contents = [
            "/root_only.txt",
            "dist/*.map",
            "build/",
            "double_slash//"
        ].joined(separator: "\n")

        let matcher = GitIgnoreMatcher().addingGitIgnore(contents: contents)

        XCTAssertTrue(matcher.isIgnored(relativePath: "root_only.txt"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "sub/root_only.txt"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "dist/app.map"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "dist/sub/app.map"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "sub/dist/app.map"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "build", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "build", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: "build/"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "build/out.o"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "sub/build/out.o"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "sub/build", isDirectory: false))

        XCTAssertFalse(matcher.isIgnored(relativePath: "double_slash", isDirectory: true))
        XCTAssertFalse(matcher.isIgnored(relativePath: "double_slash/a"))
    }

    func testDoubleStarGlobs() {
        let contents = [
            "**/deep",
            "a/**/b",
            "abc/**",
            "dir_glob/**/",
            "foo**bar"
        ].joined(separator: "\n")

        let matcher = GitIgnoreMatcher().addingGitIgnore(contents: contents)

        XCTAssertTrue(matcher.isIgnored(relativePath: "deep"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "x/deep"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "x/y/deep"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "a/b"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "a/x/b"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "a/x/y/b"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "z/a/b"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "abc", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: "abc/x"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "abc/x/y"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "dir_glob", isDirectory: true))
        XCTAssertFalse(matcher.isIgnored(relativePath: "dir_glob/x", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "dir_glob/x", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: "dir_glob/x/"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "dir_glob/x/y"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "foobar"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "fooxbar"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "foo/bar"))

        let allDirMatcher = GitIgnoreMatcher().addingGitIgnore(contents: "**/\n")
        XCTAssertFalse(allDirMatcher.isIgnored(relativePath: "top.txt", isDirectory: false))
        XCTAssertTrue(allDirMatcher.isIgnored(relativePath: "dir", isDirectory: true))
        XCTAssertTrue(allDirMatcher.isIgnored(relativePath: "dir/file.txt", isDirectory: false))

        let rootStarMatcher = GitIgnoreMatcher().addingGitIgnore(contents: "/**\n")
        XCTAssertTrue(rootStarMatcher.isIgnored(relativePath: "top.txt"))
        XCTAssertTrue(rootStarMatcher.isIgnored(relativePath: "a/b/c.txt"))
    }

    func testNegationAndExcludedParentDirectorySemantics() {
        let contents = [
            "*.log",
            "!important.log",
            "dir_only/",
            "!dir_only/keep.txt",
            "dir_star/*",
            "!dir_star/keep.txt",
            "dir_re/",
            "!dir_re/",
            "flip.txt",
            "!flip.txt",
            "flip.txt"
        ].joined(separator: "\n")

        let matcher = GitIgnoreMatcher().addingGitIgnore(contents: contents)

        XCTAssertTrue(matcher.isIgnored(relativePath: "debug.log"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "important.log"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "nested/important.log"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "dir_only/keep.txt"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "dir_only/other.txt"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "dir_star/keep.txt"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "dir_star/other.txt"))

        XCTAssertFalse(matcher.isIgnored(relativePath: "dir_re/file.txt"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "flip.txt"))
    }

    func testPrecedenceAcrossInfoExcludeRootAndNestedGitIgnore() {
        var matcher = GitIgnoreMatcher()
            .addingInfoExclude(contents: "*.secret\n*.shared\n")
            .addingGitIgnore(contents: "!override.shared\n*.tmp\n/root.txt\n")
            .addingGitIgnore(contents: "!*.tmp\n/local.txt\n*.gen\n!keep.gen\n", inDirectory: "packages/core")

        XCTAssertTrue(matcher.isIgnored(relativePath: "a.secret"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/core/a.secret"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "other.shared"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "override.shared"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "a.tmp"))
        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/web/a.tmp"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "packages/core/a.tmp"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "packages/core/sub/a.tmp"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/core/local.txt"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "packages/core/sub/local.txt"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "local.txt"))

        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/core/auto.gen"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "packages/core/keep.gen"))

        matcher = matcher.replacingGitIgnore(contents: nil, inDirectory: "packages/core")
        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/core/a.tmp"))
        XCTAssertFalse(matcher.isIgnored(relativePath: "packages/core/auto.gen"))
    }

    func testWalkerPrunesIgnoredDirectoriesExcludesDotGitAndSupportsLinkedWorktreeExclude() throws {
        let root = try makeTempDirectory()
        let externalCommonGit = try makeTempDirectory()
        let linkedGitDir = externalCommonGit.appendingPathComponent("worktrees/wt-1")

        try writeFile(at: externalCommonGit.appendingPathComponent("info/exclude"), contents: "*.secret\n")
        try writeFile(at: linkedGitDir.appendingPathComponent("commondir"), contents: "../..\n")
        try writeFile(at: root.appendingPathComponent(".git"), contents: "gitdir: \(linkedGitDir.path)\n")
        try writeFile(at: root.appendingPathComponent(".gitignore"), contents: "ignored_dir/\n*.log\n")
        try writeFile(at: root.appendingPathComponent("README.md"), contents: "# Hello\n")
        try writeFile(at: root.appendingPathComponent("app.log"), contents: "log\n")
        try writeFile(at: root.appendingPathComponent("token.secret"), contents: "secret\n")
        try writeFile(at: root.appendingPathComponent("ignored_dir/deep/file.md"), contents: "hidden\n")

        let ignoredDir = root.appendingPathComponent("ignored_dir")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ignoredDir.path)

        let snapshot = try WorktreeWalker.walk(rootURL: root)
        XCTAssertEqual(snapshot.relativePaths, [".gitignore", "README.md"])
        XCTAssertFalse(snapshot.relativePaths.contains(where: { $0.hasPrefix(".git/") || $0 == ".git" }))
        XCTAssertTrue(snapshot.ignoreMatcher.isIgnored(relativePath: "token.secret"))
        XCTAssertTrue(snapshot.skippedCyclicSymlinks.isEmpty)

        let loadedMatcher = try GitIgnoreMatcher.load(rootURL: root)
        XCTAssertEqual(loadedMatcher, snapshot.ignoreMatcher)

        let excludeURL = externalCommonGit.appendingPathComponent("info/exclude")
        try writeFile(at: excludeURL, contents: "")
        let updated = try snapshot.applying(changedPaths: [excludeURL.resolvingSymlinksInPath().path])
        XCTAssertEqual(updated.relativePaths, [".gitignore", "README.md", "token.secret"])
    }

    func testWalkerSymlinkLoopsBrokenSymlinksAndNonCyclicSymlinks() throws {
        let root = try makeTempDirectory()
        let externalDir = try makeTempDirectory()
        try writeFile(at: externalDir.appendingPathComponent("ext_doc.md"), contents: "external\n")
        let externalFile = externalDir.appendingPathComponent("standalone.md")
        try writeFile(at: externalFile, contents: "standalone\n")

        try writeFile(at: root.appendingPathComponent(".gitignore"), contents: "link_to_ext/\n")
        try writeFile(at: root.appendingPathComponent("loop/real.md"), contents: "real\n")
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("loop/self_loop").path,
            withDestinationPath: "."
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("loop/parent_loop").path,
            withDestinationPath: ".."
        )

        try writeFile(at: root.appendingPathComponent("a/a.md"), contents: "a\n")
        try writeFile(at: root.appendingPathComponent("b/b.md"), contents: "b\n")
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("a/to_b").path,
            withDestinationPath: "../b"
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("b/to_a").path,
            withDestinationPath: "../a"
        )

        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("l1").path,
            withDestinationPath: "l2"
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("l2").path,
            withDestinationPath: "l1"
        )

        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("broken_link").path,
            withDestinationPath: "does_not_exist.md"
        )

        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("link_to_ext").path,
            withDestinationPath: externalDir.path
        )
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("link_file.md").path,
            withDestinationPath: externalFile.path
        )

        let snapshot = try WorktreeWalker.walk(rootPath: root.path)

        XCTAssertTrue(snapshot.relativePaths.contains("loop/real.md"))
        XCTAssertTrue(snapshot.relativePaths.contains("link_to_ext/ext_doc.md"))
        XCTAssertTrue(snapshot.relativePaths.contains("link_file.md"))
        XCTAssertFalse(snapshot.relativePaths.contains("broken_link"))
        XCTAssertFalse(snapshot.relativePaths.contains(where: { $0.hasPrefix("loop/self_loop/") }))
        XCTAssertFalse(snapshot.relativePaths.contains(where: { $0.hasPrefix("loop/parent_loop/") }))
        XCTAssertFalse(snapshot.relativePaths.contains(where: { $0.hasPrefix("a/to_b/") || $0.hasPrefix("b/to_a/") }))

        let closedLinks = snapshot.root.children.prefix(2).map { $0.children[0] }
        XCTAssertEqual(closedLinks.map(\.relativePath), ["a/to_b", "b/to_a"])
        XCTAssertEqual(
            closedLinks.map(\.kind),
            [.directorySymlink(targetRelativePath: "b"), .directorySymlink(targetRelativePath: "a")]
        )

        XCTAssertEqual(
            snapshot.skippedCyclicSymlinks,
            [
                "l1",
                "l2",
                "loop/parent_loop",
                "loop/self_loop"
            ]
        )
    }

    func testWalkerErrorsOnInvalidOrUnreadableRoots() throws {
        let root = try makeTempDirectory()
        let missing = root.appendingPathComponent("does_not_exist").path

        XCTAssertThrowsError(try WorktreeWalker.walk(rootPath: "")) { error in
            XCTAssertEqual(error as? WorktreeError, .rootNotFound(""))
        }

        XCTAssertThrowsError(try WorktreeWalker.walk(rootPath: missing)) { error in
            XCTAssertEqual(error as? WorktreeError, .rootNotFound(missing))
        }

        let fileURL = root.appendingPathComponent("file.md")
        try writeFile(at: fileURL, contents: "hello\n")
        XCTAssertThrowsError(try WorktreeWalker.walk(rootPath: fileURL.path)) { error in
            XCTAssertEqual(error as? WorktreeError, .rootNotDirectory(fileURL.path))
        }

        let lockedDir = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)

        XCTAssertThrowsError(try WorktreeWalker.walk(rootPath: lockedDir.path)) { error in
            guard case WorktreeError.unreadableDirectory(_, let code) = error else {
                XCTFail("Expected unreadableDirectory, got \(error)")
                return
            }
            XCTAssertEqual(code, EACCES)
        }
    }

    func testDeterministicSidebarNodeOrderingAndFileNodeInvariants() throws {
        let root = try makeTempDirectory()
        try writeFile(at: root.appendingPathComponent("zebra.md"), contents: "")
        try writeFile(at: root.appendingPathComponent("Alpha.md"), contents: "")
        try writeFile(at: root.appendingPathComponent("beta.md"), contents: "")
        try writeFile(at: root.appendingPathComponent("Docs/guide.md"), contents: "")
        try writeFile(at: root.appendingPathComponent("assets/logo.png"), contents: "")

        let snapshot = try WorktreeWalker.walk(rootPath: root.path)
        let topNames = snapshot.root.children.map(\.name)
        XCTAssertEqual(topNames, ["assets", "Docs", "Alpha.md", "beta.md", "zebra.md"])

        let fileNode = try XCTUnwrap(snapshot.root.children.first(where: { $0.name == "Alpha.md" }))
        XCTAssertFalse(fileNode.isDirectory)
        XCTAssertTrue(fileNode.children.isEmpty)

        let dirNode = try XCTUnwrap(snapshot.root.children.first(where: { $0.name == "Docs" }))
        XCTAssertTrue(dirNode.isDirectory)
        XCTAssertEqual(dirNode.children.map(\.relativePath), ["Docs/guide.md"])

        XCTAssertEqual(
            snapshot.relativePaths,
            ["Alpha.md", "Docs/guide.md", "assets/logo.png", "beta.md", "zebra.md"]
        )
    }

    func testIncrementalUpdatesMatchFreshWalkAcrossMutations() throws {
        let root = try makeTempDirectory()
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".git/info"),
            withIntermediateDirectories: true
        )
        try writeFile(at: root.appendingPathComponent(".git/info/exclude"), contents: "*.secret\n")
        try writeFile(at: root.appendingPathComponent(".gitignore"), contents: "*.log\nbuild/\n")
        try writeFile(at: root.appendingPathComponent("README.md"), contents: "# Root\n")
        try writeFile(at: root.appendingPathComponent("docs/intro.md"), contents: "# Intro\n")
        try writeFile(at: root.appendingPathComponent("docs/debug.log"), contents: "ignored\n")

        var snapshot = try WorktreeWalker.walk(rootPath: root.path)

        let unchanged = try snapshot.applying(changedPaths: [
            "",
            "/tmp/definitely_outside_galley_worktree_xyz.md",
            "../escape.md",
            ".git/HEAD",
            ".git/index"
        ])
        XCTAssertEqual(unchanged, snapshot)

        try writeFile(at: root.appendingPathComponent("docs/guide.md"), contents: "# Guide\n")
        try writeFile(at: root.appendingPathComponent("docs/noise.log"), contents: "ignored\n")
        snapshot = try snapshot.applying(changedPaths: ["./docs/guide.md", "docs/noise.log"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.relativePaths.contains("docs/guide.md"))
        XCTAssertFalse(snapshot.relativePaths.contains("docs/noise.log"))

        try writeFile(at: root.appendingPathComponent("docs/guide.md"), contents: "# Guide v2\n")
        let modified = try snapshot.applying(changedPaths: [root.appendingPathComponent("docs/guide.md").path])
        XCTAssertEqual(modified, snapshot)
        XCTAssertEqual(modified, try WorktreeWalker.walk(rootPath: root.path))

        try writeFile(at: root.appendingPathComponent("packages/core/.gitignore"), contents: "*.gen\n!keep.gen\n")
        try writeFile(at: root.appendingPathComponent("packages/core/auto.gen"), contents: "gen\n")
        try writeFile(at: root.appendingPathComponent("packages/core/keep.gen"), contents: "keep\n")
        try writeFile(at: root.appendingPathComponent("packages/core/src/lib.swift"), contents: "struct A {}\n")
        snapshot = try snapshot.applying(changedPaths: [
            "packages/core/src/lib.swift",
            "packages/core/auto.gen",
            "packages/core/keep.gen"
        ])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.relativePaths.contains("packages/core/keep.gen"))
        XCTAssertFalse(snapshot.relativePaths.contains("packages/core/auto.gen"))

        try writeFile(at: root.appendingPathComponent("packages/core/.gitignore"), contents: "*.gen\n!keep.gen\n!auto.gen\n")
        snapshot = try snapshot.applying(changedPaths: ["packages/core/.gitignore"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.relativePaths.contains("packages/core/auto.gen"))

        try FileManager.default.removeItem(at: root.appendingPathComponent("packages/core/.gitignore"))
        snapshot = try snapshot.applying(changedPaths: ["packages/core/.gitignore"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))

        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("docs/loop").path,
            withDestinationPath: ".."
        )
        snapshot = try snapshot.applying(changedPaths: ["docs/loop"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertEqual(snapshot.skippedCyclicSymlinks, ["docs/loop"])

        try FileManager.default.removeItem(at: root.appendingPathComponent("docs/loop"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("docs/guide.md"))
        snapshot = try snapshot.applying(changedPaths: ["docs/loop", "docs/guide.md"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.skippedCyclicSymlinks.isEmpty)
        XCTAssertFalse(snapshot.relativePaths.contains("docs/guide.md"))

        try FileManager.default.removeItem(at: root.appendingPathComponent("docs/intro.md"))
        try writeFile(at: root.appendingPathComponent("docs/intro.md/child.md"), contents: "nested\n")
        snapshot = try snapshot.applying(changedPaths: ["docs/intro.md/child.md"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.relativePaths.contains("docs/intro.md/child.md"))

        try FileManager.default.removeItem(at: root.appendingPathComponent("docs"))
        snapshot = try snapshot.applying(changedPaths: ["docs", "docs/intro.md/child.md"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertFalse(snapshot.relativePaths.contains(where: { $0.hasPrefix("docs/") }))

        try writeFile(at: root.appendingPathComponent("top.secret"), contents: "s\n")
        try writeFile(at: root.appendingPathComponent(".gitignore"), contents: "*.log\nbuild/\n!*.secret\n")
        snapshot = try snapshot.applying(changedPaths: [".gitignore"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.relativePaths.contains("top.secret"))

        try writeFile(at: root.appendingPathComponent("README.md"), contents: "# Root\n")
        try writeFile(at: root.appendingPathComponent(".git/info/exclude"), contents: "README.md\n")
        try writeFile(at: root.appendingPathComponent(".gitignore"), contents: "*.log\nlink_ext/\n")
        snapshot = try snapshot.applying(changedPaths: [".git/info/exclude"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertFalse(snapshot.relativePaths.contains("README.md"))

        let externalDir = try makeTempDirectory()
        try writeFile(at: externalDir.appendingPathComponent("first.md"), contents: "1\n")
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("link_ext").path,
            withDestinationPath: externalDir.path
        )
        snapshot = try snapshot.applying(changedPaths: ["link_ext"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.relativePaths.contains("link_ext/first.md"))

        try writeFile(at: externalDir.appendingPathComponent("second.md"), contents: "2\n")
        snapshot = try snapshot.applying(changedPaths: ["link_ext/second.md"])
        XCTAssertEqual(snapshot, try WorktreeWalker.walk(rootPath: root.path))
        XCTAssertTrue(snapshot.relativePaths.contains("link_ext/second.md"))
    }

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-worktree-tests-\(UUID().uuidString)", isDirectory: true)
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

    private func restorePermissionsRecursively(at url: URL) throws {
        let fm = FileManager.default
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                continue
            }
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path)
        }
    }
}
