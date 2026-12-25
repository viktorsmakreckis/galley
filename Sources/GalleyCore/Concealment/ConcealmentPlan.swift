import CTreeSitter
import CTreeSitterMarkdown
import CTreeSitterMarkdownInline

/// The table row that shows its Markdown. Selected text does not open a row.
public enum OpenTableRow: Sendable, Equatable {
    case atCaret
    case at(UTF16CodeUnitOffset)
    case none
}

extension PipeTableDescriptor {
    /// These rows decide how wide the columns are, so every plan lists them, also when they are off screen. The names of
    /// the columns and the line below them count.
    public static let measuredRowCount = 128
}

/// Immutable viewport concealment snapshot produced from `DualGrammarEngine` block and inline trees.
public struct ConcealmentPlan: Sendable, Equatable {
    public let viewportUTF8Range: UTF8ByteRange
    public let viewportUTF16Range: UTF16Range
    public let selection: UTF16Range?
    public let chromeMode: EditorChromeMode
    public let concealedSpans: [ConcealedSpan]
    public let revealedDelimiterSpans: [ConcealedSpan]
    public let semanticSpans: [SemanticSpan]
    public let hangingMarkers: [HangingMarginMarker]
    public let fencedCodeBlocks: [FencedCodeBlockDescriptor]
    public let listItems: [ListItemDescriptor]
    public let taskCheckboxes: [TaskCheckboxDescriptor]
    public let thematicBreaks: [ThematicBreakDescriptor]
    public let pipeTables: [PipeTableDescriptor]
    public let frontmatter: FrontmatterDescriptor?
    public let atomicSkipRanges: [AtomicSkipRange]
    public let strippedProse: StrippedProseProjection

    public init(
        viewportUTF8Range: UTF8ByteRange,
        viewportUTF16Range: UTF16Range,
        selection: UTF16Range?,
        chromeMode: EditorChromeMode,
        concealedSpans: [ConcealedSpan],
        revealedDelimiterSpans: [ConcealedSpan],
        semanticSpans: [SemanticSpan],
        hangingMarkers: [HangingMarginMarker],
        fencedCodeBlocks: [FencedCodeBlockDescriptor],
        atomicSkipRanges: [AtomicSkipRange],
        strippedProse: StrippedProseProjection,
        listItems: [ListItemDescriptor] = [],
        taskCheckboxes: [TaskCheckboxDescriptor] = [],
        thematicBreaks: [ThematicBreakDescriptor] = [],
        pipeTables: [PipeTableDescriptor] = [],
        frontmatter: FrontmatterDescriptor? = nil
    ) {
        self.viewportUTF8Range = viewportUTF8Range
        self.viewportUTF16Range = viewportUTF16Range
        self.selection = selection
        self.chromeMode = chromeMode
        self.concealedSpans = concealedSpans
        self.revealedDelimiterSpans = revealedDelimiterSpans
        self.semanticSpans = semanticSpans
        self.hangingMarkers = hangingMarkers
        self.fencedCodeBlocks = fencedCodeBlocks
        self.listItems = listItems
        self.taskCheckboxes = taskCheckboxes
        self.thematicBreaks = thematicBreaks
        self.pipeTables = pipeTables
        self.frontmatter = frontmatter
        self.atomicSkipRanges = atomicSkipRanges
        self.strippedProse = strippedProse
    }

    /// Without `references`, the plan collects the definitions itself when the text on screen needs them. That reads
    /// the whole document.
    public static func build(
        engine: DualGrammarEngine,
        references: LinkReferenceDefinitionIndex? = nil,
        viewport: UTF8ByteRange? = nil,
        selection: UTF16Range? = nil,
        openTableRow: OpenTableRow = .atCaret,
        chromeMode: EditorChromeMode
    ) -> ConcealmentPlan {
        let mapper = ViewportUTF16Mapper(engine: engine, requestedViewport: viewport)
        if mapper.viewportBytes.isEmpty {
            let emptyProse = StrippedProseProjection(
                sourceRange: mapper.viewportUTF16Range,
                proseText: "",
                proseUTF16Length: 0,
                hiddenRanges: [],
                segments: []
            )
            return ConcealmentPlan(
                viewportUTF8Range: mapper.viewportUTF8Range,
                viewportUTF16Range: mapper.viewportUTF16Range,
                selection: selection,
                chromeMode: chromeMode,
                concealedSpans: [],
                revealedDelimiterSpans: [],
                semanticSpans: [],
                hangingMarkers: [],
                fencedCodeBlocks: [],
                atomicSkipRanges: [],
                strippedProse: emptyProse
            )
        }

        var builder = PlanBuilder(
            engine: engine,
            references: references,
            mapper: mapper,
            selection: selection,
            openTableRow: openTableRow,
            chromeMode: chromeMode
        )
        return builder.build()
    }

    public static func build(
        engine: DualGrammarEngine,
        references: LinkReferenceDefinitionIndex? = nil,
        lineRange: ClosedRange<DocumentLineIndex>,
        selection: UTF16Range? = nil,
        openTableRow: OpenTableRow = .atCaret,
        chromeMode: EditorChromeMode
    ) -> ConcealmentPlan {
        let viewport = Self.resolveViewportRange(engine: engine, lineRange: lineRange)
        return build(
            engine: engine,
            references: references,
            viewport: viewport,
            selection: selection,
            openTableRow: openTableRow,
            chromeMode: chromeMode
        )
    }

    /// Returns the atomic skip range that strictly contains `offset`, if any.
    public func atomicSkipRange(containing offset: UTF16CodeUnitOffset) -> AtomicSkipRange? {
        var low = 0
        var high = atomicSkipRanges.count
        while low < high {
            let mid = low + (high - low) / 2
            let candidate = atomicSkipRanges[mid]
            if candidate.range.upperBound <= offset {
                low = mid + 1
            } else if candidate.range.lowerBound >= offset {
                high = mid
            } else {
                return candidate
            }
        }
        return nil
    }

