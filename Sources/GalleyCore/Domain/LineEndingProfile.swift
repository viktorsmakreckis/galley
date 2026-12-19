public enum LineEnding: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case lf
    case crlf
    case cr

    public var bytes: [UInt8] {
        switch self {
        case .lf:
            return [0x0A]
        case .crlf:
            return [0x0D, 0x0A]
        case .cr:
            return [0x0D]
        }
    }

    public var string: String {
        switch self {
        case .lf:
            return "\n"
        case .crlf:
            return "\r\n"
        case .cr:
            return "\r"
        }
    }

    public var displayName: String {
        switch self {
        case .lf:
            return "LF"
        case .crlf:
            return "CRLF"
        case .cr:
            return "CR"
        }
    }
}

public enum LineEndingProfile: Sendable, Equatable, Hashable, Codable {
    case lf
    case crlf
    case cr
    case mixed([LineEnding])

    public static func from(lineEndings: [LineEnding]) -> LineEndingProfile {
        guard let first = lineEndings.first else {
            return .lf
        }
        if lineEndings.allSatisfy({ $0 == first }) {
            switch first {
            case .lf:
                return .lf
            case .crlf:
                return .crlf
            case .cr:
                return .cr
            }
        }
        return .mixed(lineEndings)
    }

    public func ending(forLineAt index: Int) -> LineEnding {
        switch self {
        case .lf:
            return .lf
        case .crlf:
            return .crlf
        case .cr:
            return .cr
        case .mixed(let endings):
            if endings.indices.contains(index) {
                return endings[index]
            }
            if index < 0 {
                return endings.first ?? .lf
            }
            return endings.last ?? .lf
        }
    }

    public var displayName: String {
        switch self {
        case .lf:
            return "LF"
        case .crlf:
            return "CRLF"
        case .cr:
            return "CR"
        case .mixed:
            return "Mixed"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case lineEndings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "lf":
            self = .lf
        case "crlf":
            self = .crlf
        case "cr":
            self = .cr
        case "mixed":
            let endings = try container.decode([LineEnding].self, forKey: .lineEndings)
            self = Self.from(lineEndings: endings)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Unknown LineEndingProfile kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .lf:
            try container.encode("lf", forKey: .kind)
        case .crlf:
            try container.encode("crlf", forKey: .kind)
        case .cr:
            try container.encode("cr", forKey: .kind)
        case .mixed(let endings):
            let normalized = Self.from(lineEndings: endings)
            switch normalized {
            case .mixed(let normalizedEndings):
                try container.encode("mixed", forKey: .kind)
                try container.encode(normalizedEndings, forKey: .lineEndings)
            case .lf, .crlf, .cr:
                try normalized.encode(to: encoder)
            }
        }
    }
}
