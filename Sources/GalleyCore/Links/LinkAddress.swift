import Foundation

/// Writes an address or a path so that a reader can trust it.
public enum LinkAddress {
    /// Cuts a long address where it matters least. The scheme and the end of the host always stay: whoever wrote the
    /// link picks everything else, and could push the host out of sight. An unclear host stays whole, unless it is longer
    /// than any real one.
    public static func shortened(_ url: URL, limit: Int) -> String {
        let address = url.absoluteString
        guard address.count > limit else {
            return address
        }
        guard let parts = Parts(of: address) else {
            return shortened(address, limit: limit)
        }
        var host = String(parts.host)
        if parts.hasOverlongUnclearHost {
            host = shortened(host, limit: 100)
        } else if parts.hasClearHost, host.count > 100 {
            host = "…" + host.suffix(99)
        }
        let user = shortened(String(parts.user), limit: 30)
        let port = shortened(String(parts.port), limit: 10)
        let start = "\(parts.scheme)\(user)\(host)\(port)"
        return start + shortened(String(parts.rest), limit: max(40, limit - start.count))
    }

    /// Whether every program reads the same host. A browser drops or changes some characters that are written as `%XX`.
    static func hasClearHost(_ url: URL) -> Bool {
        Parts(of: url.absoluteString)?.hasClearHost ?? false
    }

    /// Nobody could read who such an address belongs to, and no real host is that long.
    static func hasOverlongUnclearHost(_ url: URL) -> Bool {
        Parts(of: url.absoluteString)?.hasOverlongUnclearHost ?? false
    }

    private struct Parts {
        /// With `://`.
        let scheme: Substring
        /// With `@`, or empty.
        let user: Substring
        let host: Substring
        /// With `:`, or empty.
        let port: Substring
        let rest: Substring

        init?(of address: String) {
            guard let schemeEnd = address.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression)?.upperBound else {
                return nil
            }
            let authority = address[schemeEnd...].prefix { !"/?#".contains($0) }
            let hostStart = authority.lastIndex(of: "@").map(authority.index(after:)) ?? authority.startIndex
            let hostAndPort = authority[hostStart...]
            let portStart = hostAndPort.range(of: ":[0-9]*$", options: .regularExpression)?.lowerBound ?? authority.endIndex
            scheme = address[..<schemeEnd]
            user = authority[..<hostStart]
            host = authority[hostStart..<portStart]
            port = authority[portStart...]
            rest = address[authority.endIndex...]
        }

        var hasClearHost: Bool {
            host.range(of: "^([A-Za-z0-9._-]+|\\[[0-9A-Fa-f:.]+\\])$", options: .regularExpression) != nil
        }

        var hasOverlongUnclearHost: Bool {
            host.count > 253 && !hasClearHost
        }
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
