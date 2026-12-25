import Foundation

/// What to ask before a link leaves Galley.
public struct LinkOpenQuestion: Sendable, Equatable {
    /// The real address, short enough to read.
    public let address: String
    /// The host that the text of the link names, when the link goes somewhere else.
    public let falseHost: String?
}

public enum LinkOpenDecision: Sendable, Equatable {
    case open
    case ask(LinkOpenQuestion)
}

/// Galley hides the address of a link, so it asks before a link does something that its text does not tell.
public enum LinkOpenPolicy {
    public static func decision(for url: URL, displayText: String) -> LinkOpenDecision {
        let named = hostNamed(by: displayText)
        let falseHost = named == host(of: url) ? nil : named
        if falseHost == nil, ["http", "https", "mailto"].contains(url.scheme?.lowercased()) {
            return .open
        }
        return .ask(LinkOpenQuestion(
            address: LinkAddress.shortened(url, limit: 200),
            falseHost: falseHost.map { LinkAddress.shortened($0, limit: 60) }
        ))
    }

    /// The host when `text` is a web address: it starts with `http://`, `https://` or `www.`, or is only a host name.
    static func hostNamed(by text: String) -> String? {
        // Characters that nobody can see must not hide what the text looks like.
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{3002}", with: ".")
        for scheme in ["https://", "http://"] where visible.lowercased().hasPrefix(scheme) {
            return host(atStartOf: visible.dropFirst(scheme.count))
        }
        if visible.lowercased().hasPrefix("www.") || isHostName(visible) {
            return host(atStartOf: visible[...])
        }
        return nil
    }

    private static func host(atStartOf address: Substring) -> String? {
        let authority = address.prefix { !$0.isWhitespace && !"/\\?#".contains($0) }
        let hostAndPort = authority.split(separator: "@", omittingEmptySubsequences: false).last ?? ""
        // `https://example.com,` or `https://example.com…` in a sentence.
        let end = hostAndPort.lastIndex { $0.isLetter || $0.isNumber || $0 == "]" }
        guard let end else {
            return nil
        }
        let written = String(hostAndPort[...end])
        return URL(string: "https://" + written).flatMap(host) ?? written.lowercased()
    }

    /// Without `www.`, and in the form that a browser uses, so that a Cyrillic “а” differs from a Latin one.
    private static func host(of url: URL) -> String? {
        guard var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else {
            return nil
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Text such as `os.path`, `node.js`, `README.md` or `e.g.` has dots too, so the last part has to be one that
    /// addresses end with.
    private static func isHostName(_ text: String) -> Bool {
        let hostAndPort = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if hostAndPort.count == 2, hostAndPort[1].isEmpty || !hostAndPort[1].allSatisfy(\.isNumber) {
            return false
        }
        let name = hostAndPort[0].hasSuffix(".") ? hostAndPort[0].dropLast() : hostAndPort[0]
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last?.lowercased() else {
            return false
        }
        let hasOnlyLabels = labels.allSatisfy { label in
            !label.isEmpty && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
        let isForeign = last.count >= 2 && last.allSatisfy(\.isLetter) && !last.utf8.allSatisfy { $0 < 0x80 }
        return hasOnlyLabels && (isForeign || last.hasPrefix("xn--") || endings.contains(last))
    }

    private static let endings: Set<String> = {
        let countries = Locale.Region.isoRegions.map { $0.identifier.lowercased() }.filter { $0.count == 2 }
        let common = """
        ac app biz blog cloud club com dev edu eu gov info int live mil net news online org page shop site store support \
        tech top uk website wiki xyz
        """
        // Also countries, but far more often the end of a file name.
        let files: Set = ["cc", "md", "mm", "py", "rs", "sh", "tf"]
        return Set(countries).union(common.split(separator: " ").map(String.init)).subtracting(files)
    }()
}
