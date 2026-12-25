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
    /// The host can't be shown in a way that a reader could trust.
    case refuse
}

/// Galley hides the address of a link, so it asks before a link does something that its text does not tell.
public enum LinkOpenPolicy {
    public static func decision(for url: URL, displayText: String) -> LinkOpenDecision {
        guard !LinkAddress.hasOverlongUnclearHost(url) else {
            return .refuse
        }
        // The text as it looks, and as it is written. Neither may name another place.
        let look = withoutLookalikes(displayText)
        let hosts = [hostNamed(by: look, endsInLatin: true), hostNamed(by: displayText)]
        let falseHost = hosts.lazy.compactMap(\.self).first { $0 != host(of: url) }
        if falseHost == nil, isClear(look), isClear(displayText), opensWithoutQuestion(url) {
            return .open
        }
        return .ask(LinkOpenQuestion(
            address: LinkAddress.shortened(url, limit: 200),
            falseHost: falseHost.map { LinkAddress.shortened($0, limit: 60) }
        ))
    }

    private static func opensWithoutQuestion(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https":
            return LinkAddress.hasClearHost(url)
        case "mailto":
            return true
        default:
            return false
        }
    }

    /// “https:// sign in” looks like an address and names no host. “HTTP: a guide” does not look like one.
    private static func isClear(_ text: String) -> Bool {
        hostNamed(by: text) != nil
            || visible(text).range(of: "^https?:\\s*[/\\\\]", options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// The host when `text` is a web address: it starts with `http:`, `https:`, `www.` or a host name, or has `http://` or
    /// `https://` in it.
    static func hostNamed(by text: String, endsInLatin: Bool = false) -> String? {
        let text = visible(text)
        // `HTTP:404` is a status.
        guard text.range(of: "^https?:[0-9]{3}$", options: [.regularExpression, .caseInsensitive]) == nil else {
            return nil
        }
        if let scheme = webScheme(atStartOf: text) {
            return host(afterScheme: text[scheme.upperBound...])
        }
        let start = String(text.prefix { !"/\\?#".contains($0) })
        if text.lowercased().hasPrefix("www.") || isHostName(start, endsInLatin: endsInLatin) {
            return host(atStartOf: text[...])
        }
        return text.range(of: "https?://", options: [.regularExpression, .caseInsensitive])
            .flatMap { host(afterScheme: text[$0.upperBound...]) }
    }

    /// Characters that nobody can see must not hide what the text looks like.
    private static func visible(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .format && !$0.properties.isDefaultIgnorableCodePoint
        }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{3002}", with: ".")
    }

    /// `ｈｔｔｐｓ：／／apple．com` and `apple․com∕login` look like an address too, and nobody sees a hair space.
    /// But `第１章．概要` is an ordinary heading, so a host in this reading has to end in Latin letters.
    private static func withoutLookalikes(_ text: String) -> String {
        let lookalikes: [Unicode.Scalar: Unicode.Scalar] = [
            "\u{A4F8}": ".",
            "\u{2044}": "/", "\u{2215}": "/", "\u{2571}": "/", "\u{27CB}": "/", "\u{29F8}": "/",
            "\u{02D0}": ":", "\u{2236}": ":", "\u{A789}": ":"
        ]
        let blanks: Set<Unicode.Scalar> = ["\u{2006}", "\u{2009}", "\u{200A}", "\u{202F}", "\u{205F}", "\u{2800}"]
        let shown = text.unicodeScalars.filter { !blanks.contains($0) }.map { lookalikes[$0] ?? $0 }
        return String(String.UnicodeScalarView(shown)).precomposedStringWithCompatibilityMapping
    }

    private static func webScheme(atStartOf text: String) -> Range<String.Index>? {
        text.range(of: "^https?:", options: [.regularExpression, .caseInsensitive])
    }

    private static func host(afterScheme rest: Substring) -> String? {
        if let host = host(atStartOf: rest.drop { "/\\".contains($0) }) {
            return host
        }
        // `https:// example.com` still looks like that host, but `https:// or` does not.
        let next = host(atStartOf: rest.drop { "/\\".contains($0) || $0.isWhitespace })
        return next.flatMap { isHostName($0) ? $0 : nil }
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
    private static func isHostName(_ text: String, endsInLatin: Bool = false) -> Bool {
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
        return hasOnlyLabels && (endings.contains(last) || !endsInLatin && (isForeign || last.hasPrefix("xn--")))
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
