import SwiftUI
import Testing

@Suite("Larger Text")
struct PhoneTextScaleTests {
    /// Each of the design's sizes grows with the system style nearest it.
    @Test(arguments: [
        (9.0, Font.TextStyle.caption2), (10, .caption2), (10.5, .caption2), (11, .caption2),
        (12, .caption), (13, .footnote), (14, .subheadline), (15, .subheadline), (16, .callout),
        (17, .body), (20, .title3), (22, .title2), (24, .title2), (26, .title), (28, .title),
        (30, .title), (34, .largeTitle), (48, .largeTitle), (60, .largeTitle),
    ])
    func style(size: Double, expected: Font.TextStyle) {
        #expect(PhoneTextScale.style(for: size) == expected)
    }

    /// Charts stop first, then the figures, then the labels.
    @Test func capsInOrder() {
        #expect(PhoneTextScale.chartCap < PhoneTextScale.figureCap)
        #expect(PhoneTextScale.figureCap < PhoneTextScale.labelCap)
        #expect(DynamicTypeSize.large < PhoneTextScale.chartCap)
    }
}
