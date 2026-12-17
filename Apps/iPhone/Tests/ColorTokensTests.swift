import Foundation
import OboloCore
import Testing

@Suite("Colours in both themes")
struct ColorTokensTests {
    /// What each was before there was a light theme, as it was written then.
    @Test("The dark values are the ones there were")
    func dark() {
        let before: [(ColorToken, UInt32, Double)] = [
            (ColorTokens.bg000, 0x050506, 1), (ColorTokens.bg100, 0x0A0A0B, 1), (ColorTokens.bg200, 0x161617, 1),
            (ColorTokens.bg300, 0x202022, 1), (ColorTokens.bg400, 0x2B2B2D, 1), (ColorTokens.line, 0x28282A, 1),
            (ColorTokens.lineStrong, 0x6B6B70, 1), (ColorTokens.ink, 0xF2F2F0, 1), (ColorTokens.inkMuted, 0x9A9A9F, 1),
            (ColorTokens.inkDisabled, 0x5C5C60, 1), (ColorTokens.accent, 0xF2703A, 1), (ColorTokens.accentInk, 0x150A05, 1),
            (ColorTokens.accentTint, 0x2B1A11, 1), (ColorTokens.positive, 0x4ADE80, 1), (ColorTokens.warning, 0xF5C542, 1),
            (ColorTokens.danger, 0xFF6B5E, 1), (ColorTokens.cycleYearly, 0xF5C542, 1), (ColorTokens.floorGrid, 0x303033, 1),
            // `Palette.ink` and `Palette.accentInk`.
            (ColorTokens.letterWhite, 0xF2F2F0, 1), (ColorTokens.letterOnWhite, 0x150A05, 1),
            // `bg100` in a `line` edge; `bg300` without one.
            (ColorTokens.segmentTrack, 0x0A0A0B, 1), (ColorTokens.segmentTrackEdge, 0x28282A, 1), (ColorTokens.segmentOn, 0x202022, 1),
            (ColorTokens.segmentOnEdge, 0x28282A, 0), (ColorTokens.segmentShadow, 0x000000, 0),
            // `bg400`, `ink` at 8%, `bg000` at half, black at 60%.
            (ColorTokens.grab, 0x2B2B2D, 1), (ColorTokens.sheetEdge, 0xF2F2F0, 0.08), (ColorTokens.scrim, 0x050506, 0.5),
            (ColorTokens.panelShadow, 0x000000, 0.6), (ColorTokens.retry, 0xA23D18, 1),
            // `warning` at 35%; `bg400`; `inkDisabled`.
            (ColorTokens.attentionEdge, 0xF5C542, 0.35), (ColorTokens.monthToCome, 0x2B2B2D, 1), (ColorTokens.monthToComeEdge, 0x5C5C60, 1),
            (ColorTokens.paidTop, 0x5C5C61, 1), (ColorTokens.paidLeft, 0x2C2C2F, 1), (ColorTokens.paidRight, 0x3E3E42, 1),
            (ColorTokens.paidEdge, 0x808086, 1), (ColorTokens.litTop, 0xF2F2F0, 1), (ColorTokens.litLeft, 0xA9A9A6, 1),
            (ColorTokens.litRight, 0xCFCFCC, 1), (ColorTokens.litEdge, 0xFFFFFF, 1), (ColorTokens.nextTop, 0xF2703A, 1),
            (ColorTokens.nextLeft, 0x8F4322, 1), (ColorTokens.nextRight, 0xB8552C, 1), (ColorTokens.nextEdge, 0xFFA47C, 1),
            (ColorTokens.stripe, 0x77777D, 1), (ColorTokens.toComeEdge, 0x3A3A3E, 1), (ColorTokens.floorTile, 0x232325, 1),
            (ColorTokens.frameEdge, 0x2F2F31, 1), (ColorTokens.historyLabel, 0x6B6B70, 1), (ColorTokens.paidSwatch, 0x5C5C61, 1),
        ]
        for (token, hex, alpha) in before { #expect(token.dark == hex && token.darkAlpha == alpha) }
        #expect(before.count == 51)
    }

    @Test("The light values are the spec's")
    func light() {
        let spec: [(ColorToken, UInt32)] = [
            (ColorTokens.bg000, 0xE9E9EC), (ColorTokens.bg100, 0xF4F4F6), (ColorTokens.bg200, 0xFFFFFF), (ColorTokens.bg300, 0xF3F3F5),
            (ColorTokens.bg400, 0xE9E9ED), (ColorTokens.line, 0xE4E4E9), (ColorTokens.lineStrong, 0xB4B4BC), (ColorTokens.ink, 0x141416),
            (ColorTokens.inkMuted, 0x6B6B73), (ColorTokens.inkDisabled, 0xA9A9B1), (ColorTokens.accent, 0xF2703A),
            (ColorTokens.accentInk, 0xFFFFFF), (ColorTokens.accentTint, 0xFDECE3), (ColorTokens.positive, 0x1F9D55),
            (ColorTokens.warning, 0xB58500), (ColorTokens.danger, 0xDC3B2F), (ColorTokens.cycleYearly, 0xF5C542),
        ]
        for (token, hex) in spec { #expect(token.light == hex && token.lightAlpha == 1) }
        #expect(ColorTokens.scrim.lightAlpha == 0.22 && ColorTokens.panelShadow.lightAlpha == 0.18)
        #expect(ColorTokens.sheetEdge.lightAlpha == 0.06 && ColorTokens.segmentShadow.lightAlpha == 0.08)
    }

    @Test("Each setting's theme, and the last one until the library is read")
    func theme() {
        #expect(Theme(.dark) == .dark && Theme(.light) == .light && Theme(.auto) == .system)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        // A first launch is dark, as a new library is.
        #expect(Theme.shown(nil, defaults: defaults) == .dark && Settings(baseCurrency: "EUR").appearance == .dark)
        Theme.light.remember(in: defaults)
        #expect(Theme.shown(nil, defaults: defaults) == .light)
        // The library's own wins: one that says dark is dark.
        #expect(Theme.shown(.dark, defaults: defaults) == .dark && Theme.shown(.auto, defaults: defaults) == .system)
    }
}
