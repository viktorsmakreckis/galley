/// Which line of a file with mixed line endings ends in what. Endings belong to lines, and this holds the text that says
/// which lines those are.
public struct LineEndingBase: Sendable, Equatable, Hashable, Codable {
    private struct Version: Sendable, Equatable, Hashable, Codable {
        /// With `\n` for every line break.
        let text: String
        /// One for each line break in `text`.
        let endings: [LineEnding]
    }

    /// The file as it was read. After a save, Undo can bring back a line that `latest` no longer has.
    private let read: Version
    /// The file as it was last read or saved.
    private let latest: Version

    /// `nil` for a file with one kind of ending, which needs no comparing.
    init?(text: String, profile: LineEndingProfile) {
        guard case .mixed(let endings) = profile else {
            return nil
        }
        read = Version(text: text, endings: endings)
        latest = read
    }

    private init(read: Version, latest: Version) {
        self.read = read
        self.latest = latest
    }

    var profile: LineEndingProfile {
        .from(lineEndings: latest.endings)
    }

    /// The base for what comes after `text` is saved.
    func saving(_ text: String) -> LineEndingBase {
        let text = FileCodec.normalizingLineEndings(text)
        if text == latest.text {
            return self
        }
        if text == read.text {
            return LineEndingBase(read: read, latest: read)
        }
        return LineEndingBase(read: read, latest: Version(text: text, endings: endings(for: text)))
    }

    private func endings(for text: String) -> [LineEnding] {
        let map = BufferDiff.lineMap(from: latest.text, to: text)
        var found = [LineEnding?](repeating: nil, count: map.new.lines.count)

        func take(from version: Version, _ old: Int, for new: Int) {
            // The last line can be without an ending.
            if found[new] == nil, version.endings.indices.contains(old) {
                found[new] = version.endings[old]
            }
        }
        map.forEachUnchangedLine { take(from: latest, $0, for: $1) }
        if read != latest, !map.changes.allSatisfy(\.new.isEmpty) {
            BufferDiff.lineMap(from: read.text, to: text).forEachUnchangedLine { take(from: read, $0, for: $1) }
        }
        for change in map.changes {
            for (old, new) in map.replacedLines(in: change) {
                take(from: latest, old, for: new)
            }
        }

        var above = found.lazy.compactMap { $0 }.first ?? latest.endings.first ?? read.endings[0]
        var endings: [LineEnding] = []
        endings.reserveCapacity(found.count)
        for ending in found {
            above = ending ?? above
            endings.append(above)
        }
        if text.utf8.last != 0x0A, !endings.isEmpty {
            endings.removeLast()
        }
        return endings
    }
}

extension DocumentMetadata {
    /// With the line endings that `text`, an edited version of the document, gets in the file.
    public func withLineEndings(for text: String) -> DocumentMetadata {
        guard let base = lineEndingBase?.saving(text) else {
            return self
        }
        var metadata = self
        metadata.lineEndingBase = base
        metadata.lineEndingProfile = base.profile
        return metadata
    }
}
