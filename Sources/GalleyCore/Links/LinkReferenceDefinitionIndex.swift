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
        entries = Self.entriesTouching(startByte: 0, endByte: engine.buffer.byteCount, in: engine)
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

    public mutating func update(after result: EngineEditResult, in engine: DualGrammarEngine) {
        let oldRange = result.bridgeEdit.oldByteRange
        let newRange = result.bridgeEdit.newByteRange
        let delta = newRange.upperBound.rawValue - oldRange.upperBound.rawValue

        var start = newRange.lowerBound.rawValue
        var end = newRange.upperBound.rawValue
        for changed in result.changedBlockRanges {
            start = min(start, changed.byteRange.lowerBound.rawValue)
            end = max(end, changed.byteRange.upperBound.rawValue)
        }

        let firstStale = entries.partitioningIndex { $0.endByte >= start }
        let firstMoved = max(firstStale, entries.partitioningIndex { $0.startByte > end - delta })
        for index in firstMoved..<entries.count {
            entries[index].startByte += delta
            entries[index].endByte += delta
        }

        let stale = entries[firstStale..<firstMoved]
        let fresh = Self.entriesTouching(startByte: start, endByte: end, in: engine)
        let changesLookup = !stale.elementsEqual(fresh) {
            $0.label == $1.label && $0.definition == $1.definition
        }
        let affectedLabels = changesLookup ? Set((stale + fresh).map(\.label)) : []
        entries.replaceSubrange(firstStale..<firstMoved, with: fresh)

        guard !affectedLabels.isEmpty else {
            return
        }
        for label in affectedLabels {
            definitionsByLabel[label] = nil
        }
        for entry in entries where affectedLabels.contains(entry.label) && definitionsByLabel[entry.label] == nil {
            definitionsByLabel[entry.label] = entry.definition
        }
    }

    private static func entriesTouching(startByte: Int, endByte: Int, in engine: DualGrammarEngine) -> [Entry] {
        guard let lower = UTF8ByteOffset(exact: max(0, startByte - 1)),
              let upper = UTF8ByteOffset(exact: endByte + 1),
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
        guard !label.isEmpty, let destination else {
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

private extension Array {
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
