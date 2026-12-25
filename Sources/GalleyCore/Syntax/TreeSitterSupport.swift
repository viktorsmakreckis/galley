import CTreeSitter
import CTreeSitterMarkdownInline
import Darwin

public struct ChildSeekResult: Sendable, Equatable {
    public let childIndex: Int64
    public let usedLinearFallback: Bool

    public init(childIndex: Int64, usedLinearFallback: Bool) {
        self.childIndex = childIndex
        self.usedLinearFallback = usedLinearFallback
    }
}

public struct SyntaxNodeSnapshot: Sendable, Equatable, Hashable {
    public let type: String
    public let isNamed: Bool
    public let isExtra: Bool
    public let isError: Bool
    public let hasError: Bool
    public let byteRange: UTF8ByteRange
    public let startPoint: SyntaxPoint
    public let endPoint: SyntaxPoint

    public init(node: TSNode) {
        self.type = SyntaxNode.type(of: node)
        self.isNamed = ts_node_is_named(node)
        self.isExtra = ts_node_is_extra(node)
        self.isError = ts_node_is_error(node)
        self.hasError = ts_node_has_error(node)
        self.byteRange = SyntaxNode.byteRange(of: node)
        self.startPoint = SyntaxPoint(ts_node_start_point(node))
        self.endPoint = SyntaxPoint(ts_node_end_point(node))
    }
}

public enum SyntaxNode {
    public static func type(of node: TSNode) -> String {
        guard let cString = ts_node_type(node) else {
            return ""
        }
        return String(cString: cString)
    }

    public static func isType(_ node: TSNode, _ expected: StaticString) -> Bool {
        guard let actual = ts_node_type(node) else {
            return false
        }
        return expected.withUTF8Buffer { buffer in
            guard let expectedBase = buffer.baseAddress else {
                return actual[0] == 0
            }
            return strncmp(actual, UnsafeRawPointer(expectedBase).assumingMemoryBound(to: CChar.self), buffer.count) == 0
                && actual[buffer.count] == 0
        }
    }

    public static func byteRange(of node: TSNode) -> UTF8ByteRange {
        let start = UTF8ByteOffset(ts_node_start_byte(node))
        let end = UTF8ByteOffset(ts_node_end_byte(node))
        return UTF8ByteRange(lowerBound: start, upperBound: end) ?? UTF8ByteRange(emptyAt: start)
    }

    public static func syntaxRange(of node: TSNode) -> SyntaxRange {
        let range = byteRange(of: node)
        let startPoint = SyntaxPoint(ts_node_start_point(node))
        let endPoint = SyntaxPoint(ts_node_end_point(node))
        return SyntaxRange(byteRange: range, startPoint: startPoint, endPoint: endPoint)
            ?? SyntaxRange(byteRange: range, startPoint: startPoint, endPoint: startPoint)!
    }

    public static func sExpression(of node: TSNode) -> String {
        guard let raw = ts_node_string(node) else {
            return ""
        }
        defer { free(raw) }
        return String(cString: raw)
    }

    public static func namedChildren(of node: TSNode) -> [TSNode] {
        let count = ts_node_named_child_count(node)
        guard count > 0 else {
            return []
        }
        var result: [TSNode] = []
        result.reserveCapacity(Int(count))
        for index in 0..<count {
            result.append(ts_node_named_child(node, index))
        }
        return result
    }

    /// Walks descendants of `root` in pre-order. Return `false` from `body` to skip descending into
    /// a node's children. When `byteRange` is provided, skips subtrees that do not intersect it.
    public static func forEachDescendant(
        of root: TSNode,
        in byteRange: UTF8ByteRange? = nil,
        _ body: (TSNode) -> Bool
    ) {
        let cursor = SyntaxCursor(node: root)
        visit(cursor: cursor, byteRange: byteRange, body: body)
    }