    /// Returns the atomic skip range whose boundary touches `offset` in `direction`, if any.
    public func atomicSkipRange(
        touching offset: UTF16CodeUnitOffset,
        direction: CursorStepDirection
    ) -> AtomicSkipRange? {
        var low = 0
        var high = atomicSkipRanges.count
        switch direction {
        case .forward:
            while low < high {
                let mid = low + (high - low) / 2
                let candidate = atomicSkipRanges[mid]
                if candidate.range.lowerBound < offset {
                    low = mid + 1
                } else if candidate.range.lowerBound > offset {
                    high = mid
                } else {
                    return candidate
                }
            }
        case .backward:
            while low < high {
                let mid = low + (high - low) / 2
                let candidate = atomicSkipRanges[mid]
                if candidate.range.upperBound < offset {
                    low = mid + 1
                } else if candidate.range.upperBound > offset {
                    high = mid
                } else {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Resolves a proposed cursor movement symmetrically across concealed atomic skip ranges.
    public func resolveAtomicStep(
        proposed: UTF16CodeUnitOffset,
        direction: CursorStepDirection
    ) -> UTF16CodeUnitOffset {
        guard let interior = atomicSkipRange(containing: proposed) else {
            return proposed
        }
        switch direction {
        case .forward:
            return interior.range.upperBound
        case .backward:
            return interior.range.lowerBound
        }
    }

    internal struct PhaseTimings: Sendable, Equatable {
        let viewportMapMilliseconds: Double
        let syntaxWalkMilliseconds: Double
        let finalizeAndProseMilliseconds: Double
    }

    internal static func buildMeasured(
        engine: DualGrammarEngine,
        references: LinkReferenceDefinitionIndex? = nil,
        lineRange: ClosedRange<DocumentLineIndex>,
        selection: UTF16Range? = nil,
        chromeMode: EditorChromeMode
    ) -> (plan: ConcealmentPlan, timings: PhaseTimings) {
        let t0 = ContinuousClock.now
        let viewport = Self.resolveViewportRange(engine: engine, lineRange: lineRange)
        let mapper = ViewportUTF16Mapper(engine: engine, requestedViewport: viewport)
        let t1 = ContinuousClock.now
        if mapper.viewportBytes.isEmpty {
            let emptyPlan = build(engine: engine, viewport: .zero, selection: selection, chromeMode: chromeMode)
            let mapMs = Self.milliseconds(from: t0.duration(to: t1))
            return (emptyPlan, PhaseTimings(viewportMapMilliseconds: mapMs, syntaxWalkMilliseconds: 0, finalizeAndProseMilliseconds: 0))
        }
        var builder = PlanBuilder(
            engine: engine,
            references: references,
            mapper: mapper,
            selection: selection,
            chromeMode: chromeMode
        )
        builder.walkSyntax()
        let t2 = ContinuousClock.now
        let plan = builder.finalize()
        let t3 = ContinuousClock.now
        return (
            plan,
            PhaseTimings(
                viewportMapMilliseconds: Self.milliseconds(from: t0.duration(to: t1)),
                syntaxWalkMilliseconds: Self.milliseconds(from: t1.duration(to: t2)),
                finalizeAndProseMilliseconds: Self.milliseconds(from: t2.duration(to: t3))
            )
        )
    }

    private static func resolveViewportRange(
        engine: DualGrammarEngine,
        lineRange: ClosedRange<DocumentLineIndex>
    ) -> UTF8ByteRange {
        guard !engine.buffer.isEmpty else {
            return .zero
        }
        let maxLine = max(0, engine.bridge.lineCount - 1)
        let clampedLow = min(lineRange.lowerBound.rawValue, maxLine)
        let clampedHigh = min(max(clampedLow, lineRange.upperBound.rawValue), maxLine)
        guard let lowIndex = DocumentLineIndex(exact: clampedLow),
              let highIndex = DocumentLineIndex(exact: clampedHigh),
              let lowRange = engine.bridge.lineUTF8Range(for: lowIndex),
              let highRange = engine.bridge.lineUTF8Range(for: highIndex),
              let resolved = UTF8ByteRange(lowerBound: lowRange.lowerBound, upperBound: highRange.upperBound)
        else {
            return .zero
        }
        return resolved
    }

    private static func milliseconds(from duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }
}

private struct BlockSymbols: Sendable {
    static let shared = BlockSymbols()

    let atxHeading: TSSymbol
    let atxH1Marker: TSSymbol
    let atxH2Marker: TSSymbol
    let atxH3Marker: TSSymbol
    let atxH4Marker: TSSymbol
    let atxH5Marker: TSSymbol
    let atxH6Marker: TSSymbol
    let setextHeading: TSSymbol
    let setextH1Underline: TSSymbol
    let setextH2Underline: TSSymbol
    let blockQuote: TSSymbol
    let blockQuoteMarker: TSSymbol
    let blockContinuation: TSSymbol
    let fencedCodeBlock: TSSymbol
    let fencedCodeBlockDelimiter: TSSymbol
    let infoString: TSSymbol
    let language: TSSymbol
    let codeFenceContent: TSSymbol
    let indentedCodeBlock: TSSymbol
    let htmlBlock: TSSymbol
    let minusMetadata: TSSymbol
    let plusMetadata: TSSymbol
    let linkReferenceDefinition: TSSymbol
    let thematicBreak: TSSymbol
    let paragraph: TSSymbol
    let inline: TSSymbol
    let list: TSSymbol
    let listItem: TSSymbol
    let listMarkerMinus: TSSymbol
    let listMarkerPlus: TSSymbol
    let listMarkerStar: TSSymbol
    let listMarkerDot: TSSymbol
    let listMarkerParenthesis: TSSymbol
    let taskListMarkerUnchecked: TSSymbol
    let taskListMarkerChecked: TSSymbol
    let pipeTable: TSSymbol
    let pipeTableHeader: TSSymbol
    let pipeTableDelimiterRow: TSSymbol
    let pipeTableDelimiterCell: TSSymbol
    let pipeTableAlignLeft: TSSymbol
    let pipeTableAlignRight: TSSymbol
    let pipeTableRow: TSSymbol
    let pipeTableCell: TSSymbol

    private init() {
        guard let lang = tree_sitter_markdown() else {
            preconditionFailure("tree_sitter_markdown returned nil")
        }
        func lookup(_ name: StaticString) -> TSSymbol {
            let symbol: TSSymbol = name.withUTF8Buffer { buffer in
                guard let base = buffer.baseAddress else {
                    return 0
                }
                return ts_language_symbol_for_name(
                    lang,
                    UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self),
                    UInt32(buffer.count),
                    true
                )
            }
            precondition(symbol != 0, "Missing block symbol \(name)")
            return symbol
        }

        self.atxHeading = lookup("atx_heading")
        self.atxH1Marker = lookup("atx_h1_marker")
        self.atxH2Marker = lookup("atx_h2_marker")
        self.atxH3Marker = lookup("atx_h3_marker")
        self.atxH4Marker = lookup("atx_h4_marker")
        self.atxH5Marker = lookup("atx_h5_marker")
        self.atxH6Marker = lookup("atx_h6_marker")
        self.setextHeading = lookup("setext_heading")
        self.setextH1Underline = lookup("setext_h1_underline")
        self.setextH2Underline = lookup("setext_h2_underline")
        self.blockQuote = lookup("block_quote")
        self.blockQuoteMarker = lookup("block_quote_marker")
        self.blockContinuation = lookup("block_continuation")
        self.fencedCodeBlock = lookup("fenced_code_block")
        self.fencedCodeBlockDelimiter = lookup("fenced_code_block_delimiter")
        self.infoString = lookup("info_string")
        self.language = lookup("language")
        self.codeFenceContent = lookup("code_fence_content")
        self.indentedCodeBlock = lookup("indented_code_block")
        self.htmlBlock = lookup("html_block")
        self.minusMetadata = lookup("minus_metadata")
        self.plusMetadata = lookup("plus_metadata")
        self.linkReferenceDefinition = lookup("link_reference_definition")
        self.thematicBreak = lookup("thematic_break")
        self.paragraph = lookup("paragraph")
        self.inline = lookup("inline")
        self.list = lookup("list")
        self.listItem = lookup("list_item")
        self.listMarkerMinus = lookup("list_marker_minus")
        self.listMarkerPlus = lookup("list_marker_plus")
        self.listMarkerStar = lookup("list_marker_star")
        self.listMarkerDot = lookup("list_marker_dot")
        self.listMarkerParenthesis = lookup("list_marker_parenthesis")
        self.taskListMarkerUnchecked = lookup("task_list_marker_unchecked")
        self.taskListMarkerChecked = lookup("task_list_marker_checked")
        self.pipeTable = lookup("pipe_table")
        self.pipeTableHeader = lookup("pipe_table_header")
        self.pipeTableDelimiterRow = lookup("pipe_table_delimiter_row")
        self.pipeTableDelimiterCell = lookup("pipe_table_delimiter_cell")
        self.pipeTableAlignLeft = lookup("pipe_table_align_left")
        self.pipeTableAlignRight = lookup("pipe_table_align_right")
        self.pipeTableRow = lookup("pipe_table_row")
        self.pipeTableCell = lookup("pipe_table_cell")
    }

    @inline(__always)
    func isListMarker(_ symbol: TSSymbol) -> Bool {
        symbol == listMarkerMinus
            || symbol == listMarkerPlus
            || symbol == listMarkerStar
            || symbol == listMarkerDot
            || symbol == listMarkerParenthesis
    }

    @inline(__always)
    func atxHeadingLevel(for symbol: TSSymbol) -> Int? {
        if symbol == atxH1Marker { return 1 }
        if symbol == atxH2Marker { return 2 }
        if symbol == atxH3Marker { return 3 }
        if symbol == atxH4Marker { return 4 }
        if symbol == atxH5Marker { return 5 }
        if symbol == atxH6Marker { return 6 }
        return nil
    }
}

private struct InlineSymbols: Sendable {
    static let shared = InlineSymbols()

    let emphasis: TSSymbol
    let strongEmphasis: TSSymbol
    let strikethrough: TSSymbol
    let emphasisDelimiter: TSSymbol
    let codeSpan: TSSymbol
    let codeSpanDelimiter: TSSymbol
    let inlineLink: TSSymbol
    let fullReferenceLink: TSSymbol
    let collapsedReferenceLink: TSSymbol
    let shortcutLink: TSSymbol
    let linkText: TSSymbol
    let image: TSSymbol
    let imageDescription: TSSymbol
    let uriAutolink: TSSymbol
    let emailAutolink: TSSymbol
    let backslashEscape: TSSymbol

    private init() {
        guard let lang = tree_sitter_markdown_inline() else {
            preconditionFailure("tree_sitter_markdown_inline returned nil")
        }
        func lookup(_ name: StaticString) -> TSSymbol {
            let symbol: TSSymbol = name.withUTF8Buffer { buffer in
                guard let base = buffer.baseAddress else {
                    return 0
                }
                return ts_language_symbol_for_name(
                    lang,
                    UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self),
                    UInt32(buffer.count),
                    true
                )
            }
            precondition(symbol != 0, "Missing inline symbol \(name)")
            return symbol
        }

        self.emphasis = lookup("emphasis")
        self.strongEmphasis = lookup("strong_emphasis")
        self.strikethrough = lookup("strikethrough")
        self.emphasisDelimiter = lookup("emphasis_delimiter")
        self.codeSpan = lookup("code_span")
        self.codeSpanDelimiter = lookup("code_span_delimiter")
        self.inlineLink = lookup("inline_link")
        self.fullReferenceLink = lookup("full_reference_link")
        self.collapsedReferenceLink = lookup("collapsed_reference_link")
        self.shortcutLink = lookup("shortcut_link")
        self.linkText = lookup("link_text")
        self.image = lookup("image")
        self.imageDescription = lookup("image_description")
        self.uriAutolink = lookup("uri_autolink")
        self.emailAutolink = lookup("email_autolink")
        self.backslashEscape = lookup("backslash_escape")
    }
}

private struct RawConcealedEntry {
    let byteRange: Range<Int>
    let span: ConcealedSpan
    let role: AtomicSkipRole
}

private struct RawBlockquoteMarkerFragment {
    let line: Int
    let markerStartByte: Int
    let markerEndByte: Int
    let prefixStartByte: Int
    let prefixEndByte: Int
    let depth: Int
}

private struct PlanBuilder {
    private static let headingDisplayTexts = ["#", "##", "###", "####", "#####", "######"]
    private static let blockquoteDisplayTexts = [">", "> >", "> > >", "> > > >"]

    private let engine: DualGrammarEngine
    private var references: LinkReferenceDefinitionIndex?
    private let mapper: ViewportUTF16Mapper
    private let selection: UTF16Range?
    private let openTableRow: OpenTableRow
    private let chromeMode: EditorChromeMode
    private let fencedChromeStyle: FencedCodeChromeStyle
    private let unfinishedItems: [UnfinishedListItem]
    private let blockSymbols = BlockSymbols.shared
    private let inlineSymbols = InlineSymbols.shared

    private var rawConcealed: [RawConcealedEntry] = []
    private var revealedSpans: [ConcealedSpan] = []
    private var semanticSpans: [SemanticSpan] = []
    private var hangingMarkers: [HangingMarginMarker] = []
    private var blockquoteFragments: [RawBlockquoteMarkerFragment] = []
    private var fencedCodeBlocks: [FencedCodeBlockDescriptor] = []
    private var listItems: [ListItemDescriptor] = []
    private var taskCheckboxes: [TaskCheckboxDescriptor] = []
    private var thematicBreaks: [ThematicBreakDescriptor] = []
    private var pipeTables: [PipeTableDescriptor] = []
    private var frontmatter: FrontmatterDescriptor?

    init(
        engine: DualGrammarEngine,
        references: LinkReferenceDefinitionIndex?,
        mapper: ViewportUTF16Mapper,
        selection: UTF16Range?,
        openTableRow: OpenTableRow = .atCaret,
        chromeMode: EditorChromeMode
    ) {
        self.engine = engine
        self.references = references
        self.mapper = mapper
        self.selection = selection
        self.openTableRow = openTableRow
        self.chromeMode = chromeMode
        self.fencedChromeStyle = FencedCodeChromeStyle(chromeMode: chromeMode)
        self.unfinishedItems = UnfinishedListItem.all(in: engine, selection: selection)
    }

    mutating func build() -> ConcealmentPlan {
        walkSyntax()
        unfinishedItems.forEach { emitUnfinishedItem($0) }
        return finalize()
    }

    mutating func walkSyntax() {
        engine.withBlockTree { blockTree in
            SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: mapper.viewportUTF8Range) { node in
                visitBlockNode(node)
            }
        }
    }

    mutating func finalize() -> ConcealmentPlan {
        finalizeBlockquoteHangingMarkers()

        rawConcealed.sort { lhs, rhs in
            if lhs.byteRange.lowerBound != rhs.byteRange.lowerBound {
                return lhs.byteRange.lowerBound < rhs.byteRange.lowerBound
            }
            return lhs.byteRange.upperBound < rhs.byteRange.upperBound
        }

        var concealedSpans: [ConcealedSpan] = []
        concealedSpans.reserveCapacity(rawConcealed.count)
        var atomicSkipRanges: [AtomicSkipRange] = []
        atomicSkipRanges.reserveCapacity(rawConcealed.count)
        var hiddenByteRanges: [Range<Int>] = []
        hiddenByteRanges.reserveCapacity(rawConcealed.count)
        var hiddenUTF16Ranges: [UTF16Range] = []
        hiddenUTF16Ranges.reserveCapacity(rawConcealed.count)

        var lastByteEnd = -1
        for entry in rawConcealed {
            guard entry.byteRange.lowerBound < entry.byteRange.upperBound,
                  entry.byteRange.lowerBound >= lastByteEnd
            else {
                continue
            }
            lastByteEnd = entry.byteRange.upperBound
            concealedSpans.append(entry.span)

            if let previousSkip = atomicSkipRanges.last,
               previousSkip.range.upperBound == entry.span.range.lowerBound,
               let previousBytes = hiddenByteRanges.last,
               previousBytes.upperBound == entry.byteRange.lowerBound,
               let mergedRange = UTF16Range(
                   lowerBound: previousSkip.range.lowerBound,
                   upperBound: entry.span.range.upperBound
               ),
               let mergedOwner = UTF16Range(
                   lowerBound: min(previousSkip.ownerNodeRange.lowerBound, entry.span.ownerNodeRange.lowerBound),
                   upperBound: max(previousSkip.ownerNodeRange.upperBound, entry.span.ownerNodeRange.upperBound)
               )
            {
                atomicSkipRanges[atomicSkipRanges.count - 1] = AtomicSkipRange(
                    range: mergedRange,
                    ownerNodeRange: mergedOwner,
                    role: .delimiterRun
                )
                hiddenByteRanges[hiddenByteRanges.count - 1] = previousBytes.lowerBound..<entry.byteRange.upperBound
                hiddenUTF16Ranges[hiddenUTF16Ranges.count - 1] = mergedRange
            } else {
                atomicSkipRanges.append(
                    AtomicSkipRange(
                        range: entry.span.range,
                        ownerNodeRange: entry.span.ownerNodeRange,
                        role: entry.role
                    )
                )
                hiddenByteRanges.append(entry.byteRange)
                hiddenUTF16Ranges.append(entry.span.range)
            }
        }

        revealedSpans.sort { lhs, rhs in
            if lhs.range.lowerBound != rhs.range.lowerBound {
                return lhs.range.lowerBound < rhs.range.lowerBound
            }
            return lhs.range.upperBound < rhs.range.upperBound
        }

        hangingMarkers.sort { lhs, rhs in
            if lhs.line != rhs.line {
                return lhs.line < rhs.line
            }
            if lhs.prefixRange.lowerBound != rhs.prefixRange.lowerBound {
                return lhs.prefixRange.lowerBound < rhs.prefixRange.lowerBound
            }
            return lhs.markerRange.lowerBound < rhs.markerRange.lowerBound
        }

        if fencedCodeBlocks.count > 1 {
            fencedCodeBlocks.sort { lhs, rhs in
                lhs.fullRange.lowerBound < rhs.fullRange.lowerBound
            }
        }

        if listItems.count > 1 {
            listItems.sort { lhs, rhs in
                if lhs.line != rhs.line {
                    return lhs.line < rhs.line
                }
                return lhs.prefixRange.lowerBound < rhs.prefixRange.lowerBound
            }
        }

        if taskCheckboxes.count > 1 {
            taskCheckboxes.sort { lhs, rhs in
                if lhs.line != rhs.line {
                    return lhs.line < rhs.line
                }
                return lhs.bracketRange.lowerBound < rhs.bracketRange.lowerBound
            }
        }

        if thematicBreaks.count > 1 {
            thematicBreaks.sort { lhs, rhs in
                if lhs.line != rhs.line {
                    return lhs.line < rhs.line
                }
                return lhs.range.lowerBound < rhs.range.lowerBound
            }
        }

        if pipeTables.count > 1 {
            pipeTables.sort { lhs, rhs in
                lhs.fullRange.lowerBound < rhs.fullRange.lowerBound
            }
        }

        semanticSpans.sort { lhs, rhs in
            if lhs.range.lowerBound != rhs.range.lowerBound {
                return lhs.range.lowerBound < rhs.range.lowerBound
            }
            return lhs.range.length > rhs.range.length
        }

        let strippedProse = StrippedProseProjection.build(
            viewportBytes: mapper.viewportBytes,
            baseUTF8: mapper.viewportUTF8Range.lowerBound.rawValue,
            sourceRange: mapper.viewportUTF16Range,
            hiddenByteRanges: hiddenByteRanges,
            hiddenUTF16Ranges: hiddenUTF16Ranges
        )

        return ConcealmentPlan(
            viewportUTF8Range: mapper.viewportUTF8Range,
            viewportUTF16Range: mapper.viewportUTF16Range,
            selection: selection,
            chromeMode: chromeMode,
            concealedSpans: concealedSpans,
            revealedDelimiterSpans: revealedSpans,
            semanticSpans: semanticSpans,
            hangingMarkers: hangingMarkers,
            fencedCodeBlocks: fencedCodeBlocks,
            atomicSkipRanges: atomicSkipRanges,
            strippedProse: strippedProse,
            listItems: listItems,
            taskCheckboxes: taskCheckboxes,
            thematicBreaks: thematicBreaks,
            pipeTables: pipeTables,
            frontmatter: frontmatter
        )
    }

    private mutating func visitBlockNode(_ node: TSNode) -> Bool {
        let symbol = ts_node_symbol(node)

        if symbol == blockSymbols.atxHeading {
            handleATXHeading(node)
            return false
        }
        if symbol == blockSymbols.setextHeading {
            handleSetextHeading(node)
            return false
        }
        if symbol == blockSymbols.blockQuote {
            handleBlockQuote(node)
            return true
        }
        if symbol == blockSymbols.blockQuoteMarker || symbol == blockSymbols.blockContinuation {
            collectBlockquoteMarker(from: node)
            return false
        }
        if symbol == blockSymbols.fencedCodeBlock {
            handleFencedCodeBlock(node)
            return false
        }
        if symbol == blockSymbols.listItem {
            handleListItem(node)
            return true
        }
        if symbol == blockSymbols.thematicBreak {
            handleThematicBreak(node)
            return false
        }
        if symbol == blockSymbols.pipeTable {
            handlePipeTable(node)
            return false
        }
        if symbol == blockSymbols.minusMetadata {
            handleFrontmatter(node, kind: .yaml)
            return false
        }
        if symbol == blockSymbols.plusMetadata {
            handleFrontmatter(node, kind: .toml)
            return false
        }
        if symbol == blockSymbols.inline || symbol == blockSymbols.pipeTableCell {
            handleInlineContainer(node)
            return false
        }
        if symbol == blockSymbols.indentedCodeBlock
            || symbol == blockSymbols.htmlBlock
            || symbol == blockSymbols.linkReferenceDefinition
        {
            collectDirectBlockContinuations(in: node)
            return false
        }
        return true
    }

    private mutating func handleATXHeading(_ node: TSNode) {
        var level: Int?
        var markerNode: TSNode?
        var inlineNode: TSNode?

        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            let childSymbol = ts_node_symbol(child)
            if markerNode == nil, let detectedLevel = blockSymbols.atxHeadingLevel(for: childSymbol) {
                level = detectedLevel
                markerNode = child
            } else if childSymbol == blockSymbols.inline {
                inlineNode = child
            } else if childSymbol == blockSymbols.blockContinuation {
                collectBlockquoteMarker(from: child)
            }
        }

        guard let headingLevel = level, let marker = markerNode else {
            return
        }

        let headingEndByte = Int(ts_node_end_byte(node))
        let rawMarkerStart = Int(ts_node_start_byte(marker))
        let rawMarkerEnd = Int(ts_node_end_byte(marker))

        var markerStart = rawMarkerStart
        var markerEnd = rawMarkerEnd
        while markerStart < markerEnd, let b = mapper.byte(at: markerStart), Self.isSpaceOrTab(b) {
            markerStart += 1
        }
        while markerEnd > markerStart, let b = mapper.byte(at: markerEnd - 1), Self.isSpaceOrTab(b) {
            markerEnd -= 1
        }
        if markerStart >= markerEnd {
            markerStart = rawMarkerStart
            markerEnd = rawMarkerEnd
        }

        var prefixEnd = markerEnd
        let separatorLimit = inlineNode.map { Int(ts_node_start_byte($0)) } ?? headingEndByte
        while prefixEnd < separatorLimit, let separator = mapper.byte(at: prefixEnd), Self.isSpaceOrTab(separator) {
            prefixEnd += 1
        }

        if mapper.intersectsViewport(startByte: rawMarkerStart, endByte: prefixEnd),
           let markerUTF16 = mapper.utf16Range(forByteStart: markerStart, end: markerEnd),
           let prefixUTF16 = mapper.utf16Range(forByteStart: rawMarkerStart, end: prefixEnd)
        {
            let line = DocumentLineIndex(ts_node_start_point(marker).row)
            let displayText = Self.headingDisplayTexts[min(max(headingLevel - 1, 0), 5)]
            hangingMarkers.append(
                HangingMarginMarker(
                    line: line,
                    kind: .heading(level: headingLevel),
                    markerRange: markerUTF16,
                    prefixRange: prefixUTF16,
                    displayText: displayText
                )
            )
        }

        if let inline = inlineNode {
            let inlineStart = Int(ts_node_start_byte(inline))
            let inlineEnd = trimTrailingLineBreak(startByte: inlineStart, endByte: Int(ts_node_end_byte(inline)))
            let contentStart = max(inlineStart, prefixEnd)
            emitClippedSemanticSpan(
                startByte: contentStart,
                endByte: inlineEnd,
                kind: .heading(level: headingLevel)
            )
            handleInlineContainer(inline)
        }
    }

