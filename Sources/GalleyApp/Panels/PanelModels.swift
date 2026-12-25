import AppKit
import Foundation
import GalleyCore

public enum ActivePanelKind: Sendable, Equatable {
    case quickSwitcher
    case commandPalette
}

@MainActor
public struct FocusRestoreSnapshot {
    public weak var window: NSWindow?
    public weak var firstResponder: NSResponder?
    public let focusContext: FocusContext

    public init(
        window: NSWindow?,
        firstResponder: NSResponder?,
        focusContext: FocusContext
    ) {
        self.window = window
        self.firstResponder = firstResponder
        self.focusContext = focusContext
    }
}

@MainActor
public enum PanelSessionState {
    case closed
    case open(kind: ActivePanelKind, priorFocus: FocusRestoreSnapshot)

    public var isOpen: Bool {
        if case .open = self {
            return true
        }
        return false
    }

    public var activeKind: ActivePanelKind? {
        if case .open(let kind, _) = self {
            return kind
        }
        return nil
    }

    public var priorFocus: FocusRestoreSnapshot? {
        if case .open(_, let priorFocus) = self {
            return priorFocus
        }
        return nil
    }
}

public struct FrecencyVisitMetadata: Sendable, Equatable {
    public var visitCount: Int
    public var lastVisitedAt: TimeInterval

    public init(visitCount: Int, lastVisitedAt: TimeInterval) {
        self.visitCount = max(0, visitCount)
        self.lastVisitedAt = lastVisitedAt
    }
}

public struct QuickSwitcherRowModel: Sendable, Equatable {
    public static let repositoryRootDisplay = "(repository root)"

    public let pathIndex: Int
    public let relativePath: String
    public let fileName: String
    public let directoryDisplay: String
    public let score: Double
    public let fuzzyScore: Int32
    public let frecencyScore: Double
    public let highlightByteOffsets: [UTF8ByteOffset]
    public let basenameByteOffset: Int
    public let visitCount: Int
    public let lastVisitedAt: TimeInterval?
    public let rankPosition: Int

    public init(
        pathIndex: Int,
        relativePath: String,
        fileName: String,
        directoryDisplay: String,
        score: Double,
        fuzzyScore: Int32,
        frecencyScore: Double,
        highlightByteOffsets: [UTF8ByteOffset],
        basenameByteOffset: Int,
        visitCount: Int,
        lastVisitedAt: TimeInterval?,
        rankPosition: Int
    ) {
        self.pathIndex = pathIndex
        self.relativePath = relativePath
        self.fileName = fileName
        self.directoryDisplay = directoryDisplay
        self.score = score
        self.fuzzyScore = fuzzyScore
        self.frecencyScore = frecencyScore
        self.highlightByteOffsets = highlightByteOffsets
        self.basenameByteOffset = max(0, basenameByteOffset)
        self.visitCount = max(0, visitCount)
        self.lastVisitedAt = lastVisitedAt
        self.rankPosition = max(1, rankPosition)
    }

    public var isFrecencyPromoted: Bool {
        frecencyScore > 0.0
    }

    public var isMarkdownFile: Bool {
        let lower = fileName.lowercased()
        return lower.hasSuffix(".md")
            || lower.hasSuffix(".markdown")
            || lower.hasSuffix(".mdown")
            || lower.hasSuffix(".mkd")
            || lower.hasSuffix(".mdx")
    }

    public var hasDirectoryPath: Bool {
        basenameByteOffset > 0
    }

    public func fileNameUTF16HighlightRanges() -> [NSRange] {
        utf16HighlightRanges(inText: fileName, baseUTF8Offset: basenameByteOffset)
    }

    public func directoryUTF16HighlightRanges() -> [NSRange] {
        guard hasDirectoryPath else {
            return []
        }
        return utf16HighlightRanges(inText: directoryDisplay, baseUTF8Offset: 0)
    }

