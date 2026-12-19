public enum ConcealedDelimiterKind: Sendable, Equatable, Hashable {
    case emphasis
    case strongEmphasis
    case strikethrough
    case codeSpan
    case linkOpening
    case linkClosing
    case imageOpening
    case imageClosing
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
