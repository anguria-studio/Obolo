import Foundation
import OboloCore

/// What the app is drawn in.
enum Theme: String, Sendable {
    case dark, light
    /// iOS's own.
    case system

    init(_ setting: AppearanceSetting) {
        switch setting {
        case .dark: self = .dark
        case .light: self = .light
        case .auto: self = .system
        }
    }

    private static let key = "lastTheme"

    /// The library's, or before it is read the one it had at the last launch: light is not
    /// dark first. `setting` is `nil` while there is none to read.
    static func shown(_ setting: AppearanceSetting?, defaults: UserDefaults) -> Theme {
        setting.map(Theme.init) ?? defaults.string(forKey: key).flatMap(Theme.init(rawValue:)) ?? .dark
    }

    func remember(in defaults: UserDefaults) { defaults.set(rawValue, forKey: Self.key) }
}
