import Darwin
import Foundation
import GalleyCore

public enum WorktreeSidebarFilter {
    private static let nonTextExtensions: Set<String> = [
        "icns", "ico", "png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff", "heic", "heif",
        "pdf", "eps", "psd", "ai", "sketch", "fig",
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso",
        "o", "a", "so", "dylib", "dll", "exe", "bin", "dat", "class", "jar", "pyc", "pyo", "wasm",
        "car", "nib", "storyboardc", "xcassets", "xcuserstate",
        "ttf", "otf", "woff", "woff2", "eot",
        "mp3", "wav", "m4a", "aac", "flac", "ogg", "opus",
        "mp4", "mov", "m4v", "avi", "mkv", "webm",
        "sqlite", "sqlite3", "db", "realm", "parquet", "avro", "pb"
    ]

    private static let hiddenExactNames: Set<String> = [
        ".ds_store",
        "thumbs.db"
    ]

    public static func isDisplayableFile(name: String) -> Bool {
        let lower = name.lowercased()
        if hiddenExactNames.contains(lower) {
            return false
        }
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex else {
            return true
        }
        let ext = String(lower[lower.index(after: dot)...])
        return !nonTextExtensions.contains(ext)
    }
}

public enum StartupTarget: Sendable, Equatable {
    case workspace(directoryURL: URL, initialFileURL: URL?)
    case standaloneFile(fileURL: URL)
    case scratchDocument

    public var defaultChromeMode: EditorChromeMode {
        switch self {
        case .workspace:
            return .technicalIDE
        case .standaloneFile, .scratchDocument:
            return .monospaceWriter
        }
    }

    public static func resolve(
        path: String?,
        explicitInitialFile: String? = nil
    ) -> StartupTarget {
        let trimmedPath = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInitial = explicitInitialFile?.trimmingCharacters(in: .whitespacesAndNewlines)

        let primaryPath: String?
        let secondaryInitialFile: String?
        if let trimmedPath, !trimmedPath.isEmpty {
            primaryPath = trimmedPath
            secondaryInitialFile = (trimmedInitial?.isEmpty == false) ? trimmedInitial : nil
        } else if let trimmedInitial, !trimmedInitial.isEmpty {
            primaryPath = trimmedInitial
            secondaryInitialFile = nil
        } else {
            return .scratchDocument
        }

        guard let targetPath = primaryPath else {
            return .scratchDocument
        }

        let expandedPath = (targetPath as NSString).expandingTildeInPath
        let targetURL = URL(fileURLWithPath: expandedPath).standardizedFileURL

        if isDirectory(atPath: targetURL.path(percentEncoded: false)) {
            let resolvedInitial: URL?
            if let secondaryInitialFile {
                let expandedInitial = (secondaryInitialFile as NSString).expandingTildeInPath
                if expandedInitial.hasPrefix("/") {
                    resolvedInitial = URL(fileURLWithPath: expandedInitial).standardizedFileURL
                } else {
                    resolvedInitial = targetURL
                        .appendingPathComponent(expandedInitial)
                        .standardizedFileURL
                }
            } else {
                resolvedInitial = nil
            }
            return .workspace(directoryURL: targetURL, initialFileURL: resolvedInitial)
        }

        return .standaloneFile(fileURL: targetURL)
    }

    /// `README.md` in the top folder, in the spelling the disk has. It can be read before the tree is known.
    static func readReadme(in rootURL: URL) -> DocumentSnapshot? {
        for spelling in ["README.md", "Readme.md", "readme.md"] {
            let url = rootURL.appendingPathComponent(spelling, isDirectory: false)
            if let name = try? url.resourceValues(forKeys: [.nameKey]).name {
                return try? GalleyEditorController.read(rootURL.appendingPathComponent(name, isDirectory: false))
            }
        }
        return nil
    }

    public static func selectInitialFile(in snapshot: WorktreeSnapshot) -> URL? {
        initialFiles(in: snapshot).first { _ in true }
    }