    public func utf16HighlightRanges(inText text: String, baseUTF8Offset: Int) -> [NSRange] {
        guard !highlightByteOffsets.isEmpty, !text.isEmpty, baseUTF8Offset >= 0 else {
            return []
        }

        let textUTF8Count = text.utf8.count
        let sliceEnd = baseUTF8Offset + textUTF8Count

        var startIndex = 0
        while startIndex < highlightByteOffsets.count
            && highlightByteOffsets[startIndex].rawValue < baseUTF8Offset
        {
            startIndex += 1
        }
        if startIndex >= highlightByteOffsets.count {
            return []
        }

        var endIndex = startIndex
        while endIndex < highlightByteOffsets.count
            && highlightByteOffsets[endIndex].rawValue < sliceEnd
        {
            endIndex += 1
        }
        if endIndex <= startIndex {
            return []
        }

        let textUTF16Count = text.utf16.count
        if textUTF8Count == textUTF16Count {
            var ranges: [NSRange] = []
            ranges.reserveCapacity(endIndex - startIndex)
            var runStart = highlightByteOffsets[startIndex].rawValue - baseUTF8Offset
            var runLength = 1
            var idx = startIndex + 1
            while idx < endIndex {
                let rel = highlightByteOffsets[idx].rawValue - baseUTF8Offset
                if rel == runStart + runLength {
                    runLength += 1
                } else if rel > runStart + runLength {
                    ranges.append(NSRange(location: runStart, length: runLength))
                    runStart = rel
                    runLength = 1
                }
                idx += 1
            }
            ranges.append(NSRange(location: runStart, length: runLength))
            return ranges
        }

        var ranges: [NSRange] = []
        ranges.reserveCapacity(endIndex - startIndex)
        var cursor = startIndex
        var utf8Pos = 0
        var utf16Pos = 0

        for scalar in text.unicodeScalars {
            let scalarUTF8Len = scalar.utf8.count
            let scalarUTF16Len = scalar.utf16.count
            let scalarUTF8End = utf8Pos + scalarUTF8Len

            while cursor < endIndex {
                let rel = highlightByteOffsets[cursor].rawValue - baseUTF8Offset
                if rel < utf8Pos {
                    cursor += 1
                } else {
                    break
                }
            }

            if cursor < endIndex {
                let rel = highlightByteOffsets[cursor].rawValue - baseUTF8Offset
                if rel >= utf8Pos && rel < scalarUTF8End {
                    if let last = ranges.last, last.location + last.length == utf16Pos {
                        ranges[ranges.count - 1] = NSRange(
                            location: last.location,
                            length: last.length + scalarUTF16Len
                        )
                    } else {
                        ranges.append(NSRange(location: utf16Pos, length: scalarUTF16Len))
                    }
                    while cursor < endIndex
                        && (highlightByteOffsets[cursor].rawValue - baseUTF8Offset) < scalarUTF8End
                    {
                        cursor += 1
                    }
                }
            } else {
                break
            }

            utf8Pos = scalarUTF8End
            utf16Pos += scalarUTF16Len
        }

        return ranges
    }

    public static func formatRelativeTime(since timestamp: TimeInterval, now: TimeInterval) -> String {
        let elapsed = max(0.0, now - timestamp)
        if elapsed < 60.0 {
            return "just now"
        }
        if elapsed < 3_600.0 {
            return "\(Int(elapsed / 60.0))m ago"
        }
        if elapsed < 86_400.0 {
            return "\(Int(elapsed / 3_600.0))h ago"
        }
        return "\(Int(elapsed / 86_400.0))d ago"
    }

    public func recencyLabelText(now: TimeInterval) -> String? {
        guard visitCount > 0 else {
            return nil
        }
        if visitCount == 1 {
            if let lastVisitedAt {
                return Self.formatRelativeTime(since: lastVisitedAt, now: now)
            }
            return "1×"
        }
        if let lastVisitedAt {
            return "\(visitCount)× · \(Self.formatRelativeTime(since: lastVisitedAt, now: now))"
        }
        return "\(visitCount)×"
    }
}

public struct QuickSwitcherQuerySnapshot: Sendable, Equatable {
    public let query: String
    public let rows: [QuickSwitcherRowModel]
    public let totalIndexedPaths: Int
    public let elapsedMilliseconds: Double
    public let usedParallelExecution: Bool
    public let stage1SurvivorCount: Int

    public init(
        query: String,
        rows: [QuickSwitcherRowModel],
        totalIndexedPaths: Int,
        elapsedMilliseconds: Double,
        usedParallelExecution: Bool,
        stage1SurvivorCount: Int
    ) {
        self.query = query
        self.rows = rows
        self.totalIndexedPaths = max(0, totalIndexedPaths)
        self.elapsedMilliseconds = max(0.0, elapsedMilliseconds)
        self.usedParallelExecution = usedParallelExecution
        self.stage1SurvivorCount = max(0, stage1SurvivorCount)
    }

