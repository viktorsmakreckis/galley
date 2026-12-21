public enum AppearancePreference: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case system
    case light
    case dark

    public static let defaultPreference: AppearancePreference = .system

    public var displayName: String {
        switch self {
        case .system:
            return "System"
        case .light:
            return "Light"
        case .dark:
            return "Dark"
        }
    }

    public var commandId: CommandId {
        switch self {
        case .system:
            return .setAppearanceSystem
        case .light:
            return .setAppearanceLight
        case .dark:
            return .setAppearanceDark
        }
    }

    public init?(commandId: CommandId) {
        switch commandId {
        case .setAppearanceSystem:
            self = .system
        case .setAppearanceLight:
            self = .light
        case .setAppearanceDark:
            self = .dark
        default:
            return nil
        }
    }
}
