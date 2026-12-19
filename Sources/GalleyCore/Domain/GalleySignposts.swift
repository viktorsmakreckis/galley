import OSLog

public struct GalleySignposts: Sendable {
    public static let subsystem = "com.galley.app"
    public static let category = "Performance"
    public static let shared = GalleySignposts()

    public enum Interval: String, Sendable, Equatable, Hashable, CaseIterable {
        case editToFrame = "edit -> parse -> layout -> frame"
        case worktreeReload = "FSEvents -> Worktree diff -> coordinated reload"
        case quickSwitcherRank = "Cmd+T query -> filter -> rank"
        case workspaceSwitch = "Workspace switch -> first interactive frame"

        public var staticName: StaticString {
            switch self {
            case .editToFrame:
                return "edit -> parse -> layout -> frame"
            case .worktreeReload:
                return "FSEvents -> Worktree diff -> coordinated reload"
            case .quickSwitcherRank:
                return "Cmd+T query -> filter -> rank"
            case .workspaceSwitch:
                return "Workspace switch -> first interactive frame"
            }
        }
    }

    private let signposter: OSSignposter

    public init(
        subsystem: String = GalleySignposts.subsystem,
        category: String = GalleySignposts.category
    ) {
        self.signposter = OSSignposter(subsystem: subsystem, category: category)
    }

    public func beginInterval(_ interval: Interval) -> OSSignpostIntervalState {
        signposter.beginInterval(interval.staticName)
    }

    public func endInterval(_ interval: Interval, _ state: OSSignpostIntervalState) {
        signposter.endInterval(interval.staticName, state)
    }

    public func withInterval<T>(_ interval: Interval, _ body: () throws -> T) rethrows -> T {
        let state = beginInterval(interval)
        defer { endInterval(interval, state) }
        return try body()
    }
}