    public static let empty = QuickSwitcherQuerySnapshot(
        query: "",
        rows: [],
        totalIndexedPaths: 0,
        elapsedMilliseconds: 0,
        usedParallelExecution: false,
        stage1SurvivorCount: 0
    )

    public var formattedPathCount: String {
        if totalIndexedPaths >= 1_000 {
            if totalIndexedPaths % 1_000 == 0 {
                return "\(totalIndexedPaths / 1_000)k"
            }
            return String(format: "%.1fk", Double(totalIndexedPaths) / 1_000.0)
        }
        return "\(totalIndexedPaths)"
    }

    public var telemetryText: String {
        String(format: "%.2f ms · %@", elapsedMilliseconds, formattedPathCount)
    }

    public var matchSummaryText: String {
        if query.isEmpty || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ""
        }
        let count = rows.isEmpty ? 0 : max(stage1SurvivorCount, rows.count)
        if count == 1 {
            return "1 match"
        }
        return "\(Self.formatGroupedInteger(count)) matches"
    }

    private static func formatGroupedInteger(_ value: Int) -> String {
        if value < 1_000 {
            return String(value)
        }
        let digits = Array(String(value).utf8)
        let digitCount = digits.count
        var result: [UInt8] = []
        result.reserveCapacity(digitCount + (digitCount - 1) / 3)
        for (index, byte) in digits.enumerated() {
            if index > 0 && (digitCount - index) % 3 == 0 {
                result.append(0x2C)
            }
            result.append(byte)
        }
        return String(decoding: result, as: UTF8.self)
    }
}

public struct CommandPaletteRowModel: Sendable, Equatable {
    public let descriptor: CommandDescriptor
    /// The same as in the menu.
    public let title: String
    public let isEnabled: Bool
    public let disabledReason: String?
    public let subtitle: String
    public let showChangedBadge: Bool
    public let titleHighlightUTF16Ranges: [NSRange]

    public init(
        descriptor: CommandDescriptor,
        title: String? = nil,
        isEnabled: Bool,
        disabledReason: String?,
        subtitle: String,
        showChangedBadge: Bool,
        titleHighlightUTF16Ranges: [NSRange] = []
    ) {
        self.descriptor = descriptor
        self.title = title ?? descriptor.title
        self.isEnabled = isEnabled
        self.disabledReason = isEnabled ? nil : disabledReason
        self.subtitle = subtitle
        self.showChangedBadge = isEnabled && showChangedBadge
        self.titleHighlightUTF16Ranges = titleHighlightUTF16Ranges
    }

    public var categoryDisplayName: String {
        switch descriptor.category {
        case .file:
            return "File"
        case .navigation:
            return "Workspace"
        case .clipboard, .editing:
            return "Editor"
        case .view:
            return "Workspace"
        case .workspace:
            return "Workspace"
        case .conflict:
            return "Buffer"
        }
    }

    public var formattedSubtitleLine: String {
        "\(categoryDisplayName) · \(subtitle)"
    }

    public func withTitleHighlights(_ ranges: [NSRange]) -> CommandPaletteRowModel {
        CommandPaletteRowModel(
            descriptor: descriptor,
            title: title,
            isEnabled: isEnabled,
            disabledReason: disabledReason,
            subtitle: subtitle,
            showChangedBadge: showChangedBadge,
            titleHighlightUTF16Ranges: ranges
        )
    }
}

public struct CommandPaletteValidationSnapshot: Sendable, Equatable {
    public let focusContext: FocusContext
    public let items: [CommandPaletteRowModel]
    public let enabledCount: Int
    public let totalCount: Int

    public init(
        focusContext: FocusContext,
        items: [CommandPaletteRowModel]
    ) {
        self.focusContext = focusContext
        self.items = items
        self.enabledCount = items.reduce(into: 0) { count, item in
            if item.isEnabled {
                count += 1
            }
        }
        self.totalCount = items.count
    }

    public func isEnabled(_ commandId: CommandId) -> Bool {
        items.first(where: { $0.descriptor.id == commandId })?.isEnabled ?? false
    }

    public func row(for commandId: CommandId) -> CommandPaletteRowModel? {
        items.first(where: { $0.descriptor.id == commandId })
    }
}