    /// The best one first. Finding a name takes time in a huge folder, so `goesOn` is asked before each.
    static func initialFiles(
        in snapshot: WorktreeSnapshot,
        while goesOn: @escaping () -> Bool = { true }
    ) -> some Sequence<URL> {
        let rootURL = URL(fileURLWithPath: snapshot.rootPath, isDirectory: true)
        let kinds: [(String) -> Bool] = [
            { !$0.contains("/") && $0.lowercased() == "readme.md" },
            { path in [".md", ".markdown"].contains { path.lowercased().hasSuffix($0) } },
            { WorktreeSidebarFilter.isDisplayableFile(name: ($0 as NSString).lastPathComponent) },
            { _ in true }
        ]
        return kinds.indices.lazy
            .flatMap { kind in
                snapshot.relativePaths.lazy
                    .prefix { _ in goesOn() }
                    .filter { path in kinds.firstIndex { $0(path) } == kind }
            }
            .map { rootURL.appendingPathComponent($0) }
    }

    private static func isDirectory(atPath path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else {
            return false
        }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }
}

public struct ChromeVisibility: Sendable, Equatable {
    public let showsBreadcrumbBar: Bool
    public let showsMinimalTitlebar: Bool
    public let showsSidebar: Bool
    public let showsSidebarOutline: Bool
    public let showsLineNumberGutter: Bool
    public let showsStatusStrip: Bool
    public let showsFloatingOutlinePopover: Bool

    public init(
        showsBreadcrumbBar: Bool,
        showsMinimalTitlebar: Bool,
        showsSidebar: Bool,
        showsSidebarOutline: Bool,
        showsLineNumberGutter: Bool,
        showsStatusStrip: Bool,
        showsFloatingOutlinePopover: Bool
    ) {
        self.showsBreadcrumbBar = showsBreadcrumbBar
        self.showsMinimalTitlebar = showsMinimalTitlebar
        self.showsSidebar = showsSidebar
        self.showsSidebarOutline = showsSidebarOutline
        self.showsLineNumberGutter = showsLineNumberGutter
        self.showsStatusStrip = showsStatusStrip
        self.showsFloatingOutlinePopover = showsFloatingOutlinePopover
    }
}

public struct ChromeLayoutState: Sendable, Equatable {
    public static let defaultSidebarWidth: CGFloat = 260
    public static let minimumSidebarWidth: CGFloat = 180
    public static let maximumSidebarWidth: CGFloat = 420

    public var mode: EditorChromeMode
    public var isSidebarOutlineVisible: Bool
    public var isFloatingOutlineVisible: Bool
    public var sidebarWidth: CGFloat

    public init(
        mode: EditorChromeMode = .monospaceWriter,
        isSidebarOutlineVisible: Bool = true,
        isFloatingOutlineVisible: Bool = false,
        sidebarWidth: CGFloat = ChromeLayoutState.defaultSidebarWidth
    ) {
        self.mode = mode
        self.isSidebarOutlineVisible = isSidebarOutlineVisible
        self.isFloatingOutlineVisible = isFloatingOutlineVisible
        self.sidebarWidth = min(
            max(sidebarWidth, Self.minimumSidebarWidth),
            Self.maximumSidebarWidth
        )
    }

    public mutating func toggleMode() {
        mode = mode.toggled
    }

    public mutating func toggleOutline() {
        switch mode {
        case .technicalIDE:
            isSidebarOutlineVisible.toggle()
        case .monospaceWriter:
            isFloatingOutlineVisible.toggle()
        }
    }

    public mutating func setOutlineVisible(_ visible: Bool) {
        switch mode {
        case .technicalIDE:
            isSidebarOutlineVisible = visible
        case .monospaceWriter:
            isFloatingOutlineVisible = visible
        }
    }

    public var isOutlineVisibleForCurrentMode: Bool {
        switch mode {
        case .technicalIDE:
            return isSidebarOutlineVisible
        case .monospaceWriter:
            return isFloatingOutlineVisible
        }
    }

    public var visibility: ChromeVisibility {
        switch mode {
        case .technicalIDE:
            return ChromeVisibility(
                showsBreadcrumbBar: true,
                showsMinimalTitlebar: false,
                showsSidebar: true,
                showsSidebarOutline: isSidebarOutlineVisible,
                showsLineNumberGutter: true,
                showsStatusStrip: true,
                showsFloatingOutlinePopover: false
            )
        case .monospaceWriter:
            return ChromeVisibility(
                showsBreadcrumbBar: false,
                showsMinimalTitlebar: true,
                showsSidebar: false,
                showsSidebarOutline: false,
                showsLineNumberGutter: false,
                showsStatusStrip: false,
                showsFloatingOutlinePopover: isFloatingOutlineVisible
            )
        }
    }
}

public struct CursorCoordinates: Sendable, Equatable, Hashable {
    public let line: Int
    public let column: Int

