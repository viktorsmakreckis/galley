import CTreeSitter

enum MarkdownRichTextExtractor {
    private struct Context {
        let engine: DualGrammarEngine
        let selection: UTF8ByteRange
        var referenceIndex: LinkReferenceDefinitionIndex?

        mutating func lookupReference(_ rawLabel: String) -> LinkReferenceDefinition? {
            let index = referenceIndex ?? LinkReferenceDefinitionIndex(engine: engine)
            referenceIndex = index
            return index.definition(forLabel: rawLabel)
        }

        mutating func extractDocumentBlocks() -> [RichTextBlock] {
            var blocks: [RichTextBlock] = []
            engine.withBlockTree { blockTree in
                let root = blockTree.rootNode()
                let cursor = SyntaxCursor(node: root)
                extractContainerChildren(cursor: cursor, into: &blocks)
            }
            return blocks
        }

        private mutating func extractContainerChildren(
            cursor: SyntaxCursor,
            into blocks: inout [RichTextBlock]
        ) {
            guard cursor.gotoFirstChild(forByte: selection.lowerBound) >= 0 else {
                return
            }
            while true {
                let child = cursor.currentNode
                let childStart = Int(ts_node_start_byte(child))
                if childStart >= selection.upperBound.rawValue {
                    break
                }
                let childEnd = Int(ts_node_end_byte(child))
                if childEnd > selection.lowerBound.rawValue && ts_node_is_named(child) {
                    if SyntaxNode.isType(child, "section") {
                        extractContainerChildren(cursor: cursor, into: &blocks)
                    } else {
                        extractBlock(child, into: &blocks)
                    }
                }
                if !cursor.gotoNextSibling() {
                    break
                }
            }
            _ = cursor.gotoParent()
        }

        private mutating func extractBlock(_ node: TSNode, into blocks: inout [RichTextBlock]) {
            if SyntaxNode.isType(node, "section") {
                let cursor = SyntaxCursor(node: node)
                extractContainerChildren(cursor: cursor, into: &blocks)
                return
            }

            if SyntaxNode.isType(node, "atx_heading") {
                if let block = extractATXHeading(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "setext_heading") {
                if let block = extractSetextHeading(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "paragraph") {
                if let block = extractParagraph(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "fenced_code_block") {
                if let block = extractFencedCodeBlock(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "indented_code_block") {
                if let block = extractIndentedCodeBlock(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "block_quote") {
                if let block = extractBlockQuote(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "list") {
                if let block = extractList(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "thematic_break") {
                blocks.append(.thematicBreak)
                return
            }

            if SyntaxNode.isType(node, "pipe_table") {
                if let block = extractPipeTable(node) {
                    blocks.append(block)
                }
                return
            }

            if SyntaxNode.isType(node, "html_block") {
                if let block = extractHTMLBlock(node) {
                    blocks.append(block)
                }
                return
            }
        }

        private mutating func extractATXHeading(_ node: TSNode) -> RichTextBlock? {
            var level: Int?
            var inlineNode: TSNode?

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if let detected = atxLevel(for: child) {
                    level = detected
                } else if SyntaxNode.isType(child, "inline") {
                    inlineNode = child
                }
            }

            guard let headingLevel = level, let inlineNode else {
                return nil
            }

            let trimmedRange = trimATXHeadingRange(SyntaxNode.byteRange(of: inlineNode))
            guard let clipped = intersect(trimmedRange, selection) else {
                return nil
            }
            let inlines = extractInlineNode(inlineNode, clipRange: clipped)
            guard !inlines.isEmpty else {
                return nil
            }
            return .heading(level: headingLevel, content: inlines)
        }

        private mutating func extractSetextHeading(_ node: TSNode) -> RichTextBlock? {
            var level: Int?
            var paragraphNode: TSNode?

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "setext_h1_underline") {
                    level = 1
                } else if SyntaxNode.isType(child, "setext_h2_underline") {
                    level = 2
                } else if SyntaxNode.isType(child, "paragraph") {
                    paragraphNode = child
                }
            }

            guard let headingLevel = level, let paragraphNode else {
                return nil
            }

            var inlineNode: TSNode?
            let pCount = ts_node_named_child_count(paragraphNode)
            for idx in 0..<pCount {
                let child = ts_node_named_child(paragraphNode, idx)
                if SyntaxNode.isType(child, "inline") {
                    inlineNode = child
                    break
                }
            }

            guard let inlineNode else {
                return nil
            }

            let trimmedRange = trimOuterWhitespaceAndLineBreaks(SyntaxNode.byteRange(of: inlineNode))
            guard let clipped = intersect(trimmedRange, selection) else {
                return nil
            }
            let inlines = extractInlineNode(inlineNode, clipRange: clipped)
            guard !inlines.isEmpty else {
                return nil
            }
            return .heading(level: headingLevel, content: inlines)
        }

        private mutating func extractParagraph(_ node: TSNode) -> RichTextBlock? {
            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "inline") {
                    let inlineRange = SyntaxNode.byteRange(of: child)
                    guard let clipped = intersect(inlineRange, selection) else {
                        return nil
                    }
                    let inlines = extractInlineNode(child, clipRange: clipped)
                    guard !inlines.isEmpty else {
                        return nil
                    }
                    return .paragraph(inlines)
                }
            }
            return nil
        }

        private func extractFencedCodeBlock(_ node: TSNode) -> RichTextBlock? {
            var openDelimiter: TSNode?
            var infoNode: TSNode?
            var contentNode: TSNode?

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if openDelimiter == nil && SyntaxNode.isType(child, "fenced_code_block_delimiter") {
                    openDelimiter = child
                } else if SyntaxNode.isType(child, "info_string") {
                    infoNode = child
                } else if SyntaxNode.isType(child, "code_fence_content") {
                    contentNode = child
                }
            }

            let language = infoNode.flatMap { extractCodeLanguage($0) }

            guard let contentNode else {
                return .codeBlock(language: language, code: "")
            }

            let contentStart = Int(ts_node_start_byte(contentNode))
            let contentEnd = Int(ts_node_end_byte(contentNode))
            guard contentEnd > selection.lowerBound.rawValue && contentStart < selection.upperBound.rawValue else {
                return nil
            }

            let fenceIndent = openDelimiter.map { computeFenceIndent(for: $0, blockStart: Int(ts_node_start_byte(node))) } ?? 0
            let segments = LinkMarkup.segments(of: contentNode, in: engine.buffer)
            var outBytes = extractCodeLines(
                segments: segments,
                stripMode: .upToSpaces(fenceIndent),
                selection: selection
            )

            if selection.upperBound.rawValue >= contentEnd, outBytes.last == 0x0A {
                outBytes.removeLast()
            }

            return .codeBlock(language: language, code: String(decoding: outBytes, as: UTF8.self))
        }

        private func computeFenceIndent(for openDelimiter: TSNode, blockStart: Int) -> Int {
            let delimiterStart = Int(ts_node_start_byte(openDelimiter))
            var scan = delimiterStart
            var spaces = 0
            while scan > blockStart && spaces < 3 {
                scan -= 1
                guard let offset = UTF8ByteOffset(exact: scan),
                      let byte = engine.buffer.byte(at: offset)
                else {
                    break
                }
                if byte == 0x20 {
                    spaces += 1
                } else {
                    break
                }
            }
            return spaces
        }

        private func extractCodeLanguage(_ infoNode: TSNode) -> String? {
            let count = ts_node_named_child_count(infoNode)
            for idx in 0..<count {
                let child = ts_node_named_child(infoNode, idx)
                if SyntaxNode.isType(child, "language") {
                    let raw = LinkMarkup.text(of: child, in: engine.buffer)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let unescaped = LinkMarkup.unescape(raw)
                    return unescaped.isEmpty ? nil : unescaped
                }
            }
            let raw = LinkMarkup.text(of: infoNode, in: engine.buffer)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                return nil
            }
            let token = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            let unescaped = LinkMarkup.unescape(token)
            return unescaped.isEmpty ? nil : unescaped
        }