    private mutating func handleSetextHeading(_ node: TSNode) {
        var level: Int?
        var paragraphNode: TSNode?
        var underlineNode: TSNode?

        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            let childSymbol = ts_node_symbol(child)
            if childSymbol == blockSymbols.setextH1Underline {
                level = 1
                underlineNode = child
            } else if childSymbol == blockSymbols.setextH2Underline {
                level = 2
                underlineNode = child
            } else if childSymbol == blockSymbols.paragraph {
                paragraphNode = child
            } else if childSymbol == blockSymbols.blockContinuation {
                collectBlockquoteMarker(from: child)
            }
        }

        guard let headingLevel = level else {
            return
        }
        let underlineRow = underlineNode.map { Int(ts_node_start_point($0).row) }
        let isHeading = !unfinishedItems.contains { $0.line.rawValue == underlineRow }

        if let paragraph = paragraphNode {
            if isHeading {
                let pStart = Int(ts_node_start_byte(paragraph))
                let pEnd = trimTrailingLineBreak(startByte: pStart, endByte: Int(ts_node_end_byte(paragraph)))
                emitClippedSemanticSpan(
                    startByte: pStart,
                    endByte: pEnd,
                    kind: .heading(level: headingLevel)
                )
            }

            let pChildCount = ts_node_named_child_count(paragraph)
            for idx in 0..<pChildCount {
                let child = ts_node_named_child(paragraph, idx)
                let sym = ts_node_symbol(child)
                if sym == blockSymbols.inline {
                    handleInlineContainer(child)
                } else if sym == blockSymbols.blockContinuation {
                    collectBlockquoteMarker(from: child)
                }
            }
        }