    private static func visit(
        cursor: SyntaxCursor,
        byteRange: UTF8ByteRange?,
        body: (TSNode) -> Bool
    ) {
        let node = cursor.currentNode
        if let byteRange {
            let start = Int(ts_node_start_byte(node))
            let end = Int(ts_node_end_byte(node))
            if byteRange.isEmpty {
                let point = byteRange.lowerBound.rawValue
                if end < point || start > point {
                    return
                }
            } else {
                if end <= byteRange.lowerBound.rawValue || start >= byteRange.upperBound.rawValue {
                    return
                }
            }
        }

        guard body(node) else {
            return
        }

        if let byteRange {
            let seekTarget = byteRange.isEmpty
                ? UTF8ByteOffset(UInt32(clamping: max(0, byteRange.lowerBound.rawValue - 1)))
                : byteRange.lowerBound
            guard cursor.gotoFirstChild(forByte: seekTarget) >= 0 else {
                return
            }
            while true {
                let child = cursor.currentNode
                let childStart = Int(ts_node_start_byte(child))
                if byteRange.isEmpty {
                    if childStart > byteRange.lowerBound.rawValue {
                        break
                    }
                } else if childStart >= byteRange.upperBound.rawValue {
                    break
                }
                visit(cursor: cursor, byteRange: byteRange, body: body)
                if !cursor.gotoNextSibling() {
                    break
                }
            }
            _ = cursor.gotoParent()
        } else {
            guard cursor.gotoFirstChild() else {
                return
            }
            while true {
                visit(cursor: cursor, byteRange: nil, body: body)
                if !cursor.gotoNextSibling() {
                    break
                }
            }
            _ = cursor.gotoParent()
        }
    }
}

public final class ManagedTSTree {
    internal let rawPointer: OpaquePointer

    internal init(rawPointer: OpaquePointer) {
        self.rawPointer = rawPointer
    }

    deinit {
        ts_tree_delete(rawPointer)
    }

    public func copy() -> ManagedTSTree {
        guard let copied = ts_tree_copy(rawPointer) else {
            preconditionFailure("ts_tree_copy returned nil")
        }
        return ManagedTSTree(rawPointer: copied)
    }

    public func edit(_ inputEdit: TSInputEdit) {
        var mutableEdit = inputEdit
        ts_tree_edit(rawPointer, &mutableEdit)
    }

    public func changedRanges(comparedTo newTree: ManagedTSTree) -> [SyntaxRange] {
        var count: UInt32 = 0
        guard let rawRanges = ts_tree_get_changed_ranges(rawPointer, newTree.rawPointer, &count) else {
            return []
        }
        defer { free(rawRanges) }
        guard count > 0 else {
            return []
        }
        var ranges: [SyntaxRange] = []
        ranges.reserveCapacity(Int(count))
        for index in 0..<Int(count) {
            if let range = SyntaxRange(rawRanges[index]) {
                ranges.append(range)
            }
        }
        return ranges
    }

    public func rootNode() -> TSNode {
        ts_tree_root_node(rawPointer)
    }

    public func rootNodeWithOffset(bytes: UTF8ByteOffset, point: SyntaxPoint) -> TSNode {
        ts_tree_root_node_with_offset(rawPointer, UInt32(clamping: bytes.rawValue), point.tsPoint)
    }

    public func sExpression() -> String {
        SyntaxNode.sExpression(of: rootNode())
    }
}

public final class SyntaxCursor {
    private var cursor: TSTreeCursor

    public init(node: TSNode) {
        self.cursor = ts_tree_cursor_new(node)
    }

    deinit {
        ts_tree_cursor_delete(&cursor)
    }

    public var currentNode: TSNode {
        ts_tree_cursor_current_node(&cursor)
    }

    public var currentFieldName: String? {
        guard let cString = ts_tree_cursor_current_field_name(&cursor) else {
            return nil
        }
        return String(cString: cString)
    }

    public func reset(to node: TSNode) {
        ts_tree_cursor_reset(&cursor, node)
    }

    @discardableResult
    public func gotoFirstChild() -> Bool {
        ts_tree_cursor_goto_first_child(&cursor)
    }

    @discardableResult
    public func gotoLastChild() -> Bool {
        ts_tree_cursor_goto_last_child(&cursor)
    }

    @discardableResult
    public func gotoNextSibling() -> Bool {
        ts_tree_cursor_goto_next_sibling(&cursor)
    }

    @discardableResult
    public func gotoPreviousSibling() -> Bool {
        ts_tree_cursor_goto_previous_sibling(&cursor)
    }