        private func extractIndentedCodeBlock(_ node: TSNode) -> RichTextBlock? {
            let nodeEnd = Int(ts_node_end_byte(node))
            let segments = LinkMarkup.segments(of: node, in: engine.buffer)
            var outBytes = extractCodeLines(
                segments: segments,
                stripMode: .indentedCodeColumns(4),
                selection: selection
            )
            if selection.upperBound.rawValue >= nodeEnd {
                while !outBytes.isEmpty {
                    if outBytes.last == 0x0A {
                        outBytes.removeLast()
                    }
                    var lineStart = outBytes.count
                    while lineStart > 0 && outBytes[lineStart - 1] != 0x0A {
                        lineStart -= 1
                    }
                    if lineStart < outBytes.count
                        && outBytes[lineStart..<outBytes.count].allSatisfy({ $0 == 0x20 || $0 == 0x09 })
                    {
                        outBytes.removeSubrange(lineStart..<outBytes.count)
                        continue
                    }
                    if outBytes.last != 0x0A {
                        break
                    }
                }
            }
            guard !outBytes.isEmpty else {
                return nil
            }
            return .codeBlock(language: nil, code: String(decoding: outBytes, as: UTF8.self))
        }

        private enum CodeIndentStripMode {
            case upToSpaces(Int)
            case indentedCodeColumns(Int)
        }

        private func extractCodeLines(
            segments: [LinkMarkup.Segment],
            stripMode: CodeIndentStripMode,
            selection: UTF8ByteRange
        ) -> [UInt8] {
            let selStart = selection.lowerBound.rawValue
            let selEnd = selection.upperBound.rawValue

            var out: [UInt8] = []
            var totalEstimate = 0
            for seg in segments {
                totalEstimate += seg.bytes.count
            }
            out.reserveCapacity(min(totalEstimate, max(64, selection.length)))

            var atLineStart = true
            var strippedColumns = 0
            var pendingCR = false

            @inline(__always)
            func emitByteIfSelected(_ byte: UInt8, at docOffset: Int) {
                if docOffset >= selStart && docOffset < selEnd {
                    out.append(byte)
                }
            }

            for seg in segments {
                var idx = 0
                let count = seg.bytes.count
                while idx < count {
                    let byte = seg.bytes[idx]
                    let docOffset = seg.startByte + idx

                    if pendingCR {
                        pendingCR = false
                        if byte == 0x0A {
                            emitByteIfSelected(0x0A, at: docOffset)
                            atLineStart = true
                            strippedColumns = 0
                            idx += 1
                            continue
                        } else {
                            emitByteIfSelected(0x0A, at: docOffset - 1)
                            atLineStart = true
                            strippedColumns = 0
                        }
                    }

                    if byte == 0x0D {
                        pendingCR = true
                        idx += 1
                        continue
                    }

                    if byte == 0x0A {
                        emitByteIfSelected(0x0A, at: docOffset)
                        atLineStart = true
                        strippedColumns = 0
                        idx += 1
                        continue
                    }

                    if atLineStart {
                        switch stripMode {
                        case .upToSpaces(let limit):
                            if byte == 0x20 && strippedColumns < limit {
                                strippedColumns += 1
                                idx += 1
                                continue
                            }
                            atLineStart = false

                        case .indentedCodeColumns(let limit):
                            if byte == 0x20 && strippedColumns < limit {
                                strippedColumns += 1
                                idx += 1
                                continue
                            }
                            if byte == 0x09 && strippedColumns < limit {
                                let nextStop = ((strippedColumns / 4) + 1) * 4
                                if nextStop <= limit {
                                    strippedColumns = nextStop
                                    idx += 1
                                    continue
                                } else {
                                    let leftover = nextStop - limit
                                    for _ in 0..<leftover {
                                        emitByteIfSelected(0x20, at: docOffset)
                                    }
                                    strippedColumns = limit
                                    atLineStart = false
                                    idx += 1
                                    continue
                                }
                            }
                            atLineStart = false
                        }
                    }

                    emitByteIfSelected(byte, at: docOffset)
                    idx += 1
                }
            }

            if pendingCR, let lastSeg = segments.last {
                let crOffset = lastSeg.startByte + lastSeg.bytes.count - 1
                emitByteIfSelected(0x0A, at: crOffset)
            }

            return out
        }

        private mutating func extractBlockQuote(_ node: TSNode) -> RichTextBlock? {
            var innerBlocks: [RichTextBlock] = []
            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                let childStart = Int(ts_node_start_byte(child))
                if childStart >= selection.upperBound.rawValue {
                    break
                }
                let childEnd = Int(ts_node_end_byte(child))
                guard childEnd > selection.lowerBound.rawValue else {
                    continue
                }
                if SyntaxNode.isType(child, "block_quote_marker")
                    || SyntaxNode.isType(child, "block_continuation")
                {
                    continue
                }
                extractBlock(child, into: &innerBlocks)
            }
            guard !innerBlocks.isEmpty else {
                return nil
            }
            return .blockQuote(innerBlocks)
        }

