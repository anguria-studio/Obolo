import Foundation
import Observation

/// TEMPORARY: three sets of background blacks to compare on the phone's own screen. The
/// losing two, the choice and its switch in Settings come out once one is picked; the
/// winner's values then go back into `PhoneDS.Palette` and `PhonePalette` as constants.
enum PhoneBackground: String, CaseIterable, Identifiable {
    case now, near, black

    var id: String { rawValue }

    var name: String {
        switch self {
        case .now: "Now"
        case .near: "Near black"
        case .black: "Black"
        }
    }

    struct Tokens: Equatable {
        let bg000, bg100, bg200, bg300, bg400, line: UInt32
    }

    var tokens: Tokens {
        switch self {
        case .now: Tokens(bg000: 0x0B0B0C, bg100: 0x131314, bg200: 0x1A1A1B, bg300: 0x242426, bg400: 0x2F2F31, line: 0x2A2A2C)
        case .near: Tokens(bg000: 0x050506, bg100: 0x0A0A0B, bg200: 0x161617, bg300: 0x202022, bg400: 0x2B2B2D, line: 0x28282A)
        case .black: Tokens(bg000: 0x000000, bg100: 0x000000, bg200: 0x161618, bg300: 0x1F1F21, bg400: 0x2A2A2C, line: 0x29292B)
        }
    }

    /// The tokens in use. Release builds have only the first set.
    @MainActor
    static var tokens: Tokens {
        #if DEBUG
        PhoneBackgroundChoice.shared.background.tokens
        #else
        PhoneBackground.now.tokens
        #endif
    }
}

#if DEBUG
/// The set picked in Settings, remembered, or given at launch: `-background black`. A view
/// that draws with a token reads this, and so redraws when it changes.
@MainActor
@Observable
final class PhoneBackgroundChoice {
    static let shared = PhoneBackgroundChoice(defaults: .standard)
    static let key = "background"

    @ObservationIgnored private let defaults: UserDefaults

    var background: PhoneBackground {
        didSet { defaults.set(background.rawValue, forKey: Self.key) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        background = defaults.string(forKey: Self.key).flatMap(PhoneBackground.init) ?? .now
    }
}
#endif
