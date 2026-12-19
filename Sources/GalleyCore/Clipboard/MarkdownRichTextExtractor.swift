import CTreeSitter

enum MarkdownRichTextExtractor {
    private struct LinkDefinition {
        let destination: String
        let title: String?
    }

    private struct ByteSegment {
        let startByte: Int
        let bytes: [UInt8]
    }

    private struct Context {
        let engine: DualGrammarEngine
        let selection: UTF8ByteRange
        var referenceTable: [String: LinkDefinition]?

        mutating func lookupReference(_ rawLabel: String) -> LinkDefinition? {
            let normalized = Self.normalizeReferenceLabel(rawLabel)
            guard !normalized.isEmpty else {
                return nil
            }
            if referenceTable == nil {
                referenceTable = collectLinkReferenceDefinitions()
            }
            return referenceTable?[normalized]
        }

        private func collectLinkReferenceDefinitions() -> [String: LinkDefinition] {
            var definitions: [String: LinkDefinition] = [:]
            engine.withBlockTree { blockTree in
                let root = blockTree.rootNode()
                SyntaxNode.forEachDescendant(of: root, in: nil) { node in
                    if SyntaxNode.isType(node, "link_reference_definition") {
                        if let (label, def) = parseLinkReferenceDefinition(node) {
                            if definitions[label] == nil {
                                definitions[label] = def
                            }
                        }
                        return false
                    }
                    if SyntaxNode.isType(node, "document")
                        || SyntaxNode.isType(node, "section")
                        || SyntaxNode.isType(node, "block_quote")
                        || SyntaxNode.isType(node, "list")
                        || SyntaxNode.isType(node, "list_item")
                    {
                        return true
                    }
                    return false
                }
            }
            return definitions
        }

        private func parseLinkReferenceDefinition(_ node: TSNode) -> (String, LinkDefinition)? {
            var labelNode: TSNode?
            var destNode: TSNode?
            var titleNode: TSNode?

            let count = ts_node_named_child_count(node)
            for idx in 0..<count {
                let child = ts_node_named_child(node, idx)
                if SyntaxNode.isType(child, "link_label") {
                    labelNode = child
                } else if SyntaxNode.isType(child, "link_destination") {
                    destNode = child
                } else if SyntaxNode.isType(child, "link_title") {
                    titleNode = child
                }
            }

            guard let labelNode, let destNode else {
                return nil
            }

            let rawLabel = extractNodeTextExcludingContinuations(labelNode)
            let normalizedLabel = Self.normalizeReferenceLabel(rawLabel)
            guard !normalizedLabel.isEmpty else {
                return nil
            }

            let destination = parseLinkDestination(destNode)
            let title = titleNode.map { parseLinkTitle($0) }
            return (normalizedLabel, LinkDefinition(destination: destination, title: title))
        }

        static func normalizeReferenceLabel(_ rawLabel: String) -> String {
            var bytes = Array(rawLabel.utf8)
            if bytes.count >= 2 && bytes.first == UInt8(ascii: "[") && bytes.last == UInt8(ascii: "]") {
                bytes.removeFirst()
                bytes.removeLast()
            }
            var collapsed: [UInt8] = []
            collapsed.reserveCapacity(bytes.count)
            var inWhitespace = false
            for byte in bytes {
                if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                    if !collapsed.isEmpty {
                        inWhitespace = true
                    }
                } else {
                    if inWhitespace {
                        collapsed.append(0x20)
                        inWhitespace = false
                    }
                    collapsed.append(byte)
                }
            }
            return String(decoding: collapsed, as: UTF8.self).lowercased()
        }