        private mutating func extractList(_ node: TSNode) -> RichTextBlock? {
            var detectedKind: ListKind?
            var items: [RichTextListItem] = []

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                let childStart = Int(ts_node_start_byte(child))
                if childStart >= selection.upperBound.rawValue {
                    break
                }
                let childEnd = Int(ts_node_end_byte(child))
                guard childEnd > selection.lowerBound.rawValue else {
                    continue
                }
                guard SyntaxNode.isType(child, "list_item") else {
                    continue
                }
                if let (kind, item) = extractListItem(child) {
                    if detectedKind == nil {
                        detectedKind = kind
                    }
                    items.append(item)
                }
            }

            guard !items.isEmpty else {
                return nil
            }
            return .list(kind: detectedKind ?? .unordered, items: items)
        }

        private mutating func extractListItem(_ node: TSNode) -> (ListKind, RichTextListItem)? {
            var kind: ListKind = .unordered
            var taskState: TaskListState?
            var taskMarkerOverlapsSelection = false
            var blocks: [RichTextBlock] = []

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "list_marker_minus")
                    || SyntaxNode.isType(child, "list_marker_plus")
                    || SyntaxNode.isType(child, "list_marker_star")
                {
                    kind = .unordered
                    continue
                }
                if SyntaxNode.isType(child, "list_marker_dot")
                    || SyntaxNode.isType(child, "list_marker_parenthesis")
                {
                    kind = .ordered(start: parseOrderedListStart(child))
                    continue
                }
                if SyntaxNode.isType(child, "task_list_marker_checked") {
                    taskState = .checked
                    taskMarkerOverlapsSelection = nodeOverlapsSelection(child)
                    continue
                }
                if SyntaxNode.isType(child, "task_list_marker_unchecked") {
                    taskState = .unchecked
                    taskMarkerOverlapsSelection = nodeOverlapsSelection(child)
                    continue
                }
                if SyntaxNode.isType(child, "block_continuation") {
                    continue
                }

                let childStart = Int(ts_node_start_byte(child))
                if childStart >= selection.upperBound.rawValue {
                    break
                }
                let childEnd = Int(ts_node_end_byte(child))
                guard childEnd > selection.lowerBound.rawValue else {
                    continue
                }
                extractBlock(child, into: &blocks)
            }

            guard !blocks.isEmpty || (taskState != nil && taskMarkerOverlapsSelection) else {
                return nil
            }
            return (kind, RichTextListItem(taskState: taskState, blocks: blocks))
        }

        private func parseOrderedListStart(_ markerNode: TSNode) -> Int {
            let range = SyntaxNode.byteRange(of: markerNode)
            guard let bytes = engine.buffer.bytes(in: range) else {
                return 1
            }
            var value = 0
            var foundDigit = false
            for byte in bytes {
                if byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") {
                    value = value &* 10 &+ Int(byte - UInt8(ascii: "0"))
                    foundDigit = true
                } else if foundDigit {
                    break
                }
            }
            return foundDigit ? value : 1
        }

        private mutating func extractPipeTable(_ node: TSNode) -> RichTextBlock? {
            var headers: [[RichTextInline]] = []
            var rows: [[[RichTextInline]]] = []

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                let childStart = Int(ts_node_start_byte(child))
                if childStart >= selection.upperBound.rawValue {
                    break
                }
                let childEnd = Int(ts_node_end_byte(child))
                guard childEnd > selection.lowerBound.rawValue else {
                    continue
                }
                if SyntaxNode.isType(child, "pipe_table_header") {
                    let extracted = extractPipeTableRow(child)
                    if !extracted.isEmpty {
                        headers = extracted
                    }
                } else if SyntaxNode.isType(child, "pipe_table_row") {
                    let extracted = extractPipeTableRow(child)
                    if !extracted.isEmpty {
                        rows.append(extracted)
                    }
                }
            }

            guard !headers.isEmpty || !rows.isEmpty else {
                return nil
            }
            return .table(headers: headers, rows: rows)
        }

        private mutating func extractPipeTableRow(_ rowNode: TSNode) -> [[RichTextInline]] {
            var cells: [[RichTextInline]] = []
            var anyMatched = false

            let count = ts_node_named_child_count(rowNode)
            for idx in 0..<count {
                let cell = ts_node_named_child(rowNode, idx)
                guard SyntaxNode.isType(cell, "pipe_table_cell") else {
                    continue
                }
                let cellStart = Int(ts_node_start_byte(cell))
                let cellEnd = Int(ts_node_end_byte(cell))
                if cellEnd > selection.lowerBound.rawValue && cellStart < selection.upperBound.rawValue {
                    let trimmed = trimOuterASCIISpacesAndTabs(SyntaxNode.byteRange(of: cell))
                    if let clipped = intersect(trimmed, selection) {
                        let inlines = extractInlineNode(cell, clipRange: clipped, inPipeTableCell: true)
                        cells.append(inlines)
                        anyMatched = true
                    } else if selection.lowerBound.rawValue <= cellStart && selection.upperBound.rawValue >= cellEnd {
                        cells.append([])
                        anyMatched = true
                    }
                } else if cellStart == cellEnd
                    && cellStart >= selection.lowerBound.rawValue
                    && cellStart <= selection.upperBound.rawValue
                {
                    cells.append([])
                    anyMatched = true
                }
            }

            return anyMatched ? cells : []
        }

        private func extractHTMLBlock(_ node: TSNode) -> RichTextBlock? {
            let nodeEnd = Int(ts_node_end_byte(node))
            let segments = LinkMarkup.segments(of: node, in: engine.buffer)
            var out = extractCodeLines(
                segments: segments,
                stripMode: .upToSpaces(0),
                selection: selection
            )
            if selection.upperBound.rawValue >= nodeEnd, out.last == 0x0A {
                out.removeLast()
            }
            guard !out.isEmpty else {
                return nil
            }
            return .paragraph([.text(String(decoding: out, as: UTF8.self))])
        }

        private mutating func extractInlineNode(
            _ blockInlineNode: TSNode,
            clipRange: UTF8ByteRange,
            inPipeTableCell: Bool = false
        ) -> [RichTextInline] {
            let descriptor = InlineNodeDescriptor.from(blockInlineNode: blockInlineNode)
            let allowedRanges = computeAllowedRanges(for: descriptor, clippedTo: clipRange)
            guard !allowedRanges.isEmpty else {
                return []
            }
            let rawAllowedRanges = LinkMarkup.includedRanges(of: descriptor)
            var result: [RichTextInline] = []
            let parsed: Void? = engine.withInlineRoot(for: descriptor) { inlineRoot in
                extractInlineChildren(
                    of: inlineRoot,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    stripBoundaryDelimiters: .none,
                    inPipeTableCell: inPipeTableCell,
                    into: &result
                )
            }
            if parsed == nil {
                // The paragraph ran out of parse time, and the editor shows it as plain text.
                appendRawText(
                    in: descriptor.byteRange.lowerBound.rawValue..<descriptor.byteRange.upperBound.rawValue,
                    allowedRanges: allowedRanges,
                    into: &result
                )
            }
            return result
        }

        private enum DelimiterStripKind {
            case none
            case emphasisOrStrong
            case strikethrough
        }

        private mutating func extractInlineChildren(
            of node: TSNode,
            allowedRanges: [UTF8ByteRange],
            rawAllowedRanges: [UTF8ByteRange],
            stripBoundaryDelimiters: DelimiterStripKind,
            inPipeTableCell: Bool,
            into out: inout [RichTextInline]
        ) {
            let nodeStart = Int(ts_node_start_byte(node))
            let nodeEnd = Int(ts_node_end_byte(node))
            guard let firstAllowed = allowedRanges.first,
                  let lastAllowed = allowedRanges.last,
                  nodeEnd > firstAllowed.lowerBound.rawValue,
                  nodeStart < lastAllowed.upperBound.rawValue
            else {
                return
            }

            let childCount = Int(ts_node_child_count(node))
            if childCount == 0 {
                appendRawText(in: nodeStart..<nodeEnd, allowedRanges: allowedRanges, into: &out)
                return
            }

            var leadingDelimiterEndIndex = 0
            var trailingDelimiterStartIndex = childCount

            if stripBoundaryDelimiters != .none {
                var expectedLeadingByte = nodeStart
                while leadingDelimiterEndIndex < childCount {
                    let child = ts_node_child(node, UInt32(leadingDelimiterEndIndex))
                    let childStart = Int(ts_node_start_byte(child))
                    let childEnd = Int(ts_node_end_byte(child))
                    if childStart == expectedLeadingByte
                        && isStructuralEmphasisDelimiter(child, kind: stripBoundaryDelimiters)
                    {
                        expectedLeadingByte = childEnd
                        leadingDelimiterEndIndex += 1
                    } else {
                        break
                    }
                }
                var expectedTrailingByte = nodeEnd
                while trailingDelimiterStartIndex > leadingDelimiterEndIndex {
                    let child = ts_node_child(node, UInt32(trailingDelimiterStartIndex - 1))
                    let childStart = Int(ts_node_start_byte(child))
                    let childEnd = Int(ts_node_end_byte(child))
                    if childEnd == expectedTrailingByte
                        && isStructuralEmphasisDelimiter(child, kind: stripBoundaryDelimiters)
                    {
                        expectedTrailingByte = childStart
                        trailingDelimiterStartIndex -= 1
                    } else {
                        break
                    }
                }
            }

            var cursor = nodeStart
            for index in 0..<childCount {
                let child = ts_node_child(node, UInt32(index))
                let childStart = Int(ts_node_start_byte(child))
                let childEnd = Int(ts_node_end_byte(child))

                let isSkippedBoundaryDelimiter = stripBoundaryDelimiters != .none
                    && (index < leadingDelimiterEndIndex
                        || index >= trailingDelimiterStartIndex
                        || SyntaxNode.isType(child, "emphasis_delimiter"))

                if isSkippedBoundaryDelimiter {
                    if childStart > cursor {
                        appendRawText(in: cursor..<childStart, allowedRanges: allowedRanges, into: &out)
                    }
                    cursor = max(cursor, childEnd)
                    continue
                }

                if !ts_node_is_named(child) && ts_node_child_count(child) == 0 {
                    continue
                }

                if childStart > cursor {
                    appendRawText(in: cursor..<childStart, allowedRanges: allowedRanges, into: &out)
                }

                if childEnd > firstAllowed.lowerBound.rawValue && childStart < lastAllowed.upperBound.rawValue {
                    extractInlineElement(
                        child,
                        allowedRanges: allowedRanges,
                        rawAllowedRanges: rawAllowedRanges,
                        inPipeTableCell: inPipeTableCell,
                        into: &out
                    )
                }

                cursor = max(cursor, childEnd)
            }

            if nodeEnd > cursor {
                appendRawText(in: cursor..<nodeEnd, allowedRanges: allowedRanges, into: &out)
            }
        }

        private func isStructuralEmphasisDelimiter(_ child: TSNode, kind: DelimiterStripKind) -> Bool {
            if SyntaxNode.isType(child, "emphasis_delimiter") {
                return true
            }
            guard !ts_node_is_named(child) else {
                return false
            }
            switch kind {
            case .none:
                return false
            case .emphasisOrStrong:
                return SyntaxNode.isType(child, "*") || SyntaxNode.isType(child, "_")
            case .strikethrough:
                return SyntaxNode.isType(child, "~")
            }
        }

        private mutating func extractInlineElement(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            rawAllowedRanges: [UTF8ByteRange],
            inPipeTableCell: Bool,
            into out: inout [RichTextInline]
        ) {
            if SyntaxNode.isType(node, "emphasis") {
                var inner: [RichTextInline] = []
                extractInlineChildren(
                    of: node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    stripBoundaryDelimiters: .emphasisOrStrong,
                    inPipeTableCell: inPipeTableCell,
                    into: &inner
                )
                if !inner.isEmpty {
                    out.append(.emphasis(inner))
                }
                return
            }

            if SyntaxNode.isType(node, "strong_emphasis") {
                var inner: [RichTextInline] = []
                extractInlineChildren(
                    of: node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    stripBoundaryDelimiters: .emphasisOrStrong,
                    inPipeTableCell: inPipeTableCell,
                    into: &inner
                )
                if !inner.isEmpty {
                    out.append(.strong(inner))
                }
                return
            }

            if SyntaxNode.isType(node, "strikethrough") {
                var inner: [RichTextInline] = []
                extractInlineChildren(
                    of: node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    stripBoundaryDelimiters: .strikethrough,
                    inPipeTableCell: inPipeTableCell,
                    into: &inner
                )
                if inner.count == 1, case .strikethrough = inner[0] {
                    out.append(inner[0])
                } else if !inner.isEmpty {
                    out.append(.strikethrough(inner))
                }
                return
            }

            if SyntaxNode.isType(node, "code_span") {
                extractCodeSpan(
                    node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    inPipeTableCell: inPipeTableCell,
                    into: &out
                )
                return
            }

            if SyntaxNode.isType(node, "inline_link") {
                extractInlineLink(
                    node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    inPipeTableCell: inPipeTableCell,
                    into: &out
                )
                return
            }

            if SyntaxNode.isType(node, "full_reference_link")
                || SyntaxNode.isType(node, "collapsed_reference_link")
                || SyntaxNode.isType(node, "shortcut_link")
            {
                extractReferenceLink(
                    node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    inPipeTableCell: inPipeTableCell,
                    into: &out
                )
                return
            }

            if SyntaxNode.isType(node, "uri_autolink") {
                extractAutolink(node, isEmail: false, allowedRanges: allowedRanges, into: &out)
                return
            }

            if SyntaxNode.isType(node, "email_autolink") {
                extractAutolink(node, isEmail: true, allowedRanges: allowedRanges, into: &out)
                return
            }

            if SyntaxNode.isType(node, "image") {
                extractImage(
                    node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    inPipeTableCell: inPipeTableCell,
                    into: &out
                )
                return
            }

            if SyntaxNode.isType(node, "backslash_escape") {
                let start = Int(ts_node_start_byte(node))
                let end = Int(ts_node_end_byte(node))
                if start + 1 < end {
                    appendRawText(in: (start + 1)..<end, allowedRanges: allowedRanges, into: &out)
                }
                return
            }

            if SyntaxNode.isType(node, "entity_reference") {
                extractEntityReference(node, allowedRanges: allowedRanges, into: &out)
                return
            }

            if SyntaxNode.isType(node, "numeric_character_reference") {
                extractNumericCharacterReference(node, allowedRanges: allowedRanges, into: &out)
                return
            }

            if SyntaxNode.isType(node, "hard_line_break") {
                if nodeOverlapsAllowedRanges(node, allowedRanges: allowedRanges) {
                    out.append(.lineBreak(hard: true))
                }
                return
            }

            if SyntaxNode.isType(node, "html_tag") {
                extractHTMLTag(node, allowedRanges: allowedRanges, into: &out)
                return
            }

            extractInlineChildren(
                of: node,
                allowedRanges: allowedRanges,
                rawAllowedRanges: rawAllowedRanges,
                stripBoundaryDelimiters: .none,
                inPipeTableCell: inPipeTableCell,
                into: &out
            )
        }

        private func extractCodeSpan(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            rawAllowedRanges: [UTF8ByteRange],
            inPipeTableCell: Bool,
            into out: inout [RichTextInline]
        ) {
            var openDelimiterEnd: Int?
            var closeDelimiterStart: Int?
            let childCount = ts_node_named_child_count(node)
            for idx in 0..<childCount {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "code_span_delimiter") {
                    if openDelimiterEnd == nil {
                        openDelimiterEnd = Int(ts_node_end_byte(child))
                    } else {
                        closeDelimiterStart = Int(ts_node_start_byte(child))
                    }
                }
            }

            guard let contentStart = openDelimiterEnd,
                  let contentEnd = closeDelimiterStart,
                  contentStart <= contentEnd
            else {
                return
            }

            var rawBytes: [(byte: UInt8, offset: Int)] = []
            rawBytes.reserveCapacity(contentEnd - contentStart)
            for allowed in rawAllowedRanges {
                let s = max(contentStart, allowed.lowerBound.rawValue)
                let e = min(contentEnd, allowed.upperBound.rawValue)
                guard s < e,
                      let range = makeByteRange(s, e),
                      let slice = engine.buffer.bytes(in: range)
                else {
                    continue
                }
                var i = 0
                while i < slice.count {
                    let b = slice[i]
                    if inPipeTableCell, b == UInt8(ascii: "\\"), i + 1 < slice.count, slice[i + 1] == UInt8(ascii: "|") {
                        rawBytes.append((UInt8(ascii: "|"), s + i + 1))
                        i += 2
                    } else if b == 0x0D {
                        rawBytes.append((0x20, s + i))
                        if i + 1 < slice.count && slice[i + 1] == 0x0A {
                            i += 2
                        } else {
                            i += 1
                        }
                    } else if b == 0x0A {
                        rawBytes.append((0x20, s + i))
                        i += 1
                    } else {
                        rawBytes.append((b, s + i))
                        i += 1
                    }
                }
            }

            var startIdx = 0
            var endIdx = rawBytes.count
            if endIdx >= 2,
               rawBytes[0].byte == 0x20,
               rawBytes[endIdx - 1].byte == 0x20,
               rawBytes.contains(where: { $0.byte != 0x20 })
            {
                startIdx = 1
                endIdx -= 1
            }

            var clipped: [UInt8] = []
            clipped.reserveCapacity(max(0, endIdx - startIdx))
            for idx in startIdx..<endIdx {
                let item = rawBytes[idx]
                if isOffsetInAllowedRanges(item.offset, allowedRanges: allowedRanges) {
                    clipped.append(item.byte)
                }
            }

            guard !clipped.isEmpty else {
                return
            }
            out.append(.code(String(decoding: clipped, as: UTF8.self)))
        }

        private mutating func extractInlineLink(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            rawAllowedRanges: [UTF8ByteRange],
            inPipeTableCell: Bool,
            into out: inout [RichTextInline]
        ) {
            var linkTextNode: TSNode?
            var destNode: TSNode?
            var titleNode: TSNode?

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "link_text") {
                    linkTextNode = child
                } else if SyntaxNode.isType(child, "link_destination") {
                    destNode = child
                } else if SyntaxNode.isType(child, "link_title") {
                    titleNode = child
                }
            }

            let destination = destNode.map { LinkMarkup.destination(fromRaw: LinkMarkup.text(of: $0, in: engine.buffer, within: rawAllowedRanges)) } ?? ""
            let title = titleNode.map { LinkMarkup.title(fromRaw: LinkMarkup.text(of: $0, in: engine.buffer, within: rawAllowedRanges)) }

            guard let linkTextNode else {
                return
            }
            var content: [RichTextInline] = []
            extractInlineChildren(
                of: linkTextNode,
                allowedRanges: allowedRanges,
                rawAllowedRanges: rawAllowedRanges,
                stripBoundaryDelimiters: .none,
                inPipeTableCell: inPipeTableCell,
                into: &content
            )
            guard !content.isEmpty else {
                return
            }
            out.append(.link(destination: destination, title: title, content: content))
        }

        private mutating func extractReferenceLink(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            rawAllowedRanges: [UTF8ByteRange],
            inPipeTableCell: Bool,
            into out: inout [RichTextInline]
        ) {
            var linkTextNode: TSNode?
            var linkLabelNode: TSNode?

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "link_text") {
                    linkTextNode = child
                } else if SyntaxNode.isType(child, "link_label") {
                    linkLabelNode = child
                }
            }

            let rawLabel: String
            if let linkLabelNode {
                rawLabel = LinkMarkup.text(of: linkLabelNode, in: engine.buffer, within: rawAllowedRanges)
            } else if let linkTextNode {
                rawLabel = LinkMarkup.text(of: linkTextNode, in: engine.buffer, within: rawAllowedRanges)
            } else {
                rawLabel = ""
            }

            if let definition = lookupReference(rawLabel) {
                guard let linkTextNode else {
                    return
                }
                var content: [RichTextInline] = []
                extractInlineChildren(
                    of: linkTextNode,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    stripBoundaryDelimiters: .none,
                    inPipeTableCell: inPipeTableCell,
                    into: &content
                )
                guard !content.isEmpty else {
                    return
                }
                out.append(.link(destination: definition.destination, title: definition.title, content: content))
                return
            }

            emitUndefinedReferenceLiteral(
                node,
                allowedRanges: allowedRanges,
                rawAllowedRanges: rawAllowedRanges,
                inPipeTableCell: inPipeTableCell,
                into: &out
            )
        }

        private mutating func emitUndefinedReferenceLiteral(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            rawAllowedRanges: [UTF8ByteRange],
            inPipeTableCell: Bool,
            into out: inout [RichTextInline]
        ) {
            let nodeStart = Int(ts_node_start_byte(node))
            let nodeEnd = Int(ts_node_end_byte(node))
            let childCount = Int(ts_node_child_count(node))

            var cursor = nodeStart
            for index in 0..<childCount {
                let child = ts_node_child(node, UInt32(index))
                let childStart = Int(ts_node_start_byte(child))
                let childEnd = Int(ts_node_end_byte(child))
                if childStart > cursor {
                    appendRawText(in: cursor..<childStart, allowedRanges: allowedRanges, into: &out)
                }
                if SyntaxNode.isType(child, "link_text") || SyntaxNode.isType(child, "image_description") {
                    extractInlineChildren(
                        of: child,
                        allowedRanges: allowedRanges,
                        rawAllowedRanges: rawAllowedRanges,
                        stripBoundaryDelimiters: .none,
                        inPipeTableCell: inPipeTableCell,
                        into: &out
                    )
                } else {
                    appendRawText(in: childStart..<childEnd, allowedRanges: allowedRanges, into: &out)
                }
                cursor = max(cursor, childEnd)
            }
            if nodeEnd > cursor {
                appendRawText(in: cursor..<nodeEnd, allowedRanges: allowedRanges, into: &out)
            }
        }

        private func extractAutolink(
            _ node: TSNode,
            isEmail: Bool,
            allowedRanges: [UTF8ByteRange],
            into out: inout [RichTextInline]
        ) {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            guard end - start >= 2,
                  let fullRange = makeByteRange(start + 1, end - 1),
                  let rawInner = engine.buffer.string(in: fullRange)
            else {
                return
            }

            var displayBytes: [UInt8] = []
            appendAllowedRawBytes(in: (start + 1)..<(end - 1), allowedRanges: allowedRanges, into: &displayBytes)
            guard !displayBytes.isEmpty else {
                return
            }

            let destination = isEmail ? "mailto:\(rawInner)" : rawInner
            let displayText = String(decoding: displayBytes, as: UTF8.self)
            out.append(.link(destination: destination, title: nil, content: [.text(displayText)]))
        }

        private mutating func extractImage(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            rawAllowedRanges: [UTF8ByteRange],
            inPipeTableCell: Bool,
            into out: inout [RichTextInline]
        ) {
            var descriptionNode: TSNode?
            var destNode: TSNode?
            var labelNode: TSNode?
            var hasInlineParens = false

            let allChildCount = ts_node_child_count(node)
            for idx in 0..<allChildCount {
                let child = ts_node_child(node, idx)
                if !ts_node_is_named(child) && SyntaxNode.isType(child, "(") {
                    hasInlineParens = true
                } else if SyntaxNode.isType(child, "image_description") {
                    descriptionNode = child
                } else if SyntaxNode.isType(child, "link_destination") {
                    destNode = child
                } else if SyntaxNode.isType(child, "link_label") {
                    labelNode = child
                }
            }

            let resolvedSource: String?
            if let destNode {
                resolvedSource = LinkMarkup.destination(fromRaw: LinkMarkup.text(of: destNode, in: engine.buffer, within: rawAllowedRanges))
            } else if hasInlineParens {
                resolvedSource = ""
            } else if let labelNode {
                let rawLabel = LinkMarkup.text(of: labelNode, in: engine.buffer, within: rawAllowedRanges)
                resolvedSource = lookupReference(rawLabel)?.destination
            } else if let descriptionNode {
                let rawLabel = LinkMarkup.text(of: descriptionNode, in: engine.buffer, within: rawAllowedRanges)
                resolvedSource = lookupReference(rawLabel)?.destination
            } else {
                resolvedSource = nil
            }

            guard let source = resolvedSource else {
                emitUndefinedReferenceLiteral(
                    node,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    inPipeTableCell: inPipeTableCell,
                    into: &out
                )
                return
            }

            let altText: String
            if let descriptionNode {
                var altInlines: [RichTextInline] = []
                extractInlineChildren(
                    of: descriptionNode,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    stripBoundaryDelimiters: .none,
                    inPipeTableCell: inPipeTableCell,
                    into: &altInlines
                )
                altText = PlainTextRenderer.render(inlines: altInlines)
            } else {
                altText = ""
            }

            out.append(.image(source: source, altText: altText))
        }

        private func extractEntityReference(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            into out: inout [RichTextInline]
        ) {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            if isRangeFullyWithinAllowedRanges(start..<end, allowedRanges: allowedRanges),
               let range = makeByteRange(start, end),
               let raw = engine.buffer.string(in: range),
               let decoded = LinkMarkup.decodeNamedEntity(raw)
            {
                MarkdownRichTextExtractor.appendText(decoded, to: &out)
                return
            }
            appendRawText(in: start..<end, allowedRanges: allowedRanges, into: &out)
        }

        private func extractNumericCharacterReference(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            into out: inout [RichTextInline]
        ) {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            if isRangeFullyWithinAllowedRanges(start..<end, allowedRanges: allowedRanges),
               let range = makeByteRange(start, end),
               let raw = engine.buffer.string(in: range),
               let decoded = LinkMarkup.decodeNumericCharacterReference(raw)
            {
                MarkdownRichTextExtractor.appendText(decoded, to: &out)
                return
            }
            appendRawText(in: start..<end, allowedRanges: allowedRanges, into: &out)
        }

        private func extractHTMLTag(
            _ node: TSNode,
            allowedRanges: [UTF8ByteRange],
            into out: inout [RichTextInline]
        ) {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            guard nodeOverlapsAllowedRanges(node, allowedRanges: allowedRanges),
                  let range = makeByteRange(start, end),
                  let raw = engine.buffer.string(in: range)
            else {
                return
            }
            if MarkdownRichTextExtractor.isHTMLBreakTag(raw) {
                out.append(.lineBreak(hard: true))
            }
        }

        private func appendRawText(
            in rawRange: Range<Int>,
            allowedRanges: [UTF8ByteRange],
            into out: inout [RichTextInline]
        ) {
            if allowedRanges.count == 1 {
                let allowed = allowedRanges[0]
                let s = max(rawRange.lowerBound, allowed.lowerBound.rawValue)
                let e = min(rawRange.upperBound, allowed.upperBound.rawValue)
                guard s < e, let clamped = makeByteRange(s, e) else {
                    return
                }
                let hasBreak = engine.buffer.withRangeSegments(clamped) { first, second -> Bool in
                    for byte in first where byte == 0x0A || byte == 0x0D {
                        return true
                    }
                    for byte in second where byte == 0x0A || byte == 0x0D {
                        return true
                    }
                    return false
                } ?? false
                if !hasBreak {
                    if let text = engine.buffer.string(in: clamped) {
                        MarkdownRichTextExtractor.appendText(text, to: &out)
                    }
                    return
                }
            }

            var bytes: [UInt8] = []
            appendAllowedRawBytes(in: rawRange, allowedRanges: allowedRanges, into: &bytes)
            guard !bytes.isEmpty else {
                return
            }

            var hasLineBreak = false
            for byte in bytes {
                if byte == 0x0A || byte == 0x0D {
                    hasLineBreak = true
                    break
                }
            }
            if !hasLineBreak {
                MarkdownRichTextExtractor.appendText(String(decoding: bytes, as: UTF8.self), to: &out)
                return
            }

            var segStart = 0
            var idx = 0
            var afterLineBreak = false
            while idx < bytes.count {
                let byte = bytes[idx]
                if byte == 0x0A || byte == 0x0D {
                    var segEnd = idx
                    while segEnd > segStart && (bytes[segEnd - 1] == 0x20 || bytes[segEnd - 1] == 0x09) {
                        segEnd -= 1
                    }
                    var trimmedStart = segStart
                    if afterLineBreak {
                        while trimmedStart < segEnd && (bytes[trimmedStart] == 0x20 || bytes[trimmedStart] == 0x09) {
                            trimmedStart += 1
                        }
                    }
                    if trimmedStart < segEnd {
                        MarkdownRichTextExtractor.appendText(
                            String(decoding: bytes[trimmedStart..<segEnd], as: UTF8.self),
                            to: &out
                        )
                    }
                    out.append(.lineBreak(hard: false))
                    if byte == 0x0D && idx + 1 < bytes.count && bytes[idx + 1] == 0x0A {
                        idx += 2
                    } else {
                        idx += 1
                    }
                    segStart = idx
                    afterLineBreak = true
                    continue
                }
                idx += 1
            }

            var tailStart = segStart
            if afterLineBreak {
                while tailStart < bytes.count && (bytes[tailStart] == 0x20 || bytes[tailStart] == 0x09) {
                    tailStart += 1
                }
            }
            if tailStart < bytes.count {
                MarkdownRichTextExtractor.appendText(
                    String(decoding: bytes[tailStart..<bytes.count], as: UTF8.self),
                    to: &out
                )
            }
        }

        private func appendAllowedRawBytes(
            in rawRange: Range<Int>,
            allowedRanges: [UTF8ByteRange],
            into out: inout [UInt8]
        ) {
            for allowed in allowedRanges {
                let s = max(rawRange.lowerBound, allowed.lowerBound.rawValue)
                let e = min(rawRange.upperBound, allowed.upperBound.rawValue)
                guard s < e,
                      let range = makeByteRange(s, e),
                      let slice = engine.buffer.bytes(in: range)
                else {
                    continue
                }
                out.append(contentsOf: slice)
            }
        }

        private func computeAllowedRanges(
            for descriptor: InlineNodeDescriptor,
            clippedTo clipRange: UTF8ByteRange
        ) -> [UTF8ByteRange] {
            guard !descriptor.relativeIncludedRanges.isEmpty else {
                return [clipRange]
            }
            let base = descriptor.byteRange.lowerBound.rawValue
            var ranges: [UTF8ByteRange] = []
            ranges.reserveCapacity(descriptor.relativeIncludedRanges.count)
            for rel in descriptor.relativeIncludedRanges {
                let absStart = max(base + rel.byteRange.lowerBound.rawValue, clipRange.lowerBound.rawValue)
                let absEnd = min(base + rel.byteRange.upperBound.rawValue, clipRange.upperBound.rawValue)
                if absStart < absEnd, let range = makeByteRange(absStart, absEnd) {
                    ranges.append(range)
                }
            }
            return ranges
        }

        private func nodeOverlapsSelection(_ node: TSNode) -> Bool {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            return end > selection.lowerBound.rawValue && start < selection.upperBound.rawValue
        }

        private func nodeOverlapsAllowedRanges(_ node: TSNode, allowedRanges: [UTF8ByteRange]) -> Bool {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            for allowed in allowedRanges {
                if end > allowed.lowerBound.rawValue && start < allowed.upperBound.rawValue {
                    return true
                }
            }
            return false
        }

        private func isOffsetInAllowedRanges(_ offset: Int, allowedRanges: [UTF8ByteRange]) -> Bool {
            for allowed in allowedRanges {
                if offset >= allowed.lowerBound.rawValue && offset < allowed.upperBound.rawValue {
                    return true
                }
            }
            return false
        }

        private func isRangeFullyWithinAllowedRanges(_ range: Range<Int>, allowedRanges: [UTF8ByteRange]) -> Bool {
            for allowed in allowedRanges {
                if range.lowerBound >= allowed.lowerBound.rawValue && range.upperBound <= allowed.upperBound.rawValue {
                    return true
                }
            }
            return false
        }

        private func atxLevel(for node: TSNode) -> Int? {
            if SyntaxNode.isType(node, "atx_h1_marker") { return 1 }
            if SyntaxNode.isType(node, "atx_h2_marker") { return 2 }
            if SyntaxNode.isType(node, "atx_h3_marker") { return 3 }
            if SyntaxNode.isType(node, "atx_h4_marker") { return 4 }
            if SyntaxNode.isType(node, "atx_h5_marker") { return 5 }
            if SyntaxNode.isType(node, "atx_h6_marker") { return 6 }
            return nil
        }

        private func trimATXHeadingRange(_ inlineRange: UTF8ByteRange) -> UTF8ByteRange {
            guard let rawBytes = engine.buffer.bytes(in: inlineRange), !rawBytes.isEmpty else {
                return UTF8ByteRange(emptyAt: inlineRange.lowerBound)
            }
            var start = 0
            var end = rawBytes.count
            while start < end && (rawBytes[start] == 0x20 || rawBytes[start] == 0x09) {
                start += 1
            }
            while end > start && isASCIIWhitespaceOrLineBreak(rawBytes[end - 1]) {
                end -= 1
            }
            var hashEnd = end
            while hashEnd > start && rawBytes[hashEnd - 1] == UInt8(ascii: "#") {
                hashEnd -= 1
            }
            if hashEnd < end {
                if hashEnd == start {
                    end = start
                } else if rawBytes[hashEnd - 1] == 0x20 || rawBytes[hashEnd - 1] == 0x09 {
                    end = hashEnd
                    while end > start && (rawBytes[end - 1] == 0x20 || rawBytes[end - 1] == 0x09) {
                        end -= 1
                    }
                }
            }
            let base = inlineRange.lowerBound.rawValue
            return makeByteRange(base + start, base + end) ?? UTF8ByteRange(emptyAt: inlineRange.lowerBound)
        }

        private func trimOuterWhitespaceAndLineBreaks(_ range: UTF8ByteRange) -> UTF8ByteRange {
            guard let rawBytes = engine.buffer.bytes(in: range), !rawBytes.isEmpty else {
                return UTF8ByteRange(emptyAt: range.lowerBound)
            }
            var start = 0
            var end = rawBytes.count
            while start < end && isASCIIWhitespaceOrLineBreak(rawBytes[start]) {
                start += 1
            }
            while end > start && isASCIIWhitespaceOrLineBreak(rawBytes[end - 1]) {
                end -= 1
            }
            let base = range.lowerBound.rawValue
            return makeByteRange(base + start, base + end) ?? UTF8ByteRange(emptyAt: range.lowerBound)
        }

        private func trimOuterASCIISpacesAndTabs(_ range: UTF8ByteRange) -> UTF8ByteRange {
            guard let rawBytes = engine.buffer.bytes(in: range), !rawBytes.isEmpty else {
                return UTF8ByteRange(emptyAt: range.lowerBound)
            }
            var start = 0
            var end = rawBytes.count
            while start < end && (rawBytes[start] == 0x20 || rawBytes[start] == 0x09) {
                start += 1
            }
            while end > start && (rawBytes[end - 1] == 0x20 || rawBytes[end - 1] == 0x09) {
                end -= 1
            }
            let base = range.lowerBound.rawValue
            return makeByteRange(base + start, base + end) ?? UTF8ByteRange(emptyAt: range.lowerBound)
        }

        private func intersect(_ lhs: UTF8ByteRange, _ rhs: UTF8ByteRange) -> UTF8ByteRange? {
            let start = max(lhs.lowerBound.rawValue, rhs.lowerBound.rawValue)
            let end = min(lhs.upperBound.rawValue, rhs.upperBound.rawValue)
            guard start < end else {
                return nil
            }
            return makeByteRange(start, end)
        }

        private func makeByteRange(_ start: Int, _ end: Int) -> UTF8ByteRange? {
            guard let s = UTF8ByteOffset(exact: start),
                  let e = UTF8ByteOffset(exact: end)
            else {
                return nil
            }
            return UTF8ByteRange(lowerBound: s, upperBound: e)
        }

        @inline(__always)
        private func isASCIIWhitespaceOrLineBreak(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
        }
    }

    static func extract(from engine: DualGrammarEngine, utf8Range: UTF8ByteRange) -> RichTextDocument {
        guard !utf8Range.isEmpty, utf8Range.upperBound.rawValue <= engine.buffer.byteCount else {
            return RichTextDocument(blocks: [])
        }
        var context = Context(engine: engine, selection: utf8Range)
        let blocks = context.extractDocumentBlocks()
        return RichTextDocument(blocks: blocks)
    }

    private static func appendText(_ text: String, to out: inout [RichTextInline]) {
        guard !text.isEmpty else {
            return
        }
        if case .text(let previous) = out.last {
            out[out.count - 1] = .text(previous + text)
        } else {
            out.append(.text(text))
        }
    }

    private static func isHTMLBreakTag(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        guard bytes.count >= 4, bytes.first == UInt8(ascii: "<"), bytes.last == UInt8(ascii: ">") else {
            return false
        }
        let b1 = bytes[1]
        let b2 = bytes[2]
        guard (b1 == UInt8(ascii: "b") || b1 == UInt8(ascii: "B")),
              (b2 == UInt8(ascii: "r") || b2 == UInt8(ascii: "R"))
        else {
            return false
        }
        var idx = 3
        let end = bytes.count - 1
        while idx < end && (bytes[idx] == 0x20 || bytes[idx] == 0x09) {
            idx += 1
        }
        if idx < end && bytes[idx] == UInt8(ascii: "/") {
            idx += 1
        }
        while idx < end && (bytes[idx] == 0x20 || bytes[idx] == 0x09) {
            idx += 1
        }
        return idx == end
    }
}
