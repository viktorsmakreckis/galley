public enum ConcealedDelimiterKind: Sendable, Equatable, Hashable {
    case emphasis
    case strongEmphasis
    case strikethrough
    case codeSpan
    case linkOpening
    case linkClosing
    case imageOpening
    case imageClosing
    case listMarker
    case taskListMarker
    case thematicBreak
    case autolinkOpening
    case autolinkClosing
    case backslashEscape

    public var isBlockLevel: Bool {
        switch self {
        case .listMarker, .taskListMarker, .thematicBreak:
            return true
        case .emphasis, .strongEmphasis, .strikethrough, .codeSpan,
             .linkOpening, .linkClosing, .imageOpening, .imageClosing,
             .autolinkOpening, .autolinkClosing, .backslashEscape:
            return false
        }
    }
}

public struct ConcealedSpan: Sendable, Equatable, Hashable {
    public let range: UTF16Range
    public let kind: ConcealedDelimiterKind
    public let ownerNodeRange: UTF16Range

    public init(
        range: UTF16Range,
        kind: ConcealedDelimiterKind,
        ownerNodeRange: UTF16Range
    ) {
        self.range = range
        self.kind = kind
        self.ownerNodeRange = ownerNodeRange
    }
}

public enum HangingMarginMarkerKind: Sendable, Equatable, Hashable {
    case heading(level: Int)
    case blockquote(depth: Int)
    case fencedCodeOpening(infoString: String?)
    case fencedCodeClosing
}

public struct HangingMarginMarker: Sendable, Equatable, Hashable {
    public let line: DocumentLineIndex
    public let kind: HangingMarginMarkerKind
    public let markerRange: UTF16Range
    public let prefixRange: UTF16Range
    public let displayText: String

    public init(
        line: DocumentLineIndex,
        kind: HangingMarginMarkerKind,
        markerRange: UTF16Range,
        prefixRange: UTF16Range,
        displayText: String
    ) {
        self.line = line
        self.kind = kind
        self.markerRange = markerRange
        self.prefixRange = prefixRange
        self.displayText = displayText
    }
}

public enum FencedCodeChromeStyle: Sendable, Equatable, Hashable {
    case styledBlockChrome
    case hangingDelimiters

    public init(chromeMode: EditorChromeMode) {
        switch chromeMode {
        case .technicalIDE:
            self = .styledBlockChrome
        case .monospaceWriter:
            self = .hangingDelimiters
        }
    }
}

public struct FencedCodeBlockDescriptor: Sendable, Equatable, Hashable {
    public let chromeStyle: FencedCodeChromeStyle
    public let fullRange: UTF16Range
    public let openingDelimiterRange: UTF16Range
    public let infoStringRange: UTF16Range?
    public let language: String?
    public let contentRange: UTF16Range?
    public let closingDelimiterRange: UTF16Range?

    public init(
        chromeStyle: FencedCodeChromeStyle,
        fullRange: UTF16Range,
        openingDelimiterRange: UTF16Range,
        infoStringRange: UTF16Range?,
        language: String?,
        contentRange: UTF16Range?,
        closingDelimiterRange: UTF16Range?
    ) {
        self.chromeStyle = chromeStyle
        self.fullRange = fullRange
        self.openingDelimiterRange = openingDelimiterRange
        self.infoStringRange = infoStringRange
        self.language = language
        self.contentRange = contentRange
        self.closingDelimiterRange = closingDelimiterRange
    }
}

public enum SemanticSpanKind: Sendable, Equatable, Hashable {
    case heading(level: Int)
    case headingUnderline(level: Int)
    case blockquote
    case emphasis
    case strongEmphasis
    case strikethrough
    case codeSpan
    case link
    case image
    case fencedCodeBlock(chromeStyle: FencedCodeChromeStyle, language: String?)
    case fencedCodeDelimiter(chromeStyle: FencedCodeChromeStyle)
    case fencedCodeContent
    case orderedListMarker
    case completedTaskItem
    case pipeTableHeader
    case pipeTableDelimiterRow
    case pipeTablePipe
    case frontmatterFence
    case frontmatterKey
}

public enum UnorderedListBullet: String, Sendable, Equatable, Hashable {
    case minus = "-"
    case plus = "+"
    case star = "*"
}

public enum OrderedListDelimiter: String, Sendable, Equatable, Hashable {
    case dot = "."
    case parenthesis = ")"
}

public enum ListMarkerKind: Sendable, Equatable, Hashable {
    case unordered(UnorderedListBullet)
    case ordered(number: Int, delimiter: OrderedListDelimiter)

    public var isUnordered: Bool {
        switch self {
        case .unordered:
            return true
        case .ordered:
            return false
        }
    }
}

public struct ListItemDescriptor: Sendable, Equatable, Hashable {
    public let line: DocumentLineIndex
    public let depth: Int
    public let markerKind: ListMarkerKind
    public let fullRange: UTF16Range
    public let markerRange: UTF16Range
    public let prefixRange: UTF16Range
    public let contentRange: UTF16Range
    public let isMarkerRevealed: Bool
    public let hasTaskCheckbox: Bool

    public init(
        line: DocumentLineIndex,
        depth: Int,
        markerKind: ListMarkerKind,
        fullRange: UTF16Range,
        markerRange: UTF16Range,
        prefixRange: UTF16Range,
        contentRange: UTF16Range,
        isMarkerRevealed: Bool,
        hasTaskCheckbox: Bool
    ) {
        self.line = line
        self.depth = depth
        self.markerKind = markerKind
        self.fullRange = fullRange
        self.markerRange = markerRange
        self.prefixRange = prefixRange
        self.contentRange = contentRange
        self.isMarkerRevealed = isMarkerRevealed
        self.hasTaskCheckbox = hasTaskCheckbox
    }
}