        if isHeading, let underline = underlineNode {
            let uStart = Int(ts_node_start_byte(underline))
            let uEnd = trimTrailingLineBreak(startByte: uStart, endByte: Int(ts_node_end_byte(underline)))
            emitClippedSemanticSpan(
                startByte: uStart,
                endByte: uEnd,
                kind: .headingUnderline(level: headingLevel)
            )
        }
    }

    private mutating func handleBlockQuote(_ node: TSNode) {
        let start = Int(ts_node_start_byte(node))
        let end = trimTrailingLineBreak(startByte: start, endByte: Int(ts_node_end_byte(node)))
        emitClippedSemanticSpan(startByte: start, endByte: end, kind: .blockquote)
    }

    private mutating func handleFencedCodeBlock(_ node: TSNode) {
        var openingDelimiterNode: TSNode?
        var closingDelimiterNode: TSNode?
        var infoStringNode: TSNode?
        var contentNode: TSNode?

        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            let sym = ts_node_symbol(child)
            if sym == blockSymbols.fencedCodeBlockDelimiter {
                if openingDelimiterNode == nil {
                    openingDelimiterNode = child
                } else {
                    closingDelimiterNode = child
                }
            } else if sym == blockSymbols.infoString {
                infoStringNode = child
            } else if sym == blockSymbols.codeFenceContent {
                contentNode = child
                collectDirectBlockContinuations(in: child)
            } else if sym == blockSymbols.blockContinuation {
                collectBlockquoteMarker(from: child)
            }
        }

        guard let openDelim = openingDelimiterNode else {
            return
        }

        let fullStart = Int(ts_node_start_byte(node))
        // In a list or quote the node also holds the prefix of the line after the closing fence.
        let rawFullEnd = Int(ts_node_end_byte(closingDelimiterNode ?? node))
        let fullEnd = trimTrailingLineBreak(startByte: fullStart, endByte: rawFullEnd)
        guard let fullUTF16 = mapper.utf16Range(forByteStart: fullStart, end: fullEnd) else {
            return
        }

        let openStart = Int(ts_node_start_byte(openDelim))
        let rawOpenEnd = infoStringNode.map { Int(ts_node_end_byte($0)) } ?? Int(ts_node_end_byte(openDelim))
        let openEnd = trimTrailingLineBreak(startByte: openStart, endByte: rawOpenEnd)
        guard let openUTF16 = mapper.utf16Range(forByteStart: openStart, end: openEnd) else {
            return
        }

        var trimmedInfoRange: UTF16Range?
        var trimmedInfoText: String?
        var languageText: String?

        if let infoNode = infoStringNode {
            let infoRawStart = Int(ts_node_start_byte(infoNode))
            let infoRawEnd = Int(ts_node_end_byte(infoNode))
            if let (tStart, tEnd) = trimWhitespaceAndLineBreaks(startByte: infoRawStart, endByte: infoRawEnd) {
                trimmedInfoRange = mapper.utf16Range(forByteStart: tStart, end: tEnd)
                trimmedInfoText = mapper.string(startByte: tStart, endByte: tEnd)
            }

            let infoChildCount = ts_node_named_child_count(infoNode)
            for idx in 0..<infoChildCount {
                let infoChild = ts_node_named_child(infoNode, idx)
                if ts_node_symbol(infoChild) == blockSymbols.language {
                    let lStart = Int(ts_node_start_byte(infoChild))
                    let lEnd = Int(ts_node_end_byte(infoChild))
                    if let (tlStart, tlEnd) = trimWhitespaceAndLineBreaks(startByte: lStart, endByte: lEnd) {
                        languageText = mapper.string(startByte: tlStart, endByte: tlEnd)
                    }
                    break
                }
            }
            if languageText == nil {
                languageText = trimmedInfoText
            }
        }

        var contentUTF16: UTF16Range?
        if let content = contentNode {
            let cStart = Int(ts_node_start_byte(content))
            let cEnd = Int(ts_node_end_byte(content))
            if cStart < cEnd {
                contentUTF16 = mapper.utf16Range(forByteStart: cStart, end: cEnd)
                emitClippedSemanticSpan(startByte: cStart, endByte: cEnd, kind: .fencedCodeContent)
            }
        }

        var closeUTF16: UTF16Range?
        var closeByteRange: Range<Int>?
        if let closeDelim = closingDelimiterNode {
            let cStart = Int(ts_node_start_byte(closeDelim))
            let cEnd = trimTrailingLineBreak(startByte: cStart, endByte: Int(ts_node_end_byte(closeDelim)))
            if cStart < cEnd, let utf16 = mapper.utf16Range(forByteStart: cStart, end: cEnd) {
                closeUTF16 = utf16
                closeByteRange = cStart..<cEnd
            }
        }

        fencedCodeBlocks.append(
            FencedCodeBlockDescriptor(
                chromeStyle: fencedChromeStyle,
                fullRange: fullUTF16,
                openingDelimiterRange: openUTF16,
                infoStringRange: trimmedInfoRange,
                language: languageText,
                contentRange: contentUTF16,
                closingDelimiterRange: closeUTF16
            )
        )

        emitClippedSemanticSpan(
            startByte: fullStart,
            endByte: fullEnd,
            kind: .fencedCodeBlock(chromeStyle: fencedChromeStyle, language: languageText)
        )
        emitClippedSemanticSpan(
            startByte: openStart,
            endByte: openEnd,
            kind: .fencedCodeDelimiter(chromeStyle: fencedChromeStyle)
        )
        if let closeByteRange {
            emitClippedSemanticSpan(
                startByte: closeByteRange.lowerBound,
                endByte: closeByteRange.upperBound,
                kind: .fencedCodeDelimiter(chromeStyle: fencedChromeStyle)
            )
        }

        if chromeMode == .monospaceWriter {
            if mapper.intersectsViewport(startByte: openStart, endByte: openEnd) {
                let openLine = DocumentLineIndex(ts_node_start_point(openDelim).row)
                let trimmedOpenStart = trimLeadingHorizontalWhitespace(startByte: openStart, endByte: openEnd)
                let openMarkerUTF16 = mapper.utf16Range(forByteStart: trimmedOpenStart, end: openEnd) ?? openUTF16
                hangingMarkers.append(
                    HangingMarginMarker(
                        line: openLine,
                        kind: .fencedCodeOpening(infoString: trimmedInfoText),
                        markerRange: openMarkerUTF16,
                        prefixRange: openUTF16,
                        displayText: mapper.string(startByte: trimmedOpenStart, endByte: openEnd)
                    )
                )
            }
            if let closeDelim = closingDelimiterNode,
               let closeUTF16,
               let closeByteRange,
               mapper.intersectsViewport(startByte: closeByteRange.lowerBound, endByte: closeByteRange.upperBound)
            {
                let closeLine = DocumentLineIndex(ts_node_start_point(closeDelim).row)
                let trimmedCloseStart = trimLeadingHorizontalWhitespace(
                    startByte: closeByteRange.lowerBound,
                    endByte: closeByteRange.upperBound
                )
                let closeMarkerUTF16 = mapper.utf16Range(
                    forByteStart: trimmedCloseStart,
                    end: closeByteRange.upperBound
                ) ?? closeUTF16
                hangingMarkers.append(
                    HangingMarginMarker(
                        line: closeLine,
                        kind: .fencedCodeClosing,
                        markerRange: closeMarkerUTF16,
                        prefixRange: closeUTF16,
                        displayText: mapper.string(
                            startByte: trimmedCloseStart,
                            endByte: closeByteRange.upperBound
                        )
                    )
                )
            }
        }
    }

    private mutating func handleListItem(_ node: TSNode) {
        var markerNode: TSNode?
        var markerSymbol: TSSymbol = 0
        var taskMarkerNode: TSNode?
        var isTaskChecked = false
        var firstParagraphNode: TSNode?
        var firstContentNode: TSNode?

        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            let sym = ts_node_symbol(child)
            if markerNode == nil, blockSymbols.isListMarker(sym) {
                markerNode = child
                markerSymbol = sym
            } else if taskMarkerNode == nil && sym == blockSymbols.taskListMarkerUnchecked {
                taskMarkerNode = child
                isTaskChecked = false
            } else if taskMarkerNode == nil && sym == blockSymbols.taskListMarkerChecked {
                taskMarkerNode = child
                isTaskChecked = true
            } else if sym == blockSymbols.blockContinuation {
                continue
            } else if firstContentNode == nil {
                firstContentNode = child
                if sym == blockSymbols.paragraph {
                    firstParagraphNode = child
                }
            }
        }

        guard let marker = markerNode else {
            return
        }

        let fullStart = Int(ts_node_start_byte(node))
        let fullEnd = trimTrailingLineBreak(startByte: fullStart, endByte: Int(ts_node_end_byte(node)))
        guard fullStart < fullEnd,
              mapper.intersectsViewport(startByte: fullStart, endByte: fullEnd),
              let fullUTF16 = mapper.utf16Range(forByteStart: fullStart, end: fullEnd)
        else {
            return
        }

        let rawMarkerStart = Int(ts_node_start_byte(marker))
        let rawMarkerEnd = trimTrailingLineBreak(startByte: rawMarkerStart, endByte: Int(ts_node_end_byte(marker)))
        guard rawMarkerStart < rawMarkerEnd else {
            return
        }

        var trimmedMarkerStart = rawMarkerStart
        var trimmedMarkerEnd = rawMarkerEnd
        while trimmedMarkerStart < trimmedMarkerEnd,
              let byte = mapper.byte(at: trimmedMarkerStart),
              Self.isSpaceOrTab(byte)
        {
            trimmedMarkerStart += 1
        }
        while trimmedMarkerEnd > trimmedMarkerStart,
              let byte = mapper.byte(at: trimmedMarkerEnd - 1),
              Self.isSpaceOrTab(byte)
        {
            trimmedMarkerEnd -= 1
        }
        if trimmedMarkerStart >= trimmedMarkerEnd {
            trimmedMarkerStart = rawMarkerStart
            trimmedMarkerEnd = rawMarkerEnd
        }

        let listPrefixStart = resolveBlockContentStartAfterPrefix(
            from: trimmedMarkerStart,
            fallbackStart: rawMarkerStart
        )
        let prefixEnd = rawMarkerEnd
        guard listPrefixStart < prefixEnd,
              let markerUTF16 = mapper.utf16Range(forByteStart: trimmedMarkerStart, end: trimmedMarkerEnd),
              let prefixUTF16 = mapper.utf16Range(forByteStart: listPrefixStart, end: prefixEnd)
        else {
            return
        }

        let markerKind: ListMarkerKind
        if markerSymbol == blockSymbols.listMarkerMinus {
            markerKind = .unordered(.minus)
        } else if markerSymbol == blockSymbols.listMarkerPlus {
            markerKind = .unordered(.plus)
        } else if markerSymbol == blockSymbols.listMarkerStar {
            markerKind = .unordered(.star)
        } else if markerSymbol == blockSymbols.listMarkerDot {
            markerKind = .ordered(
                number: parseOrderedListNumber(startByte: trimmedMarkerStart, endByte: trimmedMarkerEnd),
                delimiter: .dot
            )
        } else {
            markerKind = .ordered(
                number: parseOrderedListNumber(startByte: trimmedMarkerStart, endByte: trimmedMarkerEnd),
                delimiter: .parenthesis
            )
        }

        let line = DocumentLineIndex(ts_node_start_point(marker).row)
        let depth = unfinishedItems.lazy.compactMap { $0.depths[line] }.first ?? listNestingDepth(for: node)

        let isMarkerRevealed: Bool
        var contentFloorByte = prefixEnd
        var contentFallbackAnchor = prefixUTF16.upperBound
        var itemTextByteRange: Range<Int>?
        var itemTextUTF16: UTF16Range?

        if let taskMarker = taskMarkerNode {
            let rawTaskStart = Int(ts_node_start_byte(taskMarker))
            let rawTaskEnd = trimTrailingLineBreak(
                startByte: rawTaskStart,
                endByte: Int(ts_node_end_byte(taskMarker))
            )
            var bracketStart = rawTaskStart
            var bracketEnd = rawTaskEnd
            while bracketStart < bracketEnd,
                  let byte = mapper.byte(at: bracketStart),
                  Self.isSpaceOrTab(byte)
            {
                bracketStart += 1
            }
            while bracketEnd > bracketStart,
                  let byte = mapper.byte(at: bracketEnd - 1),
                  Self.isSpaceOrTab(byte)
            {
                bracketEnd -= 1
            }
            if bracketStart >= bracketEnd {
                bracketStart = rawTaskStart
                bracketEnd = rawTaskEnd
            }

            var taskPrefixEnd = bracketEnd
            if let nextByte = mapper.byte(at: taskPrefixEnd), Self.isSpaceOrTab(nextByte) {
                taskPrefixEnd += 1
            }
            contentFloorByte = max(contentFloorByte, taskPrefixEnd)

            if let paragraph = firstParagraphNode,
               let textBytes = inlineContentByteRange(of: paragraph, floorByte: taskPrefixEnd),
               let utf16 = mapper.utf16Range(forByteStart: textBytes.lowerBound, end: textBytes.upperBound)
            {
                itemTextByteRange = textBytes
                itemTextUTF16 = utf16
            }

            let isOrdered = !markerKind.isUnordered
            if isOrdered {
                emitClippedSemanticSpan(
                    startByte: trimmedMarkerStart,
                    endByte: trimmedMarkerEnd,
                    kind: .orderedListMarker
                )
            }

            let taskPrefixStart = isOrdered ? bracketStart : listPrefixStart
            let orderedPrefixColumnCount = isOrdered ? max(0, bracketStart - listPrefixStart) : 0

            if bracketStart < bracketEnd,
               taskPrefixStart < taskPrefixEnd,
               let bracketUTF16 = mapper.utf16Range(forByteStart: bracketStart, end: bracketEnd),
               let taskPrefixUTF16 = mapper.utf16Range(forByteStart: taskPrefixStart, end: taskPrefixEnd)
            {
                let taskRevealed = isSelectionActive(for: taskPrefixUTF16)
                emitBlockDelimiter(
                    rawRange: taskPrefixStart..<taskPrefixEnd,
                    kind: .taskListMarker,
                    role: .delimiterRun,
                    ownerNodeRange: taskPrefixUTF16,
                    isActive: taskRevealed
                )
                if isTaskChecked, let textBytes = itemTextByteRange {
                    emitClippedSemanticSpan(
                        startByte: textBytes.lowerBound,
                        endByte: textBytes.upperBound,
                        kind: .completedTaskItem
                    )
                }
                taskCheckboxes.append(
                    TaskCheckboxDescriptor(
                        line: line,
                        depth: depth,
                        isChecked: isTaskChecked,
                        bracketRange: bracketUTF16,
                        markerPrefixRange: taskPrefixUTF16,
                        itemTextRange: itemTextUTF16,
                        isRevealed: taskRevealed,
                        isOrderedList: isOrdered,
                        orderedPrefixColumnCount: orderedPrefixColumnCount
                    )
                )
                isMarkerRevealed = isOrdered ? true : taskRevealed
                contentFallbackAnchor = taskPrefixUTF16.upperBound
            } else {
                isMarkerRevealed = true
            }
        } else {
            if let paragraph = firstParagraphNode,
               let textBytes = inlineContentByteRange(of: paragraph, floorByte: prefixEnd),
               let utf16 = mapper.utf16Range(forByteStart: textBytes.lowerBound, end: textBytes.upperBound)
            {
                itemTextByteRange = textBytes
                itemTextUTF16 = utf16
            }

            if markerKind.isUnordered {
                let revealed = isSelectionActive(for: prefixUTF16)
                emitBlockDelimiter(
                    rawRange: listPrefixStart..<prefixEnd,
                    kind: .listMarker,
                    role: .delimiterRun,
                    ownerNodeRange: prefixUTF16,
                    isActive: revealed
                )
                isMarkerRevealed = revealed
            } else {
                emitClippedSemanticSpan(
                    startByte: trimmedMarkerStart,
                    endByte: trimmedMarkerEnd,
                    kind: .orderedListMarker
                )
                isMarkerRevealed = true
            }
        }

        let contentUTF16: UTF16Range
        if let itemTextUTF16 {
            contentUTF16 = itemTextUTF16
        } else if let contentNode = firstContentNode {
            let cStart = max(contentFloorByte, Int(ts_node_start_byte(contentNode)))
            let cEnd = max(cStart, trimTrailingLineBreak(startByte: cStart, endByte: Int(ts_node_end_byte(contentNode))))
            contentUTF16 = mapper.utf16Range(forByteStart: cStart, end: cEnd)
                ?? UTF16Range(emptyAt: contentFallbackAnchor)
        } else {
            contentUTF16 = UTF16Range(emptyAt: contentFallbackAnchor)
        }

        listItems.append(
            ListItemDescriptor(
                line: line,
                depth: depth,
                markerKind: markerKind,
                fullRange: fullUTF16,
                markerRange: markerUTF16,
                prefixRange: prefixUTF16,
                contentRange: contentUTF16,
                isMarkerRevealed: isMarkerRevealed,
                hasTaskCheckbox: taskMarkerNode != nil
            )
        )
    }

    private mutating func emitUnfinishedItem(_ item: UnfinishedListItem) {
        guard !listItems.contains(where: { $0.line == item.line }),
              mapper.intersectsViewport(startByte: item.prefixRange.lowerBound, endByte: item.prefixRange.upperBound),
              let marker = mapper.utf16Range(forByteStart: item.markerRange.lowerBound, end: item.markerRange.upperBound),
              let prefix = mapper.utf16Range(forByteStart: item.prefixRange.lowerBound, end: item.prefixRange.upperBound)
        else {
            return
        }
        let isRevealed = !item.markerKind.isUnordered || isSelectionActive(for: prefix)
        if item.markerKind.isUnordered {
            emitBlockDelimiter(
                rawRange: item.prefixRange,
                kind: .listMarker,
                role: .delimiterRun,
                ownerNodeRange: prefix,
                isActive: isRevealed
            )
        } else {
            emitClippedSemanticSpan(
                startByte: item.markerRange.lowerBound,
                endByte: item.markerRange.upperBound,
                kind: .orderedListMarker
            )
        }
        listItems.append(
            ListItemDescriptor(
                line: item.line,
                depth: item.depths[item.line] ?? 1,
                markerKind: item.markerKind,
                fullRange: prefix,
                markerRange: marker,
                prefixRange: prefix,
                contentRange: UTF16Range(emptyAt: prefix.upperBound),
                isMarkerRevealed: isRevealed,
                hasTaskCheckbox: false
            )
        )
    }

    private func inlineContentByteRange(of paragraphNode: TSNode, floorByte: Int) -> Range<Int>? {
        var targetNode = paragraphNode
        let childCount = ts_node_named_child_count(paragraphNode)
        for index in 0..<childCount {
            let child = ts_node_named_child(paragraphNode, index)
            if ts_node_symbol(child) == blockSymbols.inline {
                targetNode = child
                break
            }
        }
        let start = max(floorByte, Int(ts_node_start_byte(targetNode)))
        let end = trimTrailingLineBreak(startByte: start, endByte: Int(ts_node_end_byte(targetNode)))
        guard start < end else {
            return nil
        }
        return start..<end
    }

    private func listNestingDepth(for listItemNode: TSNode) -> Int {
        var depth = 0
        var current = ts_node_parent(listItemNode)
        while !ts_node_is_null(current) {
            if ts_node_symbol(current) == blockSymbols.list {
                depth += 1
            }
            current = ts_node_parent(current)
        }
        return max(1, depth)
    }

    private func parseOrderedListNumber(startByte: Int, endByte: Int) -> Int {
        var number = 0
        var foundDigit = false
        var idx = startByte
        while idx < endByte, let byte = mapper.byte(at: idx) {
            if byte >= 0x30 && byte <= 0x39 {
                number = number &* 10 &+ Int(byte - 0x30)
                foundDigit = true
            } else if foundDigit {
                break
            }
            idx += 1
        }
        return foundDigit ? number : 1
    }

    private func resolveBlockContentStartAfterPrefix(from targetStart: Int, fallbackStart: Int) -> Int {
        var cursor = targetStart
        while cursor > 0, let prev = mapper.byte(at: cursor - 1), Self.isSpaceOrTab(prev) {
            cursor -= 1
        }
        if cursor == 0 {
            return 0
        }
        guard let preceding = mapper.byte(at: cursor - 1) else {
            return fallbackStart
        }
        if Self.isLineBreak(preceding) {
            return cursor
        }
        if preceding == 0x3E {
            if cursor < targetStart, let afterGT = mapper.byte(at: cursor), Self.isSpaceOrTab(afterGT) {
                return cursor + 1
            }
            return cursor
        }
        return fallbackStart
    }

    private mutating func handleThematicBreak(_ node: TSNode) {
        collectDirectBlockContinuations(in: node)

        var rawStart = Int(ts_node_start_byte(node))
        let trimmedEnd = trimTrailingLineBreak(startByte: rawStart, endByte: Int(ts_node_end_byte(node)))
        guard rawStart < trimmedEnd else {
            return
        }

        while rawStart < trimmedEnd {
            var scan = rawStart
            while scan < trimmedEnd, let b = mapper.byte(at: scan), Self.isSpaceOrTab(b) {
                scan += 1
            }
            if scan < trimmedEnd, mapper.byte(at: scan) == 0x3E {
                rawStart = scan + 1
                if rawStart < trimmedEnd, let after = mapper.byte(at: rawStart), Self.isSpaceOrTab(after) {
                    rawStart += 1
                }
            } else {
                break
            }
        }

        let contentStart = resolveBlockContentStartAfterPrefix(from: rawStart, fallbackStart: rawStart)
        guard contentStart < trimmedEnd,
              mapper.intersectsViewport(startByte: contentStart, endByte: trimmedEnd),
              let contentUTF16 = mapper.utf16Range(forByteStart: contentStart, end: trimmedEnd)
        else {
            return
        }

        let active = isSelectionActive(for: contentUTF16)
        let line = DocumentLineIndex(ts_node_start_point(node).row)
        thematicBreaks.append(
            ThematicBreakDescriptor(
                line: line,
                range: contentUTF16,
                isRevealed: active
            )
        )
        emitBlockDelimiter(
            rawRange: contentStart..<trimmedEnd,
            kind: .thematicBreak,
            role: .delimiterRun,
            ownerNodeRange: contentUTF16,
            isActive: active
        )
    }

    private mutating func handlePipeTable(_ node: TSNode) {
        let fullStart = Int(ts_node_start_byte(node))
        let fullEnd = trimTrailingLineBreak(startByte: fullStart, endByte: Int(ts_node_end_byte(node)))
        guard fullStart < fullEnd,
              mapper.intersectsViewport(startByte: fullStart, endByte: fullEnd),
              let fullUTF16 = mapper.utf16Range(forByteStart: fullStart, end: fullEnd)
        else {
            return
        }

        var headerRowRange: UTF16Range?
        var delimiterRowRange: UTF16Range?
        var pipeDelimiterRanges: [UTF16Range] = []
        var columnAlignments: [PipeTableColumnAlignment] = []
        var rows: [PipeTableRowDescriptor] = []
        var rowIndex = 0

        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            let sym = ts_node_symbol(child)
            if sym == blockSymbols.blockContinuation {
                collectBlockquoteMarker(from: child)
                continue
            }

            let rowStart = Int(ts_node_start_byte(child))
            let rawRowEnd = Int(ts_node_end_byte(child))
            let rowEnd = trimTrailingLineBreak(startByte: rowStart, endByte: rawRowEnd)
            let rowVisible = mapper.intersectsViewport(startByte: rowStart, endByte: max(rowStart, rawRowEnd))
            if rowIndex >= PipeTableDescriptor.measuredRowCount, rowStart > mapper.viewportUTF8Range.upperBound.rawValue {
                break
            }

            if sym == blockSymbols.pipeTableHeader {
                if rowStart < rowEnd {
                    headerRowRange = mapper.utf16Range(forByteStart: rowStart, end: rowEnd)
                    if rowVisible {
                        emitClippedSemanticSpan(startByte: rowStart, endByte: rowEnd, kind: .pipeTableHeader)
                    }
                }
                let cells = collectPipeTableDataRow(
                    child,
                    isVisible: rowVisible,
                    pipeRanges: &pipeDelimiterRanges
                )
                if let rowUTF16 = pipeTableRowRange(for: child, rowStart: rowStart, rowEnd: rowEnd) {
                    rows.append(
                        PipeTableRowDescriptor(
                            line: DocumentLineIndex(ts_node_start_point(child).row),
                            kind: .header,
                            range: rowUTF16,
                            cells: cells,
                            isActive: isTableRowOpen(rowUTF16)
                        )
                    )
                }
                rowIndex += 1
            } else if sym == blockSymbols.pipeTableDelimiterRow {
                if rowStart < rowEnd {
                    delimiterRowRange = mapper.utf16Range(forByteStart: rowStart, end: rowEnd)
                    if rowVisible {
                        emitClippedSemanticSpan(startByte: rowStart, endByte: rowEnd, kind: .pipeTableDelimiterRow)
                    }
                }
                columnAlignments = collectPipeTableDelimiterRow(
                    child,
                    isVisible: rowVisible,
                    pipeRanges: &pipeDelimiterRanges
                )
                if let rowUTF16 = pipeTableRowRange(for: child, rowStart: rowStart, rowEnd: rowEnd) {
                    rows.append(
                        PipeTableRowDescriptor(
                            line: DocumentLineIndex(ts_node_start_point(child).row),
                            kind: .delimiter,
                            range: rowUTF16,
                            cells: [],
                            isActive: isTableRowOpen(rowUTF16)
                        )
                    )
                }
                rowIndex += 1
            } else if sym == blockSymbols.pipeTableRow {
                if rowVisible || rowIndex < PipeTableDescriptor.measuredRowCount {
                    let cells = collectPipeTableDataRow(
                        child,
                        isVisible: rowVisible,
                        pipeRanges: &pipeDelimiterRanges
                    )
                    if let rowUTF16 = pipeTableRowRange(for: child, rowStart: rowStart, rowEnd: rowEnd) {
                        rows.append(
                            PipeTableRowDescriptor(
                                line: DocumentLineIndex(ts_node_start_point(child).row),
                                kind: .body,
                                range: rowUTF16,
                                cells: cells,
                                isActive: isTableRowOpen(rowUTF16)
                            )
                        )
                    }
                }
                rowIndex += 1
            }
        }

        guard let resolvedHeaderRange = headerRowRange else {
            return
        }

        pipeTables.append(
            PipeTableDescriptor(
                fullRange: fullUTF16,
                headerRowRange: resolvedHeaderRange,
                delimiterRowRange: delimiterRowRange,
                pipeDelimiterRanges: pipeDelimiterRanges,
                columnAlignments: columnAlignments,
                rows: rows
            )
        )
    }

    private mutating func collectPipeTableDelimiterRow(
        _ rowNode: TSNode,
        isVisible: Bool,
        pipeRanges: inout [UTF16Range]
    ) -> [PipeTableColumnAlignment] {
        var alignments: [PipeTableColumnAlignment] = []
        let count = ts_node_child_count(rowNode)
        for index in 0..<count {
            let child = ts_node_child(rowNode, index)
            let cStart = Int(ts_node_start_byte(child))
            let cEnd = Int(ts_node_end_byte(child))
            if !ts_node_is_named(child) {
                if isVisible,
                   cEnd == cStart + 1,
                   mapper.byte(at: cStart) == 0x7C,
                   let clipped = mapper.clipToViewport(startByte: cStart, endByte: cEnd),
                   let pipeUTF16 = mapper.utf16Range(forByteStart: clipped.lowerBound, end: clipped.upperBound),
                   !pipeUTF16.isEmpty
                {
                    semanticSpans.append(SemanticSpan(range: pipeUTF16, kind: .pipeTablePipe))
                    pipeRanges.append(pipeUTF16)
                }
            } else {
                let sym = ts_node_symbol(child)
                if sym == blockSymbols.blockContinuation {
                    if isVisible && cStart < cEnd {
                        collectBlockquoteMarker(from: child)
                    }
                } else if sym == blockSymbols.pipeTableDelimiterCell {
                    var alignLeft = false
                    var alignRight = false
                    let cellChildCount = ts_node_named_child_count(child)
                    for cellIdx in 0..<cellChildCount {
                        let marker = ts_node_named_child(child, cellIdx)
                        let markerSymbol = ts_node_symbol(marker)
                        if markerSymbol == blockSymbols.pipeTableAlignLeft {
                            alignLeft = true
                        } else if markerSymbol == blockSymbols.pipeTableAlignRight {
                            alignRight = true
                        }
                    }
                    switch (alignLeft, alignRight) {
                    case (true, true):
                        alignments.append(.center)
                    case (true, false):
                        alignments.append(.left)
                    case (false, true):
                        alignments.append(.right)
                    case (false, false):
                        alignments.append(.none)
                    }
                }
            }
        }
        return alignments
    }

    private mutating func collectPipeTableDataRow(
        _ rowNode: TSNode,
        isVisible: Bool,
        pipeRanges: inout [UTF16Range]
    ) -> [PipeTableCellDescriptor] {
        var cells: [PipeTableCellDescriptor] = []
        var previousPipeEnd: Int?
        var sawCellSincePipe = false

        collectPipeTableDataChildren(
            of: rowNode,
            isVisible: isVisible,
            pipeRanges: &pipeRanges,
            cells: &cells,
            previousPipeEnd: &previousPipeEnd,
            sawCellSincePipe: &sawCellSincePipe
        )
        return cells
    }

    private mutating func collectPipeTableDataChildren(
        of parentNode: TSNode,
        isVisible: Bool,
        pipeRanges: inout [UTF16Range],
        cells: inout [PipeTableCellDescriptor],
        previousPipeEnd: inout Int?,
        sawCellSincePipe: inout Bool
    ) {
        let count = ts_node_child_count(parentNode)
        for index in 0..<count {
            let child = ts_node_child(parentNode, index)
            let cStart = Int(ts_node_start_byte(child))
            let cEnd = Int(ts_node_end_byte(child))
            if !ts_node_is_named(child) {
                if cEnd == cStart + 1 && mapper.byte(at: cStart) == 0x7C {
                    recordPipeTableDataPipe(
                        startByte: cStart,
                        endByte: cEnd,
                        isVisible: isVisible,
                        pipeRanges: &pipeRanges,
                        cells: &cells,
                        previousPipeEnd: &previousPipeEnd,
                        sawCellSincePipe: &sawCellSincePipe
                    )
                }
            } else {
                let sym = ts_node_symbol(child)
                if sym == blockSymbols.blockContinuation {
                    if isVisible && cStart < cEnd {
                        collectBlockquoteMarker(from: child)
                    }
                } else if sym == blockSymbols.pipeTableCell {
                    sawCellSincePipe = true
                    if let cellDescriptor = makePipeTableCellDescriptor(startByte: cStart, endByte: cEnd) {
                        cells.append(cellDescriptor)
                    }
                    if isVisible
                        && cStart < cEnd
                        && mapper.intersectsViewport(startByte: cStart, endByte: cEnd)
                    {
                        handleInlineContainer(child)
                    }
                } else if ts_node_is_error(child) {
                    if ts_node_child_count(child) > 0 {
                        collectPipeTableDataChildren(
                            of: child,
                            isVisible: isVisible,
                            pipeRanges: &pipeRanges,
                            cells: &cells,
                            previousPipeEnd: &previousPipeEnd,
                            sawCellSincePipe: &sawCellSincePipe
                        )
                    } else if cStart < cEnd {
                        var byteOffset = cStart
                        while byteOffset < cEnd {
                            if mapper.byte(at: byteOffset) == 0x7C {
                                recordPipeTableDataPipe(
                                    startByte: byteOffset,
                                    endByte: byteOffset + 1,
                                    isVisible: isVisible,
                                    pipeRanges: &pipeRanges,
                                    cells: &cells,
                                    previousPipeEnd: &previousPipeEnd,
                                    sawCellSincePipe: &sawCellSincePipe
                                )
                            }
                            byteOffset += 1
                        }
                    }
                }
            }
        }
    }

    private mutating func recordPipeTableDataPipe(
        startByte: Int,
        endByte: Int,
        isVisible: Bool,
        pipeRanges: inout [UTF16Range],
        cells: inout [PipeTableCellDescriptor],
        previousPipeEnd: inout Int?,
        sawCellSincePipe: inout Bool
    ) {
        if let prevEnd = previousPipeEnd, !sawCellSincePipe {
            if let emptyCell = makePipeTableCellDescriptor(startByte: prevEnd, endByte: startByte) {
                cells.append(emptyCell)
            }
        }
        previousPipeEnd = endByte
        sawCellSincePipe = false
        if isVisible,
           let clipped = mapper.clipToViewport(startByte: startByte, endByte: endByte),
           let pipeUTF16 = mapper.utf16Range(forByteStart: clipped.lowerBound, end: clipped.upperBound),
           !pipeUTF16.isEmpty
        {
            semanticSpans.append(SemanticSpan(range: pipeUTF16, kind: .pipeTablePipe))
            pipeRanges.append(pipeUTF16)
        }
    }

    private func makePipeTableCellDescriptor(startByte: Int, endByte: Int) -> PipeTableCellDescriptor? {
        let clampedEnd = max(startByte, trimTrailingLineBreak(startByte: startByte, endByte: endByte))
        guard let rawUTF16 = mapper.utf16Range(forByteStart: startByte, end: clampedEnd) else {
            return nil
        }
        var contentStart = startByte
        var contentEnd = clampedEnd
        while contentStart < contentEnd,
              let byte = mapper.byte(at: contentStart),
              Self.isSpaceOrTab(byte)
        {
            contentStart += 1
        }
        while contentEnd > contentStart,
              let byte = mapper.byte(at: contentEnd - 1),
              Self.isSpaceOrTab(byte)
        {
            contentEnd -= 1
        }
        let contentUTF16: UTF16Range
        if contentStart < contentEnd,
           let trimmedUTF16 = mapper.utf16Range(forByteStart: contentStart, end: contentEnd)
        {
            contentUTF16 = trimmedUTF16
        } else {
            contentUTF16 = UTF16Range(emptyAt: rawUTF16.lowerBound)
        }
        return PipeTableCellDescriptor(rawRange: rawUTF16, contentRange: contentUTF16)
    }

    private func pipeTableRowRange(for rowNode: TSNode, rowStart: Int, rowEnd: Int) -> UTF16Range? {
        guard rowStart < rowEnd else {
            return nil
        }
        var contentStart = rowStart
        let count = ts_node_named_child_count(rowNode)
        for index in 0..<count {
            let child = ts_node_named_child(rowNode, index)
            if ts_node_symbol(child) == blockSymbols.blockContinuation {
                let contEnd = Int(ts_node_end_byte(child))
                if contEnd > contentStart && contEnd <= rowEnd {
                    contentStart = contEnd
                }
            } else {
                break
            }
        }
        let lineStart = resolveBlockContentStartAfterPrefix(from: contentStart, fallbackStart: contentStart)
        guard lineStart < rowEnd else {
            return mapper.utf16Range(forByteStart: rowStart, end: rowEnd)
        }
        return mapper.utf16Range(forByteStart: lineStart, end: rowEnd)
    }

    private mutating func handleFrontmatter(_ node: TSNode, kind: FrontmatterKind) {
        let fullStart = Int(ts_node_start_byte(node))
        let fullEnd = trimTrailingLineBreak(startByte: fullStart, endByte: Int(ts_node_end_byte(node)))
        guard fullStart < fullEnd,
              mapper.intersectsViewport(startByte: fullStart, endByte: fullEnd),
              let fullUTF16 = mapper.utf16Range(forByteStart: fullStart, end: fullEnd),
              let slice = mapper.sliceBytes(startByte: fullStart, endByte: fullEnd)
        else {
            return
        }

        let baseShift = fullStart - slice.startIndex
        var lineBounds: [(start: Int, end: Int)] = []
        var lineStart = slice.startIndex
        var cursor = slice.startIndex
        while cursor <= slice.endIndex {
            let atEnd = cursor == slice.endIndex
            if atEnd || slice[cursor] == 0x0A {
                var lineEnd = cursor
                if lineEnd > lineStart && slice[lineEnd - 1] == 0x0D {
                    lineEnd -= 1
                }
                lineBounds.append((lineStart, lineEnd))
                lineStart = cursor + 1
            }
            cursor += 1
        }

        guard let firstLine = lineBounds.first,
              firstLine.start < firstLine.end,
              let openingFenceUTF16 = mapper.utf16Range(
                  forByteStart: baseShift + firstLine.start,
                  end: baseShift + firstLine.end
              )
        else {
            return
        }
        emitClippedSemanticSpan(
            startByte: baseShift + firstLine.start,
            endByte: baseShift + firstLine.end,
            kind: .frontmatterFence
        )

        var closingFenceUTF16: UTF16Range?
        var interiorEndIndex = lineBounds.count
        if lineBounds.count > 1, let lastLine = lineBounds.last, lastLine.start < lastLine.end {
            var trimStart = lastLine.start
            var trimEnd = lastLine.end
            while trimStart < trimEnd && Self.isSpaceOrTab(slice[trimStart]) {
                trimStart += 1
            }
            while trimEnd > trimStart && Self.isSpaceOrTab(slice[trimEnd - 1]) {
                trimEnd -= 1
            }
            let isClosingFence: Bool
            if trimEnd - trimStart >= 3 {
                let b0 = slice[trimStart]
                let b1 = slice[trimStart + 1]
                let b2 = slice[trimStart + 2]
                switch kind {
                case .yaml:
                    isClosingFence = (b0 == 0x2D && b1 == 0x2D && b2 == 0x2D)
                        || (b0 == 0x2E && b1 == 0x2E && b2 == 0x2E)
                case .toml:
                    isClosingFence = (b0 == 0x2B && b1 == 0x2B && b2 == 0x2B)
                }
            } else {
                isClosingFence = false
            }

            if isClosingFence {
                closingFenceUTF16 = mapper.utf16Range(
                    forByteStart: baseShift + lastLine.start,
                    end: baseShift + lastLine.end
                )
                emitClippedSemanticSpan(
                    startByte: baseShift + lastLine.start,
                    endByte: baseShift + lastLine.end,
                    kind: .frontmatterFence
                )
                interiorEndIndex = lineBounds.count - 1
            }
        }

        var keyRanges: [UTF16Range] = []
        if interiorEndIndex > 1 {
            for lineIdx in 1..<interiorEndIndex {
                let line = lineBounds[lineIdx]
                var firstNonSpace = line.start
                var lastNonSpaceEnd = line.end
                while firstNonSpace < lastNonSpaceEnd && Self.isSpaceOrTab(slice[firstNonSpace]) {
                    firstNonSpace += 1
                }
                while lastNonSpaceEnd > firstNonSpace && Self.isSpaceOrTab(slice[lastNonSpaceEnd - 1]) {
                    lastNonSpaceEnd -= 1
                }
                guard firstNonSpace < lastNonSpaceEnd else {
                    continue
                }

                let firstByte = slice[firstNonSpace]
                if firstByte == 0x23 {
                    continue
                }

                var keyEndSliceIndex: Int?
                switch kind {
                case .yaml:
                    if firstByte == 0x2D
                        && (firstNonSpace + 1 == lastNonSpaceEnd || Self.isSpaceOrTab(slice[firstNonSpace + 1]))
                    {
                        continue
                    }
                    var idx = firstNonSpace
                    while idx < lastNonSpaceEnd {
                        if slice[idx] == 0x3A
                            && (idx + 1 == lastNonSpaceEnd || Self.isSpaceOrTab(slice[idx + 1]))
                        {
                            var trimmedEnd = idx
                            while trimmedEnd > firstNonSpace && Self.isSpaceOrTab(slice[trimmedEnd - 1]) {
                                trimmedEnd -= 1
                            }
                            if trimmedEnd > firstNonSpace {
                                keyEndSliceIndex = trimmedEnd
                            }
                            break
                        }
                        idx += 1
                    }

                case .toml:
                    if firstByte == 0x5B && slice[lastNonSpaceEnd - 1] == 0x5D {
                        keyEndSliceIndex = lastNonSpaceEnd
                    } else {
                        var idx = firstNonSpace
                        while idx < lastNonSpaceEnd {
                            let byte = slice[idx]
                            if byte == 0x23 {
                                break
                            }
                            if byte == 0x3D {
                                var trimmedEnd = idx
                                while trimmedEnd > firstNonSpace && Self.isSpaceOrTab(slice[trimmedEnd - 1]) {
                                    trimmedEnd -= 1
                                }
                                if trimmedEnd > firstNonSpace {
                                    keyEndSliceIndex = trimmedEnd
                                }
                                break
                            }
                            idx += 1
                        }
                    }
                }

                if let keyEnd = keyEndSliceIndex {
                    let absKeyStart = baseShift + firstNonSpace
                    let absKeyEnd = baseShift + keyEnd
                    emitClippedSemanticSpan(startByte: absKeyStart, endByte: absKeyEnd, kind: .frontmatterKey)
                    if let keyUTF16 = mapper.utf16Range(forByteStart: absKeyStart, end: absKeyEnd) {
                        keyRanges.append(keyUTF16)
                    }
                }
            }
        }

        frontmatter = FrontmatterDescriptor(
            kind: kind,
            fullRange: fullUTF16,
            openingFenceRange: openingFenceUTF16,
            closingFenceRange: closingFenceUTF16,
            keyRanges: keyRanges
        )
    }

    private mutating func collectDirectBlockContinuations(in node: TSNode) {
        let childCount = ts_node_named_child_count(node)
        guard childCount > 0 else {
            return
        }
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            if ts_node_symbol(child) == blockSymbols.blockContinuation {
                collectBlockquoteMarker(from: child)
            }
        }
    }

    private mutating func collectBlockquoteMarker(from node: TSNode) {
        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard nodeStart < nodeEnd, mapper.intersectsViewport(startByte: nodeStart, endByte: nodeEnd) else {
            return
        }
        guard let slice = mapper.sliceBytes(startByte: nodeStart, endByte: nodeEnd) else {
            return
        }

        let startRow = Int(ts_node_start_point(node).row)
        var rowOffset = 0
        var lineStart = slice.startIndex
        var cursor = slice.startIndex

        while cursor <= slice.endIndex {
            let atEnd = cursor == slice.endIndex
            if atEnd || slice[cursor] == 0x0A {
                var lineEnd = cursor
                if lineEnd > lineStart && slice[lineEnd - 1] == 0x0D {
                    lineEnd -= 1
                }
                if lineStart < lineEnd {
                    var firstGT: Int?
                    var lastGT: Int?
                    var gtCount = 0
                    var idx = lineStart
                    while idx < lineEnd {
                        if slice[idx] == 0x3E {
                            if firstGT == nil {
                                firstGT = idx
                            }
                            lastGT = idx
                            gtCount += 1
                        }
                        idx += 1
                    }
                    if let first = firstGT, let last = lastGT, gtCount > 0 {
                        let baseShift = nodeStart - slice.startIndex
                        let prefixStart = baseShift + lineStart
                        let markerStart = baseShift + first
                        let markerEnd = baseShift + last + 1
                        var prefixEnd = markerEnd
                        if last + 1 < lineEnd && Self.isSpaceOrTab(slice[last + 1]) {
                            prefixEnd = markerEnd + 1
                        }
                        if mapper.intersectsViewport(startByte: prefixStart, endByte: prefixEnd) {
                            blockquoteFragments.append(
                                RawBlockquoteMarkerFragment(
                                    line: startRow + rowOffset,
                                    markerStartByte: markerStart,
                                    markerEndByte: markerEnd,
                                    prefixStartByte: prefixStart,
                                    prefixEndByte: prefixEnd,
                                    depth: gtCount
                                )
                            )
                        }
                    }
                }
                rowOffset += 1
                lineStart = cursor + 1
            }
            cursor += 1
        }
    }

    private mutating func finalizeBlockquoteHangingMarkers() {
        guard !blockquoteFragments.isEmpty else {
            return
        }
        blockquoteFragments.sort { lhs, rhs in
            if lhs.line != rhs.line {
                return lhs.line < rhs.line
            }
            if lhs.prefixStartByte != rhs.prefixStartByte {
                return lhs.prefixStartByte < rhs.prefixStartByte
            }
            return lhs.prefixEndByte < rhs.prefixEndByte
        }

        var current = blockquoteFragments[0]
        for index in 1..<blockquoteFragments.count {
            let next = blockquoteFragments[index]
            if next.line == current.line && canCoalesceBlockquoteGap(from: current.prefixEndByte, to: next.prefixStartByte) {
                if next.prefixEndByte <= current.prefixEndByte && next.markerStartByte >= current.markerStartByte {
                    continue
                }
                current = RawBlockquoteMarkerFragment(
                    line: current.line,
                    markerStartByte: min(current.markerStartByte, next.markerStartByte),
                    markerEndByte: max(current.markerEndByte, next.markerEndByte),
                    prefixStartByte: current.prefixStartByte,
                    prefixEndByte: max(current.prefixEndByte, next.prefixEndByte),
                    depth: current.depth + next.depth
                )
            } else {
                appendBlockquoteMarker(current)
                current = next
            }
        }
        appendBlockquoteMarker(current)
    }

    private func canCoalesceBlockquoteGap(from previousEnd: Int, to nextStart: Int) -> Bool {
        if nextStart <= previousEnd {
            return true
        }
        var cursor = previousEnd
        while cursor < nextStart {
            guard let byte = mapper.byte(at: cursor), Self.isSpaceOrTab(byte) else {
                return false
            }
            cursor += 1
        }
        return true
    }

    private mutating func appendBlockquoteMarker(_ fragment: RawBlockquoteMarkerFragment) {
        guard let lineIndex = DocumentLineIndex(exact: fragment.line),
              let markerUTF16 = mapper.utf16Range(
                  forByteStart: fragment.markerStartByte,
                  end: fragment.markerEndByte
              ),
              let prefixUTF16 = mapper.utf16Range(
                  forByteStart: fragment.prefixStartByte,
                  end: fragment.prefixEndByte
              )
        else {
            return
        }
        let displayText: String
        if fragment.depth >= 1 && fragment.depth <= Self.blockquoteDisplayTexts.count {
            displayText = Self.blockquoteDisplayTexts[fragment.depth - 1]
        } else {
            displayText = Array(repeating: ">", count: fragment.depth).joined(separator: " ")
        }
        hangingMarkers.append(
            HangingMarginMarker(
                line: lineIndex,
                kind: .blockquote(depth: fragment.depth),
                markerRange: markerUTF16,
                prefixRange: prefixUTF16,
                displayText: displayText
            )
        )
    }

    private mutating func handleInlineContainer(_ blockNode: TSNode) {
        collectDirectBlockContinuations(in: blockNode)

        let descriptor = InlineNodeDescriptor.from(blockInlineNode: blockNode)
        guard !descriptor.byteRange.isEmpty else {
            return
        }

        let allowedRanges = absoluteIncludedRanges(for: descriptor)
        guard !allowedRanges.isEmpty else {
            return
        }

        engine.withInlineRoot(for: descriptor) { inlineRoot in
            visitInlineChildren(
                of: inlineRoot,
                allowedRanges: allowedRanges,
                inheritedActivationRange: nil
            )
        }
    }

    private func absoluteIncludedRanges(for descriptor: InlineNodeDescriptor) -> [Range<Int>] {
        let base = descriptor.byteRange.lowerBound.rawValue
        let end = descriptor.byteRange.upperBound.rawValue
        if descriptor.relativeIncludedRanges.isEmpty {
            return base < end ? [base..<end] : []
        }
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(descriptor.relativeIncludedRanges.count)
        for rel in descriptor.relativeIncludedRanges {
            let absStart = base + rel.byteRange.lowerBound.rawValue
            let absEnd = base + rel.byteRange.upperBound.rawValue
            if absStart < absEnd {
                ranges.append(absStart..<absEnd)
            }
        }
        return ranges
    }

    private mutating func visitInlineChildren(
        of parent: TSNode,
        allowedRanges: [Range<Int>],
        inheritedActivationRange: UTF16Range?
    ) {
        let count = ts_node_named_child_count(parent)
        guard count > 0 else {
            return
        }
        for index in 0..<count {
            let child = ts_node_named_child(parent, index)
            visitInlineNode(
                child,
                allowedRanges: allowedRanges,
                inheritedActivationRange: inheritedActivationRange
            )
        }
    }

    private mutating func visitInlineNode(
        _ node: TSNode,
        allowedRanges: [Range<Int>],
        inheritedActivationRange: UTF16Range?
    ) {
        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard nodeStart < nodeEnd, mapper.intersectsViewport(startByte: nodeStart, endByte: nodeEnd) else {
            return
        }

        let symbol = ts_node_symbol(node)

        if symbol == inlineSymbols.backslashEscape {
            handleBackslashEscapeNode(node, allowedRanges: allowedRanges)
            return
        }
        if symbol == inlineSymbols.uriAutolink || symbol == inlineSymbols.emailAutolink {
            handleAutolinkNode(node, allowedRanges: allowedRanges)
            return
        }
        if symbol == inlineSymbols.emphasis {
            handleEmphasisNode(
                node,
                delimiterKind: .emphasis,
                semanticKind: .emphasis,
                allowedRanges: allowedRanges,
                inheritedActivationRange: inheritedActivationRange
            )
            return
        }
        if symbol == inlineSymbols.strongEmphasis {
            handleEmphasisNode(
                node,
                delimiterKind: .strongEmphasis,
                semanticKind: .strongEmphasis,
                allowedRanges: allowedRanges,
                inheritedActivationRange: inheritedActivationRange
            )
            return
        }
        if symbol == inlineSymbols.strikethrough {
            handleStrikethroughNode(
                node,
                allowedRanges: allowedRanges,
                inheritedActivationRange: inheritedActivationRange
            )
            return
        }
        if symbol == inlineSymbols.codeSpan {
            handleCodeSpanNode(
                node,
                allowedRanges: allowedRanges,
                inheritedActivationRange: inheritedActivationRange
            )
            return
        }
        if symbol == inlineSymbols.inlineLink {
            handleLinkNode(node, allowedRanges: allowedRanges)
            return
        }
        if symbol == inlineSymbols.fullReferenceLink
            || symbol == inlineSymbols.collapsedReferenceLink
            || symbol == inlineSymbols.shortcutLink
        {
            // Without a definition it is text in brackets, such as `matrix[i][j]`.
            if isDefined(node, allowedRanges: allowedRanges) {
                handleLinkNode(node, allowedRanges: allowedRanges)
            } else {
                visitInlineChildren(of: node, allowedRanges: allowedRanges, inheritedActivationRange: nil)
            }
            return
        }
        if symbol == inlineSymbols.image {
            handleImageNode(node, allowedRanges: allowedRanges)
            return
        }
        visitInlineChildren(of: node, allowedRanges: allowedRanges, inheritedActivationRange: nil)
    }

    private mutating func handleEmphasisNode(
        _ node: TSNode,
        delimiterKind: ConcealedDelimiterKind,
        semanticKind: SemanticSpanKind,
        allowedRanges: [Range<Int>],
        inheritedActivationRange: UTF16Range?
    ) {
        guard let split = extractDelimiterPair(
            of: node,
            delimiterSymbol: inlineSymbols.emphasisDelimiter
        ) else {
            visitInlineChildren(of: node, allowedRanges: allowedRanges, inheritedActivationRange: nil)
            return
        }

        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard let nodeUTF16 = mapper.utf16Range(forByteStart: nodeStart, end: nodeEnd) else {
            return
        }
        let effectiveOwner = inheritedActivationRange ?? nodeUTF16
        let active = isSelectionActive(for: effectiveOwner)

        emitDelimiter(
            rawRange: split.openingRange,
            kind: delimiterKind,
            role: .openingDelimiter,
            ownerNodeRange: effectiveOwner,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitDelimiter(
            rawRange: split.closingRange,
            kind: delimiterKind,
            role: .closingDelimiter,
            ownerNodeRange: effectiveOwner,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitClippedSemanticSpan(
            startByte: split.openingRange.upperBound,
            endByte: split.closingRange.lowerBound,
            kind: semanticKind
        )

        visitInteriorChildren(
            of: node,
            interiorStartIndex: split.firstInteriorChildIndex,
            interiorEndIndex: split.lastInteriorChildIndex,
            interiorByteStart: split.openingRange.upperBound,
            interiorByteEnd: split.closingRange.lowerBound,
            effectiveOwner: effectiveOwner,
            allowedRanges: allowedRanges
        )
    }

    private mutating func handleStrikethroughNode(
        _ node: TSNode,
        allowedRanges: [Range<Int>],
        inheritedActivationRange: UTF16Range?
    ) {
        guard let outerSplit = extractDelimiterPair(
            of: node,
            delimiterSymbol: inlineSymbols.emphasisDelimiter
        ) else {
            visitInlineChildren(of: node, allowedRanges: allowedRanges, inheritedActivationRange: nil)
            return
        }

        // `tree-sitter-markdown-inline` parses `~~text~~` as nested `strikethrough` nodes, each
        // owning a 1-byte `~` `emphasis_delimiter`. Coalesce directly wrapped layers into one span.
        let openStart = outerSplit.openingRange.lowerBound
        var openEnd = outerSplit.openingRange.upperBound
        var closeStart = outerSplit.closingRange.lowerBound
        let closeEnd = outerSplit.closingRange.upperBound
        var innermost = node
        var innermostSplit = outerSplit

        while innermostSplit.firstInteriorChildIndex == innermostSplit.lastInteriorChildIndex {
            let soleChild = ts_node_named_child(innermost, innermostSplit.firstInteriorChildIndex)
            guard ts_node_symbol(soleChild) == inlineSymbols.strikethrough,
                  Int(ts_node_start_byte(soleChild)) == openEnd,
                  Int(ts_node_end_byte(soleChild)) == closeStart,
                  let innerSplit = extractDelimiterPair(
                      of: soleChild,
                      delimiterSymbol: inlineSymbols.emphasisDelimiter
                  ),
                  innerSplit.openingRange.lowerBound == openEnd,
                  innerSplit.closingRange.upperBound == closeStart
            else {
                break
            }
            openEnd = innerSplit.openingRange.upperBound
            closeStart = innerSplit.closingRange.lowerBound
            innermost = soleChild
            innermostSplit = innerSplit
        }

        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard let nodeUTF16 = mapper.utf16Range(forByteStart: nodeStart, end: nodeEnd) else {
            return
        }
        let effectiveOwner = inheritedActivationRange ?? nodeUTF16
        let active = isSelectionActive(for: effectiveOwner)

        emitDelimiter(
            rawRange: openStart..<openEnd,
            kind: .strikethrough,
            role: .openingDelimiter,
            ownerNodeRange: effectiveOwner,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitDelimiter(
            rawRange: closeStart..<closeEnd,
            kind: .strikethrough,
            role: .closingDelimiter,
            ownerNodeRange: effectiveOwner,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitClippedSemanticSpan(
            startByte: openEnd,
            endByte: closeStart,
            kind: .strikethrough
        )

        visitInteriorChildren(
            of: innermost,
            interiorStartIndex: innermostSplit.firstInteriorChildIndex,
            interiorEndIndex: innermostSplit.lastInteriorChildIndex,
            interiorByteStart: openEnd,
            interiorByteEnd: closeStart,
            effectiveOwner: effectiveOwner,
            allowedRanges: allowedRanges
        )
    }

    private mutating func handleCodeSpanNode(
        _ node: TSNode,
        allowedRanges: [Range<Int>],
        inheritedActivationRange: UTF16Range?
    ) {
        guard let split = extractDelimiterPair(
            of: node,
            delimiterSymbol: inlineSymbols.codeSpanDelimiter
        ) else {
            return
        }

        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard let nodeUTF16 = mapper.utf16Range(forByteStart: nodeStart, end: nodeEnd) else {
            return
        }
        let effectiveOwner = inheritedActivationRange ?? nodeUTF16
        let active = isSelectionActive(for: effectiveOwner)

        emitDelimiter(
            rawRange: split.openingRange,
            kind: .codeSpan,
            role: .openingDelimiter,
            ownerNodeRange: effectiveOwner,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitDelimiter(
            rawRange: split.closingRange,
            kind: .codeSpan,
            role: .closingDelimiter,
            ownerNodeRange: effectiveOwner,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitClippedSemanticSpan(
            startByte: split.openingRange.upperBound,
            endByte: split.closingRange.lowerBound,
            kind: .codeSpan
        )
    }

    private mutating func isDefined(_ reference: TSNode, allowedRanges: [Range<Int>]) -> Bool {
        guard let label = LinkMarkup.label(ofReference: reference) else {
            return false
        }
        let index = references ?? LinkReferenceDefinitionIndex(engine: engine)
        references = index
        let included = allowedRanges.compactMap { LinkMarkup.byteRange($0.lowerBound, $0.upperBound) }
        return index.definition(forLabel: LinkMarkup.text(of: label, in: engine.buffer, within: included)) != nil
    }

    private mutating func handleLinkNode(_ node: TSNode, allowedRanges: [Range<Int>]) {
        var linkTextNode: TSNode?
        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            if ts_node_symbol(child) == inlineSymbols.linkText {
                linkTextNode = child
                break
            }
        }

        guard let linkText = linkTextNode else {
            return
        }

        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        let textStart = Int(ts_node_start_byte(linkText))
        let textEnd = Int(ts_node_end_byte(linkText))
        guard textStart < textEnd, nodeStart < textStart, textEnd < nodeEnd else {
            return
        }
        guard let ownerUTF16 = mapper.utf16Range(forByteStart: nodeStart, end: nodeEnd) else {
            return
        }

        let active = isSelectionActive(for: ownerUTF16)
        emitDelimiter(
            rawRange: nodeStart..<textStart,
            kind: .linkOpening,
            role: .openingDelimiter,
            ownerNodeRange: ownerUTF16,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitDelimiter(
            rawRange: textEnd..<nodeEnd,
            kind: .linkClosing,
            role: .closingDelimiter,
            ownerNodeRange: ownerUTF16,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitClippedSemanticSpan(startByte: textStart, endByte: textEnd, kind: .link)

        visitInlineChildren(of: linkText, allowedRanges: allowedRanges, inheritedActivationRange: nil)
    }

    private mutating func handleImageNode(_ node: TSNode, allowedRanges: [Range<Int>]) {
        var descriptionNode: TSNode?
        let childCount = ts_node_named_child_count(node)
        for index in 0..<childCount {
            let child = ts_node_named_child(node, index)
            if ts_node_symbol(child) == inlineSymbols.imageDescription {
                descriptionNode = child
                break
            }
        }

        guard let desc = descriptionNode else {
            return
        }

        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        let descStart = Int(ts_node_start_byte(desc))
        let descEnd = Int(ts_node_end_byte(desc))
        let isInline = descEnd + 1 < nodeEnd && mapper.byte(at: descEnd + 1) == UInt8(ascii: "(")
        guard descStart < descEnd, nodeStart < descStart, isInline || isDefined(node, allowedRanges: allowedRanges) else {
            visitInlineChildren(of: desc, allowedRanges: allowedRanges, inheritedActivationRange: nil)
            return
        }
        guard let ownerUTF16 = mapper.utf16Range(forByteStart: nodeStart, end: nodeEnd) else {
            return
        }

        let active = isSelectionActive(for: ownerUTF16)
        emitDelimiter(
            rawRange: nodeStart..<descStart,
            kind: .imageOpening,
            role: .openingDelimiter,
            ownerNodeRange: ownerUTF16,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitDelimiter(
            rawRange: descEnd..<nodeEnd,
            kind: .imageClosing,
            role: .closingDelimiter,
            ownerNodeRange: ownerUTF16,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitClippedSemanticSpan(startByte: descStart, endByte: descEnd, kind: .image)

        visitInlineChildren(of: desc, allowedRanges: allowedRanges, inheritedActivationRange: nil)
    }

    private mutating func handleAutolinkNode(_ node: TSNode, allowedRanges: [Range<Int>]) {
        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard nodeEnd - nodeStart >= 3,
              mapper.byte(at: nodeStart) == 0x3C,
              mapper.byte(at: nodeEnd - 1) == 0x3E,
              let ownerUTF16 = mapper.utf16Range(forByteStart: nodeStart, end: nodeEnd)
        else {
            return
        }

        let active = isSelectionActive(for: ownerUTF16)
        emitDelimiter(
            rawRange: nodeStart..<(nodeStart + 1),
            kind: .autolinkOpening,
            role: .openingDelimiter,
            ownerNodeRange: ownerUTF16,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitDelimiter(
            rawRange: (nodeEnd - 1)..<nodeEnd,
            kind: .autolinkClosing,
            role: .closingDelimiter,
            ownerNodeRange: ownerUTF16,
            isActive: active,
            allowedRanges: allowedRanges
        )
        emitClippedSemanticSpan(startByte: nodeStart + 1, endByte: nodeEnd - 1, kind: .link)
    }

    private mutating func handleBackslashEscapeNode(_ node: TSNode, allowedRanges: [Range<Int>]) {
        let nodeStart = Int(ts_node_start_byte(node))
        let nodeEnd = Int(ts_node_end_byte(node))
        guard nodeEnd - nodeStart >= 2,
              mapper.byte(at: nodeStart) == 0x5C,
              let ownerUTF16 = mapper.utf16Range(forByteStart: nodeStart, end: nodeEnd)
        else {
            return
        }

        let active = isSelectionActive(for: ownerUTF16)
        emitDelimiter(
            rawRange: nodeStart..<(nodeStart + 1),
            kind: .backslashEscape,
            role: .openingDelimiter,
            ownerNodeRange: ownerUTF16,
            isActive: active,
            allowedRanges: allowedRanges
        )
    }

    private mutating func visitInteriorChildren(
        of parent: TSNode,
        interiorStartIndex: UInt32,
        interiorEndIndex: UInt32,
        interiorByteStart: Int,
        interiorByteEnd: Int,
        effectiveOwner: UTF16Range,
        allowedRanges: [Range<Int>]
    ) {
        guard interiorStartIndex <= interiorEndIndex else {
            return
        }
        let isSingleChild = interiorStartIndex == interiorEndIndex
        for idx in interiorStartIndex...interiorEndIndex {
            let child = ts_node_named_child(parent, idx)
            var propagated: UTF16Range?
            if isSingleChild {
                let childSym = ts_node_symbol(child)
                let isFlushFormat = childSym == inlineSymbols.emphasis
                    || childSym == inlineSymbols.strongEmphasis
                    || childSym == inlineSymbols.strikethrough
                if isFlushFormat,
                   Int(ts_node_start_byte(child)) == interiorByteStart,
                   Int(ts_node_end_byte(child)) == interiorByteEnd
                {
                    propagated = effectiveOwner
                }
            }
            visitInlineNode(
                child,
                allowedRanges: allowedRanges,
                inheritedActivationRange: propagated
            )
        }
    }

    private struct DelimiterSplit {
        let openingRange: Range<Int>
        let closingRange: Range<Int>
        let firstInteriorChildIndex: UInt32
        let lastInteriorChildIndex: UInt32
    }

    private func extractDelimiterPair(
        of node: TSNode,
        delimiterSymbol: TSSymbol
    ) -> DelimiterSplit? {
        let count = ts_node_named_child_count(node)
        guard count >= 2 else {
            return nil
        }

        let firstChild = ts_node_named_child(node, 0)
        guard ts_node_symbol(firstChild) == delimiterSymbol else {
            return nil
        }
        let openStart = Int(ts_node_start_byte(firstChild))
        var openEnd = Int(ts_node_end_byte(firstChild))
        var firstInterior: UInt32 = 1

        while firstInterior < count - 1 {
            let next = ts_node_named_child(node, firstInterior)
            guard ts_node_symbol(next) == delimiterSymbol,
                  Int(ts_node_start_byte(next)) == openEnd
            else {
                break
            }
            openEnd = Int(ts_node_end_byte(next))
            firstInterior += 1
        }

        let lastChild = ts_node_named_child(node, count - 1)
        guard ts_node_symbol(lastChild) == delimiterSymbol else {
            return nil
        }
        var closeStart = Int(ts_node_start_byte(lastChild))
        let closeEnd = Int(ts_node_end_byte(lastChild))
        var lastInterior: Int = Int(count) - 2

        while lastInterior >= Int(firstInterior) {
            let prev = ts_node_named_child(node, UInt32(lastInterior))
            guard ts_node_symbol(prev) == delimiterSymbol,
                  Int(ts_node_end_byte(prev)) == closeStart
            else {
                break
            }
            closeStart = Int(ts_node_start_byte(prev))
            lastInterior -= 1
        }

        guard openStart < openEnd, closeStart < closeEnd, openEnd <= closeStart else {
            return nil
        }

        let clampedLastInterior = lastInterior >= Int(firstInterior) ? UInt32(lastInterior) : 0
        let adjustedFirstInterior = lastInterior >= Int(firstInterior) ? firstInterior : 1

        return DelimiterSplit(
            openingRange: openStart..<openEnd,
            closingRange: closeStart..<closeEnd,
            firstInteriorChildIndex: adjustedFirstInterior,
            lastInteriorChildIndex: clampedLastInterior
        )
    }

    private mutating func emitBlockDelimiter(
        rawRange: Range<Int>,
        kind: ConcealedDelimiterKind,
        role: AtomicSkipRole,
        ownerNodeRange: UTF16Range,
        isActive: Bool
    ) {
        emitDelimiter(
            rawRange: rawRange,
            kind: kind,
            role: role,
            ownerNodeRange: ownerNodeRange,
            isActive: isActive,
            allowedRanges: [rawRange]
        )
    }

    private mutating func emitDelimiter(
        rawRange: Range<Int>,
        kind: ConcealedDelimiterKind,
        role: AtomicSkipRole,
        ownerNodeRange: UTF16Range,
        isActive: Bool,
        allowedRanges: [Range<Int>]
    ) {
        guard rawRange.lowerBound < rawRange.upperBound else {
            return
        }

        for allowed in allowedRanges {
            let start = max(rawRange.lowerBound, allowed.lowerBound)
            let end = min(rawRange.upperBound, allowed.upperBound)
            guard start < end, let clipped = mapper.clipToViewport(startByte: start, endByte: end) else {
                continue
            }

            let baseUTF8 = mapper.viewportUTF8Range.lowerBound.rawValue
            var segStart = clipped.lowerBound
            var cursor = clipped.lowerBound
            while cursor <= clipped.upperBound {
                let atEnd = cursor == clipped.upperBound
                let isLineBreak = !atEnd && Self.isLineBreak(mapper.viewportBytes[cursor - baseUTF8])
                if atEnd || isLineBreak {
                    if segStart < cursor,
                       let utf16 = mapper.utf16Range(forByteStart: segStart, end: cursor)
                    {
                        let span = ConcealedSpan(
                            range: utf16,
                            kind: kind,
                            ownerNodeRange: ownerNodeRange
                        )
                        if isActive {
                            revealedSpans.append(span)
                        } else {
                            rawConcealed.append(
                                RawConcealedEntry(
                                    byteRange: segStart..<cursor,
                                    span: span,
                                    role: role
                                )
                            )
                        }
                    }
                    segStart = cursor + 1
                }
                cursor += 1
            }
        }
    }

    private mutating func emitClippedSemanticSpan(
        startByte: Int,
        endByte: Int,
        kind: SemanticSpanKind
    ) {
        guard let clipped = mapper.clipToViewport(startByte: startByte, endByte: endByte),
              let utf16 = mapper.utf16Range(forByteStart: clipped.lowerBound, end: clipped.upperBound),
              !utf16.isEmpty
        else {
            return
        }
        semanticSpans.append(SemanticSpan(range: utf16, kind: kind))
    }

    private func isTableRowOpen(_ row: UTF16Range) -> Bool {
        switch openTableRow {
        case .atCaret:
            return selection?.isEmpty == true && isSelectionActive(for: row)
        case .at(let offset):
            return row.lowerBound <= offset && offset <= row.upperBound
        case .none:
            return false
        }
    }

    @inline(__always)
    private func isSelectionActive(for ownerRange: UTF16Range) -> Bool {
        guard let selection else {
            return false
        }
        if selection.isEmpty {
            let caret = selection.lowerBound
            return ownerRange.lowerBound <= caret && caret <= ownerRange.upperBound
        }
        return selection.lowerBound < ownerRange.upperBound
            && selection.upperBound > ownerRange.lowerBound
    }

    private func trimTrailingLineBreak(startByte: Int, endByte: Int) -> Int {
        var end = endByte
        if end > startByte, mapper.byte(at: end - 1) == 0x0A {
            end -= 1
        }
        if end > startByte, mapper.byte(at: end - 1) == 0x0D {
            end -= 1
        }
        return end
    }

    private func trimLeadingHorizontalWhitespace(startByte: Int, endByte: Int) -> Int {
        var start = startByte
        while start < endByte, let b = mapper.byte(at: start), Self.isSpaceOrTab(b) {
            start += 1
        }
        return start < endByte ? start : startByte
    }

    private func trimWhitespaceAndLineBreaks(startByte: Int, endByte: Int) -> (Int, Int)? {
        var start = startByte
        var end = endByte
        while start < end, let b = mapper.byte(at: start), Self.isWhitespaceOrLineBreak(b) {
            start += 1
        }
        while end > start, let b = mapper.byte(at: end - 1), Self.isWhitespaceOrLineBreak(b) {
            end -= 1
        }
        guard start < end else {
            return nil
        }
        return (start, end)
    }

    @inline(__always)
    private static func isSpaceOrTab(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09
    }

    @inline(__always)
    private static func isLineBreak(_ byte: UInt8) -> Bool {
        byte == 0x0A || byte == 0x0D
    }

    @inline(__always)
    private static func isWhitespaceOrLineBreak(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}