    public init(line: Int, column: Int) {
        self.line = max(1, line)
        self.column = max(1, column)
    }

    public static func compute(
        utf16Offset: Int,
        bridge: UTF8UTF16Bridge
    ) -> CursorCoordinates {
        let clamped = min(max(0, utf16Offset), bridge.utf16CodeUnitCount)
        let offset = UTF16CodeUnitOffset(exact: clamped) ?? .zero
        guard let lineIndex = bridge.lineIndex(for: offset),
              let lineRange = bridge.lineUTF16Range(for: lineIndex)
        else {
            return CursorCoordinates(line: 1, column: 1)
        }
        let column = max(1, (clamped - lineRange.lowerBound.rawValue) + 1)
        return CursorCoordinates(line: lineIndex.oneBased, column: column)
    }
}

public enum WordCounter {
    public static func countWords(in buffer: UTF8GapBuffer) -> Int {
        guard !buffer.isEmpty else {
            return 0
        }
        return buffer.withSegments { prefix, suffix in
            var count = 0
            var inWord = false
            scanSegment(prefix, count: &count, inWord: &inWord)
            scanSegment(suffix, count: &count, inWord: &inWord)
            return count
        }
    }

    public static func countWords(in text: String) -> Int {
        guard !text.isEmpty else {
            return 0
        }
        var mutable = text
        return mutable.withUTF8 { bytes in
            var count = 0
            var inWord = false
            scanSegment(bytes, count: &count, inWord: &inWord)
            return count
        }
    }

    @inline(__always)
    private static func scanSegment(
        _ segment: UnsafeBufferPointer<UInt8>,
        count: inout Int,
        inWord: inout Bool
    ) {
        guard let base = segment.baseAddress else {
            return
        }
        let n = segment.count
        var i = 0
        while i < n {
            let byte = base[i]
            if isWhitespace(byte) {
                inWord = false
            } else if !inWord {
                inWord = true
                count += 1
            }
            i += 1
        }
    }

    @inline(__always)
    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
    }
}

public struct BreadcrumbModel: Sendable, Equatable {
    public let segments: [String]
    public let isDirty: Bool
    public let chromeMode: EditorChromeMode

    public init(
        segments: [String],
        isDirty: Bool,
        chromeMode: EditorChromeMode
    ) {
        self.segments = segments.isEmpty ? ["Untitled"] : segments
        self.isDirty = isDirty
        self.chromeMode = chromeMode
    }

    public var fileName: String {
        segments.last ?? "Untitled"
    }

    public var formattedPath: String {
        segments.joined(separator: " › ")
    }

    public var windowTitle: String {
        isDirty ? "\(fileName) — Edited" : fileName
    }

    public static func make(
        workspaceRootURL: URL?,
        activeFileURL: URL?,
        realPath: String? = nil,
        fallbackTitle: String = "Untitled",
        isDirty: Bool,
        chromeMode: EditorChromeMode
    ) -> BreadcrumbModel {
        let safeFallback = fallbackTitle.isEmpty ? "Untitled" : fallbackTitle

        if let workspaceRootURL, let activeFileURL {
            let rootPath = canonicalPath(for: workspaceRootURL)
            let filePath = canonicalPath(for: activeFileURL)
            let rootName = workspaceRootURL.lastPathComponent.isEmpty
                ? rootPath
                : workspaceRootURL.lastPathComponent

            let prefix = rootPath == "/" ? "/" : rootPath + "/"
            if filePath.hasPrefix(prefix) {
                let relative = String(filePath.dropFirst(prefix.count))
                let parts = relative
                    .split(separator: "/", omittingEmptySubsequences: true)
                    .map(String.init)
                if !parts.isEmpty {
                    return BreadcrumbModel(
                        segments: [rootName] + parts,
                        isDirty: isDirty,
                        chromeMode: chromeMode
                    )
                }
            }

            // A link leads out of the folder, so the title says where to.
            return BreadcrumbModel(
                segments: [(filePath as NSString).abbreviatingWithTildeInPath],
                isDirty: isDirty,
                chromeMode: chromeMode
            )
        }

        if let activeFileURL {
            let fileName = activeFileURL.lastPathComponent.isEmpty
                ? safeFallback
                : activeFileURL.lastPathComponent
            return BreadcrumbModel(
                segments: [realPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? fileName],
                isDirty: isDirty,
                chromeMode: chromeMode
            )
        }

        if let workspaceRootURL {
            let rootName = workspaceRootURL.lastPathComponent
            if !rootName.isEmpty {
                return BreadcrumbModel(
                    segments: [rootName, safeFallback],
                    isDirty: isDirty,
                    chromeMode: chromeMode
                )
            }
        }

        return BreadcrumbModel(
            segments: [safeFallback],
            isDirty: isDirty,
            chromeMode: chromeMode
        )
    }

