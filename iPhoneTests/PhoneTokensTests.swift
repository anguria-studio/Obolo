import Foundation
import OboloCore
import Testing

@Suite("Colours in both themes")
struct PhoneTokensTests {
    /// What each was before there was a light theme, as it was written then.
    @Test("The dark values are the ones there were")
    func dark() {
        let before: [(PhoneToken, UInt32, Double)] = [
            (PhoneTokens.bg000, 0x050506, 1), (PhoneTokens.bg100, 0x0A0A0B, 1), (PhoneTokens.bg200, 0x161617, 1),
            (PhoneTokens.bg300, 0x202022, 1), (PhoneTokens.bg400, 0x2B2B2D, 1), (PhoneTokens.line, 0x28282A, 1),
            (PhoneTokens.lineStrong, 0x6B6B70, 1), (PhoneTokens.ink, 0xF2F2F0, 1), (PhoneTokens.inkMuted, 0x9A9A9F, 1),
            (PhoneTokens.inkDisabled, 0x5C5C60, 1), (PhoneTokens.accent, 0xF2703A, 1), (PhoneTokens.accentInk, 0x150A05, 1),
            (PhoneTokens.accentTint, 0x2B1A11, 1), (PhoneTokens.positive, 0x4ADE80, 1), (PhoneTokens.warning, 0xF5C542, 1),
            (PhoneTokens.danger, 0xFF6B5E, 1), (PhoneTokens.cycleYearly, 0xF5C542, 1), (PhoneTokens.floorGrid, 0x303033, 1),
            // `Palette.ink` and `Palette.accentInk`.
            (PhoneTokens.letterWhite, 0xF2F2F0, 1), (PhoneTokens.letterOnWhite, 0x150A05, 1),
            // `bg100` in a `line` edge; `bg300` without one.
            (PhoneTokens.segmentTrack, 0x0A0A0B, 1), (PhoneTokens.segmentTrackEdge, 0x28282A, 1), (PhoneTokens.segmentOn, 0x202022, 1),
            (PhoneTokens.segmentOnEdge, 0x28282A, 0), (PhoneTokens.segmentShadow, 0x000000, 0),
            // `bg400`, `ink` at 8%, `bg000` at half, black at 60%.
            (PhoneTokens.grab, 0x2B2B2D, 1), (PhoneTokens.sheetEdge, 0xF2F2F0, 0.08), (PhoneTokens.scrim, 0x050506, 0.5),
            (PhoneTokens.panelShadow, 0x000000, 0.6), (PhoneTokens.retry, 0xA23D18, 1),
            // `warning` at 35%; `bg400`; `inkDisabled`.
            (PhoneTokens.attentionEdge, 0xF5C542, 0.35), (PhoneTokens.monthToCome, 0x2B2B2D, 1), (PhoneTokens.monthToComeEdge, 0x5C5C60, 1),
            (PhoneTokens.paidTop, 0x5C5C61, 1), (PhoneTokens.paidLeft, 0x2C2C2F, 1), (PhoneTokens.paidRight, 0x3E3E42, 1),
            (PhoneTokens.paidEdge, 0x808086, 1), (PhoneTokens.litTop, 0xF2F2F0, 1), (PhoneTokens.litLeft, 0xA9A9A6, 1),
            (PhoneTokens.litRight, 0xCFCFCC, 1), (PhoneTokens.litEdge, 0xFFFFFF, 1), (PhoneTokens.nextTop, 0xF2703A, 1),
            (PhoneTokens.nextLeft, 0x8F4322, 1), (PhoneTokens.nextRight, 0xB8552C, 1), (PhoneTokens.nextEdge, 0xFFA47C, 1),
            (PhoneTokens.stripe, 0x77777D, 1), (PhoneTokens.toComeEdge, 0x3A3A3E, 1), (PhoneTokens.floorTile, 0x232325, 1),
            (PhoneTokens.frameEdge, 0x2F2F31, 1), (PhoneTokens.historyLabel, 0x6B6B70, 1), (PhoneTokens.paidSwatch, 0x5C5C61, 1),
        ]
        for (token, hex, alpha) in before { #expect(token.dark == hex && token.darkAlpha == alpha) }
        #expect(before.count == 51)
    }

    @Test("The light values are the spec's")
    func light() {
        let spec: [(PhoneToken, UInt32)] = [
            (PhoneTokens.bg000, 0xE9E9EC), (PhoneTokens.bg100, 0xF4F4F6), (PhoneTokens.bg200, 0xFFFFFF), (PhoneTokens.bg300, 0xF3F3F5),
            (PhoneTokens.bg400, 0xE9E9ED), (PhoneTokens.line, 0xE4E4E9), (PhoneTokens.lineStrong, 0xB4B4BC), (PhoneTokens.ink, 0x141416),
            (PhoneTokens.inkMuted, 0x6B6B73), (PhoneTokens.inkDisabled, 0xA9A9B1), (PhoneTokens.accent, 0xF2703A),
            (PhoneTokens.accentInk, 0xFFFFFF), (PhoneTokens.accentTint, 0xFDECE3), (PhoneTokens.positive, 0x1F9D55),
            (PhoneTokens.warning, 0xB58500), (PhoneTokens.danger, 0xDC3B2F), (PhoneTokens.cycleYearly, 0xF5C542),
        ]
        for (token, hex) in spec { #expect(token.light == hex && token.lightAlpha == 1) }
        #expect(PhoneTokens.scrim.lightAlpha == 0.22 && PhoneTokens.panelShadow.lightAlpha == 0.18)
        #expect(PhoneTokens.sheetEdge.lightAlpha == 0.06 && PhoneTokens.segmentShadow.lightAlpha == 0.08)
    }

    @Test("Each setting's theme, and the last one until the library is read")
    func theme() {
        #expect(PhoneTheme(.dark) == .dark && PhoneTheme(.light) == .light && PhoneTheme(.auto) == .system)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        // A first launch is dark, as a new library is.
        #expect(PhoneTheme.shown(nil, defaults: defaults) == .dark && Settings(baseCurrency: "EUR").appearance == .dark)
        PhoneTheme.light.remember(in: defaults)
        #expect(PhoneTheme.shown(nil, defaults: defaults) == .light)
        // The library's own wins: one that says dark is dark.
        #expect(PhoneTheme.shown(.dark, defaults: defaults) == .dark && PhoneTheme.shown(.auto, defaults: defaults) == .system)
    }
}
