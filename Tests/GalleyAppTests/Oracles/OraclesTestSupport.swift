import AppKit
import Darwin
import Foundation
import GalleyCore
import QuartzCore
import XCTest
@testable import GalleyApp

internal struct OracleProcessResult: Sendable, Equatable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

internal enum OracleProcessRunner {
    static func isolatedGitEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        return env
    }

    static func run(
        executable: String,
        arguments: [String],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil
    ) throws -> OracleProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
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

        return OracleProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        )
    }

    static func runGit(
        _ arguments: [String],
        in directory: URL,
        disableExcludesFile: Bool = false
    ) throws -> OracleProcessResult {
        var prefix = [
            "-c", "commit.gpgsign=false",
            "-c", "core.autocrlf=false",
            "-c", "core.safecrlf=false"
        ]
        if disableExcludesFile {
            prefix.append(contentsOf: ["-c", "core.excludesfile="])
        }
        return try run(
            executable: "/usr/bin/git",
            arguments: prefix + arguments,
            workingDirectory: directory,
            environment: isolatedGitEnvironment()
        )
    }

    static func sha256Hex(of fileURL: URL) throws -> String {
        let result = try run(
            executable: "/usr/bin/shasum",
            arguments: ["-a", "256", fileURL.path(percentEncoded: false)]
        )
        guard result.exitCode == 0 else {
            throw NSError(
                domain: "OracleProcessRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "shasum failed: \(result.stderr)"]
            )
        }
        return String(result.stdout.prefix(64))
    }

    static func octalPermissions(of fileURL: URL) throws -> String {
        let result = try run(
            executable: "/usr/bin/stat",
            arguments: ["-f", "%Lp", fileURL.path(percentEncoded: false)]
        )
        guard result.exitCode == 0 else {
            throw NSError(
                domain: "OracleProcessRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "stat -f %Lp failed: \(result.stderr)"]
            )
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func inodeNumber(of fileURL: URL) throws -> UInt64 {
        let result = try run(
            executable: "/usr/bin/stat",
            arguments: ["-f", "%i", fileURL.path(percentEncoded: false)]
        )
        guard result.exitCode == 0,
              let inode = UInt64(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            throw NSError(
                domain: "OracleProcessRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "stat -f %i failed: \(result.stderr)"]
            )
        }
        return inode
    }

    static func setMode(_ mode: String, on fileURL: URL) throws {
        let result = try run(
            executable: "/bin/chmod",
            arguments: [mode, fileURL.path(percentEncoded: false)]
        )
        guard result.exitCode == 0 else {
            throw NSError(
                domain: "OracleProcessRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "chmod \(mode) failed: \(result.stderr)"]
            )
        }
    }

    static func writeXattr(name: String, value: String, on fileURL: URL) throws {
        let result = try run(
            executable: "/usr/bin/xattr",
            arguments: ["-w", name, value, fileURL.path(percentEncoded: false)]
        )
        guard result.exitCode == 0 else {
            throw NSError(
                domain: "OracleProcessRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "xattr -w failed: \(result.stderr)"]
            )
        }
    }

    static func readXattr(name: String, on fileURL: URL) throws -> String {
        let result = try run(
            executable: "/usr/bin/xattr",
            arguments: ["-p", name, fileURL.path(percentEncoded: false)]
        )
        guard result.exitCode == 0 else {
            throw NSError(
                domain: "OracleProcessRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "xattr -p failed: \(result.stderr)"]
            )
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func gitCheckIgnore(repoURL: URL, relativePath: String) throws -> Bool {
        let result = try runGit(
            ["check-ignore", "-q", "--no-index", relativePath],
            in: repoURL,
            disableExcludesFile: true
        )
        guard result.exitCode == 0 || result.exitCode == 1 else {
            throw NSError(
                domain: "OracleProcessRunner",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "git check-ignore failed for \(relativePath): \(result.stderr)"]
            )
        }
        return result.exitCode == 0
    }
}

internal struct OracleFixturePaths: Sendable {
    static let hostileFileNames: [String] = [
        "hostile_crlf.md",
        "hostile_mixed_eol.md",
        "hostile_bom_no_trailing_nl.md",
        "hostile_unicode.md",
        "gfm_edge_cases.md"
    ]

    let repoRootURL: URL
    let corpusRootURL: URL

    var commonMarkSpecURL: URL {
        repoRootURL.appendingPathComponent("Tests/Fixtures/commonmark_0.31.2_spec.json")
    }

    var markdownDirURL: URL {
        corpusRootURL.appendingPathComponent("markdown", isDirectory: true)
    }

    var gfmEdgeCasesURL: URL {
        markdownDirURL.appendingPathComponent("gfm_edge_cases.md")
    }

    var gfmExpectedHeadingsURL: URL {
        markdownDirURL.appendingPathComponent("gfm_expected_headings.json")
    }

    var showcaseURL: URL {
        markdownDirURL.appendingPathComponent("showcase_sample.md")
    }

    var hostileUnicodeURL: URL {
        markdownDirURL.appendingPathComponent("hostile_unicode.md")
    }

    var hostile50kURL: URL {
        markdownDirURL.appendingPathComponent("hostile_50k.md")
    }

    var gitTortureRepoURL: URL {
        corpusRootURL.appendingPathComponent("git_torture", isDirectory: true)
    }

    var gitIgnoreOracleURL: URL {
        corpusRootURL.appendingPathComponent("git_ignore_oracle.json")
    }

    var navPaths35kURL: URL {
        corpusRootURL.appendingPathComponent("nav_benchmark/paths_35k.txt")
    }

    var navQueriesURL: URL {
        corpusRootURL.appendingPathComponent("nav_benchmark/queries_labeled.json")
    }

    func markdownFileURL(named fileName: String) -> URL {
        markdownDirURL.appendingPathComponent(fileName)
    }

    static func resolve(
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> OracleFixturePaths {
        let fm = FileManager.default
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var foundRepoRoot: URL?
        while cursor.path != "/" {
            if fm.fileExists(atPath: cursor.appendingPathComponent("Package.swift").path) {
                foundRepoRoot = cursor
                break
            }
            cursor.deleteLastPathComponent()
        }

        let repoRoot = try XCTUnwrap(
            foundRepoRoot,
            "Unable to locate repository root containing Package.swift",
            file: file,
            line: line
        )

        let corpusRoot: URL
        if let envDir = ProcessInfo.processInfo.environment["GALLEY_CORPUS_DIR"], !envDir.isEmpty {
            corpusRoot = URL(fileURLWithPath: envDir, isDirectory: true)
        } else {
            corpusRoot = repoRoot.appendingPathComponent(".build/test-corpus", isDirectory: true)
        }

        let paths = OracleFixturePaths(repoRootURL: repoRoot, corpusRootURL: corpusRoot)
        let requiredFiles: [URL] = [
            paths.commonMarkSpecURL,
            paths.gfmExpectedHeadingsURL,
            paths.showcaseURL,
            paths.hostile50kURL,
            paths.gitTortureRepoURL,
            paths.gitIgnoreOracleURL,
            paths.navPaths35kURL,
            paths.navQueriesURL
        ] + Self.hostileFileNames.map { paths.markdownFileURL(named: $0) }

        for required in requiredFiles {
            guard fm.fileExists(atPath: required.path) else {
                XCTFail(
                    "Missing required oracle fixture at \(required.path). Run `python3 scripts/generate-corpus.py`.",
                    file: file,
                    line: line
                )
                throw NSError(
                    domain: "OracleFixturePaths",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Missing oracle fixture: \(required.path)"]
                )
            }
        }

        return paths
    }
}

internal struct HostileFileReceipt: Sendable {
    static let xattrName = "com.galley.test"
    static let expectedMode = "640"

    let fileName: String
    let url: URL
    let originalSHA256: String
    let originalBytes: Data
    let originalMetadata: DocumentMetadata
    let xattrValue: String
}

internal struct HostileGitFixtureRepo: Sendable {
    let repoURL: URL
    let receipts: [HostileFileReceipt]

    static func create(
        using fixtures: OracleFixturePaths,
        inside parentDir: URL
    ) throws -> HostileGitFixtureRepo {
        let repoURL = parentDir.appendingPathComponent("hostile-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)

        var receipts: [HostileFileReceipt] = []
        receipts.reserveCapacity(OracleFixturePaths.hostileFileNames.count)

        for fileName in OracleFixturePaths.hostileFileNames {
            let sourceURL = fixtures.markdownFileURL(named: fileName)
            let destURL = repoURL.appendingPathComponent(fileName)
            try FileManager.default.copyItem(at: sourceURL, to: destURL)

            let originalBytes = try Data(contentsOf: destURL)
            let decoded = FileCodec.decode(originalBytes)
            let digest = try OracleProcessRunner.sha256Hex(of: destURL)

            try OracleProcessRunner.setMode("0640", on: destURL)
            let attrValue = "galley-oracle-\(fileName)"
            try OracleProcessRunner.writeXattr(name: HostileFileReceipt.xattrName, value: attrValue, on: destURL)

            receipts.append(
                HostileFileReceipt(
                    fileName: fileName,
                    url: destURL,
                    originalSHA256: digest,
                    originalBytes: originalBytes,
                    originalMetadata: decoded.metadata,
                    xattrValue: attrValue
                )
            )
        }

        let initResult = try OracleProcessRunner.runGit(["init", "-b", "main"], in: repoURL)
        guard initResult.exitCode == 0 else {
            throw NSError(domain: "HostileGitFixtureRepo", code: Int(initResult.exitCode), userInfo: [NSLocalizedDescriptionKey: initResult.stderr])
        }
        let addResult = try OracleProcessRunner.runGit(["add", "."], in: repoURL)
        guard addResult.exitCode == 0 else {
            throw NSError(domain: "HostileGitFixtureRepo", code: Int(addResult.exitCode), userInfo: [NSLocalizedDescriptionKey: addResult.stderr])
        }
        let commitResult = try OracleProcessRunner.runGit(
            ["-c", "user.name=Galley Oracle", "-c", "user.email=oracle@galley.local", "commit", "-m", "Add hostile corpus"],
            in: repoURL
        )
        guard commitResult.exitCode == 0 else {
            throw NSError(domain: "HostileGitFixtureRepo", code: Int(commitResult.exitCode), userInfo: [NSLocalizedDescriptionKey: commitResult.stderr])
        }

        return HostileGitFixtureRepo(repoURL: repoURL, receipts: receipts)
    }
}

@MainActor
internal final class HostedOracleApp {
    let controller: MainWindowController
    let coordinator: GalleyInputCoordinator
    let window: NSWindow
    let documentIO: CoordinatedDocumentIO
    let pasteboard: NSPasteboard
    let sessionFileURL: URL

    private let ownedTempDirectory: URL
    private var isTornDown = false

    init(
        initialMode: EditorChromeMode = .technicalIDE,
        autoWatchFiles: Bool = false,
        warmCapacity: Int = WarmWorkspaceCache.defaultWarmCapacity,
        builtMenu: BuiltMainMenu = MainMenuBuilder.build(registry: .default),
        sessionFileURL explicitSessionURL: URL? = nil,
        documentIO: CoordinatedDocumentIO = CoordinatedDocumentIO(),
        appearanceController: AppearanceController = .shared
    ) throws {
        _ = NSApplication.shared

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-oracle-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let resolvedSessionURL = explicitSessionURL ?? tempDir.appendingPathComponent("session.json")
        let sessionStore = SessionStore(fileURL: resolvedSessionURL)

        let controller = MainWindowController(
            contentRect: MainWindowController.defaultWindowRect,
            initialMode: initialMode,
            documentIO: documentIO,
            autoWatchFiles: autoWatchFiles,
            sessionStore: sessionStore,
            warmCapacity: warmCapacity
        )
        let coordinator = GalleyInputCoordinator(builtMainMenu: builtMenu, appearanceController: appearanceController)
        coordinator.attach(to: controller, installEventMonitor: false)

        guard let window = controller.window else {
            coordinator.detach()
            controller.shutdownWorkspaces()
            try? FileManager.default.removeItem(at: tempDir)
            throw NSError(domain: "HostedOracleApp", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing NSWindow"])
        }
        window.orderBack(nil)
        window.layoutIfNeeded()

        self.controller = controller
        self.coordinator = coordinator
        self.window = window
        self.documentIO = documentIO
        self.pasteboard = NSPasteboard.withUniqueName()
        self.sessionFileURL = resolvedSessionURL
        self.ownedTempDirectory = tempDir
    }

    func refreshLayout() {
        window.layoutIfNeeded()
        controller.editorController.layoutVisibleViewport()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    func synthesizeKeyEvent(
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifiers: NSEvent.ModifierFlags,
        keyCode: UInt16 = 0
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    func press(_ characters: String, _ modifiers: NSEvent.ModifierFlags = .command, keyCode: UInt16 = 0) throws {
        let event = try synthesizeKeyEvent(characters: characters, modifiers: modifiers, keyCode: keyCode)
        XCTAssertTrue(coordinator.dispatchKeyEvent(event), "nothing handled \(characters.debugDescription)")
        finishEvent()
    }

    /// Ends the event's undo group, which AppKit does between two real events.
    func finishEvent() {
        RunLoop.current.run(until: Date())
        refreshLayout()
    }

    @discardableResult
    func dispatchCommandS() throws -> Bool {
        let event = try synthesizeKeyEvent(
            characters: "s",
            charactersIgnoringModifiers: "s",
            modifiers: [.command],
            keyCode: 1
        )
        return coordinator.dispatchKeyEvent(event)
    }

    func assertTextKit2Clean(
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let editor = controller.editorController
        let textView = editor.textView
        let diagnostics = editor.diagnosticsSnapshot()
        XCTAssertTrue(
            textView.textLayoutManager === textView.galleyTextLayoutManager,
            "\(context): expected TextKit 2 layout manager",
            file: file,
            line: line
        )
        XCTAssertTrue(
            textView.textContentStorage === textView.galleyContentStorage,
            "\(context): expected TextKit 2 content storage",
            file: file,
            line: line
        )
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0, "\(context): TK1 fallback", file: file, line: line)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0, "\(context): unsupported attr", file: file, line: line)
        XCTAssertTrue(textView.hasEmptyRenderingAttributes(), "\(context): rendering attributes must remain empty", file: file, line: line)
    }

    func tearDown() {
        guard !isTornDown else {
            return
        }
        isTornDown = true
        controller.editorController.dismissConflictDiffSheet()
        controller.panelCoordinator.dismissActivePanel(restoreFocus: false)
        coordinator.detach()
        controller.shutdownWorkspaces()
        window.orderOut(nil)
        controller.close()
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: ownedTempDirectory)
    }
}

internal struct OracleCommonMarkExample: Decodable, Sendable {
    let example: Int
    let markdown: String
    let html: String
    let section: String

    static func extractHTMLHeadingLevels(from html: String) -> [Int] {
        var levels: [Int] = []
        let bytes = Array(html.utf8)
        var i = 0
        while i + 3 < bytes.count {
            if bytes[i] == 0x3C && bytes[i + 1] == 0x68 {
                let digit = bytes[i + 2]
                if digit >= 0x31 && digit <= 0x36 {
                    let next = bytes[i + 3]
                    if next == 0x3E || next == 0x20 {
                        levels.append(Int(digit - 0x30))
                    }
                }
            }
            i += 1
        }
        return levels
    }
}

internal struct OracleExpectedGFMHeading: Decodable, Sendable {
    let level: Int
    let text: String
    let line: Int
}

internal struct OracleNavQuery: Decodable, Sendable {
    struct RecentVisit: Decodable, Sendable {
        let path: String
        let visits: Int
        let hoursAgo: Double

        private enum CodingKeys: String, CodingKey {
            case path
            case visits
            case hoursAgo = "hours_ago"
        }
    }

    let query: String
    let expected: String
    let category: String
    let recent: [RecentVisit]?

    func makeFrecencyAndMetadata(
        now: TimeInterval
    ) -> (FrecencyTracker, [String: FrecencyVisitMetadata]) {
        var tracker = FrecencyTracker()
        var metadata: [String: FrecencyVisitMetadata] = [:]
        if let recent {
            for item in recent {
                let ts = now - item.hoursAgo * 3_600.0
                tracker.recordVisits(path: item.path, count: item.visits, at: ts)
                metadata[item.path] = FrecencyVisitMetadata(
                    visitCount: item.visits,
                    lastVisitedAt: ts
                )
            }
        }
        return (tracker, metadata)
    }
}

internal struct OraclePRNG: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        guard upperBound > 1 else {
            return 0
        }
        return Int(nextUInt64() % UInt64(upperBound))
    }
}

@MainActor
internal func oracleWaitUntil(
    timeout: TimeInterval = 5.0,
    pollIntervalMilliseconds: Int = 20,
    condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
    }
    return condition()
}

/// What a window shows at this moment. Nothing is asked to draw again, so a view that missed an appearance change
/// still has its old colors here.
@MainActor
internal struct WindowLook {
    private let layerColors: [String]
    private let pixels: [UInt8]

    init(of window: NSWindow, withoutTextIn identifiers: Set<String>) throws {
        let root = try XCTUnwrap(window.contentView)
        Self.clearText(in: root, identifiers: identifiers)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()

        layerColors = Self.layerColors(of: root, path: "")
        let layer = try XCTUnwrap(root.layer)
        let width = Int(root.bounds.width), height = Int(root.bounds.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(
                CGContext(
                    data: bytes.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            layer.render(in: context)
        }
        self.pixels = pixels
    }

    func differingLayerColors(from other: WindowLook) -> [String] {
        layerColors.difference(from: other.layerColors).map { change in
            switch change {
            case .insert(_, let color, _): "has \(color)"
            case .remove(_, let color, _): "lacks \(color)"
            }
        }
    }

    func differingPixels(from other: WindowLook) -> Int {
        guard pixels.count == other.pixels.count else {
            return max(pixels.count, other.pixels.count) / 4
        }
        return stride(from: 0, to: pixels.count, by: 4).count { pixel in
            (pixel..<pixel + 4).contains { abs(Int(pixels[$0]) - Int(other.pixels[$0])) > 8 }
        }
    }

    private static func clearText(in view: NSView, identifiers: Set<String>) {
        if let field = view as? NSTextField, identifiers.contains(field.accessibilityIdentifier()) {
            field.stringValue = ""
        }
        for child in view.subviews {
            clearText(in: child, identifiers: identifiers)
        }
    }

    /// Leaves out hidden views. A view may wait with its colors until it shows.
    private static func layerColors(of view: NSView, path: String) -> [String] {
        guard !view.isHidden else {
            return []
        }
        let path = "\(path)/\(type(of: view))"
        let colors = [
            ("fill", view.layer?.backgroundColor),
            ("border", view.layer?.borderColor),
            ("shadow", view.layer?.shadowColor)
        ].compactMap { name, color in
            color.map { "\(path) \(name) \($0.components ?? [])" }
        }
        return colors + view.subviews.flatMap { layerColors(of: $0, path: path) }
    }
}