    internal static func canonicalPath(for url: URL) -> String {
        CanonicalFilePath(url: url).path
    }
}

public struct StatusStripModel: Sendable, Equatable {
    public let encodingDisplay: String
    public let lineEndingDisplay: String
    public let syntaxModeDisplay: String
    public let cursor: CursorCoordinates
    public let wordCount: Int
    public let isDirty: Bool
    public let hasConflict: Bool
    public let workspaceName: String?
    public let gitBranch: String?
    public let fileName: String

    public init(
        encodingDisplay: String,
        lineEndingDisplay: String,
        syntaxModeDisplay: String,
        cursor: CursorCoordinates,
        wordCount: Int,
        isDirty: Bool,
        hasConflict: Bool,
        workspaceName: String?,
        gitBranch: String?,
        fileName: String
    ) {
        self.encodingDisplay = encodingDisplay
        self.lineEndingDisplay = lineEndingDisplay
        self.syntaxModeDisplay = syntaxModeDisplay
        self.cursor = cursor
        self.wordCount = max(0, wordCount)
        self.isDirty = isDirty
        self.hasConflict = hasConflict
        self.workspaceName = workspaceName
        self.gitBranch = gitBranch
        self.fileName = fileName.isEmpty ? "Untitled" : fileName
    }

    public var formattedCursor: String {
        "Ln \(cursor.line), Col \(cursor.column)"
    }

    public var formattedWordCount: String {
        wordCount == 1 ? "1 word" : "\(wordCount) words"
    }

    public var formattedDirtyIndicator: String {
        if hasConflict {
            return "Conflict"
        }
        if isDirty {
            return "Modified"
        }
        return ""
    }

    public var formattedRightSummary: String {
        "\(encodingDisplay) · \(lineEndingDisplay) · \(syntaxModeDisplay) · \(formattedCursor) · \(formattedWordCount)"
    }

    public var formattedLeftSummary: String {
        var parts: [String] = []
        if !formattedDirtyIndicator.isEmpty {
            parts.append(formattedDirtyIndicator)
        }
        if let gitBranch, !gitBranch.isEmpty {
            parts.append(gitBranch)
        }
        if let workspaceName, !workspaceName.isEmpty {
            parts.append(workspaceName)
        } else {
            parts.append(fileName)
        }
        return parts.joined(separator: " · ")
    }

    public static func make(
        metadata: DocumentMetadata,
        fileURL: URL?,
        fallbackFileName: String = "Untitled",
        cursor: CursorCoordinates,
        wordCount: Int,
        isDirty: Bool,
        hasConflict: Bool,
        workspaceName: String?,
        gitBranch: String?
    ) -> StatusStripModel {
        let encodingDisplay: String
        if metadata.encoding == .utf8 && metadata.hasUTF8BOM {
            encodingDisplay = "UTF-8 BOM"
        } else {
            encodingDisplay = metadata.encoding.displayName
        }

        let fileName = fileURL?.lastPathComponent.isEmpty == false
            ? fileURL!.lastPathComponent
            : fallbackFileName

        return StatusStripModel(
            encodingDisplay: encodingDisplay,
            lineEndingDisplay: metadata.lineEndingProfile.displayName,
            syntaxModeDisplay: syntaxModeDisplay(for: fileURL),
            cursor: cursor,
            wordCount: wordCount,
            isDirty: isDirty,
            hasConflict: hasConflict,
            workspaceName: workspaceName,
            gitBranch: gitBranch,
            fileName: fileName
        )
    }

    public static func syntaxModeDisplay(for fileURL: URL?) -> String {
        guard let ext = fileURL?.pathExtension.lowercased(), !ext.isEmpty else {
            return "Markdown"
        }
        switch ext {
        case "md", "markdown", "mdown", "mkd", "mdx":
            return "Markdown"
        case "swift":
            return "Swift"
        case "json":
            return "JSON"
        case "py":
            return "Python"
        case "sh", "bash", "zsh":
            return "Shell"
        case "yaml", "yml":
            return "YAML"
        case "toml":
            return "TOML"
        case "txt":
            return "Plain Text"
        default:
            return "Plain Text"
        }
    }