public struct TaskCheckboxDescriptor: Sendable, Equatable, Hashable {
    public let line: DocumentLineIndex
    public let depth: Int
    public let isChecked: Bool
    public let bracketRange: UTF16Range
    public let markerPrefixRange: UTF16Range
    public let itemTextRange: UTF16Range?
    public let isRevealed: Bool
    public let isOrderedList: Bool
    public let orderedPrefixColumnCount: Int

    public init(
        line: DocumentLineIndex,
        depth: Int,
        isChecked: Bool,
        bracketRange: UTF16Range,
        markerPrefixRange: UTF16Range,
        itemTextRange: UTF16Range?,
        isRevealed: Bool,
        isOrderedList: Bool,
        orderedPrefixColumnCount: Int
    ) {
        self.line = line
        self.depth = depth
        self.isChecked = isChecked
        self.bracketRange = bracketRange
        self.markerPrefixRange = markerPrefixRange
        self.itemTextRange = itemTextRange
        self.isRevealed = isRevealed
        self.isOrderedList = isOrderedList
        self.orderedPrefixColumnCount = orderedPrefixColumnCount
    }
}

public struct ThematicBreakDescriptor: Sendable, Equatable, Hashable {
    public let line: DocumentLineIndex
    public let range: UTF16Range
    public let isRevealed: Bool

    public init(
        line: DocumentLineIndex,
        range: UTF16Range,
        isRevealed: Bool
    ) {
        self.line = line
        self.range = range
        self.isRevealed = isRevealed
    }
}

public enum PipeTableColumnAlignment: Sendable, Equatable, Hashable {
    case none
    case left
    case center
    case right
}

public enum PipeTableRowKind: Sendable, Equatable, Hashable {
    case header
    case delimiter
    case body
}

public struct PipeTableCellDescriptor: Sendable, Equatable, Hashable {
    public let rawRange: UTF16Range
    public let contentRange: UTF16Range

    public init(rawRange: UTF16Range, contentRange: UTF16Range) {
        self.rawRange = rawRange
        self.contentRange = contentRange
    }
}

public struct PipeTableRowDescriptor: Sendable, Equatable, Hashable {
    public let line: DocumentLineIndex
    public let kind: PipeTableRowKind
    public let range: UTF16Range
    public let cells: [PipeTableCellDescriptor]
    public let isActive: Bool

    public init(
        line: DocumentLineIndex,
        kind: PipeTableRowKind,
        range: UTF16Range,
        cells: [PipeTableCellDescriptor],
        isActive: Bool
    ) {
        self.line = line
        self.kind = kind
        self.range = range
        self.cells = cells
        self.isActive = isActive
    }
}

public struct PipeTableDescriptor: Sendable, Equatable, Hashable {
    public let fullRange: UTF16Range
    public let headerRowRange: UTF16Range
    public let delimiterRowRange: UTF16Range?
    public let pipeDelimiterRanges: [UTF16Range]
    public let columnAlignments: [PipeTableColumnAlignment]
    public let rows: [PipeTableRowDescriptor]

    public var columnCount: Int {
        max(rows.first(where: { $0.kind == .header })?.cells.count ?? 0, columnAlignments.count)
    }

    public init(
        fullRange: UTF16Range,
        headerRowRange: UTF16Range,
        delimiterRowRange: UTF16Range?,
        pipeDelimiterRanges: [UTF16Range],
        columnAlignments: [PipeTableColumnAlignment] = [],
        rows: [PipeTableRowDescriptor] = []
    ) {
        self.fullRange = fullRange
        self.headerRowRange = headerRowRange
        self.delimiterRowRange = delimiterRowRange
        self.pipeDelimiterRanges = pipeDelimiterRanges
        self.columnAlignments = columnAlignments
        self.rows = rows
    }
}

public enum FrontmatterKind: Sendable, Equatable, Hashable {
    case yaml
    case toml
}

public struct FrontmatterDescriptor: Sendable, Equatable, Hashable {
    public let kind: FrontmatterKind
    public let fullRange: UTF16Range
    public let openingFenceRange: UTF16Range
    public let closingFenceRange: UTF16Range?
    public let keyRanges: [UTF16Range]

    public init(
        kind: FrontmatterKind,
        fullRange: UTF16Range,
        openingFenceRange: UTF16Range,
        closingFenceRange: UTF16Range?,
        keyRanges: [UTF16Range]
    ) {
        self.kind = kind
        self.fullRange = fullRange
        self.openingFenceRange = openingFenceRange
        self.closingFenceRange = closingFenceRange
        self.keyRanges = keyRanges
    }
}

public struct SemanticSpan: Sendable, Equatable, Hashable {
    public let range: UTF16Range
    public let kind: SemanticSpanKind

    public init(range: UTF16Range, kind: SemanticSpanKind) {
        self.range = range
        self.kind = kind
    }
}

public enum AtomicSkipRole: Sendable, Equatable, Hashable {
    case openingDelimiter
    case closingDelimiter
    case delimiterRun
}

public struct AtomicSkipRange: Sendable, Equatable, Hashable {
    public let range: UTF16Range
    public let ownerNodeRange: UTF16Range
    public let role: AtomicSkipRole

    public init(
        range: UTF16Range,
        ownerNodeRange: UTF16Range,
        role: AtomicSkipRole
    ) {
        self.range = range
        self.ownerNodeRange = ownerNodeRange
        self.role = role
    }
}

public enum CursorStepDirection: Sendable, Equatable, Hashable {
    case forward
    case backward
}
