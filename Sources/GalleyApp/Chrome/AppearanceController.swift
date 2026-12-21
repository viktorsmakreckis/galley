import AppKit
import Foundation
import GalleyCore
import QuartzCore

@MainActor
public final class AppearanceController {
    public static let userDefaultsKey = "com.galley.appearancePreference"
    public static let shared = AppearanceController()

    public private(set) var preference: AppearancePreference
    public var onPreferenceChange: ((AppearancePreference) -> Void)?

    private let userDefaults: UserDefaults
    private let applyAppAppearance: (NSAppearance?) -> Void

    public init(
        userDefaults: UserDefaults = .standard,
        applyAppAppearance: ((NSAppearance?) -> Void)? = nil
    ) {
        self.userDefaults = userDefaults
        self.applyAppAppearance = applyAppAppearance ?? { appearance in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            NSApplication.shared.appearance = appearance
            CATransaction.commit()
        }
        if let rawValue = userDefaults.string(forKey: Self.userDefaultsKey),
           let stored = AppearancePreference(rawValue: rawValue)
        {
            self.preference = stored
        } else {
            self.preference = .defaultPreference
        }
    }

    public static func nsAppearance(for preference: AppearancePreference) -> NSAppearance? {
        switch preference {
        case .system:
            return nil
        case .light:
            return NSAppearance(named: .aqua)
        case .dark:
            return NSAppearance(named: .darkAqua)
        }
    }

    public func applyCurrentPreference() {
        applyAppAppearance(Self.nsAppearance(for: preference))
    }

    @discardableResult
    public func setPreference(
        _ newPreference: AppearancePreference,
        persist: Bool = true,
        apply: Bool = true
    ) -> AppearancePreference {
        preference = newPreference
        if persist {
            userDefaults.set(newPreference.rawValue, forKey: Self.userDefaultsKey)
        }
        if apply {
            applyAppAppearance(Self.nsAppearance(for: newPreference))
        }
        onPreferenceChange?(newPreference)
        return newPreference
    }
}