    public static func readGitBranch(workspaceRootURL: URL?) -> String? {
        guard let workspaceRootURL else {
            return nil
        }

        let rootPath = BreadcrumbModel.canonicalPath(for: workspaceRootURL)
        let dotGitPath = rootPath == "/" ? "/.git" : "\(rootPath)/.git"

        var st = stat()
        guard lstat(dotGitPath, &st) == 0 else {
            return nil
        }

        let mode = st.st_mode & S_IFMT
        let gitDirPath: String
        if mode == S_IFDIR {
            gitDirPath = dotGitPath
        } else if mode == S_IFREG || mode == S_IFLNK {
            var resolvedStat = stat()
            if mode == S_IFLNK,
               stat(dotGitPath, &resolvedStat) == 0,
               (resolvedStat.st_mode & S_IFMT) == S_IFDIR
            {
                gitDirPath = dotGitPath
            } else if let contents = readSmallTextFile(atPath: dotGitPath),
                      let parsedDir = parseGitDirPointer(contents, relativeTo: rootPath)
            {
                gitDirPath = parsedDir
            } else {
                return nil
            }
        } else {
            return nil
        }

        let headPath = gitDirPath == "/" ? "/HEAD" : "\(gitDirPath)/HEAD"
        guard let headContents = readSmallTextFile(atPath: headPath) else {
            return nil
        }
        let trimmed = headContents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        if trimmed.hasPrefix("ref:") {
            let refTarget = trimmed
                .dropFirst("ref:".count)
                .trimmingCharacters(in: .whitespaces)
            let headsPrefix = "refs/heads/"
            if refTarget.hasPrefix(headsPrefix) {
                let branch = String(refTarget.dropFirst(headsPrefix.count))
                return branch.isEmpty ? nil : branch
            }
            return refTarget.isEmpty ? nil : refTarget
        }

        if trimmed.count >= 7, trimmed.allSatisfy({ $0.isHexDigit }) {
            return String(trimmed.prefix(7))
        }

        return nil
    }

    private static func readSmallTextFile(atPath path: String) -> String? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            return nil
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: 4096)
        var bytes: [UInt8] = []
        while bytes.count < 65_536 {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                bytes.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parseGitDirPointer(_ text: String, relativeTo rootPath: String) -> String? {
        guard let firstLine = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first else {
            return nil
        }
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("gitdir:") else {
            return nil
        }
        let rawTarget = trimmed
            .dropFirst("gitdir:".count)
            .trimmingCharacters(in: .whitespaces)
        guard !rawTarget.isEmpty else {
            return nil
        }
        if rawTarget.hasPrefix("/") {
            return URL(fileURLWithPath: rawTarget).standardizedFileURL.path(percentEncoded: false)
        }
        let joined = rootPath == "/" ? "/\(rawTarget)" : "\(rootPath)/\(rawTarget)"
        return URL(fileURLWithPath: joined).standardizedFileURL.path(percentEncoded: false)
    }
}

public struct OutlinePopoverModel: Sendable, Equatable {
    public let symbols: [DocumentSymbol]
    public let activeSymbolIndex: Int?
    public let lineCount: Int
    public let lineEndingDisplay: String

    public init(
        symbols: [DocumentSymbol],
        activeSymbolIndex: Int?,
        lineCount: Int,
        lineEndingDisplay: String
    ) {
        self.symbols = symbols
        if let activeSymbolIndex, symbols.indices.contains(activeSymbolIndex) {
            self.activeSymbolIndex = activeSymbolIndex
        } else {
            self.activeSymbolIndex = nil
        }
        self.lineCount = max(1, lineCount)
        self.lineEndingDisplay = lineEndingDisplay
    }

    public var footerText: String {
        let headingLabel = symbols.count == 1 ? "1 heading" : "\(symbols.count) headings"
        let lineLabel = lineCount == 1 ? "1 line" : "\(lineCount) lines"
        return "\(headingLabel) · \(lineLabel) · \(lineEndingDisplay)"
    }

    public static func activeIndex(
        forLine zeroBasedLine: Int,
        in symbols: [DocumentSymbol]
    ) -> Int? {
        guard !symbols.isEmpty else {
            return nil
        }
        var low = 0
        var high = symbols.count - 1
        var match: Int?
        while low <= high {
            let mid = low + (high - low) / 2
            if symbols[mid].line.rawValue <= zeroBasedLine {
                match = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return match
    }
}