    @discardableResult
    public func gotoParent() -> Bool {
        ts_tree_cursor_goto_parent(&cursor)
    }

    /// Moves to the first child that contains or starts at/after `goalByte`.
    @discardableResult
    public func gotoFirstChild(forByte goalByte: UTF8ByteOffset) -> Int64 {
        gotoFirstChildWithDiagnostics(forByte: goalByte).childIndex
    }

    /// Moves to the first child that contains or starts at/after `goalByte`, reporting whether the
    /// linear sibling-scan fallback ran.
    ///
    /// Upstream `tree-sitter` (`Sources/CTreeSitter/src/tree_cursor.c:291-314`) can return `-1`
    /// when a hidden repeat wrapper ends in a trailing hidden blank line containing `goalByte`
    /// or when a zero-width child begins at `goalByte`.
    @discardableResult
    public func gotoFirstChildWithDiagnostics(forByte goalByte: UTF8ByteOffset) -> ChildSeekResult {
        let target = UInt32(clamping: goalByte.rawValue)
        let fastIndex = ts_tree_cursor_goto_first_child_for_byte(&cursor, target)
        if fastIndex >= 0 {
            return ChildSeekResult(childIndex: fastIndex, usedLinearFallback: false)
        }

        guard ts_tree_cursor_goto_first_child(&cursor) else {
            return ChildSeekResult(childIndex: -1, usedLinearFallback: false)
        }

        var childIndex: Int64 = 0
        while true {
            let node = ts_tree_cursor_current_node(&cursor)
            let startByte = ts_node_start_byte(node)
            let endByte = ts_node_end_byte(node)
            if endByte > target || startByte >= target {
                return ChildSeekResult(childIndex: childIndex, usedLinearFallback: true)
            }
            if !ts_tree_cursor_goto_next_sibling(&cursor) {
                _ = ts_tree_cursor_goto_parent(&cursor)
                return ChildSeekResult(childIndex: -1, usedLinearFallback: true)
            }
            childIndex += 1
        }
    }
}

public final class ManagedTSParser {
    private let rawPointer: OpaquePointer
    private let limitsTime: Bool
    private var hasCustomIncludedRanges = false

    private struct TwoSegmentReadPayload {
        let firstBase: UnsafePointer<CChar>?
        let firstCount: UInt32
        let secondBase: UnsafePointer<CChar>?
        let secondCount: UInt32
    }

    /// With `limitsTime`, a parse that uses more processor time than its text should need returns `nil`.
    public init(language: OpaquePointer, limitsTime: Bool = false) {
        guard let parser = ts_parser_new() else {
            preconditionFailure("ts_parser_new returned nil")
        }
        guard ts_parser_set_language(parser, language) else {
            ts_parser_delete(parser)
            preconditionFailure("ts_parser_set_language failed")
        }
        self.rawPointer = parser
        self.limitsTime = limitsTime
    }

    /// A parser for the text inside one block. The grammar needs seconds for a few kilobytes of `**` and `__`
    /// that never close, so its time is limited.
    static func forInlineText() -> ManagedTSParser {
        guard let language = tree_sitter_markdown_inline() else {
            preconditionFailure("tree_sitter_markdown_inline returned nil")
        }
        return ManagedTSParser(language: language, limitsTime: true)
    }

    /// On a fast core dense ordinary text needs about 1 ms for each kilobyte, and up to 7 times that on the slow cores that
    /// macOS gives a hidden app. Not 50 ms for all, because a file can have many short paragraphs of marks that never close.
    static func cpuTimeLimitNanoseconds(byteCount: Int) -> UInt64 {
        min(5_000_000 + 10_000 * UInt64(byteCount), 50_000_000)
    }

    deinit {
        ts_parser_delete(rawPointer)
    }

    public func reset() {
        ts_parser_reset(rawPointer)
    }

    @discardableResult
    public func setIncludedRanges(_ ranges: [TSRange]) -> Bool {
        if ranges.isEmpty {
            if !hasCustomIncludedRanges {
                return true
            }
            let ok = ts_parser_set_included_ranges(rawPointer, nil, 0)
            if ok {
                hasCustomIncludedRanges = false
            }
            return ok
        }
        let ok = ranges.withUnsafeBufferPointer { buffer in
            ts_parser_set_included_ranges(rawPointer, buffer.baseAddress, UInt32(buffer.count))
        }
        if ok {
            hasCustomIncludedRanges = true
        }
        return ok
    }

