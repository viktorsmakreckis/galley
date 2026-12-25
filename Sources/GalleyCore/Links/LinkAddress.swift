import Foundation

/// Writes an address or a path so that a reader can trust it.
public enum LinkAddress {
    /// Cuts a long address where it matters least. The scheme and the end of the host always stay: whoever wrote the
    /// link picks everything else, and could push the host out of sight.
    public static func shortened(_ url: URL, limit: Int) -> String {
        let address = url.absoluteString
        guard address.count > limit else {
            return address
        }
        guard let schemeEnd = address.range(of: "://")?.upperBound else {
            return shortened(address, limit: limit)
        }
        let authority = address[schemeEnd...].prefix { !"/?#".contains($0) }
        let rest = address[authority.endIndex...]
        let hostStart = authority.lastIndex(of: "@").map(authority.index(after:)) ?? authority.startIndex
        let user = shortened(String(authority[..<hostStart]), limit: 30)
        let host = authority[hostStart...]
        let shownHost = host.count > 100 ? "…" + host.suffix(99) : String(host)
        let start = address[..<schemeEnd] + user + shownHost
        return start + shortened(String(rest), limit: max(40, limit - start.count))
    }

    /// Keeps both ends of a path or a name. Characters that are invisible, or that turn the direction of the text
    /// around, are written as in an address, for example `%E2%80%AE`.
    public static func shortened(_ text: String, limit: Int) -> String {
        var visible = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator:
                visible += escaped(scalar)
            case .format where !["\u{200C}", "\u{200D}"].contains(scalar):
                visible += escaped(scalar)
            default:
                visible.unicodeScalars.append(scalar)
            }
        }
        guard visible.count > limit else {
            return visible
        }
        let end = (limit - 1) / 2
        return visible.prefix(limit - 1 - end) + "…" + visible.suffix(end)
    }

    private static func escaped(_ scalar: Unicode.Scalar) -> String {
        String(scalar).utf8.map { String(format: "%%%02X", $0) }.joined()
    }
}
