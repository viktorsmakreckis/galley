import CTreeSitter

public struct LinkReferenceDefinition: Sendable, Equatable {
    public let destination: String
    public let title: String?

    public init(destination: String, title: String?) {
        self.destination = destination
        self.title = title
    }
}

/// Every link reference definition (`[label]: destination "title"`) in a document, by label.
public struct LinkReferenceDefinitionIndex: Sendable, Equatable {
    private struct Entry: Sendable, Equatable {
        var startByte: Int
        var endByte: Int
        let label: String
        let definition: LinkReferenceDefinition
    }

    private var entries: [Entry]
    private var definitionsByLabel: [String: LinkReferenceDefinition]

    public init(engine: DualGrammarEngine) {
        entries = Self.entries(overlapping: 0..<(engine.buffer.byteCount + 1), in: engine)
        definitionsByLabel = Dictionary(
            entries.map { ($0.label, $0.definition) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public var count: Int {
        entries.count
    }

    public func definition(forLabel rawLabel: String) -> LinkReferenceDefinition? {
        definitionsByLabel[LinkMarkup.normalizedLabel(rawLabel)]
    }

    /// Returns the labels that got their first definition or lost their last one. Text in brackets with such a label
    /// has just become a link, or stopped being one.
    @discardableResult
    public mutating func update(after result: EngineEditResult, in engine: DualGrammarEngine) -> Set<String> {
        let oldRange = result.bridgeEdit.oldByteRange
        let newRange = result.bridgeEdit.newByteRange
        let delta = newRange.upperBound.rawValue - oldRange.upperBound.rawValue

        // One byte wider than the change, so a definition that ends or starts at it counts as overlapping.
        let changed = [newRange] + result.changedBlockRanges.map(\.byteRange)
        var start = max(0, changed.map(\.lowerBound.rawValue).min()! - 1)
        var end = changed.map(\.upperBound.rawValue).max()! + 1

        // An edit can shrink a definition away from the edited bytes, or split one in two. So the range
        // grows until no definition, old or new, crosses its edges. Everything outside it only moved.
        var firstStale = 0
        var firstMoved = 0
        var fresh: [Entry] = []
        while true {
            firstStale = entries.partitioningIndex { $0.endByte > start }
            firstMoved = entries.partitioningIndex { $0.startByte >= end - delta }
            fresh = Self.entries(overlapping: start..<end, in: engine)
            let stale = entries[firstStale..<firstMoved]
            let widerStart = min(start, stale.first?.startByte ?? start, fresh.first?.startByte ?? start)
            let widerEnd = max(end, stale.last.map { $0.endByte + delta } ?? end, fresh.last?.endByte ?? end)
            if widerStart == start, widerEnd == end {
                break
            }
            start = widerStart
            end = widerEnd
        }

        for index in firstMoved..<entries.count {
            entries[index].startByte += delta
            entries[index].endByte += delta
        }

        let stale = entries[firstStale..<firstMoved]
        let changesLookup = !stale.elementsEqual(fresh) {
            $0.label == $1.label && $0.definition == $1.definition
        }
        let affectedLabels = changesLookup ? Set((stale + fresh).map(\.label)) : []
        entries.replaceSubrange(firstStale..<firstMoved, with: fresh)

        guard !affectedLabels.isEmpty else {
            return []
        }
        let wereDefined = affectedLabels.filter { definitionsByLabel.removeValue(forKey: $0) != nil }
        for entry in entries where affectedLabels.contains(entry.label) && definitionsByLabel[entry.label] == nil {
            definitionsByLabel[entry.label] = entry.definition
        }
        return affectedLabels.filter { wereDefined.contains($0) != (definitionsByLabel[$0] != nil) }
    }

    private static func entries(overlapping bytes: Range<Int>, in engine: DualGrammarEngine) -> [Entry] {
        guard let lower = UTF8ByteOffset(exact: bytes.lowerBound),
              let upper = UTF8ByteOffset(exact: bytes.upperBound),
              let window = UTF8ByteRange(lowerBound: lower, upperBound: upper)
        else {
            return []
        }
        var entries: [Entry] = []
        engine.withBlockTree { blockTree in
            SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: window) { node in
                if SyntaxNode.isType(node, "link_reference_definition") {
                    if let entry = entry(for: node, in: engine.buffer) {
                        entries.append(entry)
                    }
                    return false
                }
                return SyntaxNode.isType(node, "document")
                    || SyntaxNode.isType(node, "section")
                    || SyntaxNode.isType(node, "block_quote")
                    || SyntaxNode.isType(node, "list")
                    || SyntaxNode.isType(node, "list_item")
            }
        }
        return entries
    }

    private static func entry(for node: TSNode, in buffer: UTF8GapBuffer) -> Entry? {
        var label = ""
        var destination: String?
        var title: String?
        for child in SyntaxNode.namedChildren(of: node) {
            if SyntaxNode.isType(child, "link_label") {
                label = LinkMarkup.normalizedLabel(LinkMarkup.text(of: child, in: buffer))
            } else if SyntaxNode.isType(child, "link_destination") {
                destination = LinkMarkup.destination(fromRaw: LinkMarkup.text(of: child, in: buffer))
            } else if SyntaxNode.isType(child, "link_title") {
                title = LinkMarkup.title(fromRaw: LinkMarkup.text(of: child, in: buffer))
            }
        }
        // `[^1]: Smith` is a footnote, as on GitHub.
        guard !label.isEmpty, !label.hasPrefix("^"), let destination else {
            return nil
        }
        return Entry(
            startByte: Int(ts_node_start_byte(node)),
            endByte: Int(ts_node_end_byte(node)),
            label: label,
            definition: LinkReferenceDefinition(destination: destination, title: title)
        )
    }
}

extension Array {
    func partitioningIndex(where belongsInSecondPartition: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = low + (high - low) / 2
            if belongsInSecondPartition(self[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}