    public func parse(buffer: UTF8GapBuffer, oldTree: ManagedTSTree? = nil) -> ManagedTSTree? {
        _ = setIncludedRanges([])
        return buffer.withSegments { first, second in
            parseSegments(first: first, second: second, oldTree: oldTree)
        }
    }

    public func parseSlice(
        buffer: UTF8GapBuffer,
        range: UTF8ByteRange,
        includedRanges: [TSRange] = [],
        oldTree: ManagedTSTree? = nil
    ) -> ManagedTSTree? {
        guard setIncludedRanges(includedRanges) else {
            return nil
        }
        return buffer.withRangeSegments(range) { first, second in
            parseSegments(first: first, second: second, oldTree: oldTree)
        } ?? nil
    }

    public func parse(bytes: [UInt8], oldTree: ManagedTSTree? = nil) -> ManagedTSTree? {
        _ = setIncludedRanges([])
        return bytes.withUnsafeBufferPointer { buffer in
            parseSegments(
                first: buffer,
                second: UnsafeBufferPointer(start: nil, count: 0),
                oldTree: oldTree
            )
        }
    }

    private func parseSegments(
        first: UnsafeBufferPointer<UInt8>,
        second: UnsafeBufferPointer<UInt8>,
        oldTree: ManagedTSTree?
    ) -> ManagedTSTree? {
        let firstCChar = first.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
        let secondCChar = second.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
        var payload = TwoSegmentReadPayload(
            firstBase: firstCChar,
            firstCount: UInt32(clamping: first.count),
            secondBase: secondCChar,
            secondCount: UInt32(clamping: second.count)
        )

        let rawTree: OpaquePointer? = withUnsafeMutablePointer(to: &payload) { payloadPtr in
            let input = TSInput(
                payload: UnsafeMutableRawPointer(payloadPtr),
                read: Self.readTwoSegments,
                encoding: TSInputEncodingUTF8,
                decode: nil
            )
            guard limitsTime else {
                return ts_parser_parse(rawPointer, oldTree?.rawPointer, input)
            }
            // The thread's own clock, so that a busy Mac does not change which paragraphs are styled.
            var deadline = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                + Self.cpuTimeLimitNanoseconds(byteCount: first.count + second.count)
            return withUnsafeMutablePointer(to: &deadline) { deadline in
                let options = TSParseOptions(payload: UnsafeMutableRawPointer(deadline)) { state in
                    guard let deadline = state?.pointee.payload else {
                        return false
                    }
                    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) > deadline.load(as: UInt64.self)
                }
                let tree = ts_parser_parse_with_options(rawPointer, oldTree?.rawPointer, input, options)
                if tree == nil {
                    // Otherwise the next parse would go on with this text.
                    ts_parser_reset(rawPointer)
                }
                return tree
            }
        }

        return rawTree.map(ManagedTSTree.init(rawPointer:))
    }

    private static let readTwoSegments: @convention(c) (
        UnsafeMutableRawPointer?,
        UInt32,
        TSPoint,
        UnsafeMutablePointer<UInt32>?
    ) -> UnsafePointer<CChar>? = { rawPayload, byteIndex, _, bytesReadOut in
        guard let rawPayload, let bytesReadOut else {
            bytesReadOut?.pointee = 0
            return nil
        }
        let payload = rawPayload.assumingMemoryBound(to: TwoSegmentReadPayload.self).pointee
        if byteIndex < payload.firstCount, let firstBase = payload.firstBase {
            bytesReadOut.pointee = payload.firstCount - byteIndex
            return firstBase.advanced(by: Int(byteIndex))
        }
        let suffixOffset = byteIndex - payload.firstCount
        if suffixOffset < payload.secondCount, let secondBase = payload.secondBase {
            bytesReadOut.pointee = payload.secondCount - suffixOffset
            return secondBase.advanced(by: Int(suffixOffset))
        }
        bytesReadOut.pointee = 0
        return nil
    }
}
