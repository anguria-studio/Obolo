import Foundation

/// A colour in both themes, 0xRRGGBB and its opacity.
struct PhoneToken: Equatable, Sendable {
    let dark: UInt32
    let light: UInt32
    var darkAlpha = 1.0
    var lightAlpha = 1.0

    init(_ dark: UInt32, _ light: UInt32, darkAlpha: Double = 1, lightAlpha: Double = 1) {
        self.dark = dark
        self.light = light
        self.darkAlpha = darkAlpha
        self.lightAlpha = lightAlpha
    }
}

/// Every colour of the phone that has a value of its own in each theme: the Mac's
/// (`App/DesignSystem/Instrument.swift`), except the darker backgrounds and `line` of the dark
/// one, which the Mac's values make gray on the phone's OLED screen. The launch screen's
/// colour (`LaunchBackground`) repeats `bg100`.
enum PhoneTokens {
    static let bg000 = PhoneToken(0x050506, 0xE9E9EC)
    static let bg100 = PhoneToken(0x0A0A0B, 0xF4F4F6)
    static let bg200 = PhoneToken(0x161617, 0xFFFFFF)
    static let bg300 = PhoneToken(0x202022, 0xF3F3F5)
    static let bg400 = PhoneToken(0x2B2B2D, 0xE9E9ED)
    static let line = PhoneToken(0x28282A, 0xE4E4E9)
    static let lineStrong = PhoneToken(0x6B6B70, 0xB4B4BC)
    static let ink = PhoneToken(0xF2F2F0, 0x141416)
    static let inkMuted = PhoneToken(0x9A9A9F, 0x6B6B73)
    static let inkDisabled = PhoneToken(0x5C5C60, 0xA9A9B1)
    static let accent = PhoneToken(0xF2703A, 0xF2703A)
    static let accentInk = PhoneToken(0x150A05, 0xFFFFFF)
    static let accentTint = PhoneToken(0x2B1A11, 0xFDECE3)
    static let positive = PhoneToken(0x4ADE80, 0x1F9D55)
    static let warning = PhoneToken(0xF5C542, 0xB58500)
    static let danger = PhoneToken(0xFF6B5E, 0xDC3B2F)
    /// Words on `danger`: near black on the dark theme's coral, white on the light theme's red,
    /// as `accentInk` is on `accent`.
    static let dangerInk = PhoneToken(0x1F0907, 0xFFFFFF)
    /// A yearly charge's mark, as on the Mac.
    static let cycleYearly = PhoneToken(0xF5C542, 0xF5C542)
    /// A letter icon's white, and the letter on it: they don't follow the theme.
    static let letterWhite = PhoneToken(0xF2F2F0, 0xF2F2F0)
    static let letterOnWhite = PhoneToken(0x150A05, 0x150A05)

    // Switches.
    static let segmentTrack = PhoneToken(0x0A0A0B, 0xE9E9ED)
    static let segmentTrackEdge = PhoneToken(0x28282A, 0xE4E4E9, lightAlpha: 0)
    static let segmentOn = PhoneToken(0x202022, 0xFFFFFF)
    static let segmentOnEdge = PhoneToken(0x28282A, 0xE4E4E9, darkAlpha: 0)
    static let segmentShadow = PhoneToken(0x000000, 0x000000, darkAlpha: 0, lightAlpha: 0.08)

    // Sheets and panels.
    static let grab = PhoneToken(0x2B2B2D, 0xD2D2D8)
    static let sheetEdge = PhoneToken(0xF2F2F0, 0x000000, darkAlpha: 0.08, lightAlpha: 0.06)
    static let scrim = PhoneToken(0x050506, 0x000000, darkAlpha: 0.5, lightAlpha: 0.22)
    static let panelShadow = PhoneToken(0x000000, 0x000000, darkAlpha: 0.6, lightAlpha: 0.18)
    /// What tries again to open a library.
    static let retry = PhoneToken(0xA23D18, 0x9E3813)

    // Home.
    /// The cube's floor grid.
    static let floorGrid = PhoneToken(0x303033, 0xD5D5DB)
    static let attentionEdge = PhoneToken(0xF5C542, 0xB58500, darkAlpha: 0.35, lightAlpha: 0.4)
    static let monthToCome = PhoneToken(0x2B2B2D, 0xD9D9DE)
    static let monthToComeEdge = PhoneToken(0x5C5C60, 0xC6C6CD)

    // Detail's payment blocks, the Mac's.
    static let paidTop = PhoneToken(0x5C5C61, 0xE2E2E7)
    static let paidLeft = PhoneToken(0x2C2C2F, 0xB3B3BA)
    static let paidRight = PhoneToken(0x3E3E42, 0xC9C9CF)
    static let paidEdge = PhoneToken(0x808086, 0xA6A6AE)
    static let litTop = PhoneToken(0xF2F2F0, 0x46464C)
    static let litLeft = PhoneToken(0xA9A9A6, 0x0F0F11)
    static let litRight = PhoneToken(0xCFCFCC, 0x2B2B30)
    static let litEdge = PhoneToken(0xFFFFFF, 0x141416)
    static let nextTop = PhoneToken(0xF2703A, 0xF2703A)
    static let nextLeft = PhoneToken(0x8F4322, 0x8F4322)
    static let nextRight = PhoneToken(0xB8552C, 0xB8552C)
    static let nextEdge = PhoneToken(0xFFA47C, 0xFFA47C)
    static let stripe = PhoneToken(0x77777D, 0xA6A6AE)
    static let toComeEdge = PhoneToken(0x3A3A3E, 0xD4D4DA)
    static let floorTile = PhoneToken(0x232325, 0xEEEEF1)
    static let frameEdge = PhoneToken(0x2F2F31, 0xD4D4DA)
    static let historyLabel = PhoneToken(0x6B6B70, 0x6B6B73)
    /// The legend's square for paid: the block's top is too near the ground in light.
    static let paidSwatch = PhoneToken(0x5C5C61, 0xB4B4BC)
}