        func extractNodeTextExcludingContinuations(_ node: TSNode) -> String {
            let segments = collectContentSegments(of: node)
            var bytes: [UInt8] = []
            for seg in segments {
                bytes.append(contentsOf: seg.bytes)
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        func collectContentSegments(of node: TSNode) -> [ByteSegment] {
            let nodeStart = Int(ts_node_start_byte(node))
            let nodeEnd = Int(ts_node_end_byte(node))
            guard nodeStart < nodeEnd else {
                return []
            }

            var excluded: [Range<Int>] = []
            SyntaxNode.forEachDescendant(of: node, in: nil) { descendant in
                if SyntaxNode.isType(descendant, "block_continuation") {
                    let s = Int(ts_node_start_byte(descendant))
                    let e = Int(ts_node_end_byte(descendant))
                    if s < e {
                        excluded.append(s..<e)
                    }
                    return false
                }
                return true
            }

            if excluded.isEmpty {
                guard let range = makeByteRange(nodeStart, nodeEnd),
                      let bytes = engine.buffer.bytes(in: range)
                else {
                    return []
                }
                return [ByteSegment(startByte: nodeStart, bytes: bytes)]
            }

            var segments: [ByteSegment] = []
            var cursor = nodeStart
            for ex in excluded {
                if ex.lowerBound > cursor {
                    if let range = makeByteRange(cursor, ex.lowerBound),
                       let bytes = engine.buffer.bytes(in: range)
                    {
                        segments.append(ByteSegment(startByte: cursor, bytes: bytes))
                    }
                }
                cursor = max(cursor, ex.upperBound)
            }
            if nodeEnd > cursor {
                if let range = makeByteRange(cursor, nodeEnd),
                   let bytes = engine.buffer.bytes(in: range)
                {
                    segments.append(ByteSegment(startByte: cursor, bytes: bytes))
                }
            }
            return segments
        }

        func parseLinkDestination(_ destNode: TSNode, rawAllowedRanges: [UTF8ByteRange]? = nil) -> String {
            var raw: String
            if let rawAllowedRanges {
                raw = extractRawText(of: destNode, rawAllowedRanges: rawAllowedRanges)
            } else {
                raw = extractNodeTextExcludingContinuations(destNode)
            }
            raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.count >= 2 && raw.hasPrefix("<") && raw.hasSuffix(">") {
                raw.removeFirst()
                raw.removeLast()
            }
            return MarkdownRichTextExtractor.unescapeMarkdownString(raw)
        }

        func parseLinkTitle(_ titleNode: TSNode, rawAllowedRanges: [UTF8ByteRange]? = nil) -> String {
            var raw: String
            if let rawAllowedRanges {
                raw = extractRawText(of: titleNode, rawAllowedRanges: rawAllowedRanges)
            } else {
                raw = extractNodeTextExcludingContinuations(titleNode)
            }
            if raw.count >= 2 {
                if (raw.hasPrefix("\"") && raw.hasSuffix("\""))
                    || (raw.hasPrefix("'") && raw.hasSuffix("'"))
                    || (raw.hasPrefix("(") && raw.hasSuffix(")"))
                {
                    raw.removeFirst()
                    raw.removeLast()
                }
            }
            return MarkdownRichTextExtractor.unescapeMarkdownString(raw)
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
            let segments = collectContentSegments(of: contentNode)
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
                    let raw = extractNodeTextExcludingContinuations(child)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let unescaped = MarkdownRichTextExtractor.unescapeMarkdownString(raw)
                    return unescaped.isEmpty ? nil : unescaped
                }
            }
            let raw = extractNodeTextExcludingContinuations(infoNode)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                return nil
            }
            let token = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            let unescaped = MarkdownRichTextExtractor.unescapeMarkdownString(token)
            return unescaped.isEmpty ? nil : unescaped
        }

        private func extractIndentedCodeBlock(_ node: TSNode) -> RichTextBlock? {
            let nodeEnd = Int(ts_node_end_byte(node))
            let segments = collectContentSegments(of: node)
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
            segments: [ByteSegment],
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
            let segments = collectContentSegments(of: node)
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
            let rawAllowedRanges = computeRawAllowedRanges(for: descriptor)
            var result: [RichTextInline] = []
            engine.withInlineRoot(for: descriptor) { inlineRoot in
                extractInlineChildren(
                    of: inlineRoot,
                    allowedRanges: allowedRanges,
                    rawAllowedRanges: rawAllowedRanges,
                    stripBoundaryDelimiters: .none,
                    inPipeTableCell: inPipeTableCell,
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

            let destination = destNode.map { parseLinkDestination($0, rawAllowedRanges: rawAllowedRanges) } ?? ""
            let title = titleNode.map { parseLinkTitle($0, rawAllowedRanges: rawAllowedRanges) }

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
                rawLabel = extractRawText(of: linkLabelNode, rawAllowedRanges: rawAllowedRanges)
            } else if let linkTextNode {
                rawLabel = extractRawText(of: linkTextNode, rawAllowedRanges: rawAllowedRanges)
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
                resolvedSource = parseLinkDestination(destNode, rawAllowedRanges: rawAllowedRanges)
            } else if hasInlineParens {
                resolvedSource = ""
            } else if let labelNode {
                let rawLabel = extractRawText(of: labelNode, rawAllowedRanges: rawAllowedRanges)
                resolvedSource = lookupReference(rawLabel)?.destination
            } else if let descriptionNode {
                let rawLabel = extractRawText(of: descriptionNode, rawAllowedRanges: rawAllowedRanges)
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
               let decoded = MarkdownRichTextExtractor.decodeNamedEntity(raw)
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
               let decoded = MarkdownRichTextExtractor.decodeNumericCharacterReference(raw)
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

        private func extractRawText(of node: TSNode, rawAllowedRanges: [UTF8ByteRange]) -> String {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            var bytes: [UInt8] = []
            appendAllowedRawBytes(in: start..<end, allowedRanges: rawAllowedRanges, into: &bytes)
            return String(decoding: bytes, as: UTF8.self)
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

        private func computeRawAllowedRanges(for descriptor: InlineNodeDescriptor) -> [UTF8ByteRange] {
            guard !descriptor.relativeIncludedRanges.isEmpty else {
                return [descriptor.byteRange]
            }
            let base = descriptor.byteRange.lowerBound.rawValue
            var ranges: [UTF8ByteRange] = []
            ranges.reserveCapacity(descriptor.relativeIncludedRanges.count)
            for rel in descriptor.relativeIncludedRanges {
                let absStart = base + rel.byteRange.lowerBound.rawValue
                let absEnd = base + rel.byteRange.upperBound.rawValue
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
        var context = Context(engine: engine, selection: utf8Range, referenceTable: nil)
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

    private static func isASCIIPunctuation(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E:
            return true
        default:
            return false
        }
    }

    private static func unescapeMarkdownString(_ raw: String) -> String {
        let bytes = Array(raw.utf8)
        var needsWork = false
        for byte in bytes {
            if byte == UInt8(ascii: "\\") || byte == UInt8(ascii: "&") {
                needsWork = true
                break
            }
        }
        guard needsWork else {
            return raw
        }

        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var idx = 0
        while idx < bytes.count {
            let byte = bytes[idx]
            if byte == UInt8(ascii: "\\"), idx + 1 < bytes.count, isASCIIPunctuation(bytes[idx + 1]) {
                out.append(bytes[idx + 1])
                idx += 2
                continue
            }
            if byte == UInt8(ascii: "&") {
                let searchLimit = min(bytes.count, idx + 32)
                var semi = idx + 1
                while semi < searchLimit && bytes[semi] != UInt8(ascii: ";") {
                    semi += 1
                }
                if semi < searchLimit && bytes[semi] == UInt8(ascii: ";") {
                    let candidate = String(decoding: bytes[idx...semi], as: UTF8.self)
                    if let decoded = decodeNumericCharacterReference(candidate) ?? decodeNamedEntity(candidate) {
                        out.append(contentsOf: decoded.utf8)
                        idx = semi + 1
                        continue
                    }
                }
            }
            out.append(byte)
            idx += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func decodeNumericCharacterReference(_ raw: String) -> String? {
        guard raw.count >= 4, raw.hasPrefix("&#"), raw.hasSuffix(";") else {
            return nil
        }
        let body = raw.dropFirst(2).dropLast()
        guard !body.isEmpty else {
            return nil
        }
        let codePoint: UInt32?
        if body.hasPrefix("x") || body.hasPrefix("X") {
            let hex = body.dropFirst()
            guard !hex.isEmpty, hex.count <= 6 else {
                return nil
            }
            codePoint = UInt32(hex, radix: 16)
        } else {
            guard body.count <= 7 else {
                return nil
            }
            codePoint = UInt32(body, radix: 10)
        }
        guard let value = codePoint else {
            return nil
        }
        if value == 0 {
            return "\u{FFFD}"
        }
        guard let scalar = Unicode.Scalar(value) else {
            return "\u{FFFD}"
        }
        return String(scalar)
    }

    private static func decodeNamedEntity(_ raw: String) -> String? {
        guard raw.count >= 3, raw.hasPrefix("&"), raw.hasSuffix(";") else {
            return nil
        }
        let name = String(raw.dropFirst().dropLast())
        return namedEntities[name]
    }

    private static let namedEntities: [String: String] = [
        "amp": "&",
        "AMP": "&",
        "lt": "<",
        "LT": "<",
        "gt": ">",
        "GT": ">",
        "quot": "\"",
        "QUOT": "\"",
        "apos": "'",
        "nbsp": "\u{00A0}",
        "ensp": "\u{2002}",
        "emsp": "\u{2003}",
        "thinsp": "\u{2009}",
        "shy": "\u{00AD}",
        "ndash": "\u{2013}",
        "mdash": "\u{2014}",
        "lsquo": "\u{2018}",
        "rsquo": "\u{2019}",
        "ldquo": "\u{201C}",
        "rdquo": "\u{201D}",
        "laquo": "\u{00AB}",
        "raquo": "\u{00BB}",
        "lsaquo": "\u{2039}",
        "rsaquo": "\u{203A}",
        "bull": "\u{2022}",
        "middot": "\u{00B7}",
        "hellip": "\u{2026}",
        "copy": "\u{00A9}",
        "COPY": "\u{00A9}",
        "reg": "\u{00AE}",
        "REG": "\u{00AE}",
        "trade": "\u{2122}",
        "times": "\u{00D7}",
        "divide": "\u{00F7}",
        "plusmn": "\u{00B1}",
        "minus": "\u{2212}",
        "deg": "\u{00B0}",
        "sect": "\u{00A7}",
        "para": "\u{00B6}",
        "euro": "\u{20AC}",
        "pound": "\u{00A3}",
        "yen": "\u{00A5}",
        "cent": "\u{00A2}",
        "larr": "\u{2190}",
        "uarr": "\u{2191}",
        "rarr": "\u{2192}",
        "darr": "\u{2193}",
        "harr": "\u{2194}",
        "lArr": "\u{21D0}",
        "rArr": "\u{21D2}",
        "ne": "\u{2260}",
        "le": "\u{2264}",
        "ge": "\u{2265}",
        "infin": "\u{221E}",
        "check": "\u{2713}",
        "cross": "\u{2717}",
        "dagger": "\u{2020}",
        "Dagger": "\u{2021}",
        "permil": "\u{2030}",
        "prime": "\u{2032}",
        "Prime": "\u{2033}",
        "iexcl": "\u{00A1}",
        "iquest": "\u{00BF}",
        "frac14": "\u{00BC}",
        "frac12": "\u{00BD}",
        "frac34": "\u{00BE}",
        "sup1": "\u{00B9}",
        "sup2": "\u{00B2}",
        "sup3": "\u{00B3}",
        "micro": "\u{00B5}",
        "not": "\u{00AC}"
    ]
}