public enum PanelPalette {
    public static let sheetTintOverlay = ChromePalette.adaptiveColor(
        light: 0xFAFBFD,
        lightAlpha: 0.94,
        dark: 0x1A1E27,
        darkAlpha: 0.90
    )
    public static let sheetBorder = ChromePalette.adaptiveColor(light: 0xC8D0DC, dark: 0x323846)
    public static let divider = ChromePalette.adaptiveColor(light: 0xDDE2E9, dark: 0x2A303C)

    public static let selectedCardFill = ChromePalette.adaptiveColor(light: 0xE1EEFE, dark: 0x243652)
    public static let selectedCardBorder = ChromePalette.adaptiveColor(light: 0x9FC3F2, dark: 0x3C5D8C)

    public static let frecencySelectedCardFill = ChromePalette.adaptiveColor(light: 0xFDF2DB, dark: 0x2F261A)
    public static let frecencySelectedCardBorder = ChromePalette.adaptiveColor(light: 0xE2B969, dark: 0x7B5B29)

    public static let disabledCardFill = ChromePalette.adaptiveColor(
        light: 0xEFF2F6,
        lightAlpha: 0.72,
        dark: 0x1E232E,
        darkAlpha: 0.55
    )
    public static let disabledCardBorder = ChromePalette.adaptiveColor(
        light: 0xDCE1E8,
        lightAlpha: 0.85,
        dark: 0x272D3B,
        darkAlpha: 0.72
    )

    public static let focusBadgeFill = ChromePalette.adaptiveColor(light: 0xE2F5EA, dark: 0x183024)
    public static let focusBadgeBorder = ChromePalette.adaptiveColor(light: 0x9BD4B4, dark: 0x2E6146)
    public static let focusBadgeText = ChromePalette.adaptiveColor(light: 0x146C3B, dark: 0x57D188)

    public static let amberPillFill = ChromePalette.adaptiveColor(light: 0xFEF3C7, dark: 0x3A2D18)
    public static let amberPillBorder = ChromePalette.adaptiveColor(light: 0xE0B14A, dark: 0x7B5B29)
    public static let amberPillText = ChromePalette.adaptiveColor(light: 0x92400E, dark: 0xF5C054)

    public static let bluePillFill = ChromePalette.adaptiveColor(light: 0xE3EFFD, dark: 0x1D2B42)
    public static let bluePillBorder = ChromePalette.adaptiveColor(light: 0xA9C8F0, dark: 0x304A70)
    public static let bluePillText = ChromePalette.adaptiveColor(light: 0x0958B8, dark: 0x6CB6FF)

    public static let neutralPillFill = ChromePalette.adaptiveColor(light: 0xECEFF4, dark: 0x252B37)
    public static let neutralPillBorder = ChromePalette.adaptiveColor(light: 0xCFD6E0, dark: 0x343B4B)
    public static let neutralPillText = ChromePalette.adaptiveColor(light: 0x4B5563, dark: 0x8B949E)

    public static let disabledPillFill = ChromePalette.adaptiveColor(light: 0xE9EDF2, dark: 0x222732)
    public static let disabledPillBorder = ChromePalette.adaptiveColor(light: 0xD0D7E0, dark: 0x2E3543)
    public static let disabledPillText = ChromePalette.adaptiveColor(light: 0x5D6775, dark: 0x6E7785)

    public static let primaryText = ChromePalette.primaryText
    public static let secondaryText = ChromePalette.secondaryText
    public static let mutedText = ChromePalette.mutedText
    public static let placeholderText = ChromePalette.adaptiveColor(light: 0x848E9B, dark: 0x6C7686)
    public static let disabledText = ChromePalette.adaptiveColor(light: 0x7A8491, dark: 0x68717F)
    public static let disabledSubtitleText = ChromePalette.adaptiveColor(light: 0x8A94A2, dark: 0x525A67)

    public static let keycapFill = ChromePalette.keycapFill
    public static let keycapBorder = ChromePalette.keycapBorder
    public static let keycapText = ChromePalette.secondaryText
    public static let disabledKeycapFill = ChromePalette.adaptiveColor(light: 0xF1F3F6, dark: 0x1E232D)
    public static let disabledKeycapBorder = ChromePalette.adaptiveColor(light: 0xD8DEE6, dark: 0x2B313F)
    public static let disabledKeycapText = ChromePalette.adaptiveColor(light: 0x8A94A2, dark: 0x545D6B)

    public static let highlightBlue = ChromePalette.accentBlue
    public static let highlightAmber = ChromePalette.dirtyAmber
}
